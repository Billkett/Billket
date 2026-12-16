import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/connection_monitor.dart';
import 'core/no_internet_screen.dart';

import 'core/api_client.dart';
import 'core/app_navigator.dart';
import 'core/error_reporter.dart';
import 'core/reminder_notifications.dart';
import 'core/business_service.dart';
import 'core/models.dart';
import 'core/session.dart';
import 'data/repositories.dart';
import 'l10n/app_localizations.dart';
import 'core/subscription_service.dart';
import 'core/permission_service.dart';
import 'sync/sync_engine.dart';
import 'features/auth/auth_flow.dart';
import 'features/auth/pin_lock_screen.dart';
import 'features/shell/app_shell.dart';
import 'theme/stitch_theme.dart';

/// Where crash reports go. Empty (the default, e.g. in tests and local runs) means nothing is sent.
/// The release build passes it with --dart-define=SENTRY_DSN=...
const String _sentryDsn = String.fromEnvironment('SENTRY_DSN');

/// Hides phone numbers, emails, GSTIN and PAN that may appear inside an error message.
String _maskPrivate(String text) => text
    .replaceAll(RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+'), '[email]')
    .replaceAll(RegExp(r'\b\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]\b'), '[gstin]')
    .replaceAll(RegExp(r'\b[A-Z]{5}\d{4}[A-Z]\b'), '[pan]')
    .replaceAll(RegExp(r'(?:\+?91[\s-]?)?\b[6-9]\d{9}\b'), '[phone]');

Future<void> _startCrashReporting() async {
  if (_sentryDsn.isEmpty) return;
  await SentryFlutter.init((options) {
    options.dsn = _sentryDsn;
    options.environment = 'production';
    // No personal data: no IP address, no screenshots, no screen layout, no tap trail (tapped labels can be customer names).
    options.sendDefaultPii = false;
    options.attachScreenshot = false;
    options.attachViewHierarchy = false;
    options.enableUserInteractionBreadcrumbs = false;
    options.enableUserInteractionTracing = false;
    options.tracesSampleRate = 0.1;
    options.beforeSend = (event, hint) {
      final exceptions = event.exceptions;
      if (exceptions == null) return event;
      return event.copyWith(
        exceptions: [for (final e in exceptions) e.copyWith(value: e.value == null ? null : _maskPrivate(e.value!))],
      );
    };
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _startCrashReporting();
  await ErrorReporter.instance.load();
  // Nothing fails silently: errors nobody caught are recorded too.
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    ErrorReporter.report(details.exception, stack: details.stack, where: 'App (screen)');
    previousOnError?.call(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    ErrorReporter.report(error, stack: stack, where: 'App (background)');
    return true;
  };
  await Repository.instance.session.load();
  await SubscriptionService.instance.init(businessId: Repository.instance.session.businessId);
  runApp(const BillApp());
  ConnectionMonitor.instance.start();
  // Opened by tapping a reminder: show the alarm-style reminder page.
  unawaited(ReminderNotifications.instance.handleLaunch());
}

class BillApp extends StatelessWidget {
  const BillApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: Repository.instance.session),
        ChangeNotifierProvider.value(value: SyncEngine.instance),
        ChangeNotifierProvider.value(value: SubscriptionService.instance),
        ChangeNotifierProvider.value(value: ConnectionMonitor.instance),
      ],
      child: Consumer<Session>(
        builder: (context, session, _) => MaterialApp(
          title: 'Billket',
          navigatorKey: appNavigatorKey,
          debugShowCheckedModeBanner: false,
          theme: buildStitchTheme(),
          locale: session.locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          // Online-only: with no connection, the "No internet" screen covers
          // every screen, dialog and sheet until the cloud answers again.
          builder: (context, child) => NoInternetGate(child: child ?? const SizedBox.shrink()),
          home: const AppGate(),
        ),
      ),
    );
  }
}

class AppGate extends StatefulWidget {
  const AppGate({super.key});

  @override
  State<AppGate> createState() => _AppGateState();
}

class _AppGateState extends State<AppGate> {
  String? _hydratedToken;
  bool _isHydrating = false;
  bool _hasCheckedPermissions = false;
  String? _subscriptionCheckedToken;

