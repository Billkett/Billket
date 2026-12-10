import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_10y.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../data/repositories.dart';
import '../theme/stitch_theme.dart';
import '../features/reminders/reminder_alarm_screen.dart';
import 'app_navigator.dart';
import 'due_alerts.dart';
import 'models.dart';
import 'subscription_service.dart';
import 'error_reporter.dart';

/// One phone notification to deliver at [when].
class PlannedReminder {
  const PlannedReminder({required this.id, required this.when, required this.title, required this.lines});

  final int id;
  final DateTime when;
  final String title;
  final List<String> lines;

  String get body => lines.length == 1 ? lines.first : '${lines.first} · +${lines.length - 1} more';
}

/// Notification ids used by reminders; everything in this range is ours.
const int kReminderIdBase = 71000;
const int kReminderIdMax = 71099;
const int kUpdateNotificationId = 72001;

/// Days ahead that reminders are scheduled for.
const int kReminderHorizonDays = 45;

/// Hour of the day reminders arrive.
const int kReminderHour = 9;

/// Works out which notifications to schedule, as a pure function so it can be
/// tested:
/// * a morning summary for each of the next 7 days (what is expiring / due
///   within 5 days, as seen on that day);
/// * after that, one reminder 5 days before and one on the day for each
///   product expiry and each customer bill due date.
List<PlannedReminder> planReminders({
  required List<Product> products,
  required List<Invoice> bills,
  required DateTime now,
  int maxCount = kReminderIdMax - kReminderIdBase, // last id is kept for productSaved
}) {
  final out = <PlannedReminder>[];
  final today = DateTime(now.year, now.month, now.day);
  var nextId = kReminderIdBase;

  for (var k = 0; k < 7 && out.length < maxCount; k++) {
    final day = today.add(Duration(days: k));
    final when = DateTime(day.year, day.month, day.day, kReminderHour);
    if (!when.isAfter(now)) continue; // today's morning already passed: the app popup covers it
    final items = buildDueAlertItems(expiring: products, dueBills: bills, now: day)
        // Long-expired stock is not news every morning.
        .where((i) => i.kind == DueAlertKind.payment || i.days >= -7)
        .toList();
    if (items.isEmpty) continue;
    final urgent = items.where((i) => i.isUrgent).length;
    out.add(PlannedReminder(
      id: nextId++,
      when: when,
      title: urgent > 0
          ? 'Billket: $urgent reminder${urgent == 1 ? '' : 's'} need attention today'
          : 'Billket: ${items.length} reminder${items.length == 1 ? '' : 's'} coming up',
      lines: items.map((i) => i.line).toList(),
    ));
  }

  // Further ahead: single reminders, so they still arrive if the app is not
  // opened for weeks.
  final summaryEnd = today.add(const Duration(days: 7));
  final singles = <(DateTime, String)>[];
  void addAt(DateTime date, String line) {
    final when = DateTime(date.year, date.month, date.day, kReminderHour);
    if (!when.isBefore(summaryEnd) && when.isBefore(today.add(const Duration(days: kReminderHorizonDays + 1)))) {
      singles.add((when, line));
    }
  }

  for (final p in products) {
    final d = DateTime.tryParse(p.expiryDate?.trim() ?? '');
    if (d == null) continue;
    addAt(d.subtract(const Duration(days: kDueAlertDays)), '${p.name}: expires in $kDueAlertDays days');
    addAt(d, '${p.name}: expires today');
  }
  for (final inv in bills) {
    final d = DateTime.tryParse(inv.dueDate?.trim() ?? '');
    if (d == null || inv.total <= inv.amountPaid) continue;
    final who = (inv.customerName?.trim().isNotEmpty ?? false) ? ' (${inv.customerName!.trim()})' : '';
    addAt(d.subtract(const Duration(days: 1)), 'Bill ${inv.number}$who: payment due tomorrow');
    addAt(d, 'Bill ${inv.number}$who: payment due today');
  }
  singles.sort((a, b) => a.$1.compareTo(b.$1));
  // Several reminders on the same morning become one notification.
  final byDay = <DateTime, List<String>>{};
  for (final (at, line) in singles) {
    byDay.putIfAbsent(at, () => []).add(line);
  }
  for (final e in byDay.entries) {
    if (out.length >= maxCount) break;
    out.add(PlannedReminder(
      id: nextId++,
      when: e.key,
      title: 'Billket reminder',
      lines: e.value,
    ));
  }
  return out;
}

/// Android FLAG_INSISTENT: the sound repeats until the reminder is opened or
/// dismissed, like an alarm clock.
const int _kFlagInsistent = 4;

