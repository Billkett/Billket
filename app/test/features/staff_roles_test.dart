import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/dates.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/session.dart';
import 'package:billket/core/staff_cloud_login.dart';
import 'package:billket/core/staff_permissions.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/features/staff/staff_form_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);
  final repo = Repository.instance;
  final session = repo.session;

  late Database db;
  late int biz;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    await session.switchOwnerSession(name: 'Owner');
    biz = await repo.createBusiness(Business(name: 'Sharma Mart', state: 'Karnataka', taxRegistered: false, invoicePrefix: 'INV-'));
    session.businessId = biz;
  });
  tearDown(() async {
    await session.switchOwnerSession(name: 'Owner');
    await db.close();
  });

  Future<int> sell() {
    final quote = BillingEngine.calculateQuote(
      lines: [LineCalcInput(quantity: 1, price: 1000, gstRate: 0)],
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: false, businessTaxRegistered: false, businessState: 'Karnataka', customerState: 'Karnataka',
    );
    return repo.finalizeSale(
      businessId: biz, number: 'INV-${DateTime.now().microsecondsSinceEpoch}', customerId: null,
      customerName: 'Walk-in', date: todayIso(), gstType: 'intra', quote: quote,
      lines: const [], amountPaid: quote.total.paise,
    );
  }

  Future<int> expense() => repo.recordExpense(
      businessId: biz, category: 'Rent', amount: 1000, mode: 'Cash', date: todayIso());

  Future<void> signInAs(UserRole role, {Set<StaffPermission>? perms, String? title}) async {
    final id = await repo.upsertStaffMember(StaffMember(
      businessId: biz, name: 'Ravi', phone: '98${role.index}1234567'.substring(0, 10), role: role, pin: '4321',
      roleTitle: title, permissions: perms == null ? null : permissionKeys(perms)));
    await session.switchStaffSession(
        businessId: biz, name: 'Ravi', role: role, phone: '9800000000', staffId: id,
        roleTitle: title, permissions: perms);
  }

  group('Role defaults', () {
    test('cashier: sells and takes payments; no purchases, expenses, costs or settings', () async {
      await signInAs(UserRole.cashier);
      expect(session.canCreateSales, isTrue);
      expect(session.has(StaffPermission.paymentsIn), isTrue);
      expect(session.canViewCosts, isFalse);
      expect(session.canManageBusinessSettings, isFalse);
      expect(session.canManageStaff, isFalse);
      expect(await sell(), greaterThan(0));
      await expectLater(expense(), throwsA(isA<StaffPermissionDenied>()));
      await expectLater(repo.upsertProduct(Product(name: 'Soap'), businessIdOverride: biz),
          throwsA(isA<StaffPermissionDenied>().having((e) => e.permission, 'permission', StaffPermission.itemsManage)));
    });

    test('salesman: bills, estimates and sales reports, but no returns, purchases or P&L', () async {
      await signInAs(UserRole.salesman);
      expect(await sell(), greaterThan(0));
      expect(session.has(StaffPermission.estimates), isTrue);
      expect(session.has(StaffPermission.returns), isFalse);
      expect(session.can('view_reports'), isTrue);
      expect(session.canViewPL, isFalse);
      await expectLater(expense(), throwsA(isA<StaffPermissionDenied>()));
    });

    test('delivery agent cannot make sales bills', () async {
      await signInAs(UserRole.deliveryBoy);
      await expectLater(sell(), throwsA(isA<StaffPermissionDenied>()));
      expect(session.has(StaffPermission.paymentsIn), isTrue);
    });

    test('owner and admin can do everything', () async {
      expect(session.permissions.length, StaffPermission.values.length);
      expect(await expense(), greaterThan(0));
      await signInAs(UserRole.admin);
      expect(session.permissions.length, StaffPermission.values.length);
    });
  });

  group('Custom roles and owner-changed permissions', () {
    test('a custom role can do exactly what was switched on', () async {
      await signInAs(UserRole.custom, title: 'Billing Clerk', perms: {StaffPermission.expenses});
      expect(session.roleDisplayName, 'Billing Clerk');
      expect(await expense(), greaterThan(0));
      await expectLater(sell(), throwsA(isA<StaffPermissionDenied>()));
    });

    test('a custom role name is never mistaken for Owner after the app restarts', () async {
      await signInAs(UserRole.custom, title: 'Store Owner Helper', perms: {StaffPermission.salesCreate});
      await session.load();
      expect(session.role, UserRole.custom);
      expect(session.isStaff, isTrue);
      expect(session.has(StaffPermission.settings), isFalse);
      expect(session.has(StaffPermission.salesCreate), isTrue);
    });

    test('a cashier given "Expenses" by the owner can record expenses', () async {
      await signInAs(UserRole.cashier, perms: {...defaultPermissionsFor(UserRole.cashier), StaffPermission.expenses});
      expect(await expense(), greaterThan(0));
    });

    test('staff cannot switch themselves to Owner or change their own access', () async {
      await signInAs(UserRole.cashier);
      await session.setRole(UserRole.owner);
      expect(session.role, UserRole.cashier);
      final me = (await repo.staffMembers(biz)).firstWhere((s) => s.id == session.staffMemberId);
      // Own name / PIN: allowed.
      await repo.upsertStaffMember(me.copyWith(name: 'Ravi Kumar', pin: '9876'));
      // Own role: refused.
      await expectLater(repo.upsertStaffMember(me.copyWith(role: UserRole.admin)),
          throwsA(isA<StaffPermissionDenied>()));
      // Someone else: refused.
      await expectLater(
          repo.upsertStaffMember(StaffMember(businessId: biz, name: 'X', phone: '9111111111', role: UserRole.admin, pin: '1111')),
          throwsA(isA<StaffPermissionDenied>()));
    });

    test('cashier edit window counts from when the bill was made', () async {
      await signInAs(UserRole.cashier);
      final id = await sell();
      final madeAt = await repo.invoiceCreatedAt(biz, id);
      expect(madeAt, isNotNull);
      expect(session.canEditInvoice(madeAt), isTrue);
      expect(session.canEditInvoice(DateTime.now().subtract(const Duration(minutes: 20))), isFalse);
      // A bare date (midnight) is what made editing impossible before.
      expect(session.canEditInvoice(todayIso()), DateTime.now().difference(DateTime.parse(todayIso())).inMinutes <= 15);
    });
  });

  group('Signing in on the staff member\'s own phone', () {
    test('the server reply links the business, keeps custom access and starts a staff session', () async {
      // Fresh phone: nothing but an empty app.
      await session.logout();
      final staff = await StaffCloudLogin.applyLoginResponse({
        'token': 'staff-token',
        'staff': {
          'id': 'st1', 'name': 'Meena', 'phone': '9876543210', 'role': 'custom', 'roleTitle': 'Billing Clerk',
          'permissions': ['sales_create', 'payments_in'], 'syncUid': 'uid-meena',
        },
        'business': {
          'id': 'cloud-biz-1', 'name': 'Gupta Traders', 'phone': '9000000001', 'subscriptionTier': 'silver',
          'subscriptionStatus': 'active', 'subscriptionExpiresAt': DateTime.now().add(const Duration(days: 30)).toIso8601String(),
          'invoicePrefix': 'GT', 'currency': 'INR', 'country': 'India', 'taxRegistered': false,
        },
      }, pin: '2468', syncAfter: false);
      expect(staff.id, isNotNull);
      expect(session.isStaff, isTrue);
      expect(session.roleDisplayName, 'Billing Clerk');
      expect(session.has(StaffPermission.salesCreate), isTrue);
      expect(session.has(StaffPermission.purchases), isFalse);
      expect(session.cloudBusinessId, 'cloud-biz-1');
      expect(session.token, 'staff-token');
      final linked = await repo.getBusiness(session.businessId!);
      expect(linked!.name, 'Gupta Traders');
      final local = await repo.findStaffByPhone('9876543210', businessId: session.businessId);
      expect(local!.pin, '2468', reason: 'can sign in again on this phone without internet');
    });

    test('owner changing the access on another phone applies at once; removing signs out', () async {
      await signInAs(UserRole.cashier);
      final myId = session.staffMemberId!;
      final me = (await repo.staffMembers(biz)).firstWhere((s) => s.id == myId);
      final changed = me.copyWith(permissions: permissionKeys({StaffPermission.salesCreate, StaffPermission.expenses}))
          .toMap()..remove('id');
      await repo.reconcileRemoteChange({'entity': 'staff', 'entityId': '$myId', 'op': 'upsert', 'payload': jsonEncode(changed)});
      expect(session.has(StaffPermission.expenses), isTrue);
      expect(session.has(StaffPermission.paymentsIn), isFalse);

      await repo.reconcileRemoteChange(
          {'entity': 'staff', 'entityId': '$myId', 'op': 'delete', 'payload': jsonEncode({'phone': me.phone})});
      expect(session.businessId, isNull, reason: 'removed staff are signed out');
    });
  });

  testWidgets('staff form: custom role needs a name and shows permission switches', (tester) async {
    await tester.pumpWidget(ChangeNotifierProvider<Session>.value(
      value: session,
      child: MaterialApp(home: Scaffold(body: StaffFormSheet(businessId: 1, onSaved: () {}))),
    ));
    expect(find.byKey(const Key('role_owner')), findsNothing, reason: 'staff can never be made Owner');
    await tester.ensureVisible(find.byKey(const Key('role_custom')));
    await tester.tap(find.byKey(const Key('role_custom')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('role_title_field')), findsOneWidget);
    expect(find.byKey(const Key('perm_purchases')), findsOneWidget);
    expect(find.byKey(const Key('perm_staff_manage')), findsOneWidget);
  });
}
