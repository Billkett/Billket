// Every form sheet and popup must fit a small phone with large text and the
// keyboard open: no "BOTTOM OVERFLOWED BY … PIXELS" stripes. A RenderFlex
// overflow is reported as a test failure, so each case below simply opens the
// sheet and pumps.
import 'dart:io';

import 'package:billket/core/models.dart';
import 'package:billket/core/session.dart';
import 'package:billket/core/units.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/core/restock_notification_service.dart';
import 'package:billket/features/backup/cloud_backup_sheet.dart';
import 'package:billket/features/compliance/nic_credentials_sheet.dart';
import 'package:billket/features/auth/business_setup_screen.dart';
import 'package:billket/features/auth/login_screen.dart';
import 'package:billket/features/shell/business_edit_screen.dart';
import 'package:billket/features/customers/party_form.dart';
import 'package:billket/features/expenses/expense_form.dart';
import 'package:billket/features/payments/payment_form.dart';
import 'package:billket/features/purchases/purchase_builder_screen.dart';
import 'package:billket/features/returns/note_builder_screen.dart';
import 'package:billket/features/sales/delivery_challan_builder_screen.dart';
import 'package:billket/features/sales/invoice_builder_screen.dart';
import 'package:billket/features/sales/quotation_builder_screen.dart';
import 'package:billket/features/settings/invoice_settings_screen.dart';
import 'package:billket/features/inventory/restock_price_update_sheet.dart';
import 'package:billket/features/more/more_screen.dart';
import 'package:billket/features/sales/hardware_scanner_dialog.dart';
import 'package:billket/features/shell/business_switcher_sheet.dart';
import 'package:billket/features/inventory/product_form.dart';
import 'package:billket/features/shell/app_shell.dart';
import 'package:billket/features/staff/staff_form_sheet.dart';
import 'package:billket/features/subscription/free_tier_paywall_dialog.dart';
import 'package:billket/features/subscription/subscription_plans_screen.dart';
import 'package:billket/features/subscription/upgrade_paywall_sheet.dart';
import 'package:billket/l10n/app_localizations.dart';
import 'package:billket/sync/sync_engine.dart';
import 'package:billket/utils/type_to_confirm.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    // The default test font draws every letter as a square, about twice as
    // wide as real text. Load Flutter's own Roboto (close to the app's Inter)
    // so widths match a phone.
    // FLUTTER_ROOT is not always set (CI); flutter_tester itself runs from
    // <flutter>/bin/cache/artifacts/engine/<platform>/, so look up from there too.
    final candidates = <String>[
      if ((Platform.environment['FLUTTER_ROOT'] ?? '').isNotEmpty)
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts',
      File(Platform.resolvedExecutable).parent.parent.parent.uri.resolve('material_fonts').toFilePath(),
    ];
    // File names differ in case between Flutter installs (Roboto-Regular.ttf
    // vs roboto-regular.ttf), and Linux file names are case-sensitive.
    File? fontFile(String dir, String name) {
      final folder = Directory(dir);
      if (!folder.existsSync()) return null;
      for (final entity in folder.listSync()) {
        if (entity is File && entity.uri.pathSegments.last.toLowerCase() == name) return entity;
      }
      return null;
    }
    final fonts = candidates.firstWhere(
      (dir) => fontFile(dir, 'roboto-regular.ttf') != null,
      orElse: () => throw StateError(
          'Flutter material_fonts not found (tried ${candidates.join(', ')}); '
          'without real fonts this layout test would measure square placeholder letters.'),
    );
    for (final family in ['Roboto', 'Inter']) {
      final loader = FontLoader(family);
      for (final f in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-black.ttf']) {
        final file = fontFile(fonts, f);
        if (file != null) {
          loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
        }
      }
      await loader.load();
    }
    final icons = fontFile(fonts, 'materialicons-regular.otf');
    if (icons != null) {
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
    }
  });

  late Database db;
  late Session session;
  late int bizId;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema),
    );
    AppDatabase.instance.useDatabaseForTesting(db);
    session = Session();
    bizId = await Repository.instance.createBusiness(Business(
      name: 'Apex Supermart and General Stores',
      state: 'West Bengal',
      gstin: '19ABCDE1234F1Z5',
      taxRegistered: true,
    ));
    session.businessId = bizId;
    session.setRole(UserRole.owner);
  });

  tearDown(() async => db.close());

  /// Small phone (320 x 568), text at 130%, and optionally the keyboard up.
  Future<void> openOn(
    WidgetTester tester,
    Future<void> Function(BuildContext context) open, {
    required bool keyboard,
  }) async {
    tester.view.physicalSize = const Size(320 * 3, 568 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.viewInsets = keyboard
        ? const FakeViewPadding(bottom: 260 * 3)
        : FakeViewPadding.zero;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<Session>.value(value: session),
        ChangeNotifierProvider<SyncEngine>.value(value: SyncEngine.instance),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en'), Locale('hi'), Locale('bn')],
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(onPressed: () => open(context), child: const Text('open')),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> sheet(BuildContext context, Widget child) => showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (_) => child,
      );

  Future<void> page(BuildContext context, Widget child) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => child));

  final cases = <String, Future<void> Function(BuildContext)>{
    'Add customer form': (c) => sheet(c, PartyFormSheet(businessId: bizId, onSaved: () async {})),
    'Add supplier form': (c) =>
        sheet(c, PartyFormSheet(businessId: bizId, onSaved: () async {}, initialPartyType: 'supplier')),
    'Add product form': (c) =>
        sheet(c, ProductFormSheet(businessId: bizId, onSaved: () async {}, onSavedProduct: (_) {})),
    'Quick actions (+ button)': (c) => sheet(c, QuickActionSheet(onTap: (_) {})),
    'Upgrade paywall': (c) => UpgradePaywallSheet.show(
          c,
          featureName: 'Cash & Bank Accounts Hub',
          description: 'Multi-account bank books, cheque clearing registers, and cash ledgers.',
          bulletPoints: const [
            'Unlimited bank accounts and cash in hand registers',
            'Cheque status tracking (Pending, Cleared, Bounced)',
            'Available on Silver, Gold, and Business Pro plans',
          ],
        ),
    'Free plan prompt': (c) => sheet(c, const FreeTierPaywallDialog()),
    'Add staff form': (c) => StaffFormSheet.show(c, businessId: bizId, onSaved: () {}),
    'Unit picker': (c) => showUnitPicker(c),
    'Type business name to delete': (c) => confirmByTypingBusinessName(
          c,
          businessName: 'Apex Supermart and General Stores',
          title: 'Delete business permanently?',
          message: 'All bills, parties, items and payments of this business will be removed '
              'from this phone and from Billket Cloud. This cannot be undone.',
        ),
    'GST portal login (NIC)': (c) => NicCredentialsSheet.show(c),
    'Cloud backup': (c) => CloudBackupSheet.show(c),
    'Barcode scanner settings': (c) => HardwareScannerDialog.show(c),
    'Business switcher': (c) => showBusinessSwitcher(c),
    'App lock PIN': (c) => showDialog<void>(context: c, builder: (_) => PinSettingsDialog(onChanged: (_) {})),
    'Restock price review': (c) => RestockPriceUpdateSheet.show(
          c,
          businessId: bizId,
          items: [
            for (var i = 0; i < 4; i++)
              RestockReviewItem(
                productId: i + 1,
                productName: 'Premium A4 Copier Paper 75 GSM Ream $i',
                restockedQty: 25,
                unit: 'PCS',
                oldPurchasePrice: 24000,
                newPurchasePrice: 26500,
                currentSalePrice: 32000,
                sourceRef: 'PUR-0042',
                date: '2026-12-08',
              ),
          ],
        ),
    // Full-screen forms.
    'New invoice screen': (c) => page(c, const InvoiceBuilderScreen()),
    'New purchase screen': (c) => page(c, const PurchaseBuilderScreen()),
    'New quotation screen': (c) => page(c, const QuotationBuilderScreen()),
    'New delivery challan screen': (c) => page(c, const DeliveryChallanBuilderScreen()),
    'Credit note screen': (c) => page(c, const NoteBuilderScreen()),
    'Payment in screen': (c) => page(c, const PaymentFormScreen(partyType: 'customer')),
    'Payment out screen': (c) => page(c, const PaymentFormScreen(partyType: 'supplier')),
    'Expense form': (c) => sheet(c, ExpenseFormSheet(businessId: bizId, onSaved: () async {})),
    'Business profile screen': (c) => page(c, BusinessEditScreen(businessId: bizId)),
    'Invoice settings screen': (c) => page(c, InvoiceSettingsScreen(businessId: bizId)),
    'Business setup screen': (c) => page(c, const BusinessSetupScreen(phone: '9876543210')),
    'Plans & billing screen': (c) => page(c, const SubscriptionPlansScreen()),
    'Login screen': (c) => page(c, const LoginScreen(isModal: true)),
    'Confirm popup with long text': (c) => showDialog<void>(
          context: c,
          builder: (_) => AlertDialog(
            scrollable: true,
            title: const Text('Cancel this invoice?'),
            content: Text('This keeps the number in your series but marks the bill as cancelled. ' * 6),
            actions: [TextButton(onPressed: () {}, child: const Text('Keep')), FilledButton(onPressed: () {}, child: const Text('Cancel bill'))],
          ),
        ),
  };

  for (final keyboard in [false, true]) {
    group(keyboard ? 'keyboard open' : 'keyboard closed', () {
      cases.forEach((name, open) {
        testWidgets('$name fits a small phone with large text', (tester) async {
          await openOn(tester, open, keyboard: keyboard);
          // Any overflow during the pumps fails the test with the widget's location.
        });
      });
    });
  }
}