/// Taps on notification buttons while the app is closed. "Stop" is handled
/// by Android itself (it just closes the notification).
@pragma('vm:entry-point')
void reminderBackgroundTap(NotificationResponse response) {}

/// Phone notifications for expiry and payment-due reminders. They arrive at
/// 9 AM with the alarm sound, even when the app is closed, and are re-armed
/// after a restart. Every call is safe: on unsupported platforms or when the
/// user has turned notifications off, nothing happens.
class ReminderNotifications {
  ReminderNotifications._();
  static final ReminderNotifications instance = ReminderNotifications._();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _askedPermission = false;
  Future<void>? _refreshing;

  static const String _channelId = 'billket_reminders';
  static const String _channelName = 'Expiry & payment reminders';
  static const String _updateChannelId = 'billket_updates';

  bool get _supported {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid && !Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  Future<bool> _ensureReady() async {
    if (_ready) return true;
    if (!_supported) return false;
    try {
      tzdata.initializeTimeZones();
      await _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('ic_stat_billket')),
        onDidReceiveNotificationResponse: (r) => _openAlarm(r.payload, r.actionId),
        onDidReceiveBackgroundNotificationResponse: reminderBackgroundTap,
      );
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(AndroidNotificationChannel(
        _channelId,
        _channelName,
        description: 'Products near expiry and customer payments falling due',
        importance: Importance.max,
        enableVibration: true,
        vibrationPattern: Int64List.fromList([0, 400, 250, 400, 250, 600]),
        enableLights: true,
        ledColor: StitchColors.primary,
        audioAttributesUsage: AudioAttributesUsage.alarm,
      ));
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        _updateChannelId,
        'App updates',
        description: 'When a new version of Billket is available',
        importance: Importance.high,
      ));
      _ready = true;
    } catch (e) {
      debugPrint('[Reminders] notifications unavailable: $e');
    }
    return _ready;
  }

  /// Asks for the Android 13+ notification permission (once per app run).
  Future<void> requestPermission() async {
    if (_askedPermission || !await _ensureReady()) return;
    _askedPermission = true;
    try {
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('[Reminders] permission request failed: $e');
    }
  }

  /// The app was started by tapping a reminder: show the alarm page.
  Future<void> handleLaunch() async {
    if (!await _ensureReady()) return;
    try {
      final d = await _plugin.getNotificationAppLaunchDetails();
      final r = d?.notificationResponse;
      if (d?.didNotificationLaunchApp == true && r != null) {
        // Wait for the first screen to be on.
        WidgetsBinding.instance.addPostFrameCallback((_) => _openAlarm(r.payload, r.actionId));
      }
    } catch (e) {
      debugPrint('[Reminders] launch details unavailable: $e');
    }
  }

  void _openAlarm(String? payload, String? actionId) {
    if (payload == null || actionId == 'stop') return;
    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      if (data['type'] != 'reminder') return;
      appNavigatorKey.currentState?.push(MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => ReminderAlarmScreen(
          title: data['title']?.toString() ?? 'Billket reminder',
          lines: (data['lines'] as List? ?? const []).map((e) => e.toString()).toList(),
        ),
      ));
    } catch (e) {
      debugPrint('[Reminders] could not open reminder: $e');
    }
  }

  static String _payload(PlannedReminder r) =>
      jsonEncode({'type': 'reminder', 'title': r.title, 'lines': r.lines.take(20).toList()});

  /// Exact "alarm clock" timing needs the "Alarms & reminders" permission
  /// (Android 12+). Without it reminders still come, a few minutes late.
  Future<bool> canRingOnTime() async {
    if (!await _ensureReady()) return true;
    try {
      return await _plugin
              .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
              ?.canScheduleExactNotifications() ??
          true;
    } catch (_) {
      return true;
    }
  }

  /// Once, when there is something to remind about and exact timing is not
  /// allowed yet: explains why, then opens the Android setting.
  Future<void> askToRingOnTime(BuildContext context) async {
    if (!_supported || await canRingOnTime()) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('reminders.asked_exact') == true || !context.mounted) return;
    await prefs.setBool('reminders.asked_exact', true);
    if (!context.mounted) return; // the screen may have closed while saving
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        icon: const Icon(Icons.alarm_on_rounded, color: StitchColors.primary, size: 40),
        title: const Text('Ring reminders on time', textAlign: TextAlign.center),
        content: const Text(
          'Allow "Alarms & reminders" for Billket so expiry and payment reminders ring at 9 AM '
          'like an alarm, even when the app is closed.',
          textAlign: TextAlign.center,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Allow')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestExactAlarmsPermission();
    } catch (e) { ErrorReporter.note(e, where: 'Reminders: exact alarm permission'); }
  }

  NotificationDetails _details(PlannedReminder r) => NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: 'Products near expiry and customer payments falling due',
          icon: 'ic_stat_billket',
          largeIcon: const DrawableResourceAndroidBitmap('@mipmap/ic_launcher'),
          color: StitchColors.primary,
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.reminder,
          visibility: NotificationVisibility.public,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          enableVibration: true,
          vibrationPattern: Int64List.fromList([0, 400, 250, 400, 250, 600]),
          enableLights: true,
          ledColor: StitchColors.primary,
          ledOnMs: 800,
          ledOffMs: 1200,
          ticker: r.title,
          // Alarm style: keeps ringing until opened or stopped.
          additionalFlags: Int32List.fromList([_kFlagInsistent]),
          autoCancel: true,
          actions: const [
            AndroidNotificationAction('open', 'Open', showsUserInterface: true, cancelNotification: true),
            AndroidNotificationAction('stop', 'Stop', cancelNotification: true),
          ],
          styleInformation: InboxStyleInformation(
            r.lines.take(6).toList(),
            contentTitle: r.title,
            summaryText: r.lines.length > 6 ? '+${r.lines.length - 6} more · open Billket' : 'Tap to open Billket',
          ),
        ),
      );

  /// Re-plans every scheduled reminder from the current data. Call it when
  /// the app opens, after items or bills change, and after a sync.
  Future<void> refresh(int businessId) {
    if (!_supported) return Future.value();
    return _refreshing ??= _refresh(businessId).whenComplete(() => _refreshing = null);
  }

  Future<void> _refresh(int businessId) async {
    if (!await _ensureReady()) return;
    try {
      final repo = Repository.instance;
      final tier = SubscriptionService.instance;
      final products = tier.canAccessNearExpiryAlert
          ? await repo.nearExpiryProducts(businessId, daysThreshold: kReminderHorizonDays)
          : <Product>[];
      final bills = tier.canAccessPaymentReminder
          ? await repo.invoicesDueSoon(businessId, days: kReminderHorizonDays)
          : <Invoice>[];
      final plan = planReminders(products: products, bills: bills, now: DateTime.now());

      final exact = await canRingOnTime();
      final pending = await _plugin.pendingNotificationRequests();
      for (final p in pending) {
        if (p.id >= kReminderIdBase && p.id <= kReminderIdMax) await _plugin.cancel(id: p.id);
      }
      for (final r in plan) {
        await _plugin.zonedSchedule(
          id: r.id,
          title: r.title,
          body: r.body,
          scheduledDate: tz.TZDateTime.from(r.when, tz.UTC),
          notificationDetails: _details(r),
          payload: _payload(r),
          // With "Alarms & reminders" allowed: rings exactly on time like an
          // alarm clock, even in battery saver. Otherwise a few minutes late.
          androidScheduleMode: exact ? AndroidScheduleMode.alarmClock : AndroidScheduleMode.inexactAllowWhileIdle,
        );
      }
      debugPrint('[Reminders] ${plan.length} reminder(s) scheduled');
    } catch (e) {
      debugPrint('[Reminders] scheduling failed: $e');
    }
  }

  /// Right after an item is saved: if its expiry is within 5 days, tell the
  /// user now, and re-plan the scheduled reminders.
  Future<void> productSaved(int businessId, Product product) async {
    if (!_supported) return;
    final items = SubscriptionService.instance.canAccessNearExpiryAlert
        ? buildDueAlertItems(expiring: [product], dueBills: const [])
        : const <DueAlertItem>[];
    if (items.isNotEmpty && await _ensureReady()) {
      final r = PlannedReminder(
        id: kReminderIdMax, // reused: only the latest edit is shown
        when: DateTime.now(),
        title: 'Expiry reminder set',
        lines: [items.first.line],
      );
      try {
        await _plugin.show(
            id: r.id, title: r.title, body: r.body, notificationDetails: _details(r), payload: _payload(r));
      } catch (e) {
        debugPrint('[Reminders] could not show: $e');
      }
    }
    await refresh(businessId);
  }

  /// "New version available" notification.
  Future<void> showUpdateAvailable(String versionLabel) async {
    if (!await _ensureReady()) return;
    try {
      await _plugin.show(
        id: kUpdateNotificationId,
        title: 'Billket update available',
        body: 'Version $versionLabel is ready. Open Billket to update.',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _updateChannelId,
            'App updates',
            icon: 'ic_stat_billket',
            color: StitchColors.primary,
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
      );
    } catch (e) {
      debugPrint('[Reminders] update notice failed: $e');
    }
  }
}