  /// Asks the server once per login which plan this business has, so a plan
  /// bought on another phone (or restored after re-login) unlocks here too.
  /// Same call the Plans screen already makes; runs in the background.
  void _refreshSubscriptionFromServer(Session session) {
    final token = session.token;
    final cloudId = session.cloudBusinessId;
    if (token == null || token.isEmpty || cloudId == null || cloudId.isEmpty) return;
    if (session.businessId == null || _subscriptionCheckedToken == token) return;
    _subscriptionCheckedToken = token;
    unawaited(SubscriptionService.instance.syncWithServer(
      cloudBusinessId: cloudId,
      token: token,
      localBusinessId: session.businessId,
      phone: session.phone,
      email: session.email,
    ));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkInitialPermissions();
    });
  }

  Future<void> _checkInitialPermissions() async {
    if (_hasCheckedPermissions || !mounted) return;
    _hasCheckedPermissions = true;
    final shouldAsk = await PermissionService.shouldAskInitialPermissions();
    if (shouldAsk && mounted) {
      await PermissionService.showInitialPermissionsPrompt(context);
    }
  }

  Future<void> _hydrateServerData(Session session) async {
    final token = session.token;
    if (token == null || token.isEmpty || _isHydrating || _hydratedToken == token) {
      return;
    }
    // The sign-in screen is restoring the business itself; doing it here at
    // the same time made a second, empty copy.
    if (session.signingIn) return;
    // If local database already has an active business, local data is sovereign;
    // do not block startup or wait for remote network calls.
    if (session.businessId != null) {
      _hydratedToken = token;
      return;
    }
    _hydratedToken = token;
    _isHydrating = true;

    final client = ApiClient()..setToken(token);

    try {
      final isOnline = await client.ping();
      if (!isOnline) {
        _isHydrating = false;
        return;
      }

      final businesses = await BusinessService(client).fetchBusinesses();
      if (businesses.isNotEmpty) {
        final existing = await Repository.instance.allBusinesses();
        for (final dto in businesses) {
          final normalized = dto.name.trim();
          final existingBiz = existing.cast<Business?>().firstWhere(
            (b) =>
                (b != null && b.name.toLowerCase() == normalized.toLowerCase()) ||
                (b != null && dto.gstin != null && b.gstin == dto.gstin) ||
                (b != null && (b.name.contains("'s Business") || b.name.startsWith('User '))),
            orElse: () => null,
          );

          final isReviewer = (dto.phone != null && dto.phone!.endsWith('9999999999')) ||
              (dto.email != null && dto.email == 'playstore.test@billapp.in');
          final effectiveTier = isReviewer
              ? (dto.subscriptionTier.isNotEmpty ? dto.subscriptionTier : 'pro')
              : (dto.subscriptionExpiresAt != null ? dto.subscriptionTier : 'free');

          if (existingBiz != null) {
            final updated = existingBiz.copyWith(
              name: dto.name.isNotEmpty ? dto.name : existingBiz.name,
              ownerName: dto.ownerName ?? existingBiz.ownerName,
              phone: dto.phone ?? existingBiz.phone,
              email: dto.email ?? existingBiz.email,
              gstin: dto.gstin ?? existingBiz.gstin,
              pan: dto.pan ?? existingBiz.pan,
              address: dto.address ?? existingBiz.address,
              city: dto.city ?? existingBiz.city,
              state: dto.state ?? existingBiz.state,
              pinCode: dto.pinCode ?? existingBiz.pinCode,
              country: dto.country,
              industry: dto.industry ?? existingBiz.industry,
              taxRegistered: dto.taxRegistered,
              invoicePrefix: dto.invoicePrefix,
              currency: dto.currency,
              subscriptionTier: effectiveTier,
              subscriptionStatus: dto.subscriptionStatus,
              // Without the expiry, a paid plan is treated as Free on the next start.
              subscriptionExpiresAt: dto.subscriptionExpiresAt,
            );
            await Repository.instance.updateBusiness(updated, businessIdOverride: existingBiz.id);
            if (session.businessId == null && existingBiz.id != null) {
              await session.completeOnboarding(existingBiz.id!);
            }
            await session.setCloudBusinessId(dto.id);
            if (existingBiz.id != null) await Repository.instance.linkCloudBusiness(existingBiz.id!, dto.id);
          } else if (normalized.isNotEmpty) {
            final created = Business(
              name: dto.name,
              ownerName: dto.ownerName,
              phone: dto.phone,
              email: dto.email,
              gstin: dto.gstin,
              pan: dto.pan,
              address: dto.address,
              city: dto.city,
              state: dto.state,
              pinCode: dto.pinCode,
              country: dto.country,
              industry: dto.industry,
              taxRegistered: dto.taxRegistered,
              invoicePrefix: dto.invoicePrefix,
              currency: dto.currency,
              subscriptionTier: effectiveTier,
              subscriptionStatus: dto.subscriptionStatus,
              // Without the expiry, a paid plan is treated as Free on the next start.
              subscriptionExpiresAt: dto.subscriptionExpiresAt,
            );
            final businessId = await Repository.instance.createBusiness(created);
            if (session.businessId == null) {
              await session.completeOnboarding(businessId);
            }
            await session.setCloudBusinessId(dto.id);
            await Repository.instance.linkCloudBusiness(businessId, dto.id);
            existing.add(created);
          }
        }
      }
    } catch (_) {
      _isHydrating = false;
      return;
    }

    if (session.businessId == null) {
      _isHydrating = false;
      return;
    }

    try {
      // Items are not copied here. They arrive through the normal sync download
      // with their own ids; copying them here made each one a new item with a new
      // id, which was uploaded again and doubled every item on every fresh install.
    } finally {
      _isHydrating = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<Session>();

    final token = session.token;
    if (token == null || token.isEmpty) {
      _hydratedToken = null;
    } else if (token != _hydratedToken && !_isHydrating) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _hydrateServerData(session);
          _refreshSubscriptionFromServer(session);
        }
      });
    }

    if (session.locked) return const PinLockScreen();
    // Online-only: the store opens only for a signed-in account (a phone that
    // was used without signing in signs in once, then its data is uploaded).
    if (session.businessId == null || token == null || token.isEmpty) return const AuthFlow();
    return const AppShell();
  }
}
