import '../core/staff_permissions.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' hide Batch;

import '../core/barcode_match.dart';
import '../core/billing_engine.dart';
import '../core/dates.dart';
import '../core/models.dart';
import '../core/money.dart';
import '../core/session.dart';
import '../core/subscription_service.dart';
import '../core/sync_service.dart';
import '../sync/sync_engine.dart';
import 'app_database.dart';
import '../core/error_reporter.dart';


/// Something deleted in the last 12 hours that can be put back.
class RecycleBinEntry {
  RecycleBinEntry({
    required this.id,
    required this.uid,
    required this.entity,
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.deletedAt,
    required this.deletedBy,
    this.restoredAt,
    this.restoredAs,
  });

  final int id;
  final String uid;

  /// invoice, customer, supplier, staff, payment, purchase
  final String entity;
  final String title;
  final String subtitle;
  final int amount;
  final DateTime deletedAt;
  final String deletedBy;
  final DateTime? restoredAt;
  final String? restoredAs;

  bool get restored => restoredAt != null;

  Duration timeLeft(DateTime now) => deletedAt.add(Repository.recycleWindow).difference(now);

  String get kindLabel =>
      const {
        'invoice': 'Invoice',
        'customer': 'Customer',
        'supplier': 'Supplier',
        'staff': 'Staff',
        'payment': 'Payment',
        'purchase': 'Purchase',
        'product': 'Item',
      }[entity] ??
      entity;

  static RecycleBinEntry fromRow(Map<String, Object?> r) => RecycleBinEntry(
        id: r['id'] as int,
        uid: (r['uid'] ?? '').toString(),
        entity: (r['entity'] ?? '').toString(),
        title: (r['title'] ?? '').toString(),
        subtitle: (r['subtitle'] ?? '').toString(),
        amount: (r['amount'] as num?)?.toInt() ?? 0,
        deletedAt: DateTime.tryParse((r['deleted_at'] ?? '').toString())?.toLocal() ?? DateTime.now(),
        deletedBy: (r['deleted_by'] ?? '').toString(),
        restoredAt: DateTime.tryParse((r['restored_at'] ?? '').toString())?.toLocal(),
        restoredAs: r['restored_as']?.toString(),
      );
}

class Repository {
  Repository._();
  static final Repository instance = Repository._();
  final Session session = Session();
  AppDatabase get _db => AppDatabase.instance;

  Future<Database> get _database async => _db.database;

  Future<void> _audit(int businessId, {
    String action = '',
    String entity = '',
    int? entityId,
    Map<String, Object?>? before,
    Map<String, Object?>? after,
  }) async {
    final db = await _database;
    await db.insert('audit_log', {
      'business_id': businessId,
      'actor': _auditActor(),
      'action': action,
      'entity': entity,
      'entity_id': entityId,
      'before': before == null ? null : jsonEncode(before),
      'after': after == null ? null : jsonEncode(after),
      'timestamp': timestampNow(),
    });
  }

  /// Who made a change, for the audit trail (MCA Rule 3(1)): staff are
  /// named, not recorded as the owner.
  String _auditActor() {
    final who = (session.cloudName ?? '').trim();
    final phone = session.mobile ?? '';
    if (session.isStaff) {
      return 'Staff #${session.staffMemberId ?? '?'}${who.isEmpty ? '' : ' $who'}${phone.isEmpty ? '' : ' ($phone)'}';
    }
    if (phone.isEmpty) return who.isEmpty ? 'owner' : who;
    return who.isEmpty ? phone : '$who ($phone)';
  }

  /// When a bill was made on this phone (bills only carry a date). Used for
  /// the cashier's 15-minute edit window; null for bills from other phones.
  Future<DateTime?> invoiceCreatedAt(int businessId, int invoiceId) async {
    final db = await _database;
    final rows = await db.query('audit_log',
        columns: ['timestamp'],
        where: "business_id = ? AND entity = 'invoice' AND action = 'create' AND entity_id = ?",
        whereArgs: [businessId, invoiceId],
        orderBy: 'id ASC',
        limit: 1);
    if (rows.isEmpty) return null;
    return DateTime.tryParse(rows.first['timestamp']?.toString() ?? '');
  }

  static int? _safeInt(dynamic val) {
    if (val == null) return null;
    if (val is int) return val;
    if (val is num) return val.toInt();
    final s = val.toString().trim();
    if (s.isEmpty || s == 'null' || s == 'undefined') return null;
    final clean = s.contains('_') ? s.split('_').last : s;
    return int.tryParse(clean);
  }

  static double? _safeDouble(dynamic val) {
    if (val == null) return null;
    if (val is double) return val;
    if (val is num) return val.toDouble();
    final s = val.toString().trim();
    if (s.isEmpty || s == 'null' || s == 'undefined') return null;
    return double.tryParse(s);
  }

  // ---------------------------------------------------------------------------
  // Multi-device sync: record identity and outgoing changes
  //
  // Local integer ids are only unique on one phone (both phones have an invoice
  // #5), so every synced row carries a global `uid`. Rows that existed before
  // uids were introduced get an `L-` prefixed uid: another phone may hold the
  // same old record under a different `L-` uid, and both the server and the
  // phones still match those by number / name.
  // ---------------------------------------------------------------------------

  static const Symbol _remoteApplyKey = #billketRemoteApply;

  /// True while a change pulled from the cloud is being applied. Writes made for
  /// it must not be queued back to the cloud. A Zone is used instead of a flag so
  /// that a user action running at the same moment is still synced normally.
  bool get _isRemoteApply => Zone.current[_remoteApplyKey] == true;

  Future<T> _asRemoteApply<T>(Future<T> Function() body) =>
      runZoned(body, zoneValues: {_remoteApplyKey: true});

  static final Random _uidRandom = Random.secure();

  /// Random RFC 4122 version-4 UUID.
  static String newSyncUid() {
    final b = List<int>.generate(16, (_) => _uidRandom.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
        '${h.substring(16, 20)}-${h.substring(20)}';
  }

  static const String _kDeviceIdKey = 'sync.device_id';
  String? _deviceIdCache;

  /// Stable id of this installation; lets a phone recognise its own changes when
  /// the server sends them back.
  Future<String> syncDeviceId() async {
    final cached = _deviceIdCache;
    if (cached != null) return cached;
    try {
      final prefs = await SharedPreferences.getInstance();
      var id = prefs.getString(_kDeviceIdKey);
      if (id == null || id.isEmpty) {
        id = newSyncUid();
        await prefs.setString(_kDeviceIdKey, id);
      }
      return _deviceIdCache = id;
    } catch (e) {
      ErrorReporter.report(e, where: 'Device id');
      // Preferences unavailable: use an id for this run rather than failing a save.
      return _deviceIdCache = newSyncUid();
    }
  }

  /// Tests simulate several phones in one process.
  set syncDeviceIdForTesting(String? id) => _deviceIdCache = id;

  /// Local table holding rows of a synced entity, or null when the entity has no uid.
  static String? syncTableFor(String entity) {
    switch (entity.toLowerCase()) {
      case 'customer':
      case 'customers':
        return 'customers';
      case 'supplier':
      case 'suppliers':
        return 'suppliers';
      case 'product':
      case 'products':
        return 'products';
      case 'invoice':
      case 'invoices':
        return 'invoices';
      case 'payment':
      case 'payments':
        return 'payments';
      case 'expense':
      case 'expenses':
      case 'purchase':
      case 'purchases':
        return 'expenses';
      case 'stock_move':
      case 'stock_moves':
        return 'stock_moves';
      case 'cheque':
      case 'cheques':
        return 'cheques';
      case 'bank_account':
      case 'bank_accounts':
        return 'bank_accounts';
      case 'txn_return':
        return 'returns';
      case 'txn_purchase_order':
        return 'purchase_orders';
      case 'txn_quotation':
        return 'quotations';
      case 'txn_sales_order':
        return 'sales_orders';
      case 'txn_challan':
        return 'delivery_challans';
      case 'staff':
      case 'staff_member':
      case 'staff_members':
        return 'staff_members';
      default:
        return null;
    }
  }

  Future<int> _legacyWatermark(DatabaseExecutor db, String table) async {
    try {
      final rows = await db.query('sync_meta',
          columns: ['value'], where: 'key = ?', whereArgs: ['legacy_max_id.$table'], limit: 1);
      if (rows.isEmpty) return 0;
      return int.tryParse(rows.first['value']?.toString() ?? '') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// The row's global uid, assigned the first time the row itself is synced.
  Future<String?> _ensureRowUid(DatabaseExecutor db, String table, int id) async {
    final rows = await db.query(table, columns: ['uid'], where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    final existing = rows.first['uid'] as String?;
    if (existing != null && existing.isNotEmpty) return existing;
    final legacy = id <= await _legacyWatermark(db, table);
    final uid = '${legacy ? 'L-' : ''}${newSyncUid()}';
    await db.update(table, {'uid': uid},
        where: "id = ? AND (uid IS NULL OR uid = '')", whereArgs: [id]);
    final again = await db.query(table, columns: ['uid'], where: 'id = ?', whereArgs: [id], limit: 1);
    return (again.isEmpty ? null : again.first['uid'] as String?) ?? uid;
  }

  /// The row already saved under [uid] in this business, if any. Used to make
  /// saves safe to repeat: the same form saved twice gives one record.
  Future<int?> _existingIdByUid(DatabaseExecutor db, String table, int businessId, String? uid) async {
    if (uid == null || uid.isEmpty) return null;
    final rows = await db.query(table,
        columns: ['id'], where: 'business_id = ? AND uid = ?', whereArgs: [businessId, uid], limit: 1);
    return rows.isEmpty ? null : rows.first['id'] as int;
  }

  /// Uid of a referenced row, if it has one. Never assigns a uid: giving an old
  /// record a fresh uid only because something points at it would make other
  /// phones treat it as a different record.
  Future<String?> _existingUid(DatabaseExecutor db, String table, Object? id) async {
    final intId = _safeInt(id);
    if (intId == null || intId == 0) return null;
    final rows = await db.query(table, columns: ['uid'], where: 'id = ?', whereArgs: [intId], limit: 1);
    if (rows.isEmpty) return null;
    final uid = rows.first['uid'] as String?;
    return (uid == null || uid.isEmpty) ? null : uid;
  }

  /// Full current row (with line items), so other phones receive every field and
  /// not only the ones a particular screen happened to put in its payload.
  Future<Map<String, dynamic>?> _syncSnapshot(DatabaseExecutor db, String table, int id) async {
    final rows = await db.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    final map = Map<String, dynamic>.from(rows.first);
    if (table == 'invoices') {
      final items = await db.query('invoice_items', where: 'invoice_id = ?', whereArgs: [id], orderBy: 'id ASC');
      map['items'] = items.map((e) => Map<String, dynamic>.from(e)).toList();
    } else if (table == 'returns') {
      final items = await db.query('return_items', where: 'return_id = ?', whereArgs: [id], orderBy: 'id ASC');
      map['items'] = items.map((e) => Map<String, dynamic>.from(e)).toList();
    } else if (table == 'purchase_orders') {
      final items = await db.query('purchase_order_items', where: 'order_id = ?', whereArgs: [id], orderBy: 'id ASC');
      map['items'] = items.map((e) => Map<String, dynamic>.from(e)).toList();
    } else if (_documentItems.containsKey(table)) {
      final (itemsTable, fk) = _documentItems[table]!;
      final items = await db.query(itemsTable, where: '$fk = ?', whereArgs: [id], orderBy: 'id ASC');
      map['items'] = items.map((e) => Map<String, dynamic>.from(e)).toList();
    } else if (table == 'expenses' && map['category'] == 'Purchase') {
      final items = await db.query('purchase_items', where: 'purchase_id = ?', whereArgs: [id], orderBy: 'id ASC');
      if (items.isNotEmpty) {
        map['items'] = items.map((e) => Map<String, dynamic>.from(e)).toList();
      }
    }
    return map;
  }

  /// Adds the global uid of every record this change points at (customer,
  /// product, invoice ...), so the receiving phone links its own copy instead of
  /// whatever happens to have the same local id there.
  Future<void> _attachRefUids(DatabaseExecutor db, Map<String, dynamic> map) async {
    Future<void> ref(Map<String, dynamic> m, String idKey, String altKey, String table, String uidKey) async {
      final uid = await _existingUid(db, table, m[idKey] ?? m[altKey]);
      if (uid != null) m[uidKey] = uid;
    }

    await ref(map, 'customer_id', 'customerId', 'customers', 'customer_uid');
    await ref(map, 'supplier_id', 'supplierId', 'suppliers', 'supplier_uid');
    await ref(map, 'invoice_id', 'invoiceId', 'invoices', 'invoice_uid');
    await ref(map, 'product_id', 'productId', 'products', 'product_uid');
    await ref(map, 'bank_account_id', 'bankAccountId', 'bank_accounts', 'bank_account_uid');
    final partyType = (map['party_type'] ?? map['partyType'])?.toString();
    if (partyType == 'customer' || partyType == 'supplier') {
      await ref(map, 'party_id', 'partyId', partyType == 'customer' ? 'customers' : 'suppliers', 'party_uid');
    }
    for (final key in const ['items', 'allocations']) {
      final list = map[key];
      if (list is! List) continue;
      final out = <dynamic>[];
      for (final raw in list) {
        if (raw is Map) {
          final m = Map<String, dynamic>.from(raw);
          await ref(m, 'product_id', 'productId', 'products', 'product_uid');
          await ref(m, 'invoice_id', 'invoiceId', 'invoices', 'invoice_uid');
          out.add(m);
        } else {
          out.add(raw);
        }
      }
      map[key] = out;
    }
  }

  /// Uid and last state of a row that is about to be deleted locally, so other
  /// phones can find their copy of exactly this record.
  Future<(String?, String?)> _deleteSyncInfo(Database db, String table, int id) async {
    if (_isRemoteApply) return (null, null);
    try {
      await AppDatabase.ensureSyncSchema(db);
      final uid = await _ensureRowUid(db, table, id);
      final snap = await _syncSnapshot(db, table, id);
      if (snap != null) await _attachRefUids(db, snap);
      return (uid, snap == null ? null : jsonEncode(snap));
    } catch (_) {
      return (null, null);
    }
  }

  Future<void> _enqueueSync(int businessId, {
    required String entity,
    required int entityId,
    required String op,
    String? payload,
    /// Uid of a row that was already deleted locally (deletes only).
    String? uid,
  }) async {
    // Applying a change that came from the cloud: it is already there.
    if (_isRemoteApply) return;
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    await _writeSyncRecord(db, businessId, entity: entity, entityId: entityId, op: op, payload: payload, uid: uid);
  }

  /// Writes one change to the outbox (sync_queue). Pass the open transaction
  /// so the record and its sync entry are saved together: after a crash or a
  /// dead battery either both exist or neither does, never a bill that the
  /// cloud and the other phones never hear about.
  ///
  /// If the outbox write itself fails, the record's uid is cleared again, so
  /// [repairUnsentRecords] finds and sends it later; the sale is never blocked.
  Future<void> _writeSyncRecord(DatabaseExecutor db, int businessId, {
    required String entity,
    required int entityId,
    required String op,
    String? payload,
    String? uid,
  }) async {
    if (_isRemoteApply) return;
    String? assignedUid;
    final table0 = syncTableFor(entity);
    try {
      if (uid == null && table0 != null && op != 'delete') {
        final before = await db.query(table0, columns: ['uid'], where: 'id = ?', whereArgs: [entityId], limit: 1);
        final had = before.isNotEmpty ? (before.first['uid'] as String?) : null;
        if (had == null || had.isEmpty) assignedUid = '';
      }
      await _writeSyncRecordInner(db, businessId, entity: entity, entityId: entityId, op: op, payload: payload, uid: uid);
      // Online-only: send it to the cloud right away (fires after the save's
      // transaction has finished).
      SyncEngine.instance.triggerSync();
    } catch (e) {
      debugPrint('[Sync] outbox write failed for $entity#$entityId: $e');
      if (assignedUid != null && table0 != null) {
        try {
          await db.update(table0, {'uid': null}, where: 'id = ?', whereArgs: [entityId]);
        } catch (e) { ErrorReporter.report(e, where: 'Sync: undo unsent id'); }
      }
    }
  }

  Future<void> _writeSyncRecordInner(DatabaseExecutor db, int businessId, {
    required String entity,
    required int entityId,
    required String op,
    String? payload,
    String? uid,
  }) async {
    var map = <String, dynamic>{};
    if (payload != null && payload.isNotEmpty) {
      try {
        final decoded = jsonDecode(payload);
        if (decoded is Map) map = Map<String, dynamic>.from(decoded);
      } catch (e) { ErrorReporter.report(e, where: 'Sync: read change'); }
    }

    final table = syncTableFor(entity);
    var rowUid = uid;
    if (table != null && op != 'delete') {
      try {
        rowUid ??= await _ensureRowUid(db, table, entityId);
        final snapshot = await _syncSnapshot(db, table, entityId);
        if (snapshot != null) {
          // Stored values win; extra keys added by the caller (amountPaid,
          // allocations, _stockDelta ...) are kept.
          snapshot.forEach((key, value) {
            if (key == 'items' && value is List && value.isEmpty && map['items'] is List) return;
            map[key] = value;
          });
        }
        await _attachRefUids(db, map);
      } catch (e) {
        ErrorReporter.report(e, where: 'Sync: prepare change');
        // Never lose a change because enrichment failed; send what we have.
      }
    }
    if (rowUid != null) map['uid'] = rowUid;
    // Orders from this version add stock only when converted to a bill. Older
    // versions added it when the order was saved and send no such mark, so the
    // receiving phone can follow whichever rule the sending phone used.
    if (entity == 'txn_purchase_order' && op != 'delete') map['stockOnConvert'] = true;
    map.putIfAbsent('id', () => entityId);
    map['originDevice'] = await syncDeviceId();

    await db.insert('sync_queue', {
      'business_id': businessId,
      'entity': entity,
      'entity_id': entityId,
      'op': op,
      'payload': jsonEncode(map),
      'idempotency_key': '${session.mobile ?? 'device'}#$entity#$entityId#$op#${DateTime.now().millisecondsSinceEpoch}#${newSyncUid().substring(0, 8)}',
      'status': 'pending',
      'attempts': 0,
      'created_at': timestampNow(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Safety net for records saved before the bill/sync-entry save was made
  /// atomic (app ≤ 1.0.20), or by any path that still saves in two steps:
  /// a record of this phone that never got a sync entry (no uid yet, and newer
  /// than the data that existed before sync was turned on) is queued now.
  /// Records that came from other phones always have a uid, so they are never
  /// sent back. Returns how many were queued.
  Future<int> repairUnsentRecords(int businessId) async {
    if (session.isStaff) return 0;
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    const plan = <(String, String, String)>[
      ('customers', 'customer', 'upsert'),
      ('suppliers', 'supplier', 'upsert'),
      ('products', 'product', 'upsert'),
      ('invoices', 'invoice', 'create'),
    ];
    var queued = 0;
    for (final (table, entity, op) in plan) {
      try {
        final watermark = await _legacyWatermark(db, table);
        final rows = await db.query(table,
            columns: ['id'],
            where: "business_id = ? AND id > ? AND (uid IS NULL OR uid = '')",
            whereArgs: [businessId, watermark],
            orderBy: 'id ASC');
        for (final r in rows) {
          final id = r['id'] as int;
          await db.transaction((txn) => _writeSyncRecord(txn, businessId, entity: entity, entityId: id, op: op));
          queued++;
        }
      } catch (e) {
        debugPrint('[Sync] repair skipped $table: $e');
      }
    }
    if (queued > 0) {
      debugPrint('[Sync] queued $queued record(s) that had missed their sync entry');
      SyncEngine.instance.triggerSync();
    }
    return queued;
  }

  Future<void> _syncOpeningBalance(Database db, int businessId, {
    required String account,
    required int amount,
    required String name,
    bool opening = true,
    bool supplierCredit = false,
  }) async {
    if (amount == 0) return;
    final isCustomer = !supplierCredit;
    final debit = isCustomer
        ? (amount > 0 ? amount : 0)
        : (amount < 0 ? -amount : 0);
    final credit = isCustomer
        ? (amount < 0 ? -amount : 0)
        : (amount > 0 ? amount : 0);
    await db.insert('ledger', {
      'business_id': businessId,
      'date': todayIso(),
      'account': account,
      'debit': debit,
      'credit': credit,
      'note': opening ? 'Opening balance $name' : 'Opening balance adjustment $name',
    });
  }

  Future<int> createBusiness(Business business) async {
    final db = await _database;
    final id = await db.insert('businesses', business.toMap());
    await _audit(id,
        action: 'create', entity: 'business', entityId: id, after: business.toMap());
    return id;
  }

  Future<Business?> getBusiness(int id) async {
    final db = await _database;
    final rows = await db.query('businesses', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : Business.fromMap(rows.first);
  }

  Future<List<Business>> allBusinesses() async {
    final db = await _database;
    final rows = await db.query('businesses', orderBy: 'id ASC');
    return rows.map(Business.fromMap).toList();
  }

  Future<void> updateBusiness(Business business, {int? businessIdOverride, bool fromSettingsScreen = false}) async {
    // Saved by a person from a settings screen: needs Business settings.
    // (Start-up and sync also refresh the business row; those are not edits.)
    if (fromSettingsScreen) _requirePermission(StaffPermission.settings);
    final db = await _database;
    final id = businessIdOverride ?? business.id ?? session.businessId;
    if (id == null) return;
    await db.update('businesses', business.toMap(), where: 'id = ?', whereArgs: [id]);
    await _audit(id, action: 'update', entity: 'business', entityId: id, after: business.toMap());
    await _enqueueSync(id, entity: 'business', entityId: id, op: 'update', payload: jsonEncode(business.toMap()));
  }

  /// Business profile received from the cloud (staff sign-in): saved on this
  /// phone only, not sent back.
  Future<void> updateBusinessFromCloud(Business business, int id) async {
    final db = await _database;
    final map = business.toMap()..remove('id');
    await db.update('businesses', map, where: 'id = ?', whereArgs: [id]);
  }

  // ---- Which cloud business each local business syncs to ------------------
  // One link per local business (a phone can hold several businesses). Sync
  // only ever sends a business's records to its own linked cloud business;
  // it never guesses (e.g. "the first business of the account").

  Future<String?> cloudBusinessIdFor(int localBusinessId) async {
    final db = await _database;
    try {
      await AppDatabase.ensureSyncSchema(db);
      final rows = await db.query('sync_meta',
          columns: ['value'], where: 'key = ?', whereArgs: ['cloud_business.$localBusinessId'], limit: 1);
      final v = rows.isEmpty ? '' : (rows.first['value']?.toString() ?? '');
      return v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  /// Links [localBusinessId] to [cloudId]. An existing link is never replaced
  /// and one cloud business is never linked to two local businesses; returns
  /// whether the business is now linked to [cloudId].
  Future<bool> linkCloudBusiness(int localBusinessId, String cloudId) async {
    final id = cloudId.trim();
    if (id.isEmpty) return false;
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    return db.transaction((txn) async {
      final mine = await txn.query('sync_meta',
          columns: ['value'], where: 'key = ?', whereArgs: ['cloud_business.$localBusinessId'], limit: 1);
      if (mine.isNotEmpty && (mine.first['value']?.toString() ?? '').isNotEmpty) {
        return mine.first['value'].toString() == id;
      }
      final taken = await txn.query('sync_meta',
          columns: ['key'], where: "key LIKE 'cloud_business.%' AND value = ?", whereArgs: [id], limit: 1);
      if (taken.isNotEmpty) return false;
      await txn.insert('sync_meta', {'key': 'cloud_business.$localBusinessId', 'value': id},
          conflictAlgorithm: ConflictAlgorithm.replace);
      return true;
    });
  }

  /// Repairs a phone where signing in created an empty second copy of a
  /// business and linked that copy to the cloud, leaving the real one (with
  /// the bills) unlinked. If the local business holding [cloudId]'s link has
  /// no records at all, the link moves to [localBusinessId] and the empty copy
  /// is removed. Nothing is moved or removed if the holder has any data.
  Future<bool> takeCloudLinkFromEmptyCopy(int localBusinessId, String cloudId) async {
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    return db.transaction((txn) async {
      final holder = await txn.query('sync_meta',
          columns: ['key'], where: "key LIKE 'cloud_business.%' AND value = ?", whereArgs: [cloudId], limit: 1);
      if (holder.isEmpty) return false;
      final otherId = int.tryParse((holder.first['key'] as String).substring('cloud_business.'.length));
      if (otherId == null || otherId == localBusinessId) return otherId == localBusinessId;
      const tables = [
        'invoices', 'products', 'customers', 'suppliers', 'payments', 'expenses', 'purchases',
        'quotations', 'delivery_challans', 'staff_members', 'bank_accounts',
      ];
      for (final t in tables) {
        try {
          final n = Sqflite.firstIntValue(await txn.rawQuery('SELECT COUNT(*) FROM $t WHERE business_id = ?', [otherId])) ?? 0;
          if (n > 0) return false;
        } catch (_) {
          // Table missing on an old install: nothing in it.
        }
      }
      final pending = Sqflite.firstIntValue(await txn.rawQuery(
              "SELECT COUNT(*) FROM sync_queue WHERE business_id = ? AND status != 'synced'", [otherId])) ?? 0;
      if (pending > 0) return false;
      await txn.delete('sync_meta', where: 'key = ?', whereArgs: ['cloud_business.$otherId']);
      await txn.delete('businesses', where: 'id = ?', whereArgs: [otherId]);
      await txn.insert('sync_meta', {'key': 'cloud_business.$localBusinessId', 'value': cloudId},
          conflictAlgorithm: ConflictAlgorithm.replace);
      return true;
    });
  }

  /// Local businesses already linked to a cloud business (cloud id -> local id).
  Future<Map<String, int>> linkedCloudBusinesses() async {
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    final rows = await db.query('sync_meta', where: "key LIKE 'cloud_business.%'");
    final out = <String, int>{};
    for (final r in rows) {
      final local = int.tryParse((r['key'] as String).substring('cloud_business.'.length));
      final v = r['value']?.toString() ?? '';
      if (local != null && v.isNotEmpty) out[v] = local;
    }
    return out;
  }

  // ---- Bill numbers: one series per phone ----------------------------------
  // Each phone of a business bills in its own series, handed out once by the
  // server: the first phone keeps the plain series (INV-0001), others get a
  // letter (INV-B-0001, INV-C-0001 ...). Two phones can then never issue the
  // same number, even offline, so a bill's number never changes after issue.

  /// This phone's series letter for [businessId]: '' = plain series, null =
  /// not received from the server yet (the plain series is used meanwhile).
  Future<String?> invoiceSeriesCode(int businessId) async {
    final db = await _database;
    try {
      await AppDatabase.ensureSyncSchema(db);
      final rows = await db.query('sync_meta',
          columns: ['value'], where: 'key = ?', whereArgs: ['invoice_series.$businessId'], limit: 1);
      if (rows.isEmpty) return null;
      final v = rows.first['value']?.toString() ?? '';
      return v.startsWith('=') ? v.substring(1) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> setInvoiceSeriesCode(int businessId, String code) async {
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    await db.insert('sync_meta', {'key': 'invoice_series.$businessId', 'value': '=${code.trim().toUpperCase()}'},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static String _billPrefix(String prefix) => prefix.trim().isEmpty ? 'INV' : prefix.trim().toUpperCase();

  /// The prefix this phone numbers bills with: INV, or INV-B for series B.
  static String seriesPrefix(String prefix, String? code) =>
      (code == null || code.isEmpty) ? _billPrefix(prefix) : '${_billPrefix(prefix)}-${code.toUpperCase()}';

  Future<int> _resolveHighestInvoiceSequence(DatabaseExecutor db, int businessId, String prefix, String? code) async {
    final pfx = _billPrefix(prefix);
    final plain = code == null || code.isEmpty;
    var highest = 0;
    if (plain) {
      final rows = await db.query('businesses',
          columns: ['invoice_sequence'], where: 'id = ?', whereArgs: [businessId]);
      highest = rows.isNotEmpty ? (rows.first['invoice_sequence'] as int? ?? 0) : 0;
    }
    final esc = RegExp.escape(pfx);
    final own = plain
        ? RegExp('^$esc-?(\\d+)\$', caseSensitive: false)
        : RegExp('^$esc-${RegExp.escape(code)}-(\\d+)\$', caseSensitive: false);
    final invRows = await db.rawQuery(
      "SELECT number FROM invoices WHERE business_id = ? AND number LIKE ?",
      [businessId, '$pfx%'],
    );
    for (final r in invRows) {
      final m = own.firstMatch((r['number'] as String? ?? '').trim());
      final seq = m == null ? null : int.tryParse(m.group(1)!);
      if (seq != null && seq > highest) highest = seq;
    }
    return highest;
  }

  SyncService get _numberService => SyncService(SyncEngine.instance.apiClient);

  /// Next bill number. The server hands it out (one series for every phone
  /// and the web, so two devices can never issue the same number). Only when
  /// the server cannot be reached does the phone number the bill itself, in
  /// its own series (INV-B-0001 ...), which also cannot clash.
  Future<String> nextInvoiceNumber(int businessId, String prefix) async {
    final cloudId = await cloudBusinessIdFor(businessId);
    if (cloudId != null && cloudId.isNotEmpty) {
      final db = await _database;
      for (var attempt = 0; attempt < 5; attempt++) {
        final fromServer = await _numberService.nextInvoiceNumber(cloudId, prefix);
        if (fromServer == null) break;
        // A bill on this phone that is not uploaded yet may already use it.
        final local = await db.query('invoices',
            columns: ['id'],
            where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
            whereArgs: [businessId, fromServer.trim().toLowerCase()],
            limit: 1);
        if (local.isNotEmpty) continue;
        final seq = InvoiceNumbering.extractSequence(fromServer);
        if (seq != null) {
          await db.rawUpdate(
              'UPDATE businesses SET invoice_sequence = MAX(COALESCE(invoice_sequence, 0), ?) WHERE id = ?',
              [seq, businessId]);
        }
        return fromServer;
      }
    }
    return _nextLocalInvoiceNumber(businessId, prefix);
  }

  /// Whether a number typed by hand is free on the server (every device).
  /// Null when the server cannot be reached.
  Future<bool?> isInvoiceNumberFreeEverywhere(int businessId, String number) async {
    final cloudId = await cloudBusinessIdFor(businessId);
    if (cloudId == null || cloudId.isEmpty) return null;
    return _numberService.invoiceNumberAvailable(cloudId, number.trim());
  }

  Future<String> _nextLocalInvoiceNumber(int businessId, String prefix) async {
    final db = await _database;
    final code = await invoiceSeriesCode(businessId);
    final effective = seriesPrefix(prefix, code);
    return db.transaction((txn) async {
      final highest = await _resolveHighestInvoiceSequence(txn, businessId, prefix, code);
      int candidateSeq = highest + 1;
      while (true) {
        final candidate = InvoiceNumbering.format(effective, candidateSeq);
        final exists = await txn.query('invoices',
            columns: ['id'],
            where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
            whereArgs: [businessId, candidate.trim().toLowerCase()],
            limit: 1);
        if (exists.isEmpty) {
          if (code == null || code.isEmpty) {
            await txn.update('businesses', {'invoice_sequence': candidateSeq},
                where: 'id = ?', whereArgs: [businessId]);
          }
          return candidate;
        }
        candidateSeq++;
      }
    });
  }

  /// Preview of the next number for the bill screen (nothing is reserved;
  /// the real number is taken from the server when the bill is saved).
  Future<String> peekNextInvoiceNumber(int businessId, String prefix) async {
    final cloudId = await cloudBusinessIdFor(businessId);
    if (cloudId != null && cloudId.isNotEmpty) {
      final fromServer = await _numberService.peekInvoiceNumber(cloudId, prefix);
      if (fromServer != null && await isInvoiceNumberAvailable(businessId, fromServer)) return fromServer;
    }
    final db = await _database;
    final code = await invoiceSeriesCode(businessId);
    final effective = seriesPrefix(prefix, code);
    final highest = await _resolveHighestInvoiceSequence(db, businessId, prefix, code);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(effective, candidateSeq);
      final exists = await db.query('invoices',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }


  Future<bool> isInvoiceNumberAvailable(int businessId, String number, {int? excludeInvoiceId}) async {
    final db = await _database;
    final where = <String>['business_id = ?', 'LOWER(TRIM(number)) = ?'];
    final args = <Object?>[businessId, number.trim().toLowerCase()];
    if (excludeInvoiceId != null) {
      where.add('id != ?');
      args.add(excludeInvoiceId);
    }
    final rows = await db.query('invoices',
        columns: ['id'],
        where: where.join(' AND '),
        whereArgs: args,
        limit: 1);
    return rows.isEmpty;
  }

  Future<int> _resolveHighestQuotationSequence(DatabaseExecutor db, int businessId, String prefix) async {
    final rows = await db.query('businesses',
        columns: ['quotation_sequence'], where: 'id = ?', whereArgs: [businessId]);
    int highest = rows.isNotEmpty ? (rows.first['quotation_sequence'] as int? ?? 0) : 0;

    final pfx = prefix.trim().isEmpty ? 'EST' : prefix.trim().toUpperCase();
    final qRows = await db.rawQuery(
      "SELECT number FROM quotations WHERE business_id = ? AND (number LIKE ? OR number LIKE ?)",
      [businessId, '$pfx-%', '$pfx%'],
    );
    for (final r in qRows) {
      final numStr = r['number'] as String?;
      if (numStr != null) {
        final seq = InvoiceNumbering.extractSequence(numStr);
        if (seq != null && seq > highest) {
          highest = seq;
        }
      }
    }
    return highest;
  }

  Future<String> nextQuotationNumber(int businessId, String prefix) async {
    final db = await _database;
    return db.transaction((txn) async {
      final highest = await _resolveHighestQuotationSequence(txn, businessId, prefix);
      int candidateSeq = highest + 1;
      while (true) {
        final candidate = InvoiceNumbering.format(prefix, candidateSeq);
        final exists = await txn.query('quotations',
            columns: ['id'],
            where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
            whereArgs: [businessId, candidate.trim().toLowerCase()],
            limit: 1);
        if (exists.isEmpty) {
          await txn.update('businesses', {'quotation_sequence': candidateSeq},
              where: 'id = ?', whereArgs: [businessId]);
          return candidate;
        }
        candidateSeq++;
      }
    });
  }

  Future<String> peekNextQuotationNumber(int businessId, String prefix) async {
    final db = await _database;
    final highest = await _resolveHighestQuotationSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('quotations',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<int> _resolveHighestPurchaseSequence(DatabaseExecutor db, int businessId, String prefix) async {
    final rows = await db.query('businesses',
        columns: ['purchase_sequence'], where: 'id = ?', whereArgs: [businessId]);
    int highest = rows.isNotEmpty ? (rows.first['purchase_sequence'] as int? ?? 0) : 0;

    final pfx = prefix.trim().isEmpty ? 'PUR' : prefix.trim().toUpperCase();
    final expRows = await db.rawQuery(
      "SELECT description FROM expenses WHERE business_id = ? AND category = 'Purchase'",
      [businessId],
    );
    for (final r in expRows) {
      final desc = r['description'] as String?;
      if (desc != null && desc.contains(pfx)) {
        final seq = InvoiceNumbering.extractSequence(desc);
        if (seq != null && seq > highest) {
          highest = seq;
        }
      }
    }
    return highest;
  }

  Future<String> nextPurchaseNumber(int businessId, String prefix) async {
    final db = await _database;
    return db.transaction((txn) async {
      final highest = await _resolveHighestPurchaseSequence(txn, businessId, prefix);
      final next = highest + 1;
      await txn.update('businesses', {'purchase_sequence': next},
          where: 'id = ?', whereArgs: [businessId]);
      return InvoiceNumbering.format(prefix, next);
    });
  }

  Future<String> peekNextPurchaseNumber(int businessId, String prefix) async {
    final db = await _database;
    final highest = await _resolveHighestPurchaseSequence(db, businessId, prefix);
    return InvoiceNumbering.format(prefix, highest + 1);
  }

  Future<int> _resolveHighestSalesOrderSequence(DatabaseExecutor db, int businessId, String prefix) async {
    int highest = 0;
    final pfx = prefix.trim().isEmpty ? 'SO' : prefix.trim().toUpperCase();
    final rows = await db.rawQuery(
      "SELECT number FROM sales_orders WHERE business_id = ? AND (number LIKE ? OR number LIKE ?)",
      [businessId, '$pfx-%', '$pfx%'],
    );
    for (final r in rows) {
      final numStr = r['number'] as String?;
      if (numStr != null) {
        final seq = InvoiceNumbering.extractSequence(numStr);
        if (seq != null && seq > highest) {
          highest = seq;
        }
      }
    }
    return highest;
  }

  Future<String> nextSalesOrderNumber(int businessId, [String prefix = 'SO']) async {
    final db = await _database;
    final highest = await _resolveHighestSalesOrderSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('sales_orders',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<String> peekNextSalesOrderNumber(int businessId, [String prefix = 'SO']) async {
    final db = await _database;
    final highest = await _resolveHighestSalesOrderSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('sales_orders',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<int> _resolveHighestPurchaseOrderSequence(DatabaseExecutor db, int businessId, String prefix) async {
    int highest = 0;
    final pfx = prefix.trim().isEmpty ? 'PO' : prefix.trim().toUpperCase();
    final rows = await db.rawQuery(
      "SELECT number FROM purchase_orders WHERE business_id = ? AND (number LIKE ? OR number LIKE ?)",
      [businessId, '$pfx-%', '$pfx%'],
    );
    for (final r in rows) {
      final numStr = r['number'] as String?;
      if (numStr != null) {
        final seq = InvoiceNumbering.extractSequence(numStr);
        if (seq != null && seq > highest) {
          highest = seq;
        }
      }
    }
    return highest;
  }

  Future<String> nextPurchaseOrderNumber(int businessId, [String prefix = 'PO']) async {
    final db = await _database;
    final highest = await _resolveHighestPurchaseOrderSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('purchase_orders',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<String> peekNextPurchaseOrderNumber(int businessId, [String prefix = 'PO']) async {
    final db = await _database;
    final highest = await _resolveHighestPurchaseOrderSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('purchase_orders',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<int> _resolveHighestChallanSequence(DatabaseExecutor db, int businessId, String prefix) async {
    int highest = 0;
    final pfx = prefix.trim().isEmpty ? 'DC' : prefix.trim().toUpperCase();
    final rows = await db.rawQuery(
      "SELECT number FROM delivery_challans WHERE business_id = ? AND (number LIKE ? OR number LIKE ?)",
      [businessId, '$pfx-%', '$pfx%'],
    );
    for (final r in rows) {
      final numStr = r['number'] as String?;
      if (numStr != null) {
        final seq = InvoiceNumbering.extractSequence(numStr);
        if (seq != null && seq > highest) {
          highest = seq;
        }
      }
    }
    return highest;
  }

  Future<String> nextChallanNumber(int businessId, [String prefix = 'DC']) async {
    final db = await _database;
    final highest = await _resolveHighestChallanSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('delivery_challans',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<String> peekNextChallanNumber(int businessId, [String prefix = 'DC']) async {
    final db = await _database;
    final highest = await _resolveHighestChallanSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('delivery_challans',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<int> _resolveHighestReturnSequence(DatabaseExecutor db, int businessId, String prefix) async {
    int highest = 0;
    final pfx = prefix.trim().isEmpty ? 'RET' : prefix.trim().toUpperCase();
    final rows = await db.rawQuery(
      "SELECT number FROM returns WHERE business_id = ? AND (number LIKE ? OR number LIKE ?)",
      [businessId, '$pfx-%', '$pfx%'],
    );
    for (final r in rows) {
      final numStr = r['number'] as String?;
      if (numStr != null) {
        final seq = InvoiceNumbering.extractSequence(numStr);
        if (seq != null && seq > highest) {
          highest = seq;
        }
      }
    }
    return highest;
  }

  Future<String> nextCreditNoteNumber(int businessId, [String prefix = 'CN']) async {
    final db = await _database;
    final highest = await _resolveHighestReturnSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('returns',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<String> peekNextCreditNoteNumber(int businessId, [String prefix = 'CN']) async {
    final db = await _database;
    final highest = await _resolveHighestReturnSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('returns',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<String> nextDebitNoteNumber(int businessId, [String prefix = 'DN']) async {
    final db = await _database;
    final highest = await _resolveHighestReturnSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('returns',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<String> peekNextDebitNoteNumber(int businessId, [String prefix = 'DN']) async {
    final db = await _database;
    final highest = await _resolveHighestReturnSequence(db, businessId, prefix);
    int candidateSeq = highest + 1;
    while (true) {
      final candidate = InvoiceNumbering.format(prefix, candidateSeq);
      final exists = await db.query('returns',
          columns: ['id'],
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
          whereArgs: [businessId, candidate.trim().toLowerCase()],
          limit: 1);
      if (exists.isEmpty) {
        return candidate;
      }
      candidateSeq++;
    }
  }

  Future<int> upsertCustomer(Customer customer, {int? businessIdOverride}) async {
    _requirePermission(StaffPermission.partiesManage);
    final db = await _database;
    final businessId = businessIdOverride ?? session.businessId;
    if (businessId == null) throw StateError('no active business');
    final map = customer.toMap()..['business_id'] = businessId;
    if (customer.id == null && !_isRemoteApply) {
      // Same name AND same phone is the same party: refuse a second copy.
      // (Two different parties may share a number, so phone alone is not enough.)
      final name = customer.name.trim();
      final phone = (customer.phone ?? '').trim();
      if (name.isNotEmpty && phone.isNotEmpty) {
        final same = await db.query('customers',
            columns: ['id'],
            where: "business_id = ? AND COALESCE(inactive, 0) = 0 AND LOWER(TRIM(name)) = ? AND TRIM(COALESCE(phone, '')) = ?",
            whereArgs: [businessId, name.toLowerCase(), phone],
            limit: 1);
        if (same.isNotEmpty) throw StateError('"$name" with phone $phone is already in your customers.');
      }
    }
    if (customer.id == null) {
      await _assertQuota(db, businessId, 'customer');
      final id = await db.insert('customers', map);
      await _audit(businessId,
          action: 'create', entity: 'customer', entityId: id, after: map);
      await _enqueueSync(businessId, entity: 'customer', entityId: id, op: 'upsert', payload: jsonEncode(map));
      await _syncOpeningBalance(db, businessId, account: 'customer:$id',
          amount: customer.openingBalance, name: customer.name);
      return id;
    }
    final before = await db.query('customers',
        where: 'id = ?', whereArgs: [customer.id]);
    await db.update('customers', map, where: 'id = ?', whereArgs: [customer.id]);
    await _audit(businessId,
        action: 'update',
        entity: 'customer',
        entityId: customer.id,
        before: before.isEmpty ? null : before.first,
        after: map);
    if (before.isNotEmpty) {
      final oldOpening = (before.first['opening_balance'] as num?)?.toInt() ?? 0;
      final delta = customer.openingBalance - oldOpening;
      if (delta != 0) {
        await _syncOpeningBalance(db, businessId, account: 'customer:${customer.id}',
            amount: delta, name: customer.name, opening: false);
      }
    }
    await _enqueueSync(businessId,
        entity: 'customer', entityId: customer.id!, op: 'upsert', payload: jsonEncode(map));
    return customer.id!;
  }

  Future<List<Customer>> customers(int businessId, {bool includeInactive = false}) async {
    final db = await _database;
    final rows = await db.query('customers',
        where: 'business_id = ?${includeInactive ? '' : ' AND inactive = 0'}',
        whereArgs: [businessId],
        orderBy: 'name COLLATE NOCASE ASC');
    return rows.map(Customer.fromMap).toList();
  }

  Future<Customer?> customer(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('customers',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    return rows.isEmpty ? null : Customer.fromMap(rows.first);
  }

  Future<void> softDeleteCustomer(int businessId, int id) async {
    _requirePermission(StaffPermission.partiesDelete);
    final db = await _database;
    final before = (await db.query('customers', where: 'id = ?', whereArgs: [id], limit: 1)).firstOrNull;
    await db.update('customers', {'inactive': 1}, where: 'id = ?', whereArgs: [id]);
    if (before != null && before['inactive'] != 1) {
      await _putInRecycleBin(businessId,
          entity: 'customer',
          title: (before['name'] ?? 'Customer').toString(),
          subtitle: (before['phone'] ?? '').toString(),
          snapshot: {'id': id, 'uid': before['uid']});
    }
    await _audit(businessId, action: 'delete', entity: 'customer', entityId: id);
    // Other phones hide the customer too (kept, not erased: old bills still need it).
    final rows = await db.query('customers', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isNotEmpty) {
      await _enqueueSync(businessId,
          entity: 'customer', entityId: id, op: 'upsert', payload: jsonEncode(rows.first));
    }
  }

  Future<int> upsertSupplier(Supplier supplier, {int? businessIdOverride}) async {
    _requirePermission(StaffPermission.partiesManage);
    final db = await _database;
    final businessId = businessIdOverride ?? session.businessId;
    if (businessId == null) throw StateError('no active business');
    final map = supplier.toMap()..['business_id'] = businessId;
    if (supplier.id == null && !_isRemoteApply) {
      // Same name AND same phone is the same party: refuse a second copy.
      // (Two different parties may share a number, so phone alone is not enough.)
      final name = supplier.name.trim();
      final phone = (supplier.phone ?? '').trim();
      if (name.isNotEmpty && phone.isNotEmpty) {
        final same = await db.query('suppliers',
            columns: ['id'],
            where: "business_id = ? AND COALESCE(inactive, 0) = 0 AND LOWER(TRIM(name)) = ? AND TRIM(COALESCE(phone, '')) = ?",
            whereArgs: [businessId, name.toLowerCase(), phone],
            limit: 1);
        if (same.isNotEmpty) throw StateError('"$name" with phone $phone is already in your suppliers.');
      }
    }
    if (supplier.id == null) {
      await _assertQuota(db, businessId, 'supplier');
      final id = await db.insert('suppliers', map);
      await _audit(businessId,
          action: 'create', entity: 'supplier', entityId: id, after: map);
      await _enqueueSync(businessId, entity: 'supplier', entityId: id, op: 'upsert', payload: jsonEncode(map));
      await _syncOpeningBalance(db, businessId, account: 'supplier:$id',
          amount: supplier.openingBalance, name: supplier.name, supplierCredit: true);
      return id;
    }
    final before = await db.query('suppliers',
        where: 'id = ?', whereArgs: [supplier.id]);
    await db.update('suppliers', map, where: 'id = ?', whereArgs: [supplier.id]);
    await _audit(businessId,
        action: 'update',
        entity: 'supplier',
        entityId: supplier.id,
        before: before.isEmpty ? null : before.first,
        after: map);
    if (before.isNotEmpty) {
      final oldOpening = (before.first['opening_balance'] as num?)?.toInt() ?? 0;
      final delta = supplier.openingBalance - oldOpening;
      if (delta != 0) {
        await _syncOpeningBalance(db, businessId, account: 'supplier:${supplier.id}',
            amount: delta, name: supplier.name, opening: false, supplierCredit: true);
      }
    }
    await _enqueueSync(businessId,
        entity: 'supplier', entityId: supplier.id!, op: 'upsert', payload: jsonEncode(map));
    return supplier.id!;
  }

  Future<List<Supplier>> suppliers(int businessId, {bool includeInactive = false}) async {
    final db = await _database;
    final rows = await db.query('suppliers',
        where: 'business_id = ?${includeInactive ? '' : ' AND inactive = 0'}',
        whereArgs: [businessId],
        orderBy: 'name COLLATE NOCASE ASC');
    return rows.map(Supplier.fromMap).toList();
  }

  Future<Supplier?> supplier(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('suppliers',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    return rows.isEmpty ? null : Supplier.fromMap(rows.first);
  }

  Future<void> softDeleteSupplier(int businessId, int id) async {
    _requirePermission(StaffPermission.partiesDelete);
    final db = await _database;
    final before = (await db.query('suppliers', where: 'id = ?', whereArgs: [id], limit: 1)).firstOrNull;
    await db.update('suppliers', {'inactive': 1}, where: 'id = ?', whereArgs: [id]);
    if (before != null && before['inactive'] != 1) {
      await _putInRecycleBin(businessId,
          entity: 'supplier',
          title: (before['name'] ?? 'Supplier').toString(),
          subtitle: (before['phone'] ?? '').toString(),
          snapshot: {'id': id, 'uid': before['uid']});
    }
    await _audit(businessId, action: 'delete', entity: 'supplier', entityId: id);
    final rows = await db.query('suppliers', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isNotEmpty) {
      await _enqueueSync(businessId,
          entity: 'supplier', entityId: id, op: 'upsert', payload: jsonEncode(rows.first));
    }
  }

  Future<List<Invoice>> invoicesForParty(int businessId, String partyType, int? partyId) async {
    final db = await _database;
    final column = partyType == 'customer' ? 'customer_id' : 'party_id';
    final table = partyType == 'customer' ? 'invoices' : 'payments';
    final String whereClause;
    final List<Object?> whereArgs;
    if (partyId == null || partyId == 0) {
      whereClause = 'business_id = ? AND ($column IS NULL OR $column = 0)';
      whereArgs = [businessId];
    } else {
      whereClause = 'business_id = ? AND $column = ?';
      whereArgs = [businessId, partyId];
    }
    final rows = await db.query(table,
        where: whereClause, whereArgs: whereArgs,
        orderBy: 'date DESC, id DESC');
    if (partyType != 'customer') return const [];
    return rows.map(Invoice.fromMap).toList();
  }

  Future<int> upsertProduct(Product product, {int? businessIdOverride}) async {
    _requirePermission(StaffPermission.itemsManage);
    final db = await _database;
    final businessId = businessIdOverride ?? session.businessId;
    if (businessId == null) throw StateError('no active business');
    final map = product.toMap()..['business_id'] = businessId;
    if (product.id == null && !_isRemoteApply) {
      // One item per name: a second "Rice 5kg" splits stock and sales between
      // two rows and shows twice on every phone and the web.
      final name = product.name.trim();
      if (name.isNotEmpty) {
        final same = await db.query('products',
            columns: ['id'],
            where: 'business_id = ? AND inactive = 0 AND LOWER(TRIM(name)) = ?',
            whereArgs: [businessId, name.toLowerCase()],
            limit: 1);
        if (same.isNotEmpty) throw StateError('An item named "$name" already exists.');
      }
    }
    if (product.id == null) {
      // only compare the identifiers that were actually filled in; passing a
      // null whereArg is unsupported by sqflite and matches nothing anyway
      final sku = product.sku?.trim() ?? '';
      final barcode = product.barcode?.trim() ?? '';
      final clauses = <String>[];
      final args = <Object?>[businessId];
      if (sku.isNotEmpty) {
        clauses.add('sku = ?');
        args.add(sku);
      }
      if (clauses.isNotEmpty) {
        final check = await db.query('products',
            where: 'business_id = ? AND (${clauses.join(' OR ')})',
            whereArgs: args,
            limit: 1);
        if (check.isNotEmpty) {
          throw StateError('Product with same SKU/barcode exists');
        }
      }
      // Barcodes are compared the way scanning compares them (case, UPC-A /
      // EAN-13), so a second product can never take an existing code.
      if (barcode.isNotEmpty) {
        final rows = await db.query('products',
            columns: ['barcode'],
            where: "business_id = ? AND barcode IS NOT NULL AND TRIM(barcode) <> ''",
            whereArgs: [businessId]);
        if (rows.any((r) => BarcodeMatch.same(r['barcode'] as String?, barcode))) {
          throw StateError('Product with same SKU/barcode exists');
        }
      }
      await _assertQuota(db, businessId, 'item');
      final id = await db.insert('products', map);
      await _audit(businessId,
          action: 'create', entity: 'product', entityId: id, after: map);
      await _enqueueSync(businessId, entity: 'product', entityId: id, op: 'upsert', payload: jsonEncode(map));
      if (product.stock != 0) {
        await db.insert('stock_moves', {
          'business_id': businessId,
          'product_id': id,
          'change_qty': product.stock,
          'qty_after': product.stock,
          'move_type': 'opening',
          'date': todayIso(),
        });
      }
      return id;
    }
    final before = await db.query('products', where: 'id = ?', whereArgs: [product.id]);
    // toDouble, not toInt: loose items (2.5 kg) lost the fraction and sent a wrong change.
    final beforeStock = before.isNotEmpty ? ((before.first['stock'] as num?)?.toDouble() ?? 0.0) : 0.0;
    await db.update('products', map, where: 'id = ?', whereArgs: [product.id]);
    if (product.stock != beforeStock) {
      await db.insert('stock_moves', {
        'business_id': businessId,
        'product_id': product.id,
        'change_qty': (product.stock - beforeStock).toDouble(),
        'qty_after': product.stock.toDouble(),
        'move_type': 'adjustment',
        'date': todayIso(),
      });
    }
    await _audit(businessId,
        action: 'update',
        entity: 'product',
        entityId: product.id,
        before: before.isEmpty ? null : before.first,
        after: map);
    // Stock is synced as a change, never as an absolute number: the other phone
    // has its own sales since then that an absolute value would erase.
    final productSyncPayload = Map<String, Object?>.from(map)
      ..['_stockDelta'] = (product.stock - beforeStock).toDouble();
    // Typing a stock figure in the item form is a physical count: other phones
    // take this exact number, which also repairs stock that drifted apart on
    // older app versions.
    if ((product.stock - beforeStock).abs() > 1e-9) productSyncPayload['_stockSet'] = product.stock.toDouble();
    await _enqueueSync(businessId,
        entity: 'product', entityId: product.id!, op: 'upsert', payload: jsonEncode(productSyncPayload));
    return product.id!;
  }

  Future<List<Product>> products(int businessId, {bool includeInactive = false}) async {
    final db = await _database;
    final rows = await db.query('products',
        where: 'business_id = ?${includeInactive ? '' : ' AND inactive = 0'}',
        whereArgs: [businessId],
        orderBy: 'name COLLATE NOCASE ASC');
    return rows.map(Product.fromMap).toList();
  }

  Future<Product?> productBySku(int businessId, String query) async {
    final db = await _database;
    final all = await db.query('products', where: 'business_id = ?', whereArgs: [businessId]);
    final byCode = BarcodeMatch.find(all.map(Product.fromMap), query);
    if (byCode != null) return byCode;
    final rows = await db.query('products',
        where: 'business_id = ? AND (sku = ? OR barcode = ? OR name LIKE ?)',
        whereArgs: [businessId, query, query, '%$query%'],
        limit: 1);
    return rows.isEmpty ? null : Product.fromMap(rows.first);
  }

  Future<void> adjustStock(Product product, double change, String moveType,
      {String? refType,
      int? refId,
      String? reason,
      int? newPurchasePrice,
      int? newSalePrice,
      String? newExpiryDate}) async {
    _requirePermission(StaffPermission.itemsManage);
    final db = await _database;
    final businessId = session.businessId;
    if (businessId == null) return;
    final newQty = (product.stock + change);
    final oldQty = product.stock;

    final updates = <String, Object?>{'stock': newQty};

    if (newSalePrice != null && newSalePrice > 0) {
      updates['sale_price'] = newSalePrice;
      product.salePrice = newSalePrice;
    }

    if (newPurchasePrice != null && newPurchasePrice > 0) {
      updates['purchase_price'] = newPurchasePrice;
      product.purchasePrice = newPurchasePrice;

      if (change > 0) {
        final oldStock = product.stock > 0 ? product.stock : 0;
        final oldCost = oldStock *
            (product.costAverage > 0
                ? product.costAverage
                : product.purchasePrice);
        final addedCost = (change * newPurchasePrice).round();
        final totalQty = oldStock + change;
        if (totalQty > 0) {
          final newAvg = ((oldCost + addedCost) / totalQty).round();
          updates['cost_average'] = newAvg;
          product.costAverage = newAvg;
        }
      }
    }

    if (newExpiryDate != null && newExpiryDate.trim().isNotEmpty) {
      final exp = newExpiryDate.trim();
      updates['expiry_date'] = exp;
      product.expiryDate = exp;
      try {
        await db.insert('batches', {
          'business_id': businessId,
          'product_id': product.id,
          'batch_number':
              'ADJ-${DateTime.now().millisecondsSinceEpoch % 1000000}',
          'expiry_date': exp,
          'quantity':
              change > 0 ? change : (newQty > 0 ? newQty.toDouble() : 0.0),
          'purchase_price': newPurchasePrice ?? product.purchasePrice,
          'sale_price': newSalePrice ?? product.salePrice,
        });
      } catch (e) { ErrorReporter.report(e, where: 'Stock: batch record'); }
    }

    final success = await db.update(
      'products',
      updates,
      where: 'id = ?',
      whereArgs: [product.id],
    );
    if (success == 0) return;
    final effectiveMoveType = (reason != null && reason.trim().isNotEmpty)
        ? '$moveType: ${reason.trim()}'
        : moveType;
    await db.insert('stock_moves', {
      'business_id': businessId,
      'product_id': product.id,
      'change_qty': change,
      'qty_after': newQty.toDouble(),
      'move_type': effectiveMoveType,
      'ref_type': refType,
      'ref_id': refId,
      'date': todayIso(),
    });
    product.stock = newQty.round();
    if (product.id != null) {
      await _enqueueSync(
        businessId,
        entity: 'product',
        entityId: product.id!,
        op: 'upsert',
        payload: jsonEncode({...updates, '_stockDelta': change}),
      );
    }
    await _audit(businessId,
        action: 'stock_adjust',
        entity: 'product',
        entityId: product.id,
        before: {'name': product.name, 'stock': oldQty},
        after: {'stock': newQty, 'change': change, 'type': moveType, if (reason != null) 'reason': reason});
  }

  /// Removes an item from the item list. It is hidden, never erased: old
  /// bills and stock history still need it, and it can be restored from
  /// Recently deleted for 12 hours. Other phones and the web hide it too.
  Future<void> softDeleteProduct(int businessId, int id) async {
    _requirePermission(StaffPermission.itemsDelete);
    final db = await _database;
    final before = (await db.query('products', where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1)).firstOrNull;
    if (before == null) throw StateError('This item is no longer on this phone.');
    if (before['inactive'] == 1) return;
    await db.update('products', {'inactive': 1}, where: 'id = ?', whereArgs: [id]);
    await _putInRecycleBin(businessId,
        entity: 'product',
        title: (before['name'] ?? 'Item').toString(),
        subtitle: [before['sku'], before['barcode']]
            .where((v) => v != null && v.toString().trim().isNotEmpty)
            .join(' · '),
        snapshot: {'id': id, 'uid': before['uid']});
    await _audit(businessId, action: 'delete', entity: 'product', entityId: id);
    final rows = await db.query('products', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isNotEmpty) {
      await _enqueueSync(businessId,
          entity: 'product', entityId: id, op: 'upsert', payload: jsonEncode(rows.first));
    }
  }

  Future<void> updateProductPricesAndExpiry(
    int businessId,
    int productId, {
    int? salePrice,
    int? purchasePrice,
    String? expiryDate,
    String? batchNumber,
  }) async {
    _requirePermission(StaffPermission.itemsManage);
    final db = await _database;
    final updates = <String, Object?>{};
    if (salePrice != null && salePrice > 0) updates['sale_price'] = salePrice;
    if (purchasePrice != null && purchasePrice > 0) updates['purchase_price'] = purchasePrice;
    if (expiryDate != null && expiryDate.trim().isNotEmpty) {
      final exp = expiryDate.trim();
      updates['expiry_date'] = exp;
      try {
        await db.insert('batches', {
          'business_id': businessId,
          'product_id': productId,
          'batch_number': (batchNumber != null && batchNumber.trim().isNotEmpty)
              ? batchNumber.trim()
              : 'RESTOCK-${DateTime.now().millisecondsSinceEpoch % 1000000}',
          'expiry_date': exp,
          'purchase_price': purchasePrice ?? 0,
          'sale_price': salePrice ?? 0,
        });
      } catch (e) { ErrorReporter.report(e, where: 'Stock: batch record'); }
    }
    if (updates.isNotEmpty) {
      await db.update('products', updates,
          where: 'id = ? AND business_id = ?', whereArgs: [productId, businessId]);
      await _audit(businessId,
          action: 'update_price_expiry', entity: 'product', entityId: productId, after: updates);
      await _enqueueSync(businessId,
          entity: 'product', entityId: productId, op: 'upsert', payload: jsonEncode(updates));
    }
  }

  Future<int> finalizeSale({
    required int businessId,
    required String number,
    required int? customerId,
    required String customerName,
    String? billingAddress,
    String? customerPhone,
    String? customerGstin,
    required String date,
    String? dueDate,
    required String gstType,
    required QuoteResult quote,
    required List<InvoiceLine> lines,
    String? paymentMode,
    String? notes,
    required int amountPaid,
    String? shipToName,
    String? shipToAddress,
    String? shipToState,
    String? shipToPincode,
    String? placeOfSupply,
    String? poNumber,
    String? poDate,
    String? vehicleNumber,
    String? ewayBillNumber,
    String? lrRrNumber,
    bool reverseCharge = false,
    String? customFieldsJson,
    List<InvoiceCharge> charges = const [],
    /// Stable id of this save, made once when the form opened. Saving again
    /// with the same id (double tap, retry) returns the record already saved.
    String? requestUid,
  }) async {
    _requirePermission(StaffPermission.salesCreate);
    final db = await _database;
    await _assertQuota(db, businessId, 'invoice');
    String finalNumber = number;
    await AppDatabase.ensureSyncSchema(db);
    var replayed = false;
    final seriesCode = _isRemoteApply ? null : await invoiceSeriesCode(businessId);
    final invoiceId = await db.transaction<int>((txn) async {
      final already = await _existingIdByUid(txn, 'invoices', businessId, requestUid);
      if (already != null) {
        replayed = true;
        return already;
      }
      final total = quote.total.paise;
      final status = resolveInvoiceStatus(total: total, amountPaid: amountPaid);

      // Verify number availability; if taken, automatically resolve to next sequence candidate
      final exists = await txn.query(
        'invoices',
        columns: ['id'],
        where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
        whereArgs: [businessId, number.trim().toLowerCase()],
        limit: 1,
      );
      // A bill replayed from another phone keeps its number (clashes are resolved
      // before replaying); only bills created on this phone are renumbered.
      if (exists.isNotEmpty && !_isRemoteApply) {
        final bizRows = await txn.query('businesses',
            columns: ['invoice_prefix'], where: 'id = ?', whereArgs: [businessId], limit: 1);
        final pfx = bizRows.isNotEmpty ? (bizRows.first['invoice_prefix'] as String? ?? 'INV') : 'INV';
        // Not issued yet (it is being saved now): take the next number in this
        // phone's own series.
        final highest = await _resolveHighestInvoiceSequence(txn, businessId, pfx, seriesCode);
        int cand = highest + 1;
        while (true) {
          final testNum = InvoiceNumbering.format(seriesPrefix(pfx, seriesCode), cand);
          final clash = await txn.query(
            'invoices',
            columns: ['id'],
            where: 'business_id = ? AND LOWER(TRIM(number)) = ?',
            whereArgs: [businessId, testNum.trim().toLowerCase()],
            limit: 1,
          );
          if (clash.isEmpty) {
            finalNumber = testNum;
            break;
          }
          cand++;
        }
      }

      Map<String, dynamic> cfMap = {};
      try {
        if (customFieldsJson != null && customFieldsJson.isNotEmpty) {
          final decoded = jsonDecode(customFieldsJson);
          if (decoded is Map<String, dynamic>) cfMap = Map<String, dynamic>.from(decoded);
        }
      } catch (e) { ErrorReporter.note(e, where: 'Customer: custom fields'); }
      if (billingAddress != null && billingAddress.isNotEmpty) {
        cfMap['billing_address'] = billingAddress;
      }
      if (customerPhone != null && customerPhone.isNotEmpty) {
        cfMap['customer_phone'] = customerPhone;
      }
      if (customerGstin != null && customerGstin.isNotEmpty) {
        cfMap['customer_gstin'] = customerGstin;
      }

      final invoiceId = await txn.insert('invoices', {
        if (requestUid != null && requestUid.isNotEmpty) 'uid': requestUid,
        'business_id': businessId,
        'number': finalNumber,
        'customer_id': customerId,
        'customer_name': customerName,
        'billing_address': billingAddress,
        'customer_phone': customerPhone,
        'customer_gstin': customerGstin,
        'date': date,
        'due_date': dueDate,
        'gst_type': gstType,
        'subtotal': quote.subtotal.paise,
        'discount': quote.itemDiscount.paise + quote.invoiceDiscount.paise,
        'discount_type': quote.lines.any((l) => l.discount.paise > 0) ? 'item' : null,
        'taxable': quote.taxable.paise > 0 ? quote.taxable.paise : total,
        'cgst': quote.cgst.paise,
        'sgst': quote.sgst.paise,
        'igst': quote.igst.paise,
        'cess': quote.cess.paise,
        'round_off': quote.roundOff.paise,
        'total': total,
        'amount_paid': amountPaid,
        'payment_mode': paymentMode,
        'status': status,
        'notes': notes,
        'ship_to_name': shipToName,
        'ship_to_address': shipToAddress,
        'ship_to_state': shipToState,
        'ship_to_pincode': shipToPincode,
        'place_of_supply': placeOfSupply,
        'po_number': poNumber,
        'po_date': poDate,
        'vehicle_number': vehicleNumber,
        'eway_bill_number': ewayBillNumber,
        'lr_rr_number': lrRrNumber,
        'reverse_charge': reverseCharge ? 1 : 0,
        'custom_fields_json': jsonEncode(cfMap),
        'charges_json': jsonEncode(charges.map((c) => c.toMap()).toList()),
      });

      // Automatically advance invoice_sequence in businesses table
      final seq = InvoiceNumbering.extractSequence(finalNumber);
      if (seq != null) {
        final currentSeqRows = await txn.query('businesses',
            columns: ['invoice_sequence'], where: 'id = ?', whereArgs: [businessId]);
        final curSeq = currentSeqRows.isNotEmpty ? (currentSeqRows.first['invoice_sequence'] as int? ?? 0) : 0;
        if (seq > curSeq) {
          await txn.update('businesses', {'invoice_sequence': seq},
              where: 'id = ?', whereArgs: [businessId]);
        }
      }

      final itemRowIds = <int>[];
      for (final line in lines) {
        itemRowIds.add(await txn.insert('invoice_items', {
          'invoice_id': invoiceId,
          'product_id': line.productId,
          'name': line.name,
          'hsn': line.hsn,
          'gst_rate': line.gstRate,
          'quantity': line.quantity,
          'price': line.price,
          'discount': line.discount,
          'discount_percent': line.discountPercent,
          'taxable': line.taxable,
          'tax': line.tax,
          'unit': line.unit,
        }));
      }

      // Selling more than the stock on hand is allowed (owner's choice,
      // 2026-12-14): the shop may have goods not yet entered. Stock goes below
      // zero (e.g. -3) and the item shows as negative until a purchase or a
      // stock count brings it back. The app warns when this happens.

      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.productId == null) continue;

        // Serial Validation
        if (line.serialNumber != null) {
          final sRows = await txn.query('serial_numbers', where: 'serial_number = ? AND status = ?', whereArgs: [line.serialNumber, 'Available'], limit: 1);
          if (sRows.isEmpty) throw StateError('Serial Number ${line.serialNumber} not available');
          await txn.update('serial_numbers', {'status': 'Sold', 'sale_ref': finalNumber}, where: 'serial_number = ?', whereArgs: [line.serialNumber]);
        }

        // Batch Validation (Simple check for expiry)
        if (line.batchNumber != null) {
          final bRows = await txn.query('batches', where: 'batch_number = ? AND product_id = ?', whereArgs: [line.batchNumber, line.productId], limit: 1);
          if (bRows.isNotEmpty) {
            final expiry = bRows.first['expiry_date'] as String?;
            if (expiry != null && (DateTime.tryParse(expiry)?.isBefore(DateTime.now()) ?? false)) {
              throw StateError('Batch ${line.batchNumber} has expired');
            }
          }
        }

        final product = await txn.query('products',
            where: 'id = ?', whereArgs: [line.productId], limit: 1);
        if (product.isEmpty) continue;

        // Unit Conversion Logic
        double qtyToDeduct = line.quantity;
        // Check if there's a conversion for this product
        final convRows = await txn.query('unit_conversions', where: 'product_id = ? AND from_unit = ?', whereArgs: [line.productId, line.unit ?? ''], limit: 1);
        if (convRows.isNotEmpty) {
          final multiplier = (convRows.first['multiplier'] as num).toDouble();
          qtyToDeduct = line.quantity * multiplier;
        }

        final current = (product.first['stock'] as num?)?.toDouble() ?? 0;
        final next = current - qtyToDeduct;
        await txn.update('products', {'stock': next},
            where: 'id = ?', whereArgs: [line.productId]);
        await txn.insert('stock_moves', {
          'business_id': businessId,
          'product_id': line.productId,
          'change_qty': -qtyToDeduct,
          'qty_after': next,
          'move_type': 'sale',
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'date': date,
        });

        final costAvg = (product.first['cost_average'] as int? ?? 0);
        final purchasePrice = (product.first['purchase_price'] as int? ?? 0);
        final cost = costAvg > 0 ? costAvg : (purchasePrice > 0 ? purchasePrice : 0);
        final cogs = Money(cost).multiply(qtyToDeduct).paise;
        // Cost of this line at the time of sale, sent with the bill so the
        // web's profit uses the same figure as this phone.
        if (i < itemRowIds.length) {
          await txn.update('invoice_items', {'cost': cogs}, where: 'id = ?', whereArgs: [itemRowIds[i]]);
        }
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'cogs',
          'debit': cogs,
          'credit': 0,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'COGS ${line.name} x${_qty(line.quantity)}',
        });
      }

      final effectiveTaxable = quote.taxable.paise > 0 ? quote.taxable.paise : total;
      await txn.insert('ledger', {
        'business_id': businessId,
        'date': date,
        'account': 'income:sales',
        'debit': 0,
        'credit': effectiveTaxable,
        'ref_type': 'invoice',
        'ref_id': invoiceId,
        'note': 'Sales $finalNumber',
      });
      final taxAmount = quote.cgst.paise + quote.sgst.paise + quote.igst.paise;
      if (taxAmount > 0) {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'gst:output',
          'debit': 0,
          'credit': taxAmount,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'GST output $finalNumber',
        });
      }
      final tcsPaise = quote.tcsTotal.paise;
      if (tcsPaise > 0) {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'tax:tcs',
          'debit': 0,
          'credit': tcsPaise,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'TCS Tax Liability $finalNumber',
        });
      }
      final chargesPaise = quote.chargesSubtotal.paise;
      if (chargesPaise > 0) {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'income:charges',
          'debit': 0,
          'credit': chargesPaise,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'Additional Charges $finalNumber',
        });
      }
      await txn.insert('ledger', {
        'business_id': businessId,
        'date': date,
        'account': 'customer:${customerId ?? 0}',
        'debit': total,
        'credit': 0,
        'ref_type': 'invoice',
        'ref_id': invoiceId,
        'note': '$customerName — $finalNumber',
      });
      if (amountPaid > 0) {
        final paymentId = await txn.insert('payments', {
          'business_id': businessId,
          'party_type': 'customer',
          'party_id': customerId,
          'party_name': customerName,
          'invoice_id': invoiceId,
          'invoice_number': finalNumber,
          'amount': amountPaid,
          'mode': paymentMode ?? 'Cash',
          'date': date,
          'type': 'in',
          'reference': 'initial_sale',
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': paymentMode == 'Cash' ? 'cash' : 'bank',
          'debit': amountPaid,
          'credit': 0,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': 'Payment in $finalNumber',
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'customer:${customerId ?? 0}',
          'debit': 0,
          'credit': amountPaid,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': 'Receipt $finalNumber',
        });
      }
      final saleCosts = await _lineCosts(txn, invoiceId);
      final invoicePayload = {
        'id': invoiceId,
        'businessId': businessId.toString(),
        'number': finalNumber,
        'customerId': customerId?.toString(),
        'customerName': customerName,
        'date': date,
        'dueDate': dueDate,
        'gstType': gstType,
        'subtotal': quote.subtotal.paise,
        'discount': quote.itemDiscount.paise + quote.invoiceDiscount.paise,
        'taxable': quote.taxable.paise,
        'cgst': quote.cgst.paise,
        'sgst': quote.sgst.paise,
        'igst': quote.igst.paise,
        'roundOff': quote.roundOff.paise,
        'total': quote.total.paise,
        'amountPaid': amountPaid,
        'tcsTotal': quote.tcsTotal.paise,
        'chargesSubtotal': quote.chargesSubtotal.paise,
        'chargesTax': quote.chargesTax.paise,
        'paymentMode': paymentMode,
        'status': resolveInvoiceStatus(total: quote.total.paise, amountPaid: amountPaid),
        'notes': notes,
        'items': [
          for (var k = 0; k < lines.length; k++)
            {
              'productId': lines[k].productId?.toString(),
              'name': lines[k].name,
              'hsn': lines[k].hsn,
              'quantity': lines[k].quantity,
              'price': lines[k].price,
              'discount': lines[k].discount,
              'gstRate': lines[k].gstRate,
              'taxable': lines[k].taxable,
              'tax': lines[k].tax,
              'cost': k < saleCosts.length ? saleCosts[k] : null,
            }
        ],
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await _writeSyncRecord(txn, businessId, entity: 'invoice', entityId: invoiceId, op: 'create', payload: jsonEncode(invoicePayload));
      return invoiceId;
    });
    if (replayed) return invoiceId;
    await _audit(businessId,
        action: 'create', entity: 'invoice', entityId: invoiceId, after: {'number': finalNumber, 'total': quote.total.paise});
    SyncEngine.instance.triggerSync();
    return invoiceId;
  }

  Future<void> updateSale({
    required int businessId,
    required int invoiceId,
    required String number,
    required int? customerId,
    required String customerName,
    String? billingAddress,
    String? customerPhone,
    String? customerGstin,
    required String date,
    String? dueDate,
    required String gstType,
    required QuoteResult quote,
    required List<InvoiceLine> lines,
    String? paymentMode,
    String? notes,
    required int amountPaid,
    String? shipToName,
    String? shipToAddress,
    String? shipToState,
    String? shipToPincode,
    String? placeOfSupply,
    String? poNumber,
    String? poDate,
    String? vehicleNumber,
    String? ewayBillNumber,
    String? lrRrNumber,
    bool reverseCharge = false,
    String? customFieldsJson,
    List<InvoiceCharge> charges = const [],
  }) async {
    _requirePermission(StaffPermission.salesEdit);
    final db = await _database;
    Map<String, Object?>? beforeAudit;
    await db.transaction<void>((txn) async {
      // 1. Verify existence of invoice
      final existingRows = await txn.query('invoices',
          where: 'business_id = ? AND id = ?',
          whereArgs: [businessId, invoiceId],
          limit: 1);
      if (existingRows.isEmpty) {
        throw StateError('Invoice $invoiceId not found');
      }
      final oldInv = existingRows.first;
      final oldItems = await txn.query('invoice_items',
          where: 'invoice_id = ?', whereArgs: [invoiceId]);
      beforeAudit = {
        'id': invoiceId,
        'number': oldInv['number'],
        'customer_name': oldInv['customer_name'],
        'customer_id': oldInv['customer_id'],
        'total': oldInv['total'],
        'subtotal': oldInv['subtotal'],
        'taxable': oldInv['taxable'],
        'status': oldInv['status'],
        'items_count': oldItems.length,
      };

      // Check number availability if changed
      final oldNumber = existingRows.first['number'] as String;
      if (number.trim().toLowerCase() != oldNumber.trim().toLowerCase()) {
        final clashRows = await txn.query('invoices',
            columns: ['id'],
            where: 'business_id = ? AND LOWER(TRIM(number)) = ? AND id != ?',
            whereArgs: [businessId, number.trim().toLowerCase(), invoiceId],
            limit: 1);
        if (clashRows.isNotEmpty) {
          throw StateError('Invoice number $number is already taken');
        }
      }

      // 2. Revert previous inventory deductions from stock moves
      final oldMoves = await txn.query('stock_moves',
          where: 'ref_type = ? AND ref_id = ?', whereArgs: ['invoice', invoiceId]);
      for (final m in oldMoves) {
        final prodId = m['product_id'] as int?;
        final changeQty = (m['change_qty'] as num?)?.toDouble() ?? 0.0;
        if (prodId != null && changeQty < 0) {
          final qtyToRestore = -changeQty;
          final pRows = await txn.query('products',
              where: 'id = ?', whereArgs: [prodId], limit: 1);
          if (pRows.isNotEmpty) {
            final curStock = (pRows.first['stock'] as num?)?.toDouble() ?? 0.0;
            await txn.update('products', {'stock': curStock + qtyToRestore},
                where: 'id = ?', whereArgs: [prodId]);
          }
        }
      }

      // Revert old serials marked Sold under the old invoice number
      await txn.update('serial_numbers', {'status': 'Available', 'sale_ref': null},
          where: 'sale_ref = ?', whereArgs: [oldNumber]);

      // Delete old stock moves for this invoice
      await txn.delete('stock_moves',
          where: 'ref_type = ? AND ref_id = ?', whereArgs: ['invoice', invoiceId]);

      // 3. Revert old ledger entries for this invoice
      await txn.delete('ledger',
          where: 'ref_type = ? AND ref_id = ?', whereArgs: ['invoice', invoiceId]);

      // 4. Remove previous linked payment records and payment ledger entries
      final linkedPayments = await txn.query('payments',
          where: "invoice_id = ? AND type = ? AND (cancelled_at IS NULL OR cancelled_at = '')", whereArgs: [invoiceId, 'in']);
      for (final p in linkedPayments) {
        final pId = p['id'] as int;
        await txn.delete('ledger',
            where: 'ref_type = ? AND ref_id = ?', whereArgs: ['payment', pId]);
        await txn.delete('payments', where: 'id = ?', whereArgs: [pId]);
      }

      // 5. Delete old invoice items
      await txn.delete('invoice_items',
          where: 'invoice_id = ?', whereArgs: [invoiceId]);

      // 6. Insert updated invoice items
      final itemRowIds = <int>[];
      for (final line in lines) {
        itemRowIds.add(await txn.insert('invoice_items', {
          'invoice_id': invoiceId,
          'product_id': line.productId,
          'name': line.name,
          'hsn': line.hsn,
          'gst_rate': line.gstRate,
          'quantity': line.quantity,
          'price': line.price,
          'discount': line.discount,
          'discount_percent': line.discountPercent,
          'taxable': line.taxable,
          'tax': line.tax,
          'unit': line.unit,
        }));
      }

      // 7. Apply new stock deductions, serials, batches and COGS
      // Same rule as finalizeSale: never more than the stock on hand.
      // Selling below zero is allowed (see finalizeSale).

      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.productId == null) continue;

        // Serial validation
        if (line.serialNumber != null) {
          final sRows = await txn.query('serial_numbers',
              where: 'serial_number = ? AND status = ?',
              whereArgs: [line.serialNumber, 'Available'],
              limit: 1);
          if (sRows.isEmpty) {
            throw StateError('Serial Number ${line.serialNumber} not available');
          }
          await txn.update('serial_numbers', {'status': 'Sold', 'sale_ref': number},
              where: 'serial_number = ?', whereArgs: [line.serialNumber]);
        }

        // Batch validation
        if (line.batchNumber != null) {
          final bRows = await txn.query('batches',
              where: 'batch_number = ? AND product_id = ?',
              whereArgs: [line.batchNumber, line.productId],
              limit: 1);
          if (bRows.isNotEmpty) {
            final expiry = bRows.first['expiry_date'] as String?;
            if (expiry != null && (DateTime.tryParse(expiry)?.isBefore(DateTime.now()) ?? false)) {
              throw StateError('Batch ${line.batchNumber} has expired');
            }
          }
        }

        final product = await txn.query('products',
            where: 'id = ?', whereArgs: [line.productId], limit: 1);
        if (product.isEmpty) continue;

        double qtyToDeduct = line.quantity;
        final convRows = await txn.query('unit_conversions',
            where: 'product_id = ? AND from_unit = ?',
            whereArgs: [line.productId, line.unit ?? ''],
            limit: 1);
        if (convRows.isNotEmpty) {
          final multiplier = (convRows.first['multiplier'] as num).toDouble();
          qtyToDeduct = line.quantity * multiplier;
        }

        final current = (product.first['stock'] as num?)?.toDouble() ?? 0;
        final next = current - qtyToDeduct;
        await txn.update('products', {'stock': next},
            where: 'id = ?', whereArgs: [line.productId]);
        await txn.insert('stock_moves', {
          'business_id': businessId,
          'product_id': line.productId,
          'change_qty': -qtyToDeduct,
          'qty_after': next,
          'move_type': 'sale',
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'date': date,
        });

        final costAvg = (product.first['cost_average'] as int? ?? 0);
        final purchasePrice = (product.first['purchase_price'] as int? ?? 0);
        final cost = costAvg > 0 ? costAvg : (purchasePrice > 0 ? purchasePrice : 0);
        final cogs = Money(cost).multiply(qtyToDeduct).paise;
        // Cost of this line at the time of sale, sent with the bill so the
        // web's profit uses the same figure as this phone.
        if (i < itemRowIds.length) {
          await txn.update('invoice_items', {'cost': cogs}, where: 'id = ?', whereArgs: [itemRowIds[i]]);
        }
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'cogs',
          'debit': cogs,
          'credit': 0,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'COGS ${line.name} x${_qty(line.quantity)}',
        });
      }

      // 8. Insert updated ledger entries for invoice
      final total = quote.total.paise;
      final effectiveTaxable = quote.taxable.paise > 0 ? quote.taxable.paise : total;
      await txn.insert('ledger', {
        'business_id': businessId,
        'date': date,
        'account': 'income:sales',
        'debit': 0,
        'credit': effectiveTaxable,
        'ref_type': 'invoice',
        'ref_id': invoiceId,
        'note': 'Sales $number',
      });
      final taxAmount = quote.cgst.paise + quote.sgst.paise + quote.igst.paise;
      if (taxAmount > 0) {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'gst:output',
          'debit': 0,
          'credit': taxAmount,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'GST output $number',
        });
      }
      final tcsPaise = quote.tcsTotal.paise;
      if (tcsPaise > 0) {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'tax:tcs',
          'debit': 0,
          'credit': tcsPaise,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'TCS Tax Liability $number',
        });
      }
      final chargesPaise = quote.chargesSubtotal.paise;
      if (chargesPaise > 0) {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'income:charges',
          'debit': 0,
          'credit': chargesPaise,
          'ref_type': 'invoice',
          'ref_id': invoiceId,
          'note': 'Additional Charges $number',
        });
      }
      await txn.insert('ledger', {
        'business_id': businessId,
        'date': date,
        'account': 'customer:${customerId ?? 0}',
        'debit': total,
        'credit': 0,
        'ref_type': 'invoice',
        'ref_id': invoiceId,
        'note': '$customerName — $number',
      });

      // 9. Payment ledger and payments record
      if (amountPaid > 0) {
        final paymentId = await txn.insert('payments', {
          'business_id': businessId,
          'party_type': 'customer',
          'party_id': customerId,
          'party_name': customerName,
          'invoice_id': invoiceId,
          'invoice_number': number,
          'amount': amountPaid,
          'mode': paymentMode ?? 'Cash',
          'date': date,
          'type': 'in',
          'reference': 'initial_sale',
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': paymentMode == 'Cash' ? 'cash' : 'bank',
          'debit': amountPaid,
          'credit': 0,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': 'Payment in $number',
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'customer:${customerId ?? 0}',
          'debit': 0,
          'credit': amountPaid,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': 'Receipt $number',
        });
      }

      // 10. Update invoices table record
      final status = resolveInvoiceStatus(total: total, amountPaid: amountPaid);
      Map<String, dynamic> updateCfMap = {};
      try {
        if (customFieldsJson != null && customFieldsJson.isNotEmpty) {
          final decoded = jsonDecode(customFieldsJson);
          if (decoded is Map<String, dynamic>) updateCfMap = Map<String, dynamic>.from(decoded);
        }
      } catch (e) { ErrorReporter.note(e, where: 'Customer: custom fields'); }
      if (billingAddress != null && billingAddress.isNotEmpty) {
        updateCfMap['billing_address'] = billingAddress;
      }
      if (customerPhone != null && customerPhone.isNotEmpty) {
        updateCfMap['customer_phone'] = customerPhone;
      }
      if (customerGstin != null && customerGstin.isNotEmpty) {
        updateCfMap['customer_gstin'] = customerGstin;
      }

      await txn.update('invoices', {
        'number': number,
        'customer_id': customerId,
        'customer_name': customerName,
        'billing_address': billingAddress,
        'customer_phone': customerPhone,
        'customer_gstin': customerGstin,
        'date': date,
        'due_date': dueDate,
        'gst_type': gstType,
        'subtotal': quote.subtotal.paise,
        'discount': quote.itemDiscount.paise + quote.invoiceDiscount.paise,
        'discount_type': quote.lines.any((l) => l.discount.paise > 0) ? 'item' : null,
        'taxable': quote.taxable.paise > 0 ? quote.taxable.paise : total,
        'cgst': quote.cgst.paise,
        'sgst': quote.sgst.paise,
        'igst': quote.igst.paise,
        'cess': quote.cess.paise,
        'round_off': quote.roundOff.paise,
        'total': total,
        'amount_paid': amountPaid,
        'payment_mode': paymentMode,
        'status': status,
        'notes': notes,
        'ship_to_name': shipToName,
        'ship_to_address': shipToAddress,
        'ship_to_state': shipToState,
        'ship_to_pincode': shipToPincode,
        'place_of_supply': placeOfSupply,
        'po_number': poNumber,
        'po_date': poDate,
        'vehicle_number': vehicleNumber,
        'eway_bill_number': ewayBillNumber,
        'lr_rr_number': lrRrNumber,
        'reverse_charge': reverseCharge ? 1 : 0,
        'custom_fields_json': jsonEncode(updateCfMap),
        'charges_json': jsonEncode(charges.map((c) => c.toMap()).toList()),
      }, where: 'id = ?', whereArgs: [invoiceId]);
    });

    await _audit(
      businessId,
      action: 'update',
      entity: 'invoice',
      entityId: invoiceId,
      before: beforeAudit,
      after: {
        'id': invoiceId,
        'number': number,
        'customer_name': customerName,
        'customer_id': customerId,
        'total': quote.total.paise,
        'subtotal': quote.subtotal.paise,
        'taxable': quote.taxable.paise,
        'status': resolveInvoiceStatus(total: quote.total.paise, amountPaid: amountPaid),
        'items_count': lines.length,
      },
    );
    final saleCosts = await _lineCosts(db, invoiceId);
    final invoicePayload = {
      'id': invoiceId,
      'businessId': businessId.toString(),
      'number': number,
      'customerId': customerId?.toString(),
      'customerName': customerName,
      'date': date,
      'dueDate': dueDate,
      'gstType': gstType,
      'subtotal': quote.subtotal.paise,
      'discount': quote.itemDiscount.paise + quote.invoiceDiscount.paise,
      'taxable': quote.taxable.paise,
      'cgst': quote.cgst.paise,
      'sgst': quote.sgst.paise,
      'igst': quote.igst.paise,
      'roundOff': quote.roundOff.paise,
      'total': quote.total.paise,
      'amountPaid': amountPaid,
      'tcsTotal': quote.tcsTotal.paise,
      'chargesSubtotal': quote.chargesSubtotal.paise,
      'chargesTax': quote.chargesTax.paise,
      'paymentMode': paymentMode,
      'status': resolveInvoiceStatus(total: quote.total.paise, amountPaid: amountPaid),
      'notes': notes,
      'items': [
        for (var k = 0; k < lines.length; k++)
          {
            'productId': lines[k].productId?.toString(),
            'name': lines[k].name,
            'hsn': lines[k].hsn,
            'quantity': lines[k].quantity,
            'price': lines[k].price,
            'discount': lines[k].discount,
            'gstRate': lines[k].gstRate,
            'taxable': lines[k].taxable,
            'tax': lines[k].tax,
            'cost': k < saleCosts.length ? saleCosts[k] : null,
          }
      ],
      'updatedAt': DateTime.now().toIso8601String(),
    };
    await _enqueueSync(businessId,
        entity: 'invoice', entityId: invoiceId, op: 'update', payload: jsonEncode(invoicePayload));
  }

  /// Updates E-Invoice IRN or E-Way Bill compliance details for an existing invoice.
  Future<void> updateInvoiceCompliance(
    int businessId,
    int invoiceId, {
    String? irn,
    String? ewayBillNumber,
    String? vehicleNumber,
    String? customFieldsJson,
  }) async {
    final db = await _database;
    final values = <String, Object?>{};
    if (irn != null) values['irn'] = irn;
    if (ewayBillNumber != null) values['eway_bill_number'] = ewayBillNumber;
    if (vehicleNumber != null) values['vehicle_number'] = vehicleNumber;
    if (customFieldsJson != null) values['custom_fields_json'] = customFieldsJson;

    if (values.isNotEmpty) {
      await db.update(
        'invoices',
        values,
        where: 'business_id = ? AND id = ?',
        whereArgs: [businessId, invoiceId],
      );

      final inv = await invoice(businessId, invoiceId);
      if (inv != null) {
        await _enqueueSync(
          businessId,
          entity: 'invoice',
          entityId: invoiceId,
          op: 'update',
          payload: jsonEncode(inv.toMap()),
        );
      }
    }
  }

  /// MCA Audit Trail & Statutory Compliance: Cancels an invoice.
  /// Reverts stock moves, restores inventory quantities, restores sold serial numbers,
  /// voids ledger entries and initial payments, updates invoice status to 'Cancelled',
  /// and writes an immutable entry into `audit_log` with before and after state.
  /// What happens to money the customer already paid on a bill being cancelled.
  /// [paidMoney]:
  /// * `advance` (default): the payment stays in cash / bank and becomes the
  ///   customer's advance (credit), usable against their next bills;
  /// * `refund`: the money is given back (a refund is recorded, paid out of
  ///   [refundMode] cash or bank), so the customer owes / holds nothing;
  /// * `legacyRemove`: the payment is removed, as app versions up to 1.0.20
  ///   did. Only used to apply a cancellation sent by such an older phone, so
  ///   every phone ends with the same figures.
  Future<void> cancelInvoice(
    int businessId,
    int invoiceId, {
    String? reason,
    String paidMoney = 'advance',
    String? refundMode,
  }) async {
    _requirePermission(StaffPermission.salesDelete);
    final db = await _database;
    String invoiceNumber = '';
    Map<String, Object?>? beforeAudit;
    var paidOnBill = 0;
    final binSnapshot = await _invoiceSnapshot(db, businessId, invoiceId);

    await db.transaction<void>((txn) async {
      // 1. Verify existence of invoice
      final invRows = await txn.query('invoices',
          where: 'business_id = ? AND id = ?',
          whereArgs: [businessId, invoiceId],
          limit: 1);
      if (invRows.isEmpty) {
        throw StateError('Invoice $invoiceId not found');
      }
      final inv = invRows.first;
      if ((inv['status'] as String?)?.toLowerCase() == 'cancelled') {
        throw StateError('Invoice $invoiceId is already cancelled');
      }
      invoiceNumber = inv['number'] as String? ?? 'INV-$invoiceId';

      // Capture before state for MCA audit trail
      final items = await txn.query('invoice_items',
          where: 'invoice_id = ?', whereArgs: [invoiceId]);
      beforeAudit = {
        'id': invoiceId,
        'number': invoiceNumber,
        'customer_name': inv['customer_name'],
        'customer_id': inv['customer_id'],
        'total': inv['total'],
        'taxable': inv['taxable'],
        'status': inv['status'],
        'date': inv['date'],
        'items_count': items.length,
      };

      // 2. Revert inventory deductions from stock moves
      final oldMoves = await txn.query('stock_moves',
          where: 'ref_type = ? AND ref_id = ?', whereArgs: ['invoice', invoiceId]);
      for (final m in oldMoves) {
        final prodId = m['product_id'] as int?;
        final changeQty = (m['change_qty'] as num?)?.toDouble() ?? 0.0;
        if (prodId != null && changeQty < 0) {
          final qtyToRestore = -changeQty;
          final pRows = await txn.query('products',
              where: 'id = ?', whereArgs: [prodId], limit: 1);
          if (pRows.isNotEmpty) {
            final curStock = (pRows.first['stock'] as num?)?.toDouble() ?? 0.0;
            final newStock = curStock + qtyToRestore;
            await txn.update('products', {'stock': newStock},
                where: 'id = ?', whereArgs: [prodId]);
            await txn.insert('stock_moves', {
              'business_id': businessId,
              'product_id': prodId,
              'change_qty': qtyToRestore,
              'qty_after': newStock,
              'move_type': 'cancel',
              'ref_type': 'invoice_cancel',
              'ref_id': invoiceId,
              'date': isoDate(DateTime.now()),
            });
          }
        }
      }

      // 3. Revert serial numbers marked sold
      await txn.update('serial_numbers', {'status': 'Available', 'sale_ref': null},
          where: 'sale_ref = ?', whereArgs: [invoiceNumber]);

      // 4. Void/delete ledger entries for this invoice
      await txn.delete('ledger',
          where: 'business_id = ? AND ref_type = ? AND ref_id = ?',
          whereArgs: [businessId, 'invoice', invoiceId]);

      // 5. Money already paid on this bill. It is never lost: the payments
      // stay in cash / bank and the customer's ledger, so with the bill's
      // charge removed above it becomes the customer's advance. A refund then
      // pays it back out.
      paidOnBill = (inv['amount_paid'] as num?)?.toInt() ?? 0;
      final linkedPayments = await txn.query('payments',
          where: "invoice_id = ? AND type = ? AND (cancelled_at IS NULL OR cancelled_at = '')", whereArgs: [invoiceId, 'in']);
      if (paidMoney == 'legacyRemove') {
        for (final p in linkedPayments) {
          final pId = p['id'] as int;
          await txn.delete('ledger',
              where: 'business_id = ? AND ref_type = ? AND ref_id = ?',
              whereArgs: [businessId, 'payment', pId]);
          await txn.delete('payments', where: 'id = ?', whereArgs: [pId]);
        }
      } else {
        for (final p in linkedPayments) {
          final pId = p['id'] as int;
          await txn.update('payments', {
            'notes': 'Bill $invoiceNumber cancelled — kept as advance',
          }, where: 'id = ?', whereArgs: [pId]);
          await txn.rawUpdate(
              "UPDATE ledger SET note = ? WHERE business_id = ? AND ref_type = 'payment' AND ref_id = ? AND account LIKE 'customer:%'",
              ['Advance (bill $invoiceNumber cancelled)', businessId, pId]);
        }
        if (paidMoney == 'refund' && paidOnBill > 0) {
          final customerId = inv['customer_id'] as int?;
          final mode = refundMode ?? (linkedPayments.isNotEmpty ? linkedPayments.first['mode'] as String? : null) ?? 'Cash';
          final today = todayIso();
          final refundId = await txn.insert('payments', {
            'business_id': businessId,
            'party_type': 'customer',
            'party_id': customerId,
            'party_name': inv['customer_name'],
            'invoice_number': invoiceNumber,
            'amount': paidOnBill,
            'mode': mode,
            'date': today,
            'type': 'out',
            'reference': 'cancel_refund',
            'notes': 'Refund — bill $invoiceNumber cancelled',
          });
          await txn.insert('ledger', {
            'business_id': businessId,
            'date': today,
            'account': mode == 'Cash' ? 'cash' : 'bank',
            'debit': 0,
            'credit': paidOnBill,
            'ref_type': 'payment',
            'ref_id': refundId,
            'note': 'Refund $invoiceNumber (cancelled)',
          });
          await txn.insert('ledger', {
            'business_id': businessId,
            'date': today,
            'account': 'customer:${customerId ?? 0}',
            'debit': paidOnBill,
            'credit': 0,
            'ref_type': 'payment',
            'ref_id': refundId,
            'note': 'Refund $invoiceNumber (cancelled)',
          });
        }
      }

      // 6. Update invoice status to 'Cancelled'
      final originalNotes = inv['notes'] as String? ?? '';
      final cancelNote = reason != null && reason.trim().isNotEmpty
          ? '[CANCELLED: ${reason.trim()}]'
          : '[CANCELLED]';
      final updatedNotes = originalNotes.isEmpty ? cancelNote : '$originalNotes\n$cancelNote';

      await txn.update('invoices', {
        'status': 'Cancelled',
        'notes': updatedNotes,
        'amount_paid': 0,
      }, where: 'id = ?', whereArgs: [invoiceId]);
    });

    if (binSnapshot.isNotEmpty) {
      await _putInRecycleBin(businessId,
          entity: 'invoice',
          title: 'Invoice $invoiceNumber',
          subtitle: (binSnapshot['customer_name'] ?? '').toString(),
          amount: _safeInt(binSnapshot['total']) ?? 0,
          snapshot: binSnapshot);
    }

    // 7. Write immutable MCA Audit Trail entry
    await _audit(
      businessId,
      action: 'cancel',
      entity: 'invoice',
      entityId: invoiceId,
      before: beforeAudit,
      after: {
        'id': invoiceId,
        'number': invoiceNumber,
        'status': 'Cancelled',
        'reason': reason ?? 'Voided by user',
        'cancelled_at': timestampNow(),
      },
    );

    // 8. Enqueue sync
    await _enqueueSync(
      businessId,
      entity: 'invoice',
      entityId: invoiceId,
      op: 'update',
      payload: jsonEncode({
        'id': invoiceId,
        'businessId': businessId.toString(),
        'number': invoiceNumber,
        'status': 'Cancelled',
        'notes': reason ?? '',
        // Other phones (1.0.21+) do the same with the paid money. Older
        // versions ignore these and remove the payment as they always did.
        'paidMoneyOnCancel': paidMoney == 'legacyRemove' ? 'legacyRemove' : paidMoney,
        if (paidMoney == 'refund') 'refundMode': refundMode ?? 'Cash',
        'paidOnCancel': paidOnBill,
        'updatedAt': DateTime.now().toIso8601String(),
      }),
    );
  }

  Future<int> createPurchase({
    required int businessId,
    required int? supplierId,
    required String supplierName,
    required String date,
    required List<(int?, String, double, int, double)> items,
    required int amountPaid,
    String? paymentMode,
    String? notes,
    String? purchaseNumber,
    bool isConvertedFromPO = false,
    /// For a bill converted from an order: true when that order already added
    /// the stock (orders saved by older app versions), so it is not added twice.
    /// New orders add no stock, so their bill adds it.
    bool poStockAlreadyAdded = true,
    /// Stable id of this save, made once when the form opened. Saving again
    /// with the same id (double tap, retry) returns the record already saved.
    String? requestUid,
  }) async {
    _requirePermission(StaffPermission.purchases);
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    await _assertQuota(db, businessId, 'purchase');
    var resolvedTotal = 0;
    String resolvedNumber = '';
    var replayed = false;
    final purchaseId = await db.transaction<int>((txn) async {
      final already = await _existingIdByUid(txn, 'expenses', businessId, requestUid);
      if (already != null) {
        replayed = true;
        return already;
      }
      final bizRows = await txn.query('businesses',
          columns: ['purchase_prefix', 'purchase_sequence'], where: 'id = ?', whereArgs: [businessId]);
      final pfx = bizRows.isNotEmpty ? (bizRows.first['purchase_prefix'] as String? ?? 'PUR') : 'PUR';
      final highest = await _resolveHighestPurchaseSequence(txn, businessId, pfx);
      final nextSeq = highest + 1;
      final number = (purchaseNumber != null && purchaseNumber.trim().isNotEmpty)
          ? purchaseNumber.trim()
          : InvoiceNumbering.format(pfx, nextSeq);
      resolvedNumber = number;

      final seq = InvoiceNumbering.extractSequence(number);
      if (seq != null) {
        final curSeq = bizRows.isNotEmpty ? (bizRows.first['purchase_sequence'] as int? ?? 0) : 0;
        if (seq > curSeq) {
          await txn.update('businesses', {'purchase_sequence': seq},
              where: 'id = ?', whereArgs: [businessId]);
        }
      }

      final purchaseId = await txn.insert('expenses', {
        if (requestUid != null && requestUid.isNotEmpty) 'uid': requestUid,
        'business_id': businessId,
        'category': 'Purchase',
        'amount': 0,
        'mode': paymentMode ?? 'Credit',
        'date': date,
        'description': notes == null || notes.isEmpty
            ? 'Purchase $number from $supplierName'
            : 'Purchase $number from $supplierName — $notes',
        'vendor': supplierName,
      });
      var total = 0;
      for (final item in items) {
        final (productId, name, qty, price, gstRate) = item;
        final lineAmount = (price * qty).round();
        final taxAmount = (price * qty * gstRate / 100).round();
        total += lineAmount + taxAmount;
        final product = productId == null
            ? null
            : (await txn.query('products',
                where: 'id = ?', whereArgs: [productId], limit: 1)).firstOrNull;
        if (product != null) {
          if (!isConvertedFromPO || !poStockAlreadyAdded) {
            final stock = (product['stock'] as num?)?.toDouble() ?? 0;
            final costAvg = (product['cost_average'] as int? ?? 0);
            final oldStock = stock > 0 ? stock : 0.0;
            final purchasePrice = (product['purchase_price'] as num?)?.toInt() ?? price;
            final effectiveCostAvg = costAvg > 0 ? costAvg : purchasePrice;
            final totalQty = oldStock + qty;
            final newAvg = totalQty > 0
                ? ((effectiveCostAvg * oldStock + price * qty) / totalQty).round()
                : price;
            final newStock = stock + qty;
            await txn.update('products', {
              'stock': newStock,
              'purchase_price': price,
              'cost_average': newAvg,
            }, where: 'id = ?', whereArgs: [productId]);
            await txn.insert('stock_moves', {
              'business_id': businessId,
              'product_id': productId,
              'change_qty': qty,
              'qty_after': stock + qty,
              'move_type': 'purchase',
              'ref_type': 'purchase',
              'ref_id': purchaseId,
              'date': date,
            });
          } else {
            await txn.update('products', {
              'purchase_price': price,
            }, where: 'id = ?', whereArgs: [productId]);
          }
        }
        await txn.insert('purchase_items', {
          'purchase_id': purchaseId,
          'product_id': productId,
          'name': name,
          'quantity': qty,
          'price': price,
          'tax': gstRate,
          'taxable': lineAmount,
          'discount': 0,
          'unit': (product != null ? product['unit'] as String? : null) ?? 'pc',
          'hsn': product != null ? product['hsn'] as String? : null,
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'purchases',
          'debit': lineAmount + taxAmount,
          'credit': 0,
          'ref_type': 'purchase',
          'ref_id': purchaseId,
          'note': '$name x${_qty(qty)} from $supplierName',
        });
      }
      resolvedTotal = total;
      await txn.update('expenses', {'amount': total}, where: 'id = ?', whereArgs: [purchaseId]);
      await txn.insert('ledger', {
        'business_id': businessId,
        'date': date,
        'account': 'supplier:${supplierId ?? 0}',
        'debit': 0,
        'credit': total,
        'ref_type': 'purchase',
        'ref_id': purchaseId,
        'note': '$supplierName — $number',
      });
      if (amountPaid > 0) {
        final paymentId = await txn.insert('payments', {
          'business_id': businessId,
          'party_type': 'supplier',
          'party_id': supplierId,
          'party_name': supplierName,
          'invoice_number': number,
          'amount': amountPaid,
          'mode': paymentMode ?? 'Cash',
          'date': date,
          'type': 'out',
          'reference': 'initial_purchase',
          'notes': 'Payment for $number',
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': paymentMode == 'Cash' ? 'cash' : 'bank',
          'debit': 0,
          'credit': amountPaid,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': 'Payment out $number',
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'supplier:${supplierId ?? 0}',
          'debit': amountPaid,
          'credit': 0,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': 'Paid $supplierName',
        });
      }
      final purchasePayload = {
        'id': purchaseId,
        'businessId': businessId.toString(),
        'number': resolvedNumber,
        'vendor': supplierName,
        'supplierId': supplierId?.toString(),
        'supplierName': supplierName,
        'amount': resolvedTotal,
        'amountPaid': amountPaid,
        'mode': paymentMode ?? 'Credit',
        'date': date,
        'description': notes == null || notes.isEmpty
            ? 'Purchase $resolvedNumber from $supplierName'
            : 'Purchase $resolvedNumber from $supplierName — $notes',
        'notes': notes,
        'items': items.map((it) => {
          'productId': it.$1,
          'name': it.$2,
          'quantity': it.$3,
          'price': it.$4,
          'tax': it.$5,
          'gstRate': it.$5,
          'unit': 'pc',
        }).toList(),
        // Older app versions read only isConvertedFromPO (true = do not add
        // stock, the order already did on their side). poStockAlreadyAdded
        // tells new versions whether this bill brings the stock in.
        'isConvertedFromPO': isConvertedFromPO,
        if (isConvertedFromPO) 'poStockAlreadyAdded': poStockAlreadyAdded,
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await _writeSyncRecord(txn, businessId, entity: 'purchase', entityId: purchaseId, op: 'create', payload: jsonEncode(purchasePayload));
      return purchaseId;
    });
    if (replayed) return purchaseId;
    await _audit(businessId, action: 'create', entity: 'purchase', entityId: purchaseId);
    SyncEngine.instance.triggerSync();
    return purchaseId;
  }

  Future<PurchaseBill?> purchase(int businessId, int purchaseId) async {
    final db = await _database;
    await AppDatabase.ensureVoidColumns(db);
    final expRows = await db.query(
      'expenses',
      where: 'id = ? AND business_id = ? AND category = ?',
      whereArgs: [purchaseId, businessId, 'Purchase'],
      limit: 1,
    );
    if (expRows.isEmpty) return null;
    final r = expRows.first;
    final total = (r['amount'] as num?)?.toInt() ?? 0;
    final vendor = r['vendor'] as String?;
    final date = r['date'] as String? ?? todayIso();
    final mode = r['mode'] as String? ?? 'Cash';
    final desc = r['description'] as String? ?? '';

    String number = 'PUR-$purchaseId';
    String? notes;
    if (desc.startsWith('Purchase ')) {
      final rem = desc.substring('Purchase '.length);
      final fromIdx = rem.indexOf(' from ');
      if (fromIdx != -1) {
        number = rem.substring(0, fromIdx).trim();
        final rest = rem.substring(fromIdx + ' from '.length);
        final dashIdx = rest.indexOf(' — ');
        if (dashIdx != -1) {
          notes = rest.substring(dashIdx + ' — '.length).trim();
        }
      }
    }

    Supplier? supp;
    if (vendor != null && vendor.isNotEmpty) {
      final suppRows = await db.query(
        'suppliers',
        where: 'business_id = ? AND name = ?',
        whereArgs: [businessId, vendor],
        limit: 1,
      );
      if (suppRows.isNotEmpty) {
        supp = Supplier.fromMap(suppRows.first);
      }
    }

    final payRows = await db.query(
      'payments',
      where: "business_id = ? AND party_type = 'supplier' AND invoice_number = ?",
      whereArgs: [businessId, number],
    );
    var paid = 0;
    for (final p in payRows) {
      paid += (p['amount'] as num?)?.toInt() ?? 0;
    }
    if (mode == 'Cash' && paid == 0 && total > 0) {
      paid = total;
    }

    List<InvoiceLine> lines = [];
    final itemRows = await db.query(
      'purchase_items',
      where: 'purchase_id = ?',
      whereArgs: [purchaseId],
    );
    if (itemRows.isNotEmpty) {
      for (final m in itemRows) {
        final pid = m['product_id'] as int?;
        final price = (m['price'] as num?)?.toInt() ?? 0;
        final qty = (m['quantity'] as num?)?.toDouble() ?? 1.0;
        final rawTax = (m['tax'] as num?)?.toDouble() ?? 0;
        var gst = (m['gst_rate'] as num?)?.toDouble() ?? (rawTax <= 100 ? rawTax : 0.0);
        final disc = (m['discount'] as num?)?.toInt() ?? 0;
        int taxable = (m['taxable'] as num?)?.toInt() ?? 0;
        if (taxable == 0 && price > 0) {
          taxable = (price * qty).round() - disc;
        }
        String? hsn = m['hsn'] as String?;
        String? unit = m['unit'] as String?;
        if (pid != null && (hsn == null || hsn.isEmpty || unit == null || unit.isEmpty || gst == 0)) {
          final pRows = await db.query('products', columns: ['hsn', 'unit', 'gst_rate'], where: 'id = ?', whereArgs: [pid], limit: 1);
          if (pRows.isNotEmpty) {
            hsn ??= pRows.first['hsn'] as String?;
            unit ??= pRows.first['unit'] as String?;
            if (gst == 0 && (pRows.first['gst_rate'] as num?) != null) {
              gst = (pRows.first['gst_rate'] as num).toDouble();
            }
          }
        }
        final taxPaise = gst > 0
            ? (taxable * (gst / 100)).round()
            : (rawTax > 100 ? rawTax.round() : 0);
        lines.add(InvoiceLine(
          productId: pid,
          name: m['name'] as String? ?? 'Item',
          hsn: hsn,
          quantity: qty,
          price: price,
          discount: disc,
          taxable: taxable,
          tax: taxPaise,
          unit: unit,
          gstRate: gst,
        ));
      }
    } else {
      final moves = await db.query(
        'stock_moves',
        where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?",
        whereArgs: [businessId, purchaseId],
      );
      for (final m in moves) {
        final pid = m['product_id'] as int?;
        final qty = (m['change_qty'] as num?)?.toDouble() ?? 1.0;
        String name = 'Item';
        int price = 0;
        double gstRate = 0;
        String? unit;
        String? hsn;
        if (pid != null) {
          final pRows = await db.query('products', where: 'id = ?', whereArgs: [pid], limit: 1);
          if (pRows.isNotEmpty) {
            final p = pRows.first;
            name = p['name'] as String? ?? 'Item';
            price = (p['purchase_price'] as num?)?.toInt() ?? (p['cost_average'] as num?)?.toInt() ?? 0;
            gstRate = (p['gst_rate'] as num?)?.toDouble() ?? 0;
            unit = p['unit'] as String?;
            hsn = p['hsn'] as String?;
          }
        }
        final taxable = (price * qty).round();
        final taxPaise = gstRate > 0 ? (taxable * (gstRate / 100)).round() : 0;
        lines.add(InvoiceLine(
          productId: pid,
          name: name,
          hsn: hsn,
          quantity: qty,
          price: price,
          taxable: taxable,
          tax: taxPaise,
          unit: unit,
          gstRate: gstRate,
        ));
      }
    }

    return PurchaseBill(
      id: purchaseId,
      businessId: businessId,
      number: number,
      supplierId: supp?.id,
      supplierName: vendor,
      supplierGstin: supp?.gstin,
      supplierPhone: supp?.phone,
      supplierAddress: supp?.address,
      date: date,
      total: total,
      amountPaid: paid,
      outstanding: (total - paid).clamp(0, total),
      paymentMode: mode,
      notes: notes,
      lines: lines,
      cancelledAt: r['cancelled_at'] as String?,
      cancelReason: r['cancel_reason'] as String?,
    );
  }

  Future<void> updatePurchase({
    required int purchaseId,
    required int businessId,
    required int? supplierId,
    required String supplierName,
    required String date,
    required List<(int?, String, double, int, double)> items,
    required int amountPaid,
    String? paymentMode,
    String? notes,
    required String purchaseNumber,
  }) async {
    _requirePermission(StaffPermission.purchases);
    final db = await _database;
    var resolvedTotal = 0;
    await db.transaction((txn) async {
      final prevMoves = await txn.query(
        'stock_moves',
        where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?",
        whereArgs: [businessId, purchaseId],
      );
      for (final m in prevMoves) {
        final pid = m['product_id'] as int?;
        final qty = (m['change_qty'] as num?)?.toDouble() ?? 0.0;
        if (pid != null && qty > 0) {
          final pRows = await txn.query('products', where: 'id = ?', whereArgs: [pid], limit: 1);
          if (pRows.isNotEmpty) {
            final curStock = (pRows.first['stock'] as num?)?.toDouble() ?? 0;
            await txn.update('products', {'stock': curStock - qty}, where: 'id = ?', whereArgs: [pid]);
          }
        }
      }
      // A bill that had products but brought in no stock was converted from
      // an order that had already added it (older app versions). Editing it
      // must not add that stock a second time.
      final oldProductLines = await txn.query('purchase_items',
          columns: ['id'], where: 'purchase_id = ? AND product_id IS NOT NULL', whereArgs: [purchaseId], limit: 1);
      final billAddsStock = prevMoves.isNotEmpty || oldProductLines.isEmpty;
      await txn.delete('stock_moves', where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?", whereArgs: [businessId, purchaseId]);
      await txn.delete('ledger', where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?", whereArgs: [businessId, purchaseId]);
      await txn.delete('purchase_items', where: 'purchase_id = ?', whereArgs: [purchaseId]);

      var total = 0;
      for (final item in items) {
        final (productId, name, qty, price, gstRate) = item;
        final lineAmount = (price * qty).round();
        final taxAmount = (price * qty * gstRate / 100).round();
        total += lineAmount + taxAmount;
        Map<String, Object?>? prodMap;
        if (productId != null) {
          final pRows = await txn.query('products', where: 'id = ?', whereArgs: [productId], limit: 1);
          if (pRows.isNotEmpty && !billAddsStock) {
            prodMap = pRows.first;
            await txn.update('products', {'purchase_price': price}, where: 'id = ?', whereArgs: [productId]);
          } else if (pRows.isNotEmpty) {
            prodMap = pRows.first;
            final stock = (prodMap['stock'] as num?)?.toDouble() ?? 0;
            final costAvg = (prodMap['cost_average'] as int? ?? 0);
            final oldStock = stock > 0 ? stock : 0.0;
            final purchasePrice = (prodMap['purchase_price'] as num?)?.toInt() ?? price;
            final effectiveCostAvg = costAvg > 0 ? costAvg : purchasePrice;
            final totalQty = oldStock + qty;
            final newAvg = totalQty > 0
                ? ((effectiveCostAvg * oldStock + price * qty) / totalQty).round()
                : price;
            final newStock = stock + qty;
            await txn.update('products', {
              'stock': newStock,
              'purchase_price': price,
              'cost_average': newAvg,
            }, where: 'id = ?', whereArgs: [productId]);
            await txn.insert('stock_moves', {
              'business_id': businessId,
              'product_id': productId,
              'change_qty': qty,
              'qty_after': newStock,
              'move_type': 'purchase',
              'ref_type': 'purchase',
              'ref_id': purchaseId,
              'date': date,
            });
          }
        }
        await txn.insert('purchase_items', {
          'purchase_id': purchaseId,
          'product_id': productId,
          'name': name,
          'quantity': qty,
          'price': price,
          'tax': gstRate,
          'taxable': lineAmount,
          'discount': 0,
          'unit': (prodMap != null ? prodMap['unit'] as String? : null) ?? 'pc',
          'hsn': prodMap != null ? prodMap['hsn'] as String? : null,
        });
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': 'purchases',
          'debit': lineAmount + taxAmount,
          'credit': 0,
          'ref_type': 'purchase',
          'ref_id': purchaseId,
          'note': '$name x${_qty(qty)} from $supplierName',
        });
      }
      resolvedTotal = total;

      await txn.update('expenses', {
        'amount': total,
        'mode': paymentMode ?? 'Credit',
        'date': date,
        'description': notes == null || notes.isEmpty
            ? 'Purchase $purchaseNumber from $supplierName'
            : 'Purchase $purchaseNumber from $supplierName — $notes',
        'vendor': supplierName,
      }, where: 'id = ? AND business_id = ?', whereArgs: [purchaseId, businessId]);

      await txn.insert('ledger', {
        'business_id': businessId,
        'date': date,
        'account': 'supplier:${supplierId ?? 0}',
        'debit': 0,
        'credit': total,
        'ref_type': 'purchase',
        'ref_id': purchaseId,
        'note': '$supplierName — $purchaseNumber',
      });
    });
    await _audit(businessId, action: 'update', entity: 'purchase', entityId: purchaseId);
    final purchasePayload = {
      'id': purchaseId,
      'businessId': businessId.toString(),
      'number': purchaseNumber,
      'vendor': supplierName,
      'supplierId': supplierId?.toString(),
      'supplierName': supplierName,
      'amount': resolvedTotal,
      'amountPaid': amountPaid,
      'mode': paymentMode ?? 'Credit',
      'date': date,
      'description': notes == null || notes.isEmpty
          ? 'Purchase $purchaseNumber from $supplierName'
          : 'Purchase $purchaseNumber from $supplierName — $notes',
      'notes': notes,
      'items': items.map((it) => {
        'productId': it.$1,
        'name': it.$2,
        'quantity': it.$3,
        'price': it.$4,
        'tax': it.$5,
        'gstRate': it.$5,
        'unit': 'pc',
      }).toList(),
      'updatedAt': DateTime.now().toIso8601String(),
    };
    await _enqueueSync(businessId, entity: 'purchase', entityId: purchaseId, op: 'upsert', payload: jsonEncode(purchasePayload));
  }

  /// Cancels a purchase bill. Unlike a delete, the bill stays on record (its
  /// number, items, GST and amount, with when and why it was cancelled) for
  /// GST and the audit trail. Its effect is removed: the stock it brought in
  /// is taken back out and its charge leaves the supplier's balance. Money
  /// already paid to the supplier is not lost: it stays as an advance with
  /// that supplier.
  Future<void> cancelPurchase(int businessId, int purchaseId, {String? reason}) async {
    _requirePermission(StaffPermission.purchasesDelete);
    final db = await _database;
    await AppDatabase.ensureVoidColumns(db);
    await AppDatabase.ensureSyncSchema(db);
    final rows = await db.query('expenses',
        where: "id = ? AND business_id = ? AND category = 'Purchase'", whereArgs: [purchaseId, businessId], limit: 1);
    if (rows.isEmpty) throw StateError('Purchase $purchaseId not found');
    final before = rows.first;
    if ((before['cancelled_at'] as String?)?.isNotEmpty == true) {
      throw StateError('Purchase is already cancelled');
    }
    final number = _purchaseNumberOf(before);
    final cleanReason = (reason ?? '').trim();
    final now = timestampNow();
    await db.transaction((txn) async {
      // 1. Take the stock back out, leaving the original moves for the trail.
      final moves = await txn.query('stock_moves',
          where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?", whereArgs: [businessId, purchaseId]);
      for (final m in moves) {
        final pid = m['product_id'] as int?;
        final qty = (m['change_qty'] as num?)?.toDouble() ?? 0.0;
        if (pid == null || qty <= 0) continue;
        final pRows = await txn.query('products', where: 'id = ?', whereArgs: [pid], limit: 1);
        if (pRows.isEmpty) continue;
        final newStock = ((pRows.first['stock'] as num?)?.toDouble() ?? 0) - qty;
        await txn.update('products', {'stock': newStock}, where: 'id = ?', whereArgs: [pid]);
        await txn.insert('stock_moves', {
          'business_id': businessId,
          'product_id': pid,
          'change_qty': -qty,
          'qty_after': newStock,
          'move_type': 'cancel',
          'ref_type': 'purchase_cancel',
          'ref_id': purchaseId,
          'date': todayIso(),
        });
      }
      // 2. Remove the bill's charge from the books (as a cancelled sale does).
      await txn.delete('ledger',
          where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?", whereArgs: [businessId, purchaseId]);
      // 3. Money paid with the bill stays with the supplier as an advance.
      await txn.update('payments', {'notes': 'Bill $number cancelled — kept as supplier advance'},
          where: "business_id = ? AND reference = 'initial_purchase' AND notes = ? AND cancelled_at IS NULL",
          whereArgs: [businessId, 'Payment for $number']);
      // 4. Mark the bill cancelled; it is never deleted.
      final desc = (before['description'] as String?) ?? '';
      await txn.update('expenses', {
        'cancelled_at': now,
        'cancel_reason': cleanReason.isEmpty ? null : cleanReason,
        'description': '$desc [CANCELLED${cleanReason.isEmpty ? '' : ': $cleanReason'}]'.trim(),
      }, where: 'id = ?', whereArgs: [purchaseId]);
    });
    await _audit(businessId,
        action: 'cancel',
        entity: 'purchase',
        entityId: purchaseId,
        before: {'number': number, 'vendor': before['vendor'], 'amount': before['amount'], 'date': before['date']},
        after: {'number': number, 'status': 'Cancelled', 'reason': cleanReason.isEmpty ? 'Cancelled by user' : cleanReason, 'cancelled_at': now});
    await _enqueueVoid(db, businessId, entity: 'purchase', table: 'expenses', id: purchaseId, reason: cleanReason, at: now);
  }

  /// Cancels a payment. The record stays (amount, party, date, mode, with when
  /// and why it was cancelled); its effect is removed from cash / bank, the
  /// party's balance and the bill it paid.
  Future<void> cancelPayment(int businessId, int paymentId, {String? reason}) async {
    // Money received: the bills' delete switch. Money paid to suppliers: the purchases' one.
    final payType = (await (await _database)
            .query('payments', columns: ['type'], where: 'id = ?', whereArgs: [paymentId], limit: 1))
        .firstOrNull?['type'];
    _requirePermission(payType == 'out' ? StaffPermission.purchasesDelete : StaffPermission.salesDelete);
    final db = await _database;
    await AppDatabase.ensureVoidColumns(db);
    await AppDatabase.ensureSyncSchema(db);
    final rows = await db.query('payments', where: 'id = ? AND business_id = ?', whereArgs: [paymentId, businessId], limit: 1);
    if (rows.isEmpty) throw StateError('Payment $paymentId not found');
    final p = rows.first;
    if ((p['cancelled_at'] as String?)?.isNotEmpty == true) throw StateError('Payment is already cancelled');
    final cleanReason = (reason ?? '').trim();
    final now = timestampNow();
    await db.transaction((txn) async {
      final invId = p['invoice_id'] as int?;
      final amt = _safeInt(p['amount']) ?? 0;
      if (invId != null && amt > 0 && p['type'] == 'in') {
        final invRows = await txn.query('invoices', where: 'id = ?', whereArgs: [invId], limit: 1);
        if (invRows.isNotEmpty && (invRows.first['status'] as String?)?.toLowerCase() != 'cancelled') {
          final curPaid = invRows.first['amount_paid'] as int? ?? 0;
          final invTotal = invRows.first['total'] as int? ?? 0;
          final newPaid = (curPaid - amt).clamp(0, invTotal);
          await txn.update('invoices', {
            'amount_paid': newPaid,
            'status': resolveInvoiceStatus(total: invTotal, amountPaid: newPaid),
          }, where: 'id = ?', whereArgs: [invId]);
        }
      }
      await txn.delete('ledger',
          where: "business_id = ? AND ref_type = 'payment' AND ref_id = ?", whereArgs: [businessId, paymentId]);
      final oldNotes = (p['notes'] as String?) ?? '';
      await txn.update('payments', {
        'cancelled_at': now,
        'cancel_reason': cleanReason.isEmpty ? null : cleanReason,
        'notes': '${oldNotes.isEmpty ? '' : '$oldNotes '}[CANCELLED${cleanReason.isEmpty ? '' : ': $cleanReason'}]'.trim(),
      }, where: 'id = ?', whereArgs: [paymentId]);
    });
    await _audit(businessId,
        action: 'cancel',
        entity: 'payment',
        entityId: paymentId,
        before: {'amount': p['amount'], 'party_name': p['party_name'], 'date': p['date'], 'mode': p['mode'], 'type': p['type']},
        after: {'status': 'Cancelled', 'reason': cleanReason.isEmpty ? 'Cancelled by user' : cleanReason, 'cancelled_at': now});
    await _enqueueVoid(db, businessId, entity: 'payment', table: 'payments', id: paymentId, reason: cleanReason, at: now);
  }

  /// Sent as a delete carrying `cancelled: true`. Phones on 1.0.21+ cancel the
  /// record and keep it; older versions delete it as before, which leaves the
  /// same cash, stock and balances. The server's log keeps the full record.
  Future<void> _enqueueVoid(Database db, int businessId,
      {required String entity, required String table, required int id, required String reason, required String at}) async {
    if (_isRemoteApply) return;
    final uid = await _ensureRowUid(db, table, id);
    final snap = await _syncSnapshot(db, table, id) ?? <String, dynamic>{};
    try {
      await _attachRefUids(db, snap);
    } catch (e) { ErrorReporter.report(e, where: 'Cancel: sync references'); }
    snap['cancelled'] = true;
    snap['cancelReason'] = reason;
    snap['cancelledAt'] = at;
    await _enqueueSync(businessId, entity: entity, entityId: id, op: 'delete', uid: uid, payload: jsonEncode(snap));
  }

  String _purchaseNumberOf(Map<String, Object?> row) {
    final desc = (row['description'] as String?) ?? '';
    final m = RegExp(r'^Purchase (\S+)').firstMatch(desc);
    return m?.group(1) ?? 'PUR-${row['id']}';
  }

  Future<void> deletePurchase(int businessId, int purchaseId) async {
    _requirePermission(StaffPermission.purchasesDelete);
    final db = await _database;
    final syncInfo = await _deleteSyncInfo(db, 'expenses', purchaseId);
    final purRow = (await db.query('expenses', where: 'id = ? AND business_id = ?', whereArgs: [purchaseId, businessId], limit: 1)).firstOrNull;
    if (purRow != null) {
      final purItems = await db.rawQuery(
          'SELECT pi.*, p.uid AS product_uid FROM purchase_items pi LEFT JOIN products p ON p.id = pi.product_id WHERE pi.purchase_id = ?',
          [purchaseId]);
      final vendor = (purRow['vendor'] ?? '').toString();
      final sup = (await db.query('suppliers', columns: ['uid'],
              where: 'business_id = ? AND LOWER(TRIM(name)) = ?', whereArgs: [businessId, vendor.trim().toLowerCase()], limit: 1))
          .firstOrNull;
      await _putInRecycleBin(businessId,
          entity: 'purchase',
          title: 'Purchase $vendor'.trim(),
          subtitle: (purRow['date'] ?? '').toString(),
          amount: _safeInt(purRow['amount']) ?? 0,
          snapshot: {...purRow, 'items': purItems, 'supplier_uid': sup?['uid']});
    }
    await db.transaction((txn) async {
      final prevMoves = await txn.query(
        'stock_moves',
        where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?",
        whereArgs: [businessId, purchaseId],
      );
      for (final m in prevMoves) {
        final pid = m['product_id'] as int?;
        final qty = (m['change_qty'] as num?)?.toDouble() ?? 0.0;
        if (pid != null && qty > 0) {
          final pRows = await txn.query('products', where: 'id = ?', whereArgs: [pid], limit: 1);
          if (pRows.isNotEmpty) {
            final curStock = (pRows.first['stock'] as num?)?.toDouble() ?? 0;
            await txn.update('products', {'stock': curStock - qty}, where: 'id = ?', whereArgs: [pid]);
          }
        }
      }
      await txn.delete('stock_moves', where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?", whereArgs: [businessId, purchaseId]);
      await txn.delete('ledger', where: "business_id = ? AND ref_type = 'purchase' AND ref_id = ?", whereArgs: [businessId, purchaseId]);
      await txn.delete('purchase_items', where: 'purchase_id = ?', whereArgs: [purchaseId]);
      await txn.delete('expenses', where: 'id = ? AND business_id = ?', whereArgs: [purchaseId, businessId]);
    });
    await _audit(businessId, action: 'delete', entity: 'purchase', entityId: purchaseId);
    await _enqueueSync(businessId, entity: 'purchase', entityId: purchaseId, op: 'delete', uid: syncInfo.$1, payload: syncInfo.$2);
  }

  Future<int> recordExpense({
    required int businessId,
    required String category,
    required int amount,
    required String mode,
    required String date,
    String? description,
    String? vendor,
  }) async {
    _requirePermission(StaffPermission.expenses);
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    // Expense, its cash/bank entry and its sync record are saved together:
    // a crash or error never leaves half an expense.
    final id = await db.transaction<int>((txn) async {
    final id = await txn.insert('expenses', {
      'business_id': businessId,
      'category': category,
      'amount': amount,
      'mode': mode,
      'date': date,
      'description': description,
      'vendor': vendor,
    });
    await txn.insert('ledger', {
      'business_id': businessId,
      'date': date,
      'account': 'expense:$category',
      'debit': amount,
      'credit': 0,
      'ref_type': 'expense',
      'ref_id': id,
      'note': description,
    });
    final isCash = mode.trim().toLowerCase() == 'cash';
    final paymentId = await txn.insert('payments', {
      'business_id': businessId,
      'party_type': 'other',
      'party_id': 0,
      'amount': amount,
      'mode': mode,
      'date': date,
      'notes': description,
      'type': 'expense',
    });
    await txn.insert('ledger', {
      'business_id': businessId,
      'date': date,
      'account': isCash ? 'cash' : 'bank',
      'debit': 0,
      'credit': amount,
      'ref_type': 'expense',
      'ref_id': paymentId,
      'note': description,
    });
    final expMap = {
      'id': id,
      'businessId': businessId.toString(),
      'category': category,
      'amount': amount,
      'mode': mode,
      'date': date,
      'description': description,
      'vendor': vendor,
      'updatedAt': DateTime.now().toIso8601String(),
    };
    await _writeSyncRecord(txn, businessId, entity: 'expense', entityId: id, op: 'create', payload: jsonEncode(expMap));
    return id;
    });
    await _audit(businessId, action: 'create', entity: 'expense', entityId: id);
    return id;
  }

  Future<int> recordPayment({
    required int businessId,
    required String partyType,
    required int amount,
    required String date,
    String? mode,
    List<int>? invoiceIds,
    int? partyId,
    String? partyName,
    /// Stable id of this save, made once when the form opened. Saving again
    /// with the same id (double tap, retry) returns the record already saved.
    String? requestUid,
  }) async {
    _requirePermission(partyType == 'supplier' ? StaffPermission.purchases : StaffPermission.paymentsIn);
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    final allocations = <Map<String, Object?>>[];
    var replayed = false;
    final id = await db.transaction<int>((txn) async {
      final already = await _existingIdByUid(txn, 'payments', businessId, requestUid);
      if (already != null) {
        replayed = true;
        return already;
      }
      final isIn = partyType == 'customer';
      final paymentId = await txn.insert('payments', {
        if (requestUid != null && requestUid.isNotEmpty) 'uid': requestUid,
        'business_id': businessId,
        'party_type': partyType,
        'party_id': partyId ?? 0,
        'party_name': partyName,
        'amount': amount,
        'mode': mode ?? 'Cash',
        'date': date,
        'type': isIn ? 'in' : 'out',
        'reference': 'receipt',
      });

      final cashAccount = mode == 'Cash' ? 'cash' : 'bank';
      await txn.insert('ledger', {
        'business_id': businessId,
        'date': date,
        'account': cashAccount,
        'debit': isIn ? amount : 0,
        'credit': isIn ? 0 : amount,
        'ref_type': 'payment',
        'ref_id': paymentId,
        'note': '${isIn ? 'Payment in' : 'Payment out'} $date',
      });

      var remaining = amount;
      var allocated = 0;
      allocations.clear();
      var resolvedPartyId = partyId;
      var resolvedPartyName = partyName;
      if (invoiceIds != null) {
        for (final invoiceId in invoiceIds) {
          if (remaining <= 0) break;
          final rows = await txn.query('invoices',
              where: 'id = ?', whereArgs: [invoiceId], limit: 1);
          if (rows.isEmpty) continue;
          final map = rows.first;
          final total = (map['total'] as int? ?? 0);
          final paid = (map['amount_paid'] as int? ?? 0);
          final outstanding = total - paid;
          final allocate = outstanding > remaining ? remaining : outstanding;
          if (allocate <= 0) continue;
          remaining -= allocate;
          allocated += allocate;
          allocations.add({'invoice_id': invoiceId, 'invoice_number': map['number'], 'amount': allocate});
          resolvedPartyId ??= map['customer_id'] as int?;
          resolvedPartyName ??= map['customer_name'] as String?;
          await txn.update('invoices', {
            'amount_paid': paid + allocate,
            'status': resolveInvoiceStatus(total: total, amountPaid: paid + allocate),
          }, where: 'id = ?', whereArgs: [invoiceId]);
          await txn.update('payments', {
            'invoice_id': invoiceId,
            'invoice_number': map['number'],
            'party_id': resolvedPartyId,
            'party_name': resolvedPartyName,
          }, where: 'id = ?', whereArgs: [paymentId]);
        }
      }

      final partyAccount = isIn
          ? 'customer:${resolvedPartyId ?? 0}'
          : 'supplier:${resolvedPartyId ?? 0}';
      final advanceOnly = invoiceIds == null || allocated <= 0;
      if (isIn) {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': partyAccount,
          'debit': 0,
          'credit': amount,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': '${advanceOnly ? 'Advance' : 'Receipt'} $date',
        });
      } else {
        await txn.insert('ledger', {
          'business_id': businessId,
          'date': date,
          'account': partyAccount,
          'debit': amount,
          'credit': 0,
          'ref_type': 'payment',
          'ref_id': paymentId,
          'note': '${advanceOnly ? 'Advance' : 'Payment'} $date',
        });
      }
      // Payment and its sync entry are saved together.
      final payRows = await txn.query('payments', where: 'id = ?', whereArgs: [paymentId], limit: 1);
      final payMap = payRows.isNotEmpty ? Map<String, dynamic>.from(payRows.first) : <String, dynamic>{
        'id': paymentId,
        'business_id': businessId,
        'party_type': partyType,
        'party_id': partyId,
        'party_name': partyName,
        'amount': amount,
        'mode': mode ?? 'Cash',
        'date': date,
        'type': partyType == 'customer' ? 'in' : 'out',
        'reference': 'receipt',
      };
      payMap['businessId'] = businessId.toString();
      payMap['partyType'] = payMap['party_type'] ?? partyType;
      payMap['partyId'] = payMap['party_id']?.toString() ?? partyId?.toString();
      payMap['partyName'] = payMap['party_name'] ?? partyName;
      payMap['invoiceId'] = payMap['invoice_id']?.toString();
      payMap['invoiceNumber'] = payMap['invoice_number'];
      // How the amount was split across bills, so other phones apply it identically.
      payMap['allocations'] = allocations;
      payMap['updatedAt'] = DateTime.now().toIso8601String();
      await _writeSyncRecord(txn, businessId, entity: 'payment', entityId: paymentId, op: 'create', payload: jsonEncode(payMap));
      return paymentId;
    });
    if (replayed) return id;
    await _audit(businessId, action: 'create', entity: 'payment', entityId: id);
    SyncEngine.instance.triggerSync();
    return id;
  }

  Future<void> deletePayment(int businessId, int paymentId) async {
    // Money received: the bills' delete switch. Money paid to suppliers: the purchases' one.
    final payType = (await (await _database)
            .query('payments', columns: ['type'], where: 'id = ?', whereArgs: [paymentId], limit: 1))
        .firstOrNull?['type'];
    _requirePermission(payType == 'out' ? StaffPermission.purchasesDelete : StaffPermission.salesDelete);
    final db = await _database;
    final syncInfo = await _deleteSyncInfo(db, 'payments', paymentId);
    final payRow = (await db.query('payments', where: 'id = ? AND business_id = ?', whereArgs: [paymentId, businessId], limit: 1)).firstOrNull;
    if (payRow != null) {
      final amount = _safeInt(payRow['amount']) ?? 0;
      await _putInRecycleBin(businessId,
          entity: 'payment',
          title: 'Payment ${formatPaise(amount)}',
          subtitle: [payRow['party_name'], payRow['invoice_number'], payRow['date']]
              .where((v) => v != null && v.toString().isNotEmpty)
              .join(' · '),
          amount: amount,
          snapshot: {
            ...payRow,
            'invoice_uid': await _uidOf(db, 'invoices', payRow['invoice_id']),
            'party_uid': await _uidOf(db, payRow['party_type'] == 'supplier' ? 'suppliers' : 'customers', payRow['party_id']),
          });
    }
    await db.transaction((txn) async {
      final rows = await txn.query('payments', where: 'id = ? AND business_id = ?', whereArgs: [paymentId, businessId], limit: 1);
      if (rows.isNotEmpty) {
        final p = rows.first;
        final invId = p['invoice_id'] as int?;
        final amt = p['amount'] as int? ?? 0;
        if (invId != null && amt > 0) {
          final invRows = await txn.query('invoices', where: 'id = ?', whereArgs: [invId], limit: 1);
          if (invRows.isNotEmpty) {
            final curPaid = invRows.first['amount_paid'] as int? ?? 0;
            final invTotal = invRows.first['total'] as int? ?? 0;
            final newPaid = (curPaid - amt).clamp(0, invTotal);
            await txn.update('invoices', {
              'amount_paid': newPaid,
              'status': resolveInvoiceStatus(total: invTotal, amountPaid: newPaid),
            }, where: 'id = ?', whereArgs: [invId]);
          }
        }
      }
      await txn.delete('ledger', where: "business_id = ? AND ref_type = 'payment' AND ref_id = ?", whereArgs: [businessId, paymentId]);
      await txn.delete('payments', where: 'id = ? AND business_id = ?', whereArgs: [paymentId, businessId]);
    });
    await _audit(businessId, action: 'delete', entity: 'payment', entityId: paymentId);
    await _enqueueSync(businessId, entity: 'payment', entityId: paymentId, op: 'delete', uid: syncInfo.$1, payload: syncInfo.$2);
  }

  Future<List<Invoice>> invoices(int businessId) async {
    final db = await _database;
    final rows = await db.query('invoices',
        where: 'business_id = ?', whereArgs: [businessId],
        orderBy: 'date DESC, id DESC');
    return rows.map(Invoice.fromMap).toList();
  }

  /// Refuses a new bill / purchase / party / item / staff user when the
  /// plan's limit is used up, whichever screen or shortcut it comes from.
  /// Changes arriving from other phones of the business are always applied.
  /// Stops the signed-in staff member from doing what their role does not
  /// allow, whichever screen or shortcut the call comes from. Changes that
  /// arrive from the cloud were already allowed on the phone that made them.
  void _requirePermission(StaffPermission permission) {
    if (_isRemoteApply) return;
    if (!session.has(permission)) throw StaffPermissionDenied(permission);
  }

  /// Staff management is the owner's (or a permitted manager's). A staff
  /// member may only update their own name / PIN, never their access.
  Future<void> _requireStaffEditAllowed(DatabaseExecutor db, StaffMember staff) async {
    if (_isRemoteApply || session.has(StaffPermission.staffManage)) return;
    if (staff.id != null && staff.id == session.staffMemberId) {
      final rows = await db.query('staff_members', where: 'id = ?', whereArgs: [staff.id], limit: 1);
      if (rows.isNotEmpty) {
        final current = StaffMember.fromMap(rows.first);
        final same = current.role == staff.role &&
            current.roleTitle == staff.roleTitle &&
            current.isActive == staff.isActive &&
            _sameKeys(current.permissions, staff.permissions);
        if (same) return;
      }
    }
    throw StaffPermissionDenied(StaffPermission.staffManage);
  }

  static bool _sameKeys(List<String>? a, List<String>? b) {
    if (a == null || b == null) return a == b;
    return a.toSet().length == b.toSet().length && a.toSet().containsAll(b);
  }

  Future<void> _assertQuota(DatabaseExecutor db, int businessId, String kind) async {
    final plan = SubscriptionService.instance;
    if (_isRemoteApply || !plan.enforcesQuotas) return;
    final biz = await db.query('businesses', columns: ['business_phone', 'name'], where: 'id = ?', whereArgs: [businessId], limit: 1);
    final phone = (biz.isEmpty ? '' : (biz.first['business_phone'] ?? '')).toString().replaceAll(RegExp(r'\D'), '');
    // Never restricted: the owner's superuser account, the Google Play
    // reviewer (recognised by its number only, never by the shop's name).
    if (phone == '999999999' || phone.endsWith('9999999999')) return;
    final yearStart = '${DateTime.now().year}-01-01';
    Future<int> count(String sql, List<Object?> args) async =>
        ((await db.rawQuery(sql, args)).first['c'] as num?)?.toInt() ?? 0;
    final int used;
    final bool ok;
    final int limit;
    switch (kind) {
      case 'invoice':
        used = await count('SELECT COUNT(*) AS c FROM invoices WHERE business_id = ? AND date >= ?', [businessId, yearStart]);
        ok = plan.canCreateSalesInvoice(used);
        limit = plan.isExpired ? 10 : plan.limits.salesInvoices;
      case 'purchase':
        used = await count("SELECT COUNT(*) AS c FROM expenses WHERE business_id = ? AND category = 'Purchase' AND date >= ?", [businessId, yearStart]);
        ok = plan.canCreatePurchase(used);
        limit = plan.isExpired ? 10 : plan.limits.purchases;
      case 'customer':
        used = await count('SELECT COUNT(*) AS c FROM customers WHERE business_id = ?', [businessId]);
        ok = plan.canAddCustomer(used);
        limit = plan.isExpired ? 50 : plan.limits.customers;
      case 'supplier':
        used = await count('SELECT COUNT(*) AS c FROM suppliers WHERE business_id = ?', [businessId]);
        ok = plan.canAddSupplier(used);
        limit = plan.isExpired ? 50 : plan.limits.suppliers;
      case 'item':
        used = await count('SELECT COUNT(*) AS c FROM products WHERE business_id = ?', [businessId]);
        ok = plan.canAddItem(used);
        limit = plan.isExpired ? 100 : plan.limits.items;
      case 'staff':
        used = await count('SELECT COUNT(*) AS c FROM staff_members WHERE business_id = ?', [businessId]);
        ok = plan.canAddStaffUser(used);
        limit = plan.limits.staffUsers;
      default:
        return;
    }
    if (!ok) throw PlanQuotaExceeded(kind: kind, limit: limit, used: used);
  }

  /// Sales bills made this calendar year (the Free plan's yearly quota).
  Future<int> getInvoicesCountThisYear(int businessId) async {
    final db = await _database;
    final res = await db.rawQuery('SELECT COUNT(*) AS c FROM invoices WHERE business_id = ? AND date >= ?',
        [businessId, '${DateTime.now().year}-01-01']);
    return (res.first['c'] as num?)?.toInt() ?? 0;
  }

  /// Purchase bills entered this calendar year.
  Future<int> getPurchasesCountThisYear(int businessId) async {
    final db = await _database;
    final res = await db.rawQuery(
        "SELECT COUNT(*) AS c FROM expenses WHERE business_id = ? AND category = 'Purchase' AND date >= ?",
        [businessId, '${DateTime.now().year}-01-01']);
    return (res.first['c'] as num?)?.toInt() ?? 0;
  }

  Future<int> getInvoicesCount(int businessId) async {
    final db = await _database;
    final res = await db.rawQuery(
      'SELECT COUNT(*) as cnt FROM invoices WHERE business_id = ?',
      [businessId],
    );
    return res.isNotEmpty ? (res.first['cnt'] as int? ?? 0) : 0;
  }

  Future<int> getCustomersCount(int businessId) async {
    final db = await _database;
    final res = await db.rawQuery(
      'SELECT COUNT(*) as cnt FROM customers WHERE business_id = ?',
      [businessId],
    );
    return res.isNotEmpty ? (res.first['cnt'] as int? ?? 0) : 0;
  }

  Future<int> getSuppliersCount(int businessId) async {
    final db = await _database;
    final res = await db.rawQuery(
      'SELECT COUNT(*) as cnt FROM suppliers WHERE business_id = ?',
      [businessId],
    );
    return res.isNotEmpty ? (res.first['cnt'] as int? ?? 0) : 0;
  }

  Future<int> getProductsCount(int businessId) async {
    final db = await _database;
    final res = await db.rawQuery(
      'SELECT COUNT(*) as cnt FROM products WHERE business_id = ?',
      [businessId],
    );
    return res.isNotEmpty ? (res.first['cnt'] as int? ?? 0) : 0;
  }

  Future<int> getPurchasesCount(int businessId) async {
    final db = await _database;
    final res = await db.rawQuery(
      "SELECT COUNT(*) as cnt FROM expenses WHERE business_id = ? AND category = 'Purchase'",
      [businessId],
    );
    return res.isNotEmpty ? (res.first['cnt'] as int? ?? 0) : 0;
  }

  Future<Invoice?> invoice(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('invoices',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    if (rows.isEmpty) return null;
    final invoice = Invoice.fromMap(rows.first);
    final items = await db.query('invoice_items',
        where: 'invoice_id = ?', whereArgs: [id], orderBy: 'id ASC');
    invoice.lines = items.map(InvoiceLine.fromMap).toList();
    return invoice;
  }

  Future<int> finalizeQuotation(Quotation quote) async {
    _requirePermission(StaffPermission.estimates);
    final db = await _database;
    final bizId = quote.businessId ?? session.businessId!;
    final id = await db.transaction<int>((txn) async {
      final qMap = <String, Object?>{
        'business_id': bizId,
        'number': quote.number,
        'customer_id': quote.customerId,
        'customer_name': quote.customerName,
        'date': quote.date,
        'expiry_date': quote.expiryDate,
        'gst_type': quote.gstType,
        'subtotal': quote.subtotal,
        'discount': quote.discount,
        'taxable': quote.taxable,
        'cgst': quote.cgst,
        'sgst': quote.sgst,
        'igst': quote.igst,
        'total': quote.total,
        'status': quote.status,
        'notes': quote.notes,
        'is_proforma': quote.isProforma ? 1 : 0,
      };

      int qId;
      try {
        qId = await txn.insert('quotations', qMap);
      } catch (e) {
        final fallbackMap = Map<String, Object?>.from(qMap)..remove('is_proforma');
        qId = await txn.insert('quotations', fallbackMap);
      }

      for (final line in quote.lines) {
        final itemMap = <String, Object?>{
          'quotation_id': qId,
          'product_id': line.productId,
          'name': line.name,
          'hsn': line.hsn,
          'gst_rate': line.gstRate,
          'quantity': line.quantity,
          'price': line.price,
          'discount': line.discount,
          'discount_percent': line.discountPercent,
          'taxable': line.taxable,
          'tax': line.tax,
          'unit': line.unit,
        };
        try {
          await txn.insert('quotation_items', itemMap);
        } catch (_) {
          final fallbackItemMap = Map<String, Object?>.from(itemMap)
            ..remove('discount_percent')
            ..remove('unit');
          await txn.insert('quotation_items', fallbackItemMap);
        }
      }
      final seq = InvoiceNumbering.extractSequence(quote.number);
      if (seq != null) {
        final currentSeqRows = await txn.query('businesses',
            columns: ['quotation_sequence'], where: 'id = ?', whereArgs: [bizId]);
        final curSeq = currentSeqRows.isNotEmpty ? (currentSeqRows.first['quotation_sequence'] as int? ?? 0) : 0;
        if (seq > curSeq) {
          await txn.update('businesses', {'quotation_sequence': seq},
              where: 'id = ?', whereArgs: [bizId]);
        }
      }
      return qId;
    });
    await _audit(bizId, action: 'create', entity: 'quotation', entityId: id);
    await _enqueueSync(bizId, entity: 'txn_quotation', entityId: id, op: 'upsert');
    return id;
  }

  Future<void> updateQuotation(Quotation quote) async {
    _requirePermission(StaffPermission.estimates);
    final db = await _database;
    final bizId = quote.businessId ?? session.businessId!;
    await db.transaction((txn) async {
      final qMap = <String, Object?>{
        'business_id': bizId,
        'number': quote.number,
        'customer_id': quote.customerId,
        'customer_name': quote.customerName,
        'date': quote.date,
        'expiry_date': quote.expiryDate,
        'gst_type': quote.gstType,
        'subtotal': quote.subtotal,
        'discount': quote.discount,
        'taxable': quote.taxable,
        'cgst': quote.cgst,
        'sgst': quote.sgst,
        'igst': quote.igst,
        'total': quote.total,
        'status': quote.status,
        'notes': quote.notes,
        'is_proforma': quote.isProforma ? 1 : 0,
      };
      try {
        await txn.update('quotations', qMap, where: 'id = ? AND business_id = ?', whereArgs: [quote.id, bizId]);
      } catch (_) {
        final fallbackMap = Map<String, Object?>.from(qMap)..remove('is_proforma');
        await txn.update('quotations', fallbackMap, where: 'id = ? AND business_id = ?', whereArgs: [quote.id, bizId]);
      }
      await txn.delete('quotation_items', where: 'quotation_id = ?', whereArgs: [quote.id]);
      for (final line in quote.lines) {
        final itemMap = <String, Object?>{
          'quotation_id': quote.id,
          'product_id': line.productId,
          'name': line.name,
          'hsn': line.hsn,
          'gst_rate': line.gstRate,
          'quantity': line.quantity,
          'price': line.price,
          'discount': line.discount,
          'discount_percent': line.discountPercent,
          'taxable': line.taxable,
          'tax': line.tax,
          'unit': line.unit,
        };
        try {
          await txn.insert('quotation_items', itemMap);
        } catch (_) {
          final fallbackItemMap = Map<String, Object?>.from(itemMap)
            ..remove('discount_percent')
            ..remove('unit');
          await txn.insert('quotation_items', fallbackItemMap);
        }
      }
    });
    await _audit(bizId, action: 'update', entity: 'quotation', entityId: quote.id);
    if (quote.id != null) await _enqueueSync(bizId, entity: 'txn_quotation', entityId: quote.id!, op: 'upsert');
  }

  Future<List<Quotation>> quotations(int businessId) async {
    final db = await _database;
    final rows = await db.query('quotations',
        where: 'business_id = ?', whereArgs: [businessId],
        orderBy: 'date DESC, id DESC');
    return rows.map(Quotation.fromMap).toList();
  }

  Future<Quotation?> quotation(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('quotations',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    if (rows.isEmpty) return null;
    final quote = Quotation.fromMap(rows.first);
    final items = await db.query('quotation_items',
        where: 'quotation_id = ?', whereArgs: [id], orderBy: 'id ASC');
    quote.lines = items.map(InvoiceLine.fromMap).toList();
    return quote;
  }

  Future<List<Quotation>> quotationsForParty(int businessId, int customerId) async {
    final db = await _database;
    final rows = await db.query(
      'quotations',
      where: 'business_id = ? AND customer_id = ?',
      whereArgs: [businessId, customerId],
      orderBy: 'date DESC, id DESC',
    );
    final quotes = rows.map(Quotation.fromMap).toList();
    for (final q in quotes) {
      if (q.id != null) {
        final items = await db.query('quotation_items',
            where: 'quotation_id = ?', whereArgs: [q.id], orderBy: 'id ASC');
        q.lines = items.map(InvoiceLine.fromMap).toList();
      }
    }
    return quotes;
  }

  Future<void> deleteQuotation(int businessId, int quotationId) async {
    _requirePermission(StaffPermission.salesDelete);
    final db = await _database;
    String? syncedUid;
    try {
      await AppDatabase.ensureSyncSchema(db);
      syncedUid = await _existingUid(db, 'quotations', quotationId);
    } catch (e) { ErrorReporter.report(e, where: 'Quotation: sync id'); }
    await db.transaction((txn) async {
      await txn.delete('quotation_items', where: 'quotation_id = ?', whereArgs: [quotationId]);
      await txn.delete('quotations', where: 'business_id = ? AND id = ?', whereArgs: [businessId, quotationId]);
    });
    await _audit(businessId, action: 'delete', entity: 'quotation', entityId: quotationId);
    if (syncedUid != null) {
      await _enqueueSync(businessId, entity: 'txn_quotation', entityId: quotationId, op: 'delete', uid: syncedUid);
    }
  }

  Future<int> finalizeReturn(TransactionReturn ret, {String? requestUid}) async {
    _requirePermission(ret.partyType == 'supplier' ? StaffPermission.purchases : StaffPermission.returns);
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    var replayed = false;
    final id = await db.transaction<int>((txn) async {
      final bizId = ret.businessId ?? session.businessId!;
      final already = await _existingIdByUid(txn, 'returns', bizId, requestUid);
      if (already != null) {
        replayed = true;
        return already;
      }
      final retId = await txn.insert('returns', ret.toMap()
        ..['business_id'] = bizId
        ..addAll({if (requestUid != null && requestUid.isNotEmpty) 'uid': requestUid}));

      for (final line in ret.lines) {
        await txn.insert('return_items', {
          'return_id': retId,
          'product_id': line.productId,
          'name': line.name,
          'hsn': line.hsn,
          'gst_rate': line.gstRate,
          'quantity': line.quantity,
          'price': line.price,
          'taxable': line.taxable,
          'tax': line.tax,
        });

        if (line.productId != null) {
          final product = await txn.query('products',
              where: 'id = ?', whereArgs: [line.productId], limit: 1);
          if (product.isNotEmpty) {
            final current = (product.first['stock'] as num?)?.toDouble() ?? 0;
            // Sales Return increases stock, Purchase Return decreases it
            final change = ret.partyType == 'customer' ? line.quantity : -line.quantity;
            final next = current + change;

            await txn.update('products', {'stock': next},
                where: 'id = ?', whereArgs: [line.productId]);

            if (ret.partyType == 'customer') {
              // Goods back on the shelf: their cost leaves COGS again, otherwise
              // profit is understated by the cost of every returned item.
              final costAvg = (product.first['cost_average'] as num?)?.toInt() ?? 0;
              final purchasePrice = (product.first['purchase_price'] as num?)?.toInt() ?? 0;
              final cost = costAvg > 0 ? costAvg : (purchasePrice > 0 ? purchasePrice : 0);
              final cogsBack = Money(cost).multiply(line.quantity).paise;
              if (cogsBack > 0) {
                await txn.insert('ledger', {
                  'business_id': bizId,
                  'date': ret.date,
                  'account': 'cogs',
                  'debit': 0,
                  'credit': cogsBack,
                  'ref_type': 'return',
                  'ref_id': retId,
                  'note': 'COGS reversal ${line.name} x${_qty(line.quantity)}',
                });
              }
            }
            await txn.insert('stock_moves', {
              'business_id': bizId,
              'product_id': line.productId,
              'change_qty': change,
              'qty_after': next,
              'move_type': ret.partyType == 'customer' ? 'sale_return' : 'purchase_return',
              'ref_type': 'return',
              'ref_id': retId,
              'date': ret.date,
            });
          }
        }
      }

      final partyAccount = ret.partyType == 'customer'
          ? 'customer:${ret.partyId ?? 0}'
          : 'supplier:${ret.partyId ?? 0}';

      if (ret.partyType == 'customer') {
        // Sales Return: Revenue down, Customer balance down
        await txn.insert('ledger', {
          'business_id': bizId,
          'date': ret.date,
          'account': 'income:sales_return',
          'debit': ret.taxable,
          'credit': 0,
          'ref_type': 'return',
          'ref_id': retId,
          'note': 'Sales Return ${ret.number}',
        });
        if (ret.tax > 0) {
          await txn.insert('ledger', {
            'business_id': bizId,
            'date': ret.date,
            'account': 'gst:output',
            'debit': ret.tax,
            'credit': 0,
            'ref_type': 'return',
            'ref_id': retId,
            'note': 'GST Reversal ${ret.number}',
          });
        }
        await txn.insert('ledger', {
          'business_id': bizId,
          'date': ret.date,
          'account': partyAccount,
          'debit': 0,
          'credit': ret.total,
          'ref_type': 'return',
          'ref_id': retId,
          'note': 'Credit Note ${ret.number}',
        });
      } else {
        // Purchase Return: Supplier balance down, Purchases down
        await txn.insert('ledger', {
          'business_id': bizId,
          'date': ret.date,
          'account': partyAccount,
          'debit': ret.total,
          'credit': 0,
          'ref_type': 'return',
          'ref_id': retId,
          'note': 'Debit Note ${ret.number}',
        });
        await txn.insert('ledger', {
          'business_id': bizId,
          'date': ret.date,
          'account': 'purchases',
          'debit': 0,
          'credit': ret.taxable + ret.tax,
          'ref_type': 'return',
          'ref_id': retId,
          'note': 'Purchase Return ${ret.number}',
        });
      }

      // Returns change stock and the party's balance, so every phone needs
      // them: the return and its sync entry are saved together.
      await _writeSyncRecord(txn, ret.businessId ?? session.businessId!, entity: 'txn_return', entityId: retId, op: 'create');
      return retId;
    });
    if (replayed) return id;
    await _audit(ret.businessId ?? session.businessId!,
        action: 'create', entity: 'return', entityId: id);
    SyncEngine.instance.triggerSync();
    return id;
  }

  Future<List<TransactionReturn>> returns(int businessId) async {
    final db = await _database;
    final rows = await db.query('returns',
        where: 'business_id = ?', whereArgs: [businessId],
        orderBy: 'date DESC, id DESC');
    return rows.map(TransactionReturn.fromMap).toList();
  }

  Future<TransactionReturn?> returnDetails(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('returns',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    if (rows.isEmpty) return null;
    final ret = TransactionReturn.fromMap(rows.first);
    final items = await db.query('return_items',
        where: 'return_id = ?', whereArgs: [id], orderBy: 'id ASC');
    ret.lines = items.map(InvoiceLine.fromMap).toList();
    return ret;
  }

  Future<void> markQuotationConverted(int businessId, int id, int invoiceId) async {
    final db = await _database;
    await db.update('quotations', {
      'status': 'Converted',
      'notes': 'Converted to Invoice ID: $invoiceId'
    }, where: 'business_id = ? AND id = ?', whereArgs: [businessId, id]);
    await _enqueueSync(businessId, entity: 'txn_quotation', entityId: id, op: 'upsert');
  }

  Future<int> finalizeSalesOrder(SalesOrder order) async {
    _requirePermission(StaffPermission.estimates);
    final db = await _database;
    final id = await db.transaction<int>((txn) async {
      final orderId = await txn.insert('sales_orders', order.toMap()..['business_id'] = order.businessId ?? session.businessId);
      for (final line in order.lines) {
        final lineTaxable = line.taxable > 0 ? line.taxable : (line.price * line.quantity).round() - line.discount;
        final lineTax = line.tax > 0 ? line.tax : (line.gstRate > 0 ? (lineTaxable * line.gstRate / 100).round() : 0);
        await txn.insert('sales_order_items', {
          'order_id': orderId,
          'product_id': line.productId,
          'name': line.name,
          'quantity': line.quantity,
          'price': line.price,
          'unit': line.unit,
          'gst_rate': line.gstRate,
          'taxable': lineTaxable,
          'tax': lineTax,
          'discount': line.discount,
          'hsn': line.hsn,
        });
      }
      return orderId;
    });
    await _audit(order.businessId ?? session.businessId!, action: 'create', entity: 'sales_order', entityId: id);
    await _enqueueSync(order.businessId ?? session.businessId!, entity: 'txn_sales_order', entityId: id, op: 'upsert');
    return id;
  }

  Future<int> finalizePurchaseOrder(PurchaseOrder order) async {
    _requirePermission(StaffPermission.purchases);
    final db = await _database;
    final bizId = order.businessId ?? session.businessId!;
    final id = await db.transaction<int>((txn) async {
      final orderId = await txn.insert('purchase_orders', order.toMap()..['business_id'] = bizId);
      for (final line in order.lines) {
        final lineTaxable = line.taxable > 0 ? line.taxable : (line.price * line.quantity).round() - line.discount;
        final lineTax = line.tax > 0 ? line.tax : (line.gstRate > 0 ? (lineTaxable * line.gstRate / 100).round() : 0);
        await txn.insert('purchase_order_items', {
          'order_id': orderId,
          'product_id': line.productId,
          'name': line.name,
          'quantity': line.quantity,
          'price': line.price,
          'unit': line.unit,
          'gst_rate': line.gstRate,
          'taxable': lineTaxable,
          'tax': lineTax,
          'discount': line.discount,
          'hsn': line.hsn,
        });

      }
      return orderId;
    });
    await _audit(bizId, action: 'create', entity: 'purchase_order', entityId: id);
    // An order is only a plan: stock and purchase price change when it is
    // converted to a purchase bill (the goods have arrived), never here.
    await _enqueueSync(bizId, entity: 'txn_purchase_order', entityId: id, op: 'create');
    return id;
  }

  Future<int> finalizeDeliveryChallan(DeliveryChallan challan) async {
    _requirePermission(StaffPermission.estimates);
    final db = await _database;
    final id = await db.transaction<int>((txn) async {
      final challanId = await txn.insert('delivery_challans', challan.toMap()..['business_id'] = challan.businessId ?? session.businessId);
      for (final line in challan.lines) {
        await txn.insert('delivery_challan_items', {
          'challan_id': challanId,
          'product_id': line.productId,
          'name': line.name,
          'quantity': line.quantity,
          'price': line.price,
          'unit': line.unit,
        });
      }
      return challanId;
    });
    await _audit(challan.businessId ?? session.businessId!, action: 'create', entity: 'delivery_challan', entityId: id);
    await _enqueueSync(challan.businessId ?? session.businessId!, entity: 'txn_challan', entityId: id, op: 'upsert');
    return id;
  }

  Future<void> updateDeliveryChallan(DeliveryChallan challan) async {
    _requirePermission(StaffPermission.estimates);
    final db = await _database;
    final bizId = challan.businessId ?? session.businessId!;
    await db.transaction((txn) async {
      await txn.update(
        'delivery_challans',
        challan.toMap()..['business_id'] = bizId,
        where: 'id = ? AND business_id = ?',
        whereArgs: [challan.id, bizId],
      );
      await txn.delete('delivery_challan_items', where: 'challan_id = ?', whereArgs: [challan.id]);
      for (final line in challan.lines) {
        await txn.insert('delivery_challan_items', {
          'challan_id': challan.id,
          'product_id': line.productId,
          'name': line.name,
          'quantity': line.quantity,
          'price': line.price,
          'unit': line.unit,
        });
      }
    });
    await _audit(bizId, action: 'update', entity: 'delivery_challan', entityId: challan.id);
    if (challan.id != null) await _enqueueSync(bizId, entity: 'txn_challan', entityId: challan.id!, op: 'upsert');
  }

  Future<void> updateSalesOrder(SalesOrder order) async {
    _requirePermission(StaffPermission.estimates);
    final db = await _database;
    final bizId = order.businessId ?? session.businessId!;
    await db.transaction((txn) async {
      await txn.update(
        'sales_orders',
        order.toMap()..['business_id'] = bizId,
        where: 'id = ? AND business_id = ?',
        whereArgs: [order.id, bizId],
      );
      await txn.delete('sales_order_items', where: 'order_id = ?', whereArgs: [order.id]);
      for (final line in order.lines) {
        final lineTaxable = line.taxable > 0 ? line.taxable : (line.price * line.quantity).round() - line.discount;
        final lineTax = line.tax > 0 ? line.tax : (line.gstRate > 0 ? (lineTaxable * line.gstRate / 100).round() : 0);
        await txn.insert('sales_order_items', {
          'order_id': order.id,
          'product_id': line.productId,
          'name': line.name,
          'quantity': line.quantity,
          'price': line.price,
          'unit': line.unit,
          'gst_rate': line.gstRate,
          'taxable': lineTaxable,
          'tax': lineTax,
          'discount': line.discount,
          'hsn': line.hsn,
        });
      }
    });
    await _audit(bizId, action: 'update', entity: 'sales_order', entityId: order.id!);
    await _enqueueSync(bizId, entity: 'txn_sales_order', entityId: order.id!, op: 'upsert');
  }

  /// [legacyStock] forces the old "an order adds stock" rule (an edit sent by
  /// an older app version); by default it applies only to orders that already
  /// added stock when they were saved.
  Future<void> updatePurchaseOrder(PurchaseOrder order, {bool? legacyStock}) async {
    _requirePermission(StaffPermission.purchases);
    final db = await _database;
    final bizId = order.businessId ?? session.businessId!;
    await db.transaction((txn) async {
      await txn.update(
        'purchase_orders',
        order.toMap()..['business_id'] = bizId,
        where: 'id = ? AND business_id = ?',
        whereArgs: [order.id, bizId],
      );

      // Orders saved by older app versions added stock when saved. Those keep
      // their stock in step with the edited lines; new orders never add stock.
      final prevMoves = await txn.query('stock_moves',
          where: "business_id = ? AND ref_type = 'purchase_order' AND ref_id = ?",
          whereArgs: [bizId, order.id]);
      for (final m in prevMoves) {
        final pid = m['product_id'] as int?;
        final change = (m['change_qty'] as num?)?.toDouble() ?? 0.0;
        if (pid != null && change > 0) {
          final pRows = await txn.query('products', where: 'id = ?', whereArgs: [pid], limit: 1);
          if (pRows.isNotEmpty) {
            final curStock = (pRows.first['stock'] as num?)?.toDouble() ?? 0.0;
            await txn.update('products', {'stock': curStock - change}, where: 'id = ?', whereArgs: [pid]);
          }
        }
      }
      final applyLegacyStock = legacyStock ?? prevMoves.isNotEmpty;
      await txn.delete('stock_moves',
          where: "business_id = ? AND ref_type = 'purchase_order' AND ref_id = ?",
          whereArgs: [bizId, order.id]);

      await txn.delete('purchase_order_items', where: 'order_id = ?', whereArgs: [order.id]);
      for (final line in order.lines) {
        final lineTaxable = line.taxable > 0 ? line.taxable : (line.price * line.quantity).round() - line.discount;
        final lineTax = line.tax > 0 ? line.tax : (line.gstRate > 0 ? (lineTaxable * line.gstRate / 100).round() : 0);
        await txn.insert('purchase_order_items', {
          'order_id': order.id,
          'product_id': line.productId,
          'name': line.name,
          'quantity': line.quantity,
          'price': line.price,
          'unit': line.unit,
          'gst_rate': line.gstRate,
          'taxable': lineTaxable,
          'tax': lineTax,
          'discount': line.discount,
          'hsn': line.hsn,
        });

        // Older order that already added stock: keep it in step.
        if (applyLegacyStock && line.productId != null) {
          final prodRows = await txn.query('products', where: 'id = ?', whereArgs: [line.productId], limit: 1);
          if (prodRows.isNotEmpty) {
            final product = prodRows.first;
            final stock = (product['stock'] as num?)?.toDouble() ?? 0;
            final costAvg = (product['cost_average'] as int? ?? 0);
            final oldStock = stock > 0 ? stock : 0.0;
            final purchasePrice = (product['purchase_price'] as num?)?.toInt() ?? line.price;
            final effectiveCostAvg = costAvg > 0 ? costAvg : purchasePrice;
            final totalQty = oldStock + line.quantity;
            final newAvg = totalQty > 0
                ? ((effectiveCostAvg * oldStock + line.price * line.quantity) / totalQty).round()
                : line.price;
            final newStock = stock + line.quantity;

            await txn.update('products', {
              'stock': newStock,
              'purchase_price': line.price,
              'cost_average': newAvg,
            }, where: 'id = ?', whereArgs: [line.productId]);

            await txn.insert('stock_moves', {
              'business_id': bizId,
              'product_id': line.productId,
              'change_qty': line.quantity,
              'qty_after': newStock,
              'move_type': 'purchase_order',
              'ref_type': 'purchase_order',
              'ref_id': order.id,
              'date': order.date,
            });
          }
        }
      }
    });
    await _audit(bizId, action: 'update', entity: 'purchase_order', entityId: order.id!);
    await _enqueueSync(bizId, entity: 'txn_purchase_order', entityId: order.id!, op: 'update');
  }

  Future<int> upsertBankAccount(BankAccount account) async {
    _requirePermission(StaffPermission.banking);
    final db = await _database;
    final bizId = session.businessId!;
    final map = account.toMap()..['business_id'] = bizId;
    if (account.id == null) {
      final id = await db.insert('bank_accounts', map);
      await _syncOpeningBalance(db, bizId, account: 'bank:$id', amount: account.openingBalance, name: account.bankName);
      await _enqueueSync(bizId, entity: 'bank_account', entityId: id, op: 'upsert');
      return id;
    }
    // A changed opening balance is booked as an adjustment, so the balance
    // follows the edit (the original entry is never rewritten).
    final old = await db.query('bank_accounts', columns: ['opening_balance'], where: 'id = ?', whereArgs: [account.id], limit: 1);
    final oldOpening = old.isEmpty ? 0 : ((old.first['opening_balance'] as num?)?.toInt() ?? 0);
    await db.update('bank_accounts', map, where: 'id = ?', whereArgs: [account.id]);
    if (old.isNotEmpty && account.openingBalance != oldOpening) {
      await _syncOpeningBalance(db, bizId,
          account: 'bank:${account.id}', amount: account.openingBalance - oldOpening, name: account.bankName, opening: false);
    }
    await _enqueueSync(bizId, entity: 'bank_account', entityId: account.id!, op: 'upsert');
    return account.id!;
  }

  /// Sends a cash/bank transfer to the other phones. Bank accounts travel by
  /// their global uid, because `bank:3` on this phone is another account there.
  Future<void> _enqueueTransfer(int bizId, {
    required String from,
    required String to,
    required int amount,
    required String date,
    String? note,
    required String kind,
  }) async {
    if (_isRemoteApply) return;
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    Future<String?> bankUid(String account) async {
      final m = RegExp(r'^bank:(\d+)$').firstMatch(account);
      if (m == null) return null;
      final id = int.parse(m.group(1)!);
      final had = await _existingUid(db, 'bank_accounts', id);
      if (had != null) return had;
      // A bank account created before sync covered banks: send it first.
      await _enqueueSync(bizId, entity: 'bank_account', entityId: id, op: 'upsert');
      return _existingUid(db, 'bank_accounts', id);
    }
    final payload = <String, dynamic>{
      'uid': newSyncUid(),
      'kind': kind,
      'from_account': from,
      'to_account': to,
      'from_bank_uid': await bankUid(from),
      'to_bank_uid': await bankUid(to),
      'amount': amount,
      'date': date,
      'note': note,
    };
    await _enqueueSync(bizId, entity: 'txn_transfer', entityId: 0, op: 'create',
        payload: jsonEncode(payload), uid: payload['uid'] as String);
  }

  Future<void> recordBankTransfer({
    required int fromAccountId,
    required int toAccountId,
    required int amount,
    required String date,
    String? note,
  }) async {
    _requirePermission(StaffPermission.banking);
    final db = await _database;
    final bizId = session.businessId!;
    await _enqueueTransfer(bizId, from: 'bank:$fromAccountId', to: 'bank:$toAccountId', amount: amount, date: date, note: note, kind: 'bank');
    await db.transaction((txn) async {
      await txn.insert('ledger', {
        'business_id': bizId,
        'date': date,
        'account': 'bank:$fromAccountId',
        'debit': 0,
        'credit': amount,
        'note': 'Transfer to Bank $toAccountId ${note ?? ''}',
      });
      await txn.insert('ledger', {
        'business_id': bizId,
        'date': date,
        'account': 'bank:$toAccountId',
        'debit': amount,
        'credit': 0,
        'note': 'Transfer from Bank $fromAccountId ${note ?? ''}',
      });
    });
    await _audit(bizId, action: 'transfer', entity: 'bank_transfer',
        after: {'from': 'bank:$fromAccountId', 'to': 'bank:$toAccountId', 'amount': amount, 'date': date, if (note != null) 'note': note});
  }

  Future<void> recordTransfer({
    required String fromAccount,
    required String toAccount,
    required int amount,
    required String date,
    String? note,
  }) async {
    _requirePermission(StaffPermission.banking);
    final db = await _database;
    final bizId = session.businessId!;
    await _enqueueTransfer(bizId, from: fromAccount, to: toAccount, amount: amount, date: date, note: note, kind: 'generic');
    await db.transaction((txn) async {
      await txn.insert('ledger', {
        'business_id': bizId,
        'date': date,
        'account': fromAccount,
        'debit': 0,
        'credit': amount,
        'note': 'Transfer to $toAccount ${note ?? ''}'.trim(),
      });
      await txn.insert('ledger', {
        'business_id': bizId,
        'date': date,
        'account': toAccount,
        'debit': amount,
        'credit': 0,
        'note': 'Transfer from $fromAccount ${note ?? ''}'.trim(),
      });
    });
    await _audit(bizId, action: 'transfer', entity: 'transfer',
        after: {'from': fromAccount, 'to': toAccount, 'amount': amount, 'date': date, if (note != null) 'note': note});
  }

  Future<List<BankAccount>> bankAccounts(int businessId) async {
    final db = await _database;
    final rows = await db.query('bank_accounts', where: 'business_id = ? AND inactive = 0', whereArgs: [businessId]);
    return rows.map(BankAccount.fromMap).toList();
  }

  Future<BankAccount?> getBankAccount(int id) async {
    final db = await _database;
    final rows = await db.query('bank_accounts', where: 'id = ? AND inactive = 0', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    return BankAccount.fromMap(rows.first);
  }

  Future<void> deleteBankAccount(int id) async {
    _requirePermission(StaffPermission.banking);
    final db = await _database;
    await db.update('bank_accounts', {'inactive': 1}, where: 'id = ?', whereArgs: [id]);
    final bizId = session.businessId;
    if (bizId != null) await _enqueueSync(bizId, entity: 'bank_account', entityId: id, op: 'upsert');
  }

  Future<CashBankSummary> getCashAndBankSummary(int businessId) async {
    final db = await _database;
    final cashRows = await db.rawQuery(
      "SELECT COALESCE(SUM(debit - credit), 0) AS balance FROM ledger WHERE business_id = ? AND account = 'cash'",
      [businessId],
    );
    final cashInHand = cashRows.isEmpty ? 0 : (cashRows.first['balance'] as num).toInt();

    final acctRows = await db.query('bank_accounts', where: 'business_id = ? AND inactive = 0', whereArgs: [businessId]);
    final accounts = acctRows.map(BankAccount.fromMap).toList();
    
    final List<BankAccountWithBalance> accountsWithBalance = [];
    int totalBank = 0;

    for (final acc in accounts) {
      final balRows = await db.rawQuery(
        "SELECT COUNT(*) AS count, COALESCE(SUM(debit - credit), 0) AS balance FROM ledger WHERE business_id = ? AND account = ?",
        [businessId, 'bank:${acc.id}'],
      );
      final count = balRows.isEmpty ? 0 : (balRows.first['count'] as num).toInt();
      var bal = balRows.isEmpty ? 0 : (balRows.first['balance'] as num).toInt();
      if (count == 0 && acc.openingBalance != 0) {
        bal = acc.openingBalance;
      }
      accountsWithBalance.add(BankAccountWithBalance(account: acc, currentBalance: bal));
      totalBank += bal;
    }

    final genericBankRows = await db.rawQuery(
      "SELECT COALESCE(SUM(debit - credit), 0) AS balance FROM ledger WHERE business_id = ? AND account = 'bank'",
      [businessId],
    );
    final genericBank = genericBankRows.isEmpty ? 0 : (genericBankRows.first['balance'] as num).toInt();
    totalBank += genericBank;

    final pendingInwardRows = await db.rawQuery(
      "SELECT COALESCE(SUM(amount), 0) AS total FROM cheques WHERE business_id = ? AND type = 'inward' AND status = 'Pending'",
      [businessId],
    );
    final pendingInward = pendingInwardRows.isEmpty ? 0 : (pendingInwardRows.first['total'] as num).toInt();

    final pendingOutwardRows = await db.rawQuery(
      "SELECT COALESCE(SUM(amount), 0) AS total FROM cheques WHERE business_id = ? AND type = 'outward' AND status = 'Pending'",
      [businessId],
    );
    final pendingOutward = pendingOutwardRows.isEmpty ? 0 : (pendingOutwardRows.first['total'] as num).toInt();

    return CashBankSummary(
      totalLiquidAssets: cashInHand + totalBank,
      cashInHand: cashInHand,
      totalBankBalance: totalBank,
      pendingChequesInward: pendingInward,
      pendingChequesOutward: pendingOutward,
      accounts: accountsWithBalance,
      unassignedBankBalance: genericBank,
    );
  }

  Future<List<Cheque>> cheques(int businessId, {String? type, String? status}) async {
    final db = await _database;
    final where = <String>['business_id = ?'];
    final args = <Object?>[businessId];
    if (type != null && type.isNotEmpty && type != 'all') {
      where.add('type = ?');
      args.add(type);
    }
    if (status != null && status.isNotEmpty && status != 'all') {
      where.add('status = ?');
      args.add(status);
    }
    final rows = await db.query(
      'cheques',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'id DESC',
    );
    return rows.map(Cheque.fromMap).toList();
  }

  Future<int> upsertCheque(Cheque cheque) async {
    _requirePermission(StaffPermission.banking);
    final db = await _database;
    final bizId = session.businessId!;
    final map = cheque.toMap()..['business_id'] = bizId;
    if (cheque.id == null) {
      final id = await db.insert('cheques', map);
      if (cheque.status == 'Cleared') {
        await _recordChequeLedger(db, bizId, cheque, id, isClear: true);
      }
      await _audit(bizId, action: 'create', entity: 'cheque', entityId: id, after: {'number': cheque.chequeNumber, 'amount': cheque.amount});
      await _enqueueSync(bizId, entity: 'cheque', entityId: id, op: 'upsert',
          payload: jsonEncode({if (cheque.status == 'Cleared') '_ledger': 'clear'}));
      return id;
    }
    await db.update('cheques', map, where: 'id = ?', whereArgs: [cheque.id]);
    await _audit(bizId, action: 'update', entity: 'cheque', entityId: cheque.id!, after: {'status': cheque.status, 'amount': cheque.amount});
    await _enqueueSync(bizId, entity: 'cheque', entityId: cheque.id!, op: 'upsert');
    return cheque.id!;
  }

  Future<void> updateChequeStatus(int chequeId, String newStatus, {String? bounceReason, String? clearingDate}) async {
    _requirePermission(StaffPermission.banking);
    final db = await _database;
    final bizId = session.businessId!;
    final rows = await db.query('cheques', where: 'id = ?', whereArgs: [chequeId]);
    if (rows.isEmpty) return;
    final chq = Cheque.fromMap(rows.first);
    final oldStatus = chq.status;

    await db.transaction((txn) async {
      await txn.update(
        'cheques',
        {
          'status': newStatus,
          if (bounceReason != null) 'bounce_reason': bounceReason,
          if (clearingDate != null) 'clearing_date': clearingDate,
        },
        where: 'id = ?',
        whereArgs: [chequeId],
      );

      if (oldStatus == 'Pending' && newStatus == 'Cleared') {
        chq.clearingDate = clearingDate;
        await _recordChequeLedger(txn, bizId, chq, chequeId, isClear: true);
      } else if (oldStatus == 'Cleared' && newStatus == 'Bounced') {
        await _recordChequeLedger(txn, bizId, chq, chequeId, isClear: false, isBounce: true, reason: bounceReason);
      }
    });

    await _audit(bizId, action: 'update_status', entity: 'cheque', entityId: chequeId, after: {'status': newStatus, 'bounce_reason': bounceReason});
    // Tell other phones which ledger effect this status change had, so they post
    // exactly the same entries (clearing credits the party; bouncing reverses it).
    final ledgerEffect = (oldStatus == 'Pending' && newStatus == 'Cleared')
        ? 'clear'
        : (oldStatus == 'Cleared' && newStatus == 'Bounced') ? 'bounce' : null;
    await _enqueueSync(bizId, entity: 'cheque', entityId: chequeId, op: 'upsert',
        payload: jsonEncode({if (ledgerEffect != null) '_ledger': ledgerEffect}));
  }

  Future<void> _recordChequeLedger(
    DatabaseExecutor db,
    int bizId,
    Cheque cheque,
    int chequeId, {
    required bool isClear,
    bool isBounce = false,
    String? reason,
  }) async {
    int? resolvedPartyId = cheque.partyId;
    if (resolvedPartyId == null || resolvedPartyId == 0) {
      if (cheque.partyName != null && cheque.partyName!.trim().isNotEmpty) {
        final table = cheque.partyType == 'supplier' ? 'suppliers' : 'customers';
        final match = await db.query(
          table,
          where: 'business_id = ? AND LOWER(TRIM(name)) = LOWER(TRIM(?))',
          whereArgs: [bizId, cheque.partyName!.trim()],
          limit: 1,
        );
        if (match.isNotEmpty) {
          resolvedPartyId = match.first['id'] as int?;
          await db.update('cheques', {'party_id': resolvedPartyId}, where: 'id = ?', whereArgs: [chequeId]);
        }
      }
    }

    final bankAccount = cheque.bankAccountId != null ? 'bank:${cheque.bankAccountId}' : 'bank';
    final partyAccount = cheque.partyType == 'supplier'
        ? (resolvedPartyId != null && resolvedPartyId > 0 ? 'supplier:$resolvedPartyId' : 'supplier:0')
        : (resolvedPartyId != null && resolvedPartyId > 0 ? 'customer:$resolvedPartyId' : 'customer:0');
    final date = cheque.clearingDate ?? cheque.date;

    if (isClear) {
      if (cheque.type == 'inward') {
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': bankAccount,
          'debit': cheque.amount,
          'credit': 0,
          'ref_type': 'cheque_clear',
          'ref_id': chequeId,
          'note': 'Cheque ${cheque.chequeNumber} cleared from ${cheque.partyName ?? 'Party'}',
        });
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': partyAccount,
          'debit': 0,
          'credit': cheque.amount,
          'ref_type': 'cheque_clear',
          'ref_id': chequeId,
          'note': 'Cheque ${cheque.chequeNumber} received & cleared',
        });
      } else {
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': partyAccount,
          'debit': cheque.amount,
          'credit': 0,
          'ref_type': 'cheque_clear',
          'ref_id': chequeId,
          'note': 'Cheque ${cheque.chequeNumber} to ${cheque.partyName ?? 'Supplier'} cleared',
        });
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': bankAccount,
          'debit': 0,
          'credit': cheque.amount,
          'ref_type': 'cheque_clear',
          'ref_id': chequeId,
          'note': 'Cheque ${cheque.chequeNumber} cleared',
        });
      }
    } else if (isBounce) {
      if (cheque.type == 'inward') {
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': partyAccount,
          'debit': cheque.amount,
          'credit': 0,
          'ref_type': 'cheque_bounce',
          'ref_id': chequeId,
          'note': 'BOUNCE REVERSAL: Cheque ${cheque.chequeNumber} (${reason ?? 'Insufficient Funds'})',
        });
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': bankAccount,
          'debit': 0,
          'credit': cheque.amount,
          'ref_type': 'cheque_bounce',
          'ref_id': chequeId,
          'note': 'BOUNCE REVERSAL: Cheque ${cheque.chequeNumber}',
        });
      } else {
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': bankAccount,
          'debit': cheque.amount,
          'credit': 0,
          'ref_type': 'cheque_bounce',
          'ref_id': chequeId,
          'note': 'BOUNCE REVERSAL: Cheque ${cheque.chequeNumber}',
        });
        await db.insert('ledger', {
          'business_id': bizId,
          'date': date,
          'account': partyAccount,
          'debit': 0,
          'credit': cheque.amount,
          'ref_type': 'cheque_bounce',
          'ref_id': chequeId,
          'note': 'BOUNCE REVERSAL: Cheque ${cheque.chequeNumber} (${reason ?? 'Bounce'})',
        });
      }
    }
  }

  Future<void> _enrichOrderLines(DatabaseExecutor db, List<InvoiceLine> lines) async {
    for (final l in lines) {
      if (l.taxable == 0 && l.price > 0) {
        l.taxable = (l.price * l.quantity).round() - l.discount;
      }
      if (l.productId != null && (l.hsn == null || l.unit == null || l.gstRate == 0)) {
        final pRows = await db.query('products', columns: ['hsn', 'unit', 'gst_rate'], where: 'id = ?', whereArgs: [l.productId], limit: 1);
        if (pRows.isNotEmpty) {
          l.hsn ??= pRows.first['hsn'] as String?;
          l.unit ??= pRows.first['unit'] as String?;
          if (l.gstRate == 0 && (pRows.first['gst_rate'] as num?) != null) {
            l.gstRate = (pRows.first['gst_rate'] as num).toDouble();
          }
        }
      }
      if (l.tax == 0 && l.gstRate > 0) {
        l.tax = (l.taxable * (l.gstRate / 100)).round();
      }
    }
  }

  Future<SalesOrder?> salesOrder(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('sales_orders',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    if (rows.isEmpty) return null;
    final order = SalesOrder.fromMap(rows.first);
    final items = await db.query('sales_order_items',
        where: 'order_id = ?', whereArgs: [id], orderBy: 'id ASC');
    order.lines = items.map(InvoiceLine.fromMap).toList();
    await _enrichOrderLines(db, order.lines);
    return order;
  }

  Future<PurchaseOrder?> purchaseOrder(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('purchase_orders',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    if (rows.isEmpty) return null;
    final po = PurchaseOrder.fromMap(rows.first);
    final items = await db.query('purchase_order_items',
        where: 'order_id = ?', whereArgs: [id], orderBy: 'id ASC');
    po.lines = items.map(InvoiceLine.fromMap).toList();
    await _enrichOrderLines(db, po.lines);
    return po;
  }

  Future<List<SalesOrder>> salesOrders(int businessId) async {
    final db = await _database;
    final rows = await db.query('sales_orders',
        where: 'business_id = ?', whereArgs: [businessId],
        orderBy: 'date DESC, id DESC');
    final orders = rows.map(SalesOrder.fromMap).toList();
    for (final o in orders) {
      if (o.id != null) {
        final items = await db.query('sales_order_items',
            where: 'order_id = ?', whereArgs: [o.id], orderBy: 'id ASC');
        o.lines = items.map(InvoiceLine.fromMap).toList();
        await _enrichOrderLines(db, o.lines);
      }
    }
    return orders;
  }

  Future<void> deleteSalesOrder(int businessId, int orderId) async {
    _requirePermission(StaffPermission.salesDelete);
    final db = await _database;
    String? syncedUid;
    try {
      await AppDatabase.ensureSyncSchema(db);
      syncedUid = await _existingUid(db, 'sales_orders', orderId);
    } catch (e) { ErrorReporter.report(e, where: 'Sales order: sync id'); }
    await db.transaction((txn) async {
      await txn.delete('sales_order_items', where: 'order_id = ?', whereArgs: [orderId]);
      await txn.delete('sales_orders', where: 'business_id = ? AND id = ?', whereArgs: [businessId, orderId]);
    });
    await _audit(businessId, action: 'delete', entity: 'sales_order', entityId: orderId);
    if (syncedUid != null) {
      await _enqueueSync(businessId, entity: 'txn_sales_order', entityId: orderId, op: 'delete', uid: syncedUid);
    }
  }

  Future<List<PurchaseOrder>> purchaseOrders(int businessId) async {
    final db = await _database;
    final rows = await db.query('purchase_orders',
        where: 'business_id = ?', whereArgs: [businessId],
        orderBy: 'date DESC, id DESC');
    final orders = rows.map(PurchaseOrder.fromMap).toList();
    for (final o in orders) {
      if (o.id != null) {
        final items = await db.query('purchase_order_items',
            where: 'order_id = ?', whereArgs: [o.id], orderBy: 'id ASC');
        o.lines = items.map(InvoiceLine.fromMap).toList();
        await _enrichOrderLines(db, o.lines);
      }
    }
    return orders;
  }

  Future<void> deletePurchaseOrder(int businessId, int orderId) async {
    _requirePermission(StaffPermission.purchasesDelete);
    final db = await _database;
    String? syncedUid;
    try {
      await AppDatabase.ensureSyncSchema(db);
      syncedUid = await _existingUid(db, 'purchase_orders', orderId);
    } catch (e) { ErrorReporter.report(e, where: 'Purchase order: sync id'); }
    await db.transaction((txn) async {
      // Older orders added stock when saved. Deleting one that was never
      // converted takes that stock back; once converted to a bill the goods
      // have arrived, so the stock stays.
      final statusRows = await txn.query('purchase_orders',
          columns: ['status'], where: 'business_id = ? AND id = ?', whereArgs: [businessId, orderId], limit: 1);
      final converted = statusRows.isNotEmpty && (statusRows.first['status'] as String?) == 'Converted';
      final prevMoves = converted
          ? const <Map<String, Object?>>[]
          : await txn.query('stock_moves',
              where: "business_id = ? AND ref_type = 'purchase_order' AND ref_id = ?",
              whereArgs: [businessId, orderId]);
      for (final m in prevMoves) {
        final pid = m['product_id'] as int?;
        final change = (m['change_qty'] as num?)?.toDouble() ?? 0.0;
        if (pid != null && change > 0) {
          final pRows = await txn.query('products', where: 'id = ?', whereArgs: [pid], limit: 1);
          if (pRows.isNotEmpty) {
            final curStock = (pRows.first['stock'] as num?)?.toDouble() ?? 0.0;
            await txn.update('products', {'stock': curStock - change}, where: 'id = ?', whereArgs: [pid]);
          }
        }
      }
      await txn.delete('stock_moves',
          where: "business_id = ? AND ref_type = 'purchase_order' AND ref_id = ?",
          whereArgs: [businessId, orderId]);

      await txn.delete('purchase_order_items', where: 'order_id = ?', whereArgs: [orderId]);
      await txn.delete('purchase_orders', where: 'business_id = ? AND id = ?', whereArgs: [businessId, orderId]);
    });
    await _audit(businessId, action: 'delete', entity: 'purchase_order', entityId: orderId);
    // Only a PO other phones received can be removed there.
    if (syncedUid != null) {
      await _enqueueSync(businessId, entity: 'txn_purchase_order', entityId: orderId, op: 'delete', uid: syncedUid);
    }
  }

  Future<DeliveryChallan?> deliveryChallan(int businessId, int id) async {
    final db = await _database;
    final rows = await db.query('delivery_challans',
        where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1);
    if (rows.isEmpty) return null;
    final dc = DeliveryChallan.fromMap(rows.first);
    final items = await db.query('delivery_challan_items',
        where: 'challan_id = ?', whereArgs: [id], orderBy: 'id ASC');
    dc.lines = items.map((m) => InvoiceLine(
      productId: m['product_id'] as int?,
      name: m['name'] as String? ?? '',
      quantity: (m['quantity'] as num?)?.toDouble() ?? 1,
      price: (m['price'] as num?)?.toInt() ?? 0,
      unit: m['unit'] as String?,
    )).toList();
    return dc;
  }

  Future<List<DeliveryChallan>> deliveryChallansForInvoice(int businessId, int invoiceId) async {
    final db = await _database;
    final rows = await db.query('delivery_challans',
        where: 'business_id = ? AND invoice_id = ?',
        whereArgs: [businessId, invoiceId],
        orderBy: 'id DESC');
    final list = <DeliveryChallan>[];
    for (final row in rows) {
      final dc = DeliveryChallan.fromMap(row);
      final items = await db.query('delivery_challan_items',
          where: 'challan_id = ?', whereArgs: [dc.id], orderBy: 'id ASC');
      dc.lines = items.map((m) => InvoiceLine(
        productId: m['product_id'] as int?,
        name: m['name'] as String? ?? '',
        quantity: (m['quantity'] as num?)?.toDouble() ?? 1,
        price: (m['price'] as num?)?.toInt() ?? 0,
        unit: m['unit'] as String?,
      )).toList();
      list.add(dc);
    }
    return list;
  }

  Future<List<DeliveryChallan>> allDeliveryChallans(int businessId) async {
    final db = await _database;
    final rows = await db.query('delivery_challans',
        where: 'business_id = ?', whereArgs: [businessId], orderBy: 'date DESC, id DESC');
    final list = <DeliveryChallan>[];
    for (final row in rows) {
      final dc = DeliveryChallan.fromMap(row);
      final items = await db.query('delivery_challan_items',
          where: 'challan_id = ?', whereArgs: [dc.id], orderBy: 'id ASC');
      dc.lines = items.map((m) => InvoiceLine(
        productId: m['product_id'] as int?,
        name: m['name'] as String? ?? '',
        quantity: (m['quantity'] as num?)?.toDouble() ?? 1,
        price: (m['price'] as num?)?.toInt() ?? 0,
        unit: m['unit'] as String?,
      )).toList();
      list.add(dc);
    }
    return list;
  }

  Future<void> deleteDeliveryChallan(int businessId, int id) async {
    _requirePermission(StaffPermission.salesDelete);
    final db = await _database;
    String? syncedUid;
    try {
      await AppDatabase.ensureSyncSchema(db);
      syncedUid = await _existingUid(db, 'delivery_challans', id);
    } catch (e) { ErrorReporter.report(e, where: 'Delivery challan: sync id'); }
    await db.transaction((txn) async {
      await txn.delete('delivery_challan_items', where: 'challan_id = ?', whereArgs: [id]);
      await txn.delete('delivery_challans', where: 'business_id = ? AND id = ?', whereArgs: [businessId, id]);
    });
    await _audit(businessId, action: 'delete', entity: 'delivery_challan', entityId: id);
    if (syncedUid != null) {
      await _enqueueSync(businessId, entity: 'txn_challan', entityId: id, op: 'delete', uid: syncedUid);
    }
  }

  Future<List<SalesOrder>> allSalesOrders(int businessId) async {
    final db = await _database;
    final rows = await db.query('sales_orders', where: 'business_id = ?', whereArgs: [businessId], orderBy: 'date DESC, id DESC');
    return rows.map(SalesOrder.fromMap).toList();
  }

  Future<List<PurchaseOrder>> allPurchaseOrders(int businessId) async {
    final db = await _database;
    final rows = await db.query('purchase_orders', where: 'business_id = ?', whereArgs: [businessId], orderBy: 'date DESC, id DESC');
    return rows.map(PurchaseOrder.fromMap).toList();
  }

  Future<int> convertQuotationToInvoice(int quotationId, {String? invoiceNumber}) async {
    final db = await _database;
    final bizId = session.businessId!;
    final q = await quotation(bizId, quotationId);
    if (q == null) throw StateError('Quotation not found');
    if (q.status == 'Converted') throw StateError('Quotation has already been converted to an invoice.');
    final biz = await getBusiness(bizId);
    if (biz == null) throw StateError('Business not found');

    Customer? cust;
    if (q.customerId != null) {
      cust = await customer(bizId, q.customerId!);
    }

    final number = invoiceNumber ?? await nextInvoiceNumber(bizId, biz.invoicePrefix);

    final lineInputs = q.lines.map((l) => LineCalcInput(
      quantity: l.quantity,
      price: l.price,
      discountPercent: l.discountPercent,
      gstRate: l.gstRate,
      taxIncluded: false,
    )).toList();

    final quoteResult = BillingEngine.calculateQuote(
      lines: lineInputs,
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: biz.taxRegistered,
      businessTaxRegistered: biz.taxRegistered,
      businessState: biz.state,
      customerState: cust?.state,
    );

    if (cust != null && cust.creditLimit > 0) {
      final curBal = await customerBalance(bizId, cust.id!);
      final newTotal = curBal + quoteResult.total.paise;
      if (newTotal > cust.creditLimit) {
        throw StateError('Cannot convert: Customer credit limit of ₹${cust.creditLimit ~/ 100} exceeded (Outstanding: ₹${curBal ~/ 100}, Invoice: ₹${quoteResult.total.paise ~/ 100}).');
      }
    }

    final invoiceLines = <InvoiceLine>[];
    for (final l in q.lines) {
      String? hsn = l.hsn;
      if (hsn == null && l.productId != null) {
        final pRows = await db.query('products', where: 'id = ?', whereArgs: [l.productId], limit: 1);
        if (pRows.isNotEmpty) {
          hsn = pRows.first['hsn'] as String?;
        }
      }
      final lineTaxable = l.taxable > 0 ? l.taxable : (l.price * l.quantity).round();
      final lineTax = l.tax > 0 ? l.tax : (lineTaxable * l.gstRate / 100).round();
      invoiceLines.add(l.copyWith(
        hsn: hsn,
        taxable: lineTaxable,
        tax: lineTax,
      ));
    }

    final invoiceId = await finalizeSale(
      businessId: bizId,
      number: number,
      customerId: q.customerId,
      customerName: q.customerName ?? 'Walk-in',
      billingAddress: cust?.billingAddress ?? cust?.address,
      customerPhone: cust?.phone,
      customerGstin: cust?.gstin,
      date: todayIso(),
      dueDate: cust != null && cust.paymentTermsDays > 0
          ? isoDate(DateTime.now().add(Duration(days: cust.paymentTermsDays)))
          : null,
      gstType: quoteResult.intraState ? 'intra' : 'inter',
      quote: quoteResult,
      lines: invoiceLines,
      amountPaid: 0,
      shipToName: cust?.name,
      shipToAddress: cust?.shippingAddress ?? cust?.billingAddress ?? cust?.address,
      shipToState: cust?.state,
      shipToPincode: cust?.pin,
      notes: 'Converted from Quotation ${q.number}',
    );

    await markQuotationConverted(bizId, quotationId, invoiceId);
    return invoiceId;
  }

  Future<int> convertSalesOrderToInvoice(int orderId, {String? invoiceNumber}) async {
    final db = await _database;
    final bizId = session.businessId!;
    final so = await salesOrder(bizId, orderId);
    if (so == null) throw StateError('Sales order not found');
    if (so.status == 'Converted') throw StateError('Sales order has already been converted to an invoice.');
    final biz = await getBusiness(bizId);
    if (biz == null) throw StateError('Business not found');

    Customer? cust;
    if (so.customerId != null) {
      cust = await customer(bizId, so.customerId!);
    }

    final number = invoiceNumber ?? await nextInvoiceNumber(bizId, biz.invoicePrefix);

    final lineInputs = <LineCalcInput>[];
    final invoiceLines = <InvoiceLine>[];

    for (final l in so.lines) {
      double gstRate = 0;
      String? hsn = l.hsn;
      if (l.productId != null) {
        final pRows = await db.query('products', where: 'id = ?', whereArgs: [l.productId], limit: 1);
        if (pRows.isNotEmpty) {
          gstRate = (pRows.first['gst_rate'] as num?)?.toDouble() ?? 0;
          hsn = pRows.first['hsn'] as String? ?? hsn;
        }
      }
      final lineTaxable = (l.price * l.quantity).round();
      final lineTax = (lineTaxable * gstRate / 100).round();
      lineInputs.add(LineCalcInput(
        quantity: l.quantity,
        price: l.price,
        gstRate: gstRate,
      ));
      invoiceLines.add(InvoiceLine(
        productId: l.productId,
        name: l.name,
        quantity: l.quantity,
        price: l.price,
        gstRate: gstRate,
        taxable: lineTaxable,
        tax: lineTax,
        hsn: hsn,
        unit: l.unit,
      ));
    }

    final quoteResult = BillingEngine.calculateQuote(
      lines: lineInputs,
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: biz.taxRegistered,
      businessTaxRegistered: biz.taxRegistered,
      businessState: biz.state,
      customerState: cust?.state,
    );

    if (cust != null && cust.creditLimit > 0) {
      final curBal = await customerBalance(bizId, cust.id!);
      final newTotal = curBal + quoteResult.total.paise;
      if (newTotal > cust.creditLimit) {
        throw StateError('Cannot convert: Customer credit limit of ₹${cust.creditLimit ~/ 100} exceeded (Outstanding: ₹${curBal ~/ 100}, Invoice: ₹${quoteResult.total.paise ~/ 100}).');
      }
    }

    final invoiceId = await finalizeSale(
      businessId: bizId,
      number: number,
      customerId: so.customerId,
      customerName: so.customerName ?? 'Walk-in',
      billingAddress: cust?.billingAddress ?? cust?.address,
      customerPhone: cust?.phone,
      customerGstin: cust?.gstin,
      date: todayIso(),
      dueDate: so.dueDate ?? (cust != null && cust.paymentTermsDays > 0
          ? isoDate(DateTime.now().add(Duration(days: cust.paymentTermsDays)))
          : null),
      gstType: quoteResult.intraState ? 'intra' : 'inter',
      quote: quoteResult,
      lines: invoiceLines,
      amountPaid: 0,
      shipToName: so.customerName ?? cust?.name,
      shipToAddress: cust?.shippingAddress ?? cust?.billingAddress ?? cust?.address,
      shipToState: cust?.state,
      shipToPincode: cust?.pin,
      notes: 'Converted from Sales Order ${so.number}',
    );

    await db.update('sales_orders', {
      'status': 'Converted',
      'notes': 'Converted to Invoice ID: $invoiceId'
    }, where: 'business_id = ? AND id = ?', whereArgs: [bizId, orderId]);
    await _enqueueSync(bizId, entity: 'txn_sales_order', entityId: orderId, op: 'upsert');

    return invoiceId;
  }

  Future<int> convertDeliveryChallanToInvoice(int challanId, {String? invoiceNumber}) async {
    final db = await _database;
    final bizId = session.businessId!;
    final dc = await deliveryChallan(bizId, challanId);
    if (dc == null) throw StateError('Delivery challan not found');
    if (dc.status == 'Converted') throw StateError('Delivery challan has already been converted to an invoice.');
    final biz = await getBusiness(bizId);
    if (biz == null) throw StateError('Business not found');

    Customer? cust;
    if (dc.customerId != null) {
      cust = await customer(bizId, dc.customerId!);
    }

    final number = invoiceNumber ?? await nextInvoiceNumber(bizId, biz.invoicePrefix);

    final lineInputs = <LineCalcInput>[];
    final invoiceLines = <InvoiceLine>[];

    for (final l in dc.lines) {
      int price = l.price;
      double gstRate = 0;
      String? hsn = l.hsn;
      if (l.productId != null) {
        final pRows = await db.query('products', where: 'id = ?', whereArgs: [l.productId], limit: 1);
        if (pRows.isNotEmpty) {
          if (price <= 0) {
            price = (pRows.first['sale_price'] as num?)?.toInt() ?? 0;
          }
          gstRate = (pRows.first['gst_rate'] as num?)?.toDouble() ?? 0;
          hsn = pRows.first['hsn'] as String? ?? hsn;
        }
      }
      final lineTaxable = (price * l.quantity).round();
      final lineTax = (lineTaxable * gstRate / 100).round();
      lineInputs.add(LineCalcInput(
        quantity: l.quantity,
        price: price,
        gstRate: gstRate,
      ));
      invoiceLines.add(InvoiceLine(
        productId: l.productId,
        name: l.name,
        quantity: l.quantity,
        price: price,
        gstRate: gstRate,
        taxable: lineTaxable,
        tax: lineTax,
        hsn: hsn,
        unit: l.unit,
      ));
    }

    final quoteResult = BillingEngine.calculateQuote(
      lines: lineInputs,
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: biz.taxRegistered,
      businessTaxRegistered: biz.taxRegistered,
      businessState: biz.state,
      customerState: cust?.state,
    );

    if (cust != null && cust.creditLimit > 0) {
      final curBal = await customerBalance(bizId, cust.id!);
      final newTotal = curBal + quoteResult.total.paise;
      if (newTotal > cust.creditLimit) {
        throw StateError('Cannot convert: Customer credit limit of ₹${cust.creditLimit ~/ 100} exceeded (Outstanding: ₹${curBal ~/ 100}, Invoice: ₹${quoteResult.total.paise ~/ 100}).');
      }
    }

    final invoiceId = await finalizeSale(
      businessId: bizId,
      number: number,
      customerId: dc.customerId,
      customerName: dc.customerName ?? 'Walk-in',
      billingAddress: cust?.billingAddress ?? cust?.address,
      customerPhone: cust?.phone,
      customerGstin: cust?.gstin,
      date: todayIso(),
      dueDate: cust != null && cust.paymentTermsDays > 0
          ? isoDate(DateTime.now().add(Duration(days: cust.paymentTermsDays)))
          : null,
      gstType: quoteResult.intraState ? 'intra' : 'inter',
      quote: quoteResult,
      lines: invoiceLines,
      amountPaid: 0,
      shipToName: dc.customerName ?? cust?.name,
      shipToAddress: dc.address ?? cust?.shippingAddress ?? cust?.billingAddress ?? cust?.address,
      shipToState: cust?.state,
      shipToPincode: cust?.pin,
      vehicleNumber: dc.vehicleNo,
      notes: 'Converted from Delivery Challan ${dc.number}',
    );

    await db.update('delivery_challans', {
      'status': 'Converted',
    }, where: 'business_id = ? AND id = ?', whereArgs: [bizId, challanId]);
    await _enqueueSync(bizId, entity: 'txn_challan', entityId: challanId, op: 'upsert');

    return invoiceId;
  }

  Future<int> convertPurchaseOrderToPurchase(int orderId) async {
    final db = await _database;
    final bizId = session.businessId!;
    final po = await purchaseOrder(bizId, orderId);
    if (po == null) throw StateError('Purchase order not found');
    if (po.status == 'Converted') throw StateError('Purchase order has already been converted to a purchase bill.');
    // Orders saved by older app versions already added their stock.
    final oldMoves = await db.query('stock_moves',
        columns: ['id'],
        where: "business_id = ? AND ref_type = 'purchase_order' AND ref_id = ?",
        whereArgs: [bizId, orderId],
        limit: 1);
    final stockAlreadyAdded = oldMoves.isNotEmpty;
    await AppDatabase.ensureSyncSchema(db);
    final poUid = await _ensureRowUid(db, 'purchase_orders', orderId);

    final items = <(int?, String, double, int, double)>[];
    for (final l in po.lines) {
      double gstRate = 0;
      if (l.productId != null) {
        final pRows = await db.query('products', where: 'id = ?', whereArgs: [l.productId], limit: 1);
        if (pRows.isNotEmpty) {
          gstRate = (pRows.first['gst_rate'] as num?)?.toDouble() ?? 0;
        }
      }
      items.add((l.productId, l.name, l.quantity, l.price, gstRate));
    }

    final purchaseId = await createPurchase(
      businessId: bizId,
      supplierId: po.supplierId,
      supplierName: po.supplierName ?? 'Direct vendor',
      date: todayIso(),
      items: items,
      amountPaid: 0,
      notes: 'Converted from Purchase Order ${po.number}',
      isConvertedFromPO: true,
      poStockAlreadyAdded: stockAlreadyAdded,
      // One order makes one bill, even if Convert runs twice.
      requestUid: poUid == null ? null : '$poUid-bill',
    );

    await db.update('purchase_orders', {
      'status': 'Converted',
      'notes': 'Converted to Purchase ID: $purchaseId'
    }, where: 'business_id = ? AND id = ?', whereArgs: [bizId, orderId]);
    await _enqueueSync(bizId, entity: 'txn_purchase_order', entityId: orderId, op: 'update');

    return purchaseId;
  }

  Future<void> recordStockTransfer({
    required int productId,
    required double quantity,
    required String fromLocation,
    required String toLocation,
    required String date,
  }) async {
    _requirePermission(StaffPermission.itemsManage);
    final db = await _database;
    final bizId = session.businessId!;
    await db.transaction((txn) async {
      await txn.insert('stock_moves', {
        'business_id': bizId,
        'product_id': productId,
        'change_qty': -quantity,
        'move_type': 'transfer_out',
        'note': 'Transfer from $fromLocation to $toLocation',
        'date': date,
      });
      await txn.insert('stock_moves', {
        'business_id': bizId,
        'product_id': productId,
        'change_qty': quantity,
        'move_type': 'transfer_in',
        'note': 'Transfer from $fromLocation to $toLocation',
        'date': date,
      });
    });
  }

  Future<void> upsertUnitConversion(UnitConversion conv) async {
    final db = await _database;
    final bizId = session.businessId!;
    final map = conv.toMap()..['business_id'] = bizId;
    if (conv.id == null) {
      await db.insert('unit_conversions', map);
    } else {
      await db.update('unit_conversions', map, where: 'id = ?', whereArgs: [conv.id]);
    }
  }

  Future<void> upsertBatch(Batch batch) async {
    final db = await _database;
    final bizId = session.businessId!;
    final map = batch.toMap()..['business_id'] = bizId;
    if (batch.id == null) {
      await db.insert('batches', map);
    } else {
      await db.update('batches', map, where: 'id = ?', whereArgs: [batch.id]);
    }
  }

  Future<void> upsertSerialNumber(SerialNumber sn) async {
    final db = await _database;
    final bizId = session.businessId!;
    final map = sn.toMap()..['business_id'] = bizId;
    if (sn.id == null) {
      // Check for duplicate serial
      final check = await db.query('serial_numbers', where: 'business_id = ? AND serial_number = ?', whereArgs: [bizId, sn.serialNumber], limit: 1);
      if (check.isNotEmpty) throw StateError('Serial Number already exists');
      await db.insert('serial_numbers', map);
    } else {
      await db.update('serial_numbers', map, where: 'id = ?', whereArgs: [sn.id]);
    }
  }

  Future<List<SearchResult>> globalSearch(int businessId, String query) async {
    if (query.trim().isEmpty) return [];
    final db = await _database;
    final List<SearchResult> results = [];
    final q = '%$query%';

    final custs = await db.query('customers',
        where: 'business_id = ? AND (name LIKE ? OR phone LIKE ?)',
        whereArgs: [businessId, q, q], limit: 5);
    results.addAll(custs.map((r) => SearchResult(
        type: 'customer', id: r['id'] as int, title: r['name'] as String, subtitle: r['phone'] as String?)));

    final prods = await db.query('products',
        where: 'business_id = ? AND (name LIKE ? OR sku LIKE ? OR barcode LIKE ?)',
        whereArgs: [businessId, q, q, q], limit: 5);
    results.addAll(prods.map((r) => SearchResult(
        type: 'product', id: r['id'] as int, title: r['name'] as String, subtitle: 'Stock: ${r['stock']}')));

    final invs = await db.query('invoices',
        where: 'business_id = ? AND (number LIKE ? OR customer_name LIKE ?)',
        whereArgs: [businessId, q, q], limit: 5);
    results.addAll(invs.map((r) => SearchResult(
        type: 'invoice', id: r['id'] as int, title: r['number'] as String, subtitle: r['customer_name'] as String?, amount: r['total'] as int?)));

    return results;
  }

  Future<Map<String, int>> balanceSheet(int businessId) async {
    final db = await _database;
    final Map<String, int> sheet = {};
    Future<int> one(String sql, [List<Object?>? extra]) async {
      final r = await db.rawQuery(sql, [businessId, ...?extra]);
      return (r.first['s'] as num?)?.toInt() ?? 0;
    }

    // ---- Assets
    sheet['cash'] = await one("SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND account = 'cash'");
    // Named bank accounts post to bank:<id>; include them with the generic bank.
    sheet['bank'] = await one("SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND (account = 'bank' OR account LIKE 'bank:%')");
    // Per party: a customer who owes you is an asset; a customer who paid in
    // advance is money you owe them (liability). Same the other way for suppliers.
    const perParty = 'SELECT account, SUM(debit - credit) AS bal FROM ledger WHERE business_id = ? AND account LIKE ? GROUP BY account';
    var receivables = 0, customerAdvances = 0, payables = 0, supplierAdvances = 0;
    for (final r in await db.rawQuery(perParty, [businessId, 'customer:%'])) {
      final bal = (r['bal'] as num?)?.toInt() ?? 0;
      if (bal > 0) receivables += bal; else customerAdvances -= bal;
    }
    for (final r in await db.rawQuery(perParty, [businessId, 'supplier:%'])) {
      final bal = (r['bal'] as num?)?.toInt() ?? 0; // debit - credit
      if (bal < 0) payables -= bal; else supplierAdvances += bal;
    }
    sheet['receivables'] = receivables;
    sheet['supplierAdvances'] = supplierAdvances;
    sheet['stock'] = await one(
        "SELECT COALESCE(SUM(MAX(stock, 0) * CASE WHEN cost_average > 0 THEN cost_average ELSE purchase_price END), 0) AS s "
        "FROM products WHERE business_id = ? AND COALESCE(inactive, 0) = 0");

    // ---- GST: tax collected on sales minus input credit on purchases.
    final gstOutput = await one("SELECT COALESCE(SUM(credit - debit), 0) AS s FROM ledger WHERE business_id = ? AND account = 'gst:output'");
    final gstInput = await one(
        "SELECT COALESCE(SUM(pi.tax), 0) AS s FROM purchase_items pi JOIN expenses e ON e.id = pi.purchase_id "
        "WHERE e.business_id = ? AND (e.cancelled_at IS NULL OR e.cancelled_at = '')");
    final gstNet = gstOutput - gstInput;
    sheet['gstPayable'] = gstNet > 0 ? gstNet : 0;
    sheet['gstCredit'] = gstNet < 0 ? -gstNet : 0;
    sheet['tcsPayable'] = await one("SELECT COALESCE(SUM(credit - debit), 0) AS s FROM ledger WHERE business_id = ? AND account = 'tax:tcs'");

    sheet['totalAssets'] = sheet['cash']! + sheet['bank']! + receivables + supplierAdvances + sheet['stock']! + sheet['gstCredit']!;

    // ---- Liabilities
    sheet['payables'] = payables;
    sheet['customerAdvances'] = customerAdvances;
    sheet['totalLiabilities'] = payables + customerAdvances + sheet['gstPayable']! + sheet['tcsPayable']!;

    // ---- Owner's equity (capital + profits kept in the business)
    sheet['equity'] = sheet['totalAssets']! - sheet['totalLiabilities']!;

    return sheet;
  }

  Future<Map<String, int>> profitAndLossReport(int businessId, String fromDate, String toDate) async {
    final db = await _database;
    Future<int> sumLedger(String account, {bool isDebit = true}) async {
      final col = isDebit ? 'debit - credit' : 'credit - debit';
      final rows = await db.rawQuery(
          'SELECT COALESCE(SUM($col), 0) AS s FROM ledger WHERE business_id = ? AND account = ? AND date >= ? AND date <= ?',
          [businessId, account, fromDate, toDate]);
      return (rows.first['s'] as num).toInt();
    }

    final sales = await db.rawQuery(
        "SELECT COALESCE(SUM(credit - debit), 0) AS s FROM ledger WHERE business_id = ? AND account = 'income:sales' AND date >= ? AND date <= ?",
        [businessId, fromDate, toDate]);
    final salesReturn = await sumLedger('income:sales_return', isDebit: true);
    final cogs = await sumLedger('cogs', isDebit: true);
    // Delivery / packing and other charges added to bills.
    final otherIncome = await sumLedger('income:charges', isDebit: false);

    final rows = await db.rawQuery(
        "SELECT category, SUM(amount) AS s FROM expenses WHERE business_id = ? AND date >= ? AND date <= ? AND category != 'Purchase' "
        "AND (cancelled_at IS NULL OR cancelled_at = '') GROUP BY category",
        [businessId, fromDate, toDate]);
    final Map<String, int> expenseMap = {};
    int totalExpenses = 0;
    for (final r in rows) {
      final cat = r['category'] as String;
      final amt = (r['s'] as num).toInt();
      expenseMap[cat] = amt;
      totalExpenses += amt;
    }

    final netSales = (sales.first['s'] as num).toInt() - salesReturn;
    final grossProfit = netSales - cogs;
    final netProfit = grossProfit + otherIncome - totalExpenses;

    return {
      'grossSales': (sales.first['s'] as num).toInt(),
      'salesReturn': salesReturn,
      'netSales': netSales,
      'cogs': cogs,
      'grossProfit': grossProfit,
      'otherIncome': otherIncome,
      ...expenseMap,
      'totalExpenses': totalExpenses,
      'netProfit': netProfit,
    };
  }

  Future<List<Payment>> payments(int businessId) async {
    final db = await _database;
    await AppDatabase.ensureVoidColumns(db);
    final rows = await db.query('payments',
        where: "business_id = ? AND (cancelled_at IS NULL OR cancelled_at = '')", whereArgs: [businessId],
        orderBy: 'date DESC, id DESC');
    return rows.map(Payment.fromMap).toList();
  }

  Future<List<Expense>> expenses(int businessId) async {
    final db = await _database;
    await AppDatabase.ensureVoidColumns(db);
    final rows = await db.query('expenses',
        where: "business_id = ? AND (cancelled_at IS NULL OR cancelled_at = '')", whereArgs: [businessId],
        orderBy: 'date DESC, id DESC');
    return rows.map(Expense.fromMap).toList();
  }

  Future<int> partyBalance(int businessId, String partyType, int partyId) async {
    final db = await _database;
    final suffix = partyType == 'customer' ? 'customer:$partyId' : 'supplier:$partyId';
    if (partyType == 'supplier') {
      final rows = await db.rawQuery(
          'SELECT COALESCE(SUM(credit - debit), 0) AS s '
          'FROM ledger WHERE business_id = ? AND account = ?',
          [businessId, suffix]);
      return rows.isEmpty ? 0 : (rows.first['s'] as int);
    }
    final rows = await db.rawQuery(
        'SELECT COALESCE(SUM(debit - credit), 0) AS s '
        'FROM ledger WHERE business_id = ? AND account = ?',
        [businessId, suffix]);
    return rows.isEmpty ? 0 : (rows.first['s'] as int);
  }

  Future<int> customerBalance(int businessId, int customerId) =>
      partyBalance(businessId, 'customer', customerId);

  Future<int> supplierBalance(int businessId, int supplierId) =>
      partyBalance(businessId, 'supplier', supplierId);

  Future<List<LedgerEntry>> partyLedger(int businessId, String partyType, int partyId) async {
    final db = await _database;
    final suffix = partyType == 'customer' ? 'customer:$partyId' : 'supplier:$partyId';
    final rows = await db.query('ledger',
        where: 'business_id = ? AND account = ?', whereArgs: [businessId, suffix],
        orderBy: 'date ASC, id ASC');
    return rows.map(LedgerEntry.fromMap).toList();
  }

  Future<List<LedgerEntry>> accountLedger(
    int businessId,
    String account, {
    DateTime? from,
    DateTime? to,
  }) async {
    final db = await _database;
    final where = <String>['business_id = ?'];
    final args = <Object?>[businessId];

    if (account == 'bank') {
      where.add("(account = 'bank' OR account LIKE 'bank:%')");
    } else {
      where.add('account = ?');
      args.add(account);
    }

    if (from != null) {
      where.add('date >= ?');
      args.add(isoDate(from));
    }
    if (to != null) {
      where.add('date <= ?');
      args.add(isoDate(to));
    }

    final rows = await db.query(
      'ledger',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC, id DESC',
    );
    return rows.map(LedgerEntry.fromMap).toList();
  }

  Future<List<StockMove>> stockMoves(int businessId, int productId) async {
    final db = await _database;
    final rows = await db.query('stock_moves',
        where: 'business_id = ? AND product_id = ?', whereArgs: [businessId, productId],
        orderBy: 'date ASC, id ASC');
    return rows.map(StockMove.fromMap).toList();
  }

  Future<List<AuditEntry>> auditLog(
    int businessId, {
    String? entity,
    int? entityId,
    String? action,
    String? startDate,
    String? endDate,
    int limit = 500,
  }) async {
    final db = await _database;
    final where = <String>['business_id = ?'];
    final args = <Object?>[businessId];

    if (entity != null && entity.trim().isNotEmpty && entity != 'all') {
      where.add('LOWER(entity) = ?');
      args.add(entity.trim().toLowerCase());
    }
    if (entityId != null) {
      where.add('entity_id = ?');
      args.add(entityId);
    }
    if (action != null && action.trim().isNotEmpty && action != 'all') {
      where.add('LOWER(action) = ?');
      args.add(action.trim().toLowerCase());
    }
    if (startDate != null && startDate.isNotEmpty) {
      where.add('timestamp >= ?');
      args.add(startDate);
    }
    if (endDate != null && endDate.isNotEmpty) {
      where.add('timestamp <= ?');
      args.add(endDate);
    }

    final rows = await db.query(
      'audit_log',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map(AuditEntry.fromMap).toList();
  }

  /// Waiting and stuck changes of [businessId] (all businesses when null). A
  /// change is stuck when the server refused it [stuckAfterAttempts] times.
  /// Upload state of the newest queued change for one record: null when nothing
  /// for it is waiting (it reached the cloud), else its status and last error.
  Future<({String status, String? error})?> pendingSyncFor(int businessId, String entity, int entityId) async {
    final db = await _database;
    final rows = await db.query(
      'sync_queue',
      columns: ['status', 'last_error'],
      where: "business_id = ? AND entity = ? AND entity_id = ? AND status != 'synced'",
      whereArgs: [businessId, entity, entityId],
      orderBy: 'id DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (status: rows.first['status']?.toString() ?? 'pending', error: rows.first['last_error']?.toString());
  }

  Future<SyncQueueHealth> syncQueueHealth({int? businessId, int stuckAfterAttempts = 3}) async {
    final db = await _database;
    final where = businessId == null ? '' : ' AND business_id = ?';
    final args = [if (businessId != null) businessId];
    final waiting = await db.rawQuery(
      "SELECT COUNT(*) AS c, MIN(created_at) AS t FROM sync_queue "
      "WHERE status != 'synced' AND NOT (status = 'failed' AND attempts >= ?)$where",
      [stuckAfterAttempts, ...args],
    );
    final stuck = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM sync_queue WHERE status = 'failed' AND attempts >= ?$where",
      [stuckAfterAttempts, ...args],
    );
    final lastErr = await db.rawQuery(
      "SELECT last_error FROM sync_queue WHERE status = 'failed' AND attempts >= ?$where "
      'ORDER BY id DESC LIMIT 1',
      [stuckAfterAttempts, ...args],
    );
    final raw = lastErr.isEmpty ? null : lastErr.first['last_error']?.toString();
    final err = raw?.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    return SyncQueueHealth(
      waiting: (waiting.first['c'] as num?)?.toInt() ?? 0,
      stuck: (stuck.first['c'] as num?)?.toInt() ?? 0,
      oldestWaitingAt: DateTime.tryParse(waiting.first['t']?.toString() ?? ''),
      lastError: err == null || err.isEmpty ? null : (err.length > 200 ? err.substring(0, 200) : err),
    );
  }

  /// When the oldest change still waiting to upload was made (null: none).
  Future<String?> oldestPendingSyncAt({int? businessId}) async {
    final db = await _database;
    final rows = await db.rawQuery(
      'SELECT MIN(created_at) AS t FROM sync_queue WHERE status != ?'
      '${businessId == null ? '' : ' AND business_id = ?'}',
      ['synced', if (businessId != null) businessId],
    );
    final t = rows.isEmpty ? null : rows.first['t'];
    if (t == null) return null;
    final parsed = DateTime.tryParse(t.toString());
    return parsed?.toUtc().toIso8601String();
  }

  Future<int> pendingSyncCount() async {
    final db = await _database;
    final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM sync_queue WHERE status != ?', ['synced']);
    return rows.isEmpty ? 0 : rows.first['c'] as int;
  }

  /// Changes still to send. With [businessId], only that business's: the
  /// cloud session belongs to one business, and another business's changes
  /// (e.g. the demo store's sample data) must never be sent into it.
  Future<List<SyncRecord>> syncQueue({int? businessId}) async {
    final db = await _database;
    final rows = businessId == null
        ? await db.query('sync_queue', orderBy: 'id ASC', where: 'status != ?', whereArgs: ['synced'])
        : await db.query('sync_queue',
            orderBy: 'id ASC', where: 'status != ? AND business_id = ?', whereArgs: ['synced', businessId]);
    return rows.map(SyncRecord.fromMap).toList();
  }

  Future<void> markSyncSuccess(int id) async {
    final db = await _database;
    final attempts = await attemptsFor(id);
    await db.update('sync_queue', {
      'status': 'synced',
      'attempts': attempts + 1,
      'synced_at': timestampNow(),
      'last_error': null,
    }, where: 'id = ?', whereArgs: [id]);
  }

  Future<int> attemptsFor(int id) async {
    final db = await _database;
    final rows = await db.query('sync_queue',
        columns: ['attempts'], where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? 0 : (rows.first['attempts'] as int? ?? 0);
  }

  Future<void> markSyncFailed(int id, String error) async {
    final db = await _database;
    final attempts = await attemptsFor(id);
    await db.update('sync_queue', {
      'status': 'failed',
      'attempts': attempts + 1,
      'last_error': error,
    }, where: 'id = ?', whereArgs: [id]);
  }

  Future<int> resetFailedSyncRecords() async {
    final db = await _database;
    return await db.update('sync_queue', {
      'status': 'pending',
      'attempts': 0,
      'last_error': null,
    }, where: "status != 'synced'");
  }

  Future<String?> resolveSyncPayload(String entity, int entityId) async {
    final db = await _database;
    switch (entity.toLowerCase()) {
      case 'business':
      case 'businesses':
        final rows = await db.query('businesses', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'invoice':
      case 'invoices':
        final rows = await db.query('invoices', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        final inv = Map<String, dynamic>.from(rows.first);
        final itemRows = await db.query('invoice_items', where: 'invoice_id = ?', whereArgs: [entityId]);
        inv['items'] = itemRows.map((it) => Map<String, dynamic>.from(it)).toList();
        return jsonEncode(inv);

      case 'payment':
      case 'payments':
        final rows = await db.query('payments', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'expense':
      case 'expenses':
        final rows = await db.query('expenses', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'product':
      case 'products':
        final rows = await db.query('products', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'customer':
      case 'customers':
        final rows = await db.query('customers', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'supplier':
      case 'suppliers':
        final rows = await db.query('suppliers', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'stock_move':
      case 'stock_moves':
        final rows = await db.query('stock_moves', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'cheque':
      case 'cheques':
        final rows = await db.query('cheques', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'purchase':
      case 'purchases':
        final rows = await db.query('expenses', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      case 'staff':
      case 'staff_members':
        final rows = await db.query('staff_members', where: 'id = ?', whereArgs: [entityId], limit: 1);
        if (rows.isEmpty) return null;
        return jsonEncode(rows.first);

      default:
        return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Multi-device sync: applying changes made on other phones
  //
  // Records are matched by global uid. Bills, payments, purchases and expenses
  // are replayed through the same functions the other phone used (finalizeSale,
  // updateSale, cancelInvoice, recordPayment, createPurchase ...), so stock,
  // ledger, customer balances and reports here end up exactly as there.
  // ---------------------------------------------------------------------------

  static final RegExp _isoDateTime = RegExp(r'^\d{4}-\d{2}-\d{2}T');
  static const Set<String> _remoteDateKeys = {
    'date', 'due_date', 'dueDate', 'po_date', 'poDate', 'expiry_date', 'expiryDate',
    'clearing_date', 'clearingDate',
  };

  /// Server rows carry timestamps ("2026-12-01T00:00:00.000Z"); this app stores
  /// plain days ("2026-12-01") and filters on them, so convert.
  static void _normalizeRemoteDates(Map<String, dynamic> data) {
    for (final key in _remoteDateKeys) {
      final v = data[key];
      if (v is String && _isoDateTime.hasMatch(v)) data[key] = v.substring(0, 10);
    }
  }

  static String? _remoteUid(Map<String, dynamic> data, Object? entityId) {
    final raw = data['uid'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    final id = entityId?.toString().trim();
    if (id != null && id.isNotEmpty && int.tryParse(id) == null) return id;
    return null;
  }

  static bool _isLegacyUid(String? uid) => uid == null || uid.startsWith('L-');

  static String _snakeCase(String key) =>
      key.replaceAllMapped(RegExp(r'[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');

  static String _norm(Object? v) => (v ?? '').toString().trim().toLowerCase();

  Future<Set<String>> _columnsOf(DatabaseExecutor db, String table) async =>
      (await db.rawQuery('PRAGMA table_info($table)')).map((c) => c['name'] as String).toSet();

  /// Remote fields that map onto local columns. Local ids and foreign keys are
  /// never copied: on this phone the same number means a different record.
  Future<Map<String, Object?>> _remoteColumns(
    DatabaseExecutor db,
    String table,
    Map<String, dynamic> data, {
    Set<String> skip = const {},
  }) async {
    final cols = await _columnsOf(db, table);
    final out = <String, Object?>{};
    data.forEach((key, value) {
      final col = cols.contains(key) ? key : _snakeCase(key);
      if (!cols.contains(col)) return;
      // *_id columns are this phone's own row links (customer_id, product_id...)
      // and are mapped separately. upi_id is ordinary data (the shop's UPI ID).
      final isLocalLink = col.endsWith('_id') && col != 'upi_id';
      if (col == 'id' || col == 'business_id' || col == 'uid' || isLocalLink || skip.contains(col)) return;
      if (value is Map || value is List) return;
      if (out.containsKey(col) && key != col) return; // the snake_case field wins over its camelCase twin
      out[col] = value is bool ? (value ? 1 : 0) : value;
    });
    return out;
  }

  /// Local row with this uid, or — when the server merged two copies of an old
  /// record — the row still carrying the alias uid (which is then replaced).
  Future<Map<String, Object?>?> _rowByUid(
    DatabaseExecutor db,
    String table,
    int bizId,
    String? uid,
    String? aliasOf,
  ) async {
    if (uid != null) {
      final rows = await db.query(table, where: 'business_id = ? AND uid = ?', whereArgs: [bizId, uid], limit: 1);
      if (rows.isNotEmpty) return rows.first;
    }
    if (aliasOf != null && aliasOf.isNotEmpty) {
      final rows = await db.query(table, where: 'business_id = ? AND uid = ?', whereArgs: [bizId, aliasOf], limit: 1);
      if (rows.isNotEmpty) {
        if (uid != null) {
          await db.update(table, {'uid': uid}, where: 'id = ?', whereArgs: [rows.first['id']]);
        }
        return rows.first;
      }
    }
    return null;
  }

  Future<void> _adoptUid(DatabaseExecutor db, String table, Map<String, Object?> row, String? uid) async {
    final current = row['uid'] as String?;
    if (uid != null && (current == null || current.isEmpty)) {
      await db.update(table, {'uid': uid}, where: 'id = ?', whereArgs: [row['id']]);
    }
  }

  Future<int?> _localIdForUid(DatabaseExecutor db, String table, int bizId, Object? uid) async {
    final u = uid?.toString().trim();
    if (u == null || u.isEmpty) return null;
    final rows = await db.query(table, columns: ['id'], where: 'business_id = ? AND uid = ?', whereArgs: [bizId, u], limit: 1);
    return rows.isEmpty ? null : rows.first['id'] as int?;
  }

  Future<int?> _localIdByName(DatabaseExecutor db, String table, int bizId, Object? name) async {
    final n = _norm(name);
    if (n.isEmpty) return null;
    final rows = await db.query(table,
        columns: ['id'], where: 'business_id = ? AND LOWER(TRIM(name)) = ?', whereArgs: [bizId, n], limit: 1);
    return rows.isEmpty ? null : rows.first['id'] as int?;
  }

  /// Local customer/supplier for a remote reference: by uid, else by name.
  Future<int?> _localParty(DatabaseExecutor db, String table, int bizId, Object? uid, Object? name) async =>
      await _localIdForUid(db, table, bizId, uid) ?? await _localIdByName(db, table, bizId, name);

  /// Applies one change pulled from the cloud. Throws when it cannot be applied,
  /// so the sync engine can keep it for a retry instead of dropping it.
  Future<void> reconcileRemoteChange(Map<String, dynamic> change) async {
    final entity = (change['entity'] as String? ?? '').toLowerCase();
    final op = (change['op'] as String? ?? 'upsert').toLowerCase();
    final payloadStr = change['payload'] as String?;
    var data = <String, dynamic>{};
    if (payloadStr != null && payloadStr.isNotEmpty) {
      try {
        final decoded = jsonDecode(payloadStr);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {
        return; // not a record payload; nothing to apply
      }
    }

    final bizId = session.businessId;
    if (bizId == null) return;

    // This phone made the change and already has it — unless the server had to
    // adjust it (renumbered a clashing bill, merged two copies of an old record).
    final origin = data['originDevice']?.toString();
    if (origin != null && origin == await syncDeviceId() && data['_serverAdjusted'] != true) return;

    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    _normalizeRemoteDates(data);
    final uid = _remoteUid(data, change['entityId']);
    final aliasOf = data['_uidAliasOf']?.toString();

    await _asRemoteApply(() async {
      switch (entity) {
        case 'customer':
        case 'customers':
          await _applyRemoteParty(db, bizId, 'customers', uid, aliasOf, op, data);
          break;
        case 'supplier':
        case 'suppliers':
          await _applyRemoteParty(db, bizId, 'suppliers', uid, aliasOf, op, data);
          break;
        case 'product':
        case 'products':
          await _applyRemoteProduct(db, bizId, uid, aliasOf, op, data);
          break;
        case 'invoice':
        case 'invoices':
          await _applyRemoteInvoice(db, bizId, uid, aliasOf, op, data);
          break;
        case 'payment':
        case 'payments':
          await _applyRemotePayment(db, bizId, uid, aliasOf, op, data);
          break;
        case 'purchase':
        case 'purchases':
          await _applyRemotePurchase(db, bizId, uid, aliasOf, op, data);
          break;
        case 'expense':
        case 'expenses':
          if ((data['category']?.toString() ?? '') == 'Purchase') {
            await _applyRemotePurchase(db, bizId, uid, aliasOf, op, data);
          } else {
            await _applyRemoteExpense(db, bizId, uid, aliasOf, op, data);
          }
          break;
        case 'business':
        case 'businesses':
          await _applyRemoteBusiness(db, bizId, data);
          break;
        case 'staff':
        case 'staff_member':
        case 'staff_members':
          await _applyRemoteStaff(db, bizId, uid, aliasOf, op, data);
          break;
        case 'bank_account':
        case 'bank_accounts':
          await _applyRemoteBankAccount(db, bizId, uid, aliasOf, op, data);
          break;
        case 'cheque':
        case 'cheques':
          await _applyRemoteCheque(db, bizId, uid, aliasOf, op, data);
          break;
        case 'txn_return':
          await _applyRemoteReturn(db, bizId, uid, op, data);
          break;
        case 'txn_invoice_settings':
          await _applyRemoteInvoiceSettings(db, bizId, data);
          break;
        case 'txn_recycle_bin':
          await _applyRemoteRecycleBin(db, bizId, data);
          break;
        case 'txn_app_lock':
          if (session.businessId == bizId) {
            await session.applySyncedPinHash(data['pin_hash']?.toString());
          }
          break;
        case 'txn_quotation':
        case 'txn_sales_order':
        case 'txn_challan':
          await _applyRemoteDocument(db, bizId, uid, op, data, syncTableFor(entity)!);
          break;
        case 'txn_purchase_order':
          await _applyRemotePurchaseOrder(db, bizId, uid, op, data);
          break;
        case 'txn_transfer':
          await _applyRemoteTransfer(db, bizId, uid, data);
          break;
        default:
          // Stock moves are not applied: each phone derives stock from the bills,
          // purchases and stock adjustments it receives. Other entities are not
          // stored on phones.
          break;
      }
    });
  }

  Future<void> _applyRemoteParty(
    Database db, int bizId, String table, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    if (op == 'delete') return; // the app never deletes customers/suppliers through sync
    final name = (data['name'] ?? '').toString().trim();
    final phone = (data['phone'] ?? '').toString().trim();
    var row = await _rowByUid(db, table, bizId, uid, aliasOf);
    // Same phone AND same name only: two different parties can share a
    // number (family shops, one owner's two firms); merging them made one
    // phone show fewer parties than the other.
    if (row == null && phone.isNotEmpty && name.isNotEmpty) {
      final rows = await db.query(table,
          where: 'business_id = ? AND phone = ? AND LOWER(TRIM(name)) = ?',
          whereArgs: [bizId, phone, name.toLowerCase()],
          limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }
    if (row == null && name.isNotEmpty) {
      final rows = await db.query(table,
          where: "business_id = ? AND LOWER(TRIM(name)) = ? AND (phone IS NULL OR phone = '' OR ? = '')",
          whereArgs: [bizId, name.toLowerCase(), phone],
          limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }

    final values = await _remoteColumns(db, table, data);
    final isSupplier = table == 'suppliers';
    final accountPrefix = isSupplier ? 'supplier' : 'customer';
    if (row != null) {
      final id = row['id'] as int;
      await _adoptUid(db, table, row, uid);
      if (values.isNotEmpty) await db.update(table, values, where: 'id = ?', whereArgs: [id]);
      final oldOpening = (row['opening_balance'] as num?)?.toInt() ?? 0;
      final newOpening = _safeInt(values['opening_balance']) ?? oldOpening;
      if (newOpening != oldOpening) {
        await _syncOpeningBalance(db, bizId, account: '$accountPrefix:$id',
            amount: newOpening - oldOpening, name: name, opening: false, supplierCredit: isSupplier);
      }
    } else {
      if (name.isEmpty) return;
      final id = await db.insert(table, {...values, 'business_id': bizId, 'name': name, 'uid': uid});
      await _syncOpeningBalance(db, bizId, account: '$accountPrefix:$id',
          amount: _safeInt(values['opening_balance']) ?? 0, name: name, supplierCredit: isSupplier);
    }
  }

  Future<void> _applyRemoteProduct(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    if (op == 'delete') return;
    final name = (data['name'] ?? '').toString().trim();
    final sku = (data['sku'] ?? '').toString().trim();
    final barcode = (data['barcode'] ?? '').toString().trim();
    var row = await _rowByUid(db, 'products', bizId, uid, aliasOf);
    if (row == null && sku.isNotEmpty) {
      final rows = await db.query('products', where: 'business_id = ? AND sku = ?', whereArgs: [bizId, sku], limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }
    if (row == null && barcode.isNotEmpty) {
      final rows = await db.query('products', where: 'business_id = ? AND barcode = ?', whereArgs: [bizId, barcode], limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }
    if (row == null && name.isNotEmpty) {
      final rows = await db.query('products',
          where: 'business_id = ? AND LOWER(TRIM(name)) = ?', whereArgs: [bizId, name.toLowerCase()], limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }

    // Stock is never copied as an absolute number (that would erase this phone's
    // own sales); it follows from bills/purchases and explicit stock changes.
    final values = await _remoteColumns(db, 'products', data, skip: const {'stock'});
    final remoteStock = _safeDouble(data['stock']) ?? 0.0;
    final delta = _safeDouble(data['_stockDelta']);

    if (row != null) {
      final id = row['id'] as int;
      await _adoptUid(db, 'products', row, uid);
      if (values.isNotEmpty) await db.update('products', values, where: 'id = ?', whereArgs: [id]);
      final current = (row['stock'] as num?)?.toDouble() ?? 0.0;
      double? next;
      final stockSet = _safeDouble(data['_stockSet']);
      Future<bool> hasOwnUnsentStockChanges() async {
        final pending = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM sync_queue WHERE business_id = ? AND status != 'synced' AND ((entity = 'product' AND entity_id = ?) OR entity IN ('invoice', 'purchase', 'stock_move', 'txn_return', 'txn_purchase_order'))",
          [bizId, id],
        );
        return ((pending.first['c'] as int?) ?? 0) > 0;
      }
      if (stockSet != null && !await hasOwnUnsentStockChanges()) {
        // A stock count from the other phone: take the exact figure.
        if ((stockSet - current).abs() > 1e-9) next = stockSet;
      } else if (delta != null) {
        if (delta.abs() > 1e-9) next = current + delta;
      } else if (data['originDevice'] == null) {
        // Change from an older app version, which only sends absolute stock: keep
        // the previous behaviour (apply it unless this phone has unsynced sales).
        final pending = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM sync_queue WHERE business_id = ? AND status != 'synced' AND ((entity = 'product' AND entity_id = ?) OR entity IN ('invoice', 'purchase', 'stock_move'))",
          [bizId, id],
        );
        if (((pending.first['c'] as int?) ?? 0) == 0 && (remoteStock - current).abs() > 1e-9) next = remoteStock;
      }
      if (next != null) {
        await db.update('products', {'stock': next}, where: 'id = ?', whereArgs: [id]);
        await db.insert('stock_moves', {
          'business_id': bizId,
          'product_id': id,
          'change_qty': next - current,
          'qty_after': next,
          'move_type': 'cloud_delta',
          'ref_type': 'sync',
          'date': todayIso(),
        });
      }
    } else {
      if (name.isEmpty) return;
      final id = await db.insert('products', {...values, 'business_id': bizId, 'name': name, 'stock': remoteStock, 'uid': uid});
      if (remoteStock != 0) {
        await db.insert('stock_moves', {
          'business_id': bizId,
          'product_id': id,
          'change_qty': remoteStock,
          'qty_after': remoteStock,
          'move_type': 'opening',
          'ref_type': 'sync',
          'date': todayIso(),
        });
      }
    }
  }

  QuoteResult _quoteFromRemote(Map<String, dynamic> data) {
    Money m(String a, [String? b]) => Money(_safeInt(data[a] ?? (b == null ? null : data[b])) ?? 0);
    final igst = m('igst');
    return QuoteResult(
      lines: const [],
      subtotal: m('subtotal'),
      itemDiscount: m('discount'),
      invoiceDiscount: Money.zero(),
      taxable: m('taxable'),
      cgst: m('cgst'),
      sgst: m('sgst'),
      igst: igst,
      cess: m('cess'),
      roundOff: m('round_off', 'roundOff'),
      total: m('total'),
      intraState: igst.paise == 0,
      chargesSubtotal: m('chargesSubtotal', 'charges_subtotal'),
      chargesTax: m('chargesTax', 'charges_tax'),
      tcsTotal: m('tcsTotal', 'tcs_total'),
    );
  }

  Future<List<InvoiceLine>> _linesFromRemote(Database db, int bizId, List<dynamic> items) async {
    final lines = <InvoiceLine>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      final it = Map<String, dynamic>.from(raw);
      final name = (it['name'] ?? 'Item').toString();
      final productId = await _localIdForUid(db, 'products', bizId, it['product_uid'] ?? it['productUid']) ??
          await _localIdByName(db, 'products', bizId, name);
      lines.add(InvoiceLine(
        productId: productId,
        name: name,
        hsn: it['hsn']?.toString(),
        gstRate: _safeDouble(it['gst_rate'] ?? it['gstRate']) ?? 0,
        quantity: _safeDouble(it['quantity']) ?? 1.0,
        price: _safeInt(it['price']) ?? 0,
        discount: _safeInt(it['discount']) ?? 0,
        discountPercent: _safeDouble(it['discount_percent'] ?? it['discountPercent']) ?? 0.0,
        taxable: _safeInt(it['taxable']) ?? 0,
        tax: _safeInt(it['tax']) ?? 0,
        unit: it['unit']?.toString(),
      ));
    }
    return lines;
  }

  /// Two phones issued the same bill number while offline. The cloud already
  /// holds the other bill under that number, so this phone's not-yet-accepted
  /// bill moves to the next free number and the change is sent to the cloud.
  Future<String> _nextFreeLocalInvoiceNumber(Database db, int bizId, String base) async {
    var n = 2;
    var candidate = '$base-$n';
    while ((await db.query('invoices',
            columns: ['id'], where: 'business_id = ? AND LOWER(TRIM(number)) = ?', whereArgs: [bizId, candidate.toLowerCase()], limit: 1))
        .isNotEmpty) {
      n++;
      candidate = '$base-$n';
    }
    return candidate;
  }

  Future<bool> _hasUnsyncedChanges(Database db, int bizId, String entity, int id) async {
    final rows = await db.rawQuery(
        "SELECT COUNT(*) AS c FROM sync_queue WHERE business_id = ? AND entity = ? AND entity_id = ? AND status != 'synced'",
        [bizId, entity, id]);
    return ((rows.first['c'] as int?) ?? 0) > 0;
  }

  Future<void> _moveClashingLocalInvoice(Database db, int bizId, Map<String, Object?> clash) async {
    final id = clash['id'] as int;
    final base = (clash['number'] ?? '').toString();
    final candidate = await _nextFreeLocalInvoiceNumber(db, bizId, base);
    await db.update('invoices', {'number': candidate}, where: 'id = ?', whereArgs: [id]);
    await db.update('payments', {'invoice_number': candidate}, where: 'invoice_id = ?', whereArgs: [id]);
    await db.update('serial_numbers', {'sale_ref': candidate}, where: 'sale_ref = ?', whereArgs: [base]);
    await db.insert('audit_log', {
      'business_id': bizId,
      'actor': 'cloud_sync',
      'action': 'renumber_duplicate',
      'entity': 'invoice',
      'entity_id': id,
      'before': jsonEncode({'number': base}),
      'after': jsonEncode({'number': candidate, 'reason': 'Same number was issued on another device'}),
      'timestamp': timestampNow(),
    });
    // This is a change of our own bill: send it (outside remote-apply mode).
    await runZoned(
      () => _enqueueSync(bizId, entity: 'invoice', entityId: id, op: 'update'),
      zoneValues: {_remoteApplyKey: false},
    );
  }

  Future<void> _applyRemoteInvoice(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    if (op == 'delete') return; // bills are cancelled, never deleted
    final number = (data['number'] ?? '').toString().trim();
    if (number.isEmpty) return;
    final customerName = (data['customer_name'] ?? data['customerName'] ?? 'Walk-in Customer').toString();
    final date = (data['date'] ?? todayIso()).toString();

    var row = await _rowByUid(db, 'invoices', bizId, uid, aliasOf);
    if (row == null && _isLegacyUid(uid)) {
      // A bill from before the update: identified by its number, as before.
      final rows = await db.query('invoices',
          where: 'business_id = ? AND LOWER(TRIM(number)) = ?', whereArgs: [bizId, number.toLowerCase()], limit: 1);
      if (rows.isNotEmpty && _isLegacyUid(rows.first['uid'] as String?)) {
        final r = rows.first;
        final sameBill = uid == null ||
            _norm(r['customer_name']) == _norm(customerName) ||
            (r['date']?.toString() ?? '') == date;
        if (sameBill) {
          row = r;
          await _adoptUid(db, 'invoices', r, uid);
        }
      }
    }

    // A different local bill holds the number (two phones issued it offline).
    var localNumber = number;
    final clashes = await db.query('invoices',
        where: 'business_id = ? AND LOWER(TRIM(number)) = ? AND id != ?',
        whereArgs: [bizId, number.toLowerCase(), row?['id'] ?? -1],
        limit: 1);
    if (clashes.isNotEmpty) {
      final clash = clashes.first;
      if (await _hasUnsyncedChanges(db, bizId, 'invoice', clash['id'] as int)) {
        // Ours has not reached the cloud yet; the cloud's bill keeps the number.
        await _moveClashingLocalInvoice(db, bizId, clash);
      } else {
        // Both bills are already in the cloud, which sends a renumbered copy of
        // one of them shortly. Keep both meanwhile under a temporary number.
        localNumber = await _nextFreeLocalInvoiceNumber(db, bizId, number);
      }
    }

    final status = (data['status'] ?? '').toString();
    final remoteCancelled = status.toLowerCase() == 'cancelled';
    // How the sending phone treated money already paid on the cancelled bill.
    // Missing: an older app version, which removed the payment.
    final remoteCancelMoney = switch ((data['paidMoneyOnCancel'] ?? '').toString()) {
      'advance' => 'advance',
      'refund' => 'refund',
      _ => 'legacyRemove',
    };
    final items = data['items'] is List ? data['items'] as List : const [];
    final customerId = await _localParty(db, 'customers', bizId, data['customer_uid'] ?? data['customerUid'], customerName);
    final amountPaid = _safeInt(data['amount_paid'] ?? data['amountPaid']) ?? 0;
    String? s(String a, [String? b]) => (data[a] ?? (b == null ? null : data[b]))?.toString();

    int invoiceId;
    if (row == null) {
      invoiceId = await finalizeSale(
        businessId: bizId,
        number: localNumber,
        customerId: customerId,
        customerName: customerName,
        billingAddress: s('billing_address', 'billingAddress'),
        customerPhone: s('customer_phone', 'customerPhone'),
        customerGstin: s('customer_gstin', 'customerGstin'),
        date: date,
        dueDate: s('due_date', 'dueDate'),
        gstType: s('gst_type', 'gstType') ?? 'gst',
        quote: _quoteFromRemote(data),
        lines: await _linesFromRemote(db, bizId, items),
        paymentMode: s('payment_mode', 'paymentMode'),
        notes: s('notes'),
        // A bill cancelled on a 1.0.21+ phone keeps its payment as an advance
        // (or refund), so it is created with that payment first.
        amountPaid: !remoteCancelled
            ? amountPaid
            : remoteCancelMoney == 'legacyRemove'
                ? 0
                : (_safeInt(data['paidOnCancel']) ?? amountPaid),
        shipToName: s('ship_to_name'),
        shipToAddress: s('ship_to_address'),
        shipToState: s('ship_to_state'),
        shipToPincode: s('ship_to_pincode'),
        placeOfSupply: s('place_of_supply'),
        poNumber: s('po_number'),
        poDate: s('po_date'),
        vehicleNumber: s('vehicle_number'),
        ewayBillNumber: s('eway_bill_number'),
        lrRrNumber: s('lr_rr_number'),
        reverseCharge: (_safeInt(data['reverse_charge']) ?? 0) == 1,
        customFieldsJson: s('custom_fields_json'),
      );
      if (remoteCancelled) {
        await cancelInvoice(bizId, invoiceId,
            paidMoney: remoteCancelMoney, refundMode: data['refundMode']?.toString());
      }
    } else {
      invoiceId = row['id'] as int;
      // Audit trail: this phone's version of the bill is replaced by another device's.
      await db.insert('audit_log', {
        'business_id': bizId,
        'actor': 'cloud_sync',
        'action': 'CONFLICT_RECONCILE',
        'entity': 'invoice',
        'entity_id': invoiceId,
        'before': jsonEncode(row),
        'after': jsonEncode(data),
        'timestamp': timestampNow(),
      });
      final localCancelled = (row['status']?.toString().toLowerCase() ?? '') == 'cancelled';
      if (remoteCancelled) {
        if (!localCancelled) {
          await cancelInvoice(bizId, invoiceId,
              paidMoney: remoteCancelMoney, refundMode: data['refundMode']?.toString());
        }
      } else if (items.isNotEmpty) {
        await updateSale(
          businessId: bizId,
          invoiceId: invoiceId,
          number: localNumber,
          customerId: customerId,
          customerName: customerName,
          billingAddress: s('billing_address', 'billingAddress'),
          customerPhone: s('customer_phone', 'customerPhone'),
          customerGstin: s('customer_gstin', 'customerGstin'),
          date: date,
          dueDate: s('due_date', 'dueDate'),
          gstType: s('gst_type', 'gstType') ?? 'gst',
          quote: _quoteFromRemote(data),
          lines: await _linesFromRemote(db, bizId, items),
          paymentMode: s('payment_mode', 'paymentMode'),
          notes: s('notes'),
          amountPaid: amountPaid,
          shipToName: s('ship_to_name'),
          shipToAddress: s('ship_to_address'),
          shipToState: s('ship_to_state'),
          shipToPincode: s('ship_to_pincode'),
          placeOfSupply: s('place_of_supply'),
          poNumber: s('po_number'),
          poDate: s('po_date'),
          vehicleNumber: s('vehicle_number'),
          ewayBillNumber: s('eway_bill_number'),
          lrRrNumber: s('lr_rr_number'),
          reverseCharge: (_safeInt(data['reverse_charge']) ?? 0) == 1,
          customFieldsJson: s('custom_fields_json'),
        );
      }
      // A change without line items (e.g. e-invoice details) only updates the
      // fields it carries, below; it must never wipe the bill's items.
    }

    // Bring every remaining column (IRN, e-way bill, charges, status, notes ...)
    // to the other phone's values; money columns only when the payload has them.
    final hasTotals = data.containsKey('total');
    final values = await _remoteColumns(db, 'invoices', data, skip: {
      'number',
      if (!hasTotals) ...{'subtotal', 'discount', 'taxable', 'cgst', 'sgst', 'igst', 'cess', 'round_off', 'total', 'amount_paid'},
      if (remoteCancelled) 'amount_paid',
    });
    if (uid != null) values['uid'] = uid;
    if (values.isNotEmpty) await db.update('invoices', values, where: 'id = ?', whereArgs: [invoiceId]);
  }

  Future<void> _applyRemotePayment(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    final amount = _safeInt(data['amount']) ?? 0;
    final date = (data['date'] ?? todayIso()).toString();
    final type = (data['type'] ?? 'in').toString();

    var row = await _rowByUid(db, 'payments', bizId, uid, aliasOf);
    if (row == null && _isLegacyUid(uid) && amount > 0) {
      final rows = await db.query('payments',
          where: "business_id = ? AND amount = ? AND date = ? AND type = ? AND (uid IS NULL OR uid LIKE 'L-%')"
              " AND COALESCE(party_name, '') = ?",
          whereArgs: [bizId, amount, date, type, (data['party_name'] ?? data['partyName'] ?? '').toString()],
          limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }

    if (op == 'delete') {
      if (row == null) return;
      if (data['cancelled'] == true) {
        if ((row['cancelled_at'] as String?)?.isNotEmpty != true) {
          await cancelPayment(bizId, row['id'] as int, reason: data['cancelReason']?.toString());
        }
      } else {
        await deletePayment(bizId, row['id'] as int);
      }
      return;
    }
    if (row != null) {
      await _adoptUid(db, 'payments', row, uid); // payments are never edited, only added or deleted
      return;
    }
    // Payments made inside a bill, purchase or expense arrive with that record.
    final reference = (data['reference'] ?? '').toString();
    if (type == 'expense' || reference == 'initial_sale' || reference == 'initial_purchase' || reference == 'cancel_refund') return;
    if (amount <= 0) return;

    final partyType = (data['party_type'] ?? data['partyType'] ?? 'customer').toString();
    final partyName = (data['party_name'] ?? data['partyName'])?.toString();
    final partyId = partyType == 'customer' || partyType == 'supplier'
        ? await _localParty(db, partyType == 'customer' ? 'customers' : 'suppliers', bizId,
            data['party_uid'] ?? data['partyUid'], partyName)
        : null;

    final invoiceIds = <int>[];
    Future<void> addInvoice(Object? invUid, Object? invNumber) async {
      var id = await _localIdForUid(db, 'invoices', bizId, invUid);
      final number = invNumber?.toString().trim() ?? '';
      if (id == null && number.isNotEmpty) {
        final rows = await db.query('invoices',
            columns: ['id'], where: 'business_id = ? AND LOWER(TRIM(number)) = ?', whereArgs: [bizId, number.toLowerCase()], limit: 1);
        if (rows.isNotEmpty) id = rows.first['id'] as int;
      }
      if (id != null && !invoiceIds.contains(id)) invoiceIds.add(id);
    }

    final allocations = data['allocations'];
    if (allocations is List && allocations.isNotEmpty) {
      for (final a in allocations) {
        if (a is Map) await addInvoice(a['invoice_uid'], a['invoice_number']);
      }
    } else {
      await addInvoice(data['invoice_uid'] ?? data['invoiceUid'], data['invoice_number'] ?? data['invoiceNumber']);
    }

    final newId = await recordPayment(
      businessId: bizId,
      partyType: partyType,
      amount: amount,
      date: date,
      mode: (data['mode'] ?? 'Cash').toString(),
      invoiceIds: invoiceIds.isEmpty ? null : invoiceIds,
      partyId: partyId,
      partyName: partyName,
    );
    if (uid != null) await db.update('payments', {'uid': uid}, where: 'id = ?', whereArgs: [newId]);
  }

  Future<void> _applyRemoteExpense(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    final amount = _safeInt(data['amount']) ?? 0;
    final date = (data['date'] ?? todayIso()).toString();
    final category = (data['category'] ?? 'General').toString();
    var row = await _rowByUid(db, 'expenses', bizId, uid, aliasOf);
    if (row == null && _isLegacyUid(uid)) {
      final rows = await db.query('expenses',
          where: "business_id = ? AND category = ? AND amount = ? AND date = ? AND (uid IS NULL OR uid LIKE 'L-%')",
          whereArgs: [bizId, category, amount, date],
          limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }
    if (op == 'delete') return; // the app has no expense delete
    if (row != null) {
      await _adoptUid(db, 'expenses', row, uid);
      return;
    }
    final newId = await recordExpense(
      businessId: bizId,
      category: category,
      amount: amount,
      mode: (data['mode'] ?? 'Cash').toString(),
      date: date,
      description: data['description']?.toString(),
      vendor: data['vendor']?.toString(),
    );
    if (uid != null) await db.update('expenses', {'uid': uid}, where: 'id = ?', whereArgs: [newId]);
  }

  Future<void> _applyRemotePurchase(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    final date = (data['date'] ?? todayIso()).toString();
    final vendor = (data['supplier_name'] ?? data['supplierName'] ?? data['vendor'] ?? '').toString();
    var row = await _rowByUid(db, 'expenses', bizId, uid, aliasOf);
    if (row == null && _isLegacyUid(uid)) {
      final amount = _safeInt(data['amount']);
      final rows = await db.query('expenses',
          where: "business_id = ? AND category = 'Purchase' AND date = ? AND COALESCE(vendor, '') = ?"
              " AND (uid IS NULL OR uid LIKE 'L-%')",
          whereArgs: [bizId, date, vendor],
          limit: 5);
      for (final r in rows) {
        // Same supplier and day is not enough: two purchases may share both.
        if (amount != null && (r['amount'] as num?)?.toInt() == amount) {
          row = r;
          break;
        }
      }
    }

    if (op == 'delete') {
      if (row == null) return;
      if (data['cancelled'] == true) {
        if ((row['cancelled_at'] as String?)?.isNotEmpty != true) {
          await cancelPurchase(bizId, row['id'] as int, reason: data['cancelReason']?.toString());
        }
      } else {
        await deletePurchase(bizId, row['id'] as int);
      }
      return;
    }

    final items = <(int?, String, double, int, double)>[];
    final rawItems = data['items'];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final it = Map<String, dynamic>.from(raw);
        final name = (it['name'] ?? 'Item').toString();
        final productId = await _localIdForUid(db, 'products', bizId, it['product_uid'] ?? it['productUid']) ??
            await _localIdByName(db, 'products', bizId, name);
        items.add((
          productId,
          name,
          _safeDouble(it['quantity']) ?? 1.0,
          _safeInt(it['price']) ?? 0,
          _safeDouble(it['gstRate'] ?? it['gst_rate'] ?? it['tax']) ?? 0,
        ));
      }
    }
    final supplierId = await _localParty(db, 'suppliers', bizId, data['supplier_uid'] ?? data['supplierUid'], vendor);
    var number = (data['number'] ?? '').toString().trim();
    if (number.isEmpty) {
      final m = RegExp(r'^Purchase (\S+) from').firstMatch((data['description'] ?? '').toString());
      number = m?.group(1) ?? '';
    }
    final notes = data['notes']?.toString();
    final amountPaid = _safeInt(data['amountPaid'] ?? data['amount_paid']) ?? 0;
    final mode = (data['mode'] ?? 'Credit').toString();

    if (row != null) {
      await _adoptUid(db, 'expenses', row, uid);
      if (items.isEmpty) return; // nothing to rebuild from; keep the local purchase as it is
      await updatePurchase(
        purchaseId: row['id'] as int,
        businessId: bizId,
        supplierId: supplierId,
        supplierName: vendor,
        date: date,
        items: items,
        amountPaid: amountPaid,
        paymentMode: mode,
        notes: notes,
        purchaseNumber: number,
      );
    } else {
      final newId = await createPurchase(
        businessId: bizId,
        supplierId: supplierId,
        supplierName: vendor,
        date: date,
        items: items,
        amountPaid: amountPaid,
        paymentMode: mode,
        notes: notes,
        purchaseNumber: number.isEmpty ? null : number,
        isConvertedFromPO: data['isConvertedFromPO'] == true,
        poStockAlreadyAdded: data['poStockAlreadyAdded'] != false,
      );
      if (uid != null) await db.update('expenses', {'uid': uid}, where: 'id = ?', whereArgs: [newId]);
    }
  }

  Future<void> _applyRemoteBusiness(Database db, int bizId, Map<String, dynamic> data) async {
    final rows = await db.query('businesses', where: 'id = ?', whereArgs: [bizId], limit: 1);
    if (rows.isEmpty) return;
    final local = rows.first;
    final values = await _remoteColumns(db, 'businesses', data, skip: const {
      'subscription_tier', 'subscription_status', 'subscription_expires_at',
    });
    // Device-specific file paths are meaningless on this phone.
    values.removeWhere((k, _) => k.endsWith('_path'));
    // Numbering only moves forward, so no phone re-issues a number already used.
    for (final seq in const ['invoice_sequence', 'quotation_sequence', 'purchase_sequence']) {
      if (!values.containsKey(seq)) continue;
      final remote = _safeInt(values[seq]) ?? 0;
      final mine = _safeInt(local[seq]) ?? 0;
      values[seq] = remote > mine ? remote : mine;
    }
    if (values.isNotEmpty) await db.update('businesses', values, where: 'id = ?', whereArgs: [bizId]);
  }

  Future<void> _applyRemoteStaff(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    final phone = (data['phone'] ?? '').toString().trim();
    var row = await _rowByUid(db, 'staff_members', bizId, uid, aliasOf);
    if (row == null && phone.isNotEmpty) {
      final rows = await db.query('staff_members', where: 'business_id = ? AND phone = ?', whereArgs: [bizId, phone], limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }
    if (op == 'delete') {
      if (row != null) {
        await deleteStaffMember(bizId, row['id'] as int);
        await _refreshSignedInStaff(db, row['id'] as int);
      }
      return;
    }
    final values = await _remoteColumns(db, 'staff_members', data);
    if (row != null) {
      await _adoptUid(db, 'staff_members', row, uid);
      if (values.isNotEmpty) await db.update('staff_members', values, where: 'id = ?', whereArgs: [row['id']]);
      await _refreshSignedInStaff(db, row['id'] as int);
    } else {
      final name = (data['name'] ?? '').toString().trim();
      if (name.isEmpty || phone.isEmpty) return;
      await db.insert('staff_members', {
        'role': 'cashier',
        'created_at': timestampNow(),
        ...values,
        'business_id': bizId,
        'name': name,
        'phone': phone,
        'uid': uid,
      });
    }
  }

  /// The owner changed (or removed) the staff member signed in on this phone:
  /// their new access applies right away; removed staff are signed out.
  Future<void> _refreshSignedInStaff(Database db, int staffId) async {
    if (!session.isStaff || session.staffMemberId != staffId) return;
    final rows = await db.query('staff_members', where: 'id = ?', whereArgs: [staffId], limit: 1);
    if (rows.isEmpty) return;
    final staff = StaffMember.fromMap(rows.first);
    if (!staff.isActive) {
      await session.logout();
      return;
    }
    await session.applyStaffAccess(
      role: staff.role,
      title: staff.roleTitle,
      permissions: staff.permissions == null ? null : staff.effectivePermissions,
    );
  }

  /// Staff added before release 1.0.18 were never stored by the server, so
  /// they could not sign in on their own phone. Sends them once from the
  /// owner's phone.
  Future<void> shareStaffWithCloudOnce(int businessId) async {
    if (session.isStaff) return;
    final prefs = await SharedPreferences.getInstance();
    // v2 (app 1.0.20): every owner phone sends its staff once more, so staff
    // who were added before staff sign-in existed can sign in. Runs after a
    // download, so a person removed on another phone is sent as removed.
    final key = 'staff_cloud_shared_v2.$businessId';
    if (prefs.getBool(key) == true) return;
    final db = await _database;
    final rows = await db.query('staff_members', where: 'business_id = ?', whereArgs: [businessId]);
    for (final r in rows) {
      final staff = StaffMember.fromMap(r);
      await _enqueueSync(businessId,
          entity: 'staff',
          entityId: staff.id!,
          op: staff.isActive ? 'upsert' : 'delete',
          payload: jsonEncode(staff.toMap()));
    }
    await prefs.setBool(key, true);
  }

  /// Keeps a copy of the staff member who just signed in on this phone (from
  /// the cloud), so the session has a local id. Not synced back: it is the
  /// owner's record. Matching later updates find it by phone.
  Future<int> cacheSignedInStaff(StaffMember staff, {String? uid}) async {
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    final rows = await db.query('staff_members',
        where: 'business_id = ? AND phone = ?', whereArgs: [staff.businessId, staff.phone], limit: 1);
    final map = staff.toMap()..remove('id');
    if (uid != null && uid.isNotEmpty) map['uid'] = uid;
    if (rows.isNotEmpty) {
      final id = rows.first['id'] as int;
      await db.update('staff_members', map, where: 'id = ?', whereArgs: [id]);
      return id;
    }
    return db.insert('staff_members', map);
  }

  Future<void> _applyRemoteBankAccount(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    if (op == 'delete') return;
    final accNum = (data['account_number'] ?? data['accountNumber'] ?? '').toString().trim();
    var row = await _rowByUid(db, 'bank_accounts', bizId, uid, aliasOf);
    if (row == null && accNum.isNotEmpty) {
      final rows = await db.query('bank_accounts',
          where: 'business_id = ? AND account_number = ?', whereArgs: [bizId, accNum], limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }
    final values = await _remoteColumns(db, 'bank_accounts', data);
    if (row != null) {
      await _adoptUid(db, 'bank_accounts', row, uid);
      if (values.isNotEmpty) await db.update('bank_accounts', values, where: 'id = ?', whereArgs: [row['id']]);
    } else {
      final bankName = (data['bank_name'] ?? data['bankName'] ?? 'Bank').toString();
      final id = await db.insert('bank_accounts', {...values, 'business_id': bizId, 'bank_name': bankName, 'uid': uid});
      await _syncOpeningBalance(db, bizId, account: 'bank:$id',
          amount: _safeInt(values['opening_balance']) ?? 0, name: bankName);
    }
  }

  Future<void> _applyRemoteCheque(
    Database db, int bizId, String? uid, String? aliasOf, String op, Map<String, dynamic> data,
  ) async {
    if (op == 'delete') return;
    final chqNum = (data['cheque_number'] ?? data['chequeNumber'] ?? '').toString().trim();
    var row = await _rowByUid(db, 'cheques', bizId, uid, aliasOf);
    if (row == null && chqNum.isNotEmpty) {
      final rows = await db.query('cheques',
          where: 'business_id = ? AND cheque_number = ?', whereArgs: [bizId, chqNum], limit: 1);
      if (rows.isNotEmpty) row = rows.first;
    }
    final values = await _remoteColumns(db, 'cheques', data);
    values['bank_account_id'] = await _localIdForUid(db, 'bank_accounts', bizId, data['bank_account_uid'] ?? data['bankAccountUid']);
    final partyType = (data['party_type'] ?? data['partyType'] ?? '').toString();
    if (partyType == 'customer' || partyType == 'supplier') {
      values['party_id'] = await _localParty(db, partyType == 'customer' ? 'customers' : 'suppliers', bizId,
          data['party_uid'] ?? data['partyUid'], data['party_name'] ?? data['partyName']);
    }
    values.removeWhere((k, v) => (k == 'bank_account_id' || k == 'party_id') && v == null);
    final oldStatus = row?['status']?.toString();
    int chequeId;
    if (row != null) {
      await _adoptUid(db, 'cheques', row, uid);
      if (values.isNotEmpty) await db.update('cheques', values, where: 'id = ?', whereArgs: [row['id']]);
      chequeId = row['id'] as int;
    } else {
      if (chqNum.isEmpty) return;
      chequeId = await db.insert('cheques', {
        'type': 'in',
        'date': todayIso(),
        ...values,
        'business_id': bizId,
        'cheque_number': chqNum,
        'uid': uid,
      });
    }

    // Post the same ledger entries the other phone posted when it cleared or
    // bounced the cheque (this is what moves To Collect / To Pay and the bank).
    final effect = data['_ledger']?.toString();
    if (effect == null) return;
    final saved = await db.query('cheques', where: 'id = ?', whereArgs: [chequeId], limit: 1);
    if (saved.isEmpty) return;
    final chq = Cheque.fromMap(saved.first);
    final already = await db.query('ledger',
        columns: ['id'],
        where: 'business_id = ? AND ref_id = ? AND ref_type = ?',
        whereArgs: [bizId, chequeId, effect == 'clear' ? 'cheque_clear' : 'cheque_bounce'],
        limit: 1);
    if (already.isNotEmpty) return; // delivered twice: post once
    if (effect == 'clear' && oldStatus != 'Cleared') {
      await _recordChequeLedger(db, bizId, chq, chequeId, isClear: true);
    } else if (effect == 'bounce') {
      await _recordChequeLedger(db, bizId, chq, chequeId, isClear: false, isBounce: true, reason: chq.bounceReason);
    }
  }

  /// Lines of a return / purchase order as this phone's own records. A line
  /// whose product has not reached this phone yet stops the apply, so the
  /// change is parked and retried instead of moving the wrong stock.
  Future<List<InvoiceLine>> _remoteLines(Database db, int bizId, Map<String, dynamic> data) async {
    final lines = <InvoiceLine>[];
    final raw = data['items'];
    if (raw is! List) return lines;
    for (final r in raw) {
      if (r is! Map) continue;
      final it = Map<String, dynamic>.from(r);
      final name = (it['name'] ?? 'Item').toString();
      final productUid = it['product_uid'] ?? it['productUid'];
      int? productId = await _localIdForUid(db, 'products', bizId, productUid);
      if (productId == null && it['product_id'] != null) {
        productId = await _localIdByName(db, 'products', bizId, name);
        if (productId == null && productUid != null) {
          throw StateError('product $productUid not on this phone yet');
        }
      }
      lines.add(InvoiceLine(
        productId: productId,
        name: name,
        hsn: it['hsn']?.toString(),
        gstRate: _safeDouble(it['gst_rate'] ?? it['gstRate']) ?? 0,
        quantity: _safeDouble(it['quantity']) ?? 0,
        price: _safeInt(it['price']) ?? 0,
        discount: _safeInt(it['discount']) ?? 0,
        taxable: _safeInt(it['taxable']) ?? 0,
        tax: _safeInt(it['tax']) ?? 0,
        unit: it['unit']?.toString(),
      ));
    }
    return lines;
  }

  Future<void> _applyRemoteReturn(
    Database db, int bizId, String? uid, String op, Map<String, dynamic> data,
  ) async {
    if (op == 'delete' || uid == null) return; // returns are never edited or deleted in the app
    if (await _rowByUid(db, 'returns', bizId, uid, null) != null) return; // already applied
    final partyType = (data['party_type'] ?? data['partyType'] ?? 'customer').toString();
    final partyName = data['party_name'] ?? data['partyName'];
    final partyUid = data['party_uid'] ?? data['partyUid'];
    final partyId = await _localParty(db, partyType == 'supplier' ? 'suppliers' : 'customers', bizId, partyUid, partyName);
    if (partyId == null && partyUid != null) throw StateError('party $partyUid not on this phone yet');
    final ret = TransactionReturn(
      businessId: bizId,
      number: (data['number'] ?? '').toString(),
      invoiceId: await _localIdForUid(db, 'invoices', bizId, data['invoice_uid'] ?? data['invoiceUid']),
      partyId: partyId,
      partyName: partyName?.toString(),
      partyType: partyType,
      date: (data['date'] ?? todayIso()).toString(),
      subtotal: _safeInt(data['subtotal']) ?? 0,
      taxable: _safeInt(data['taxable']) ?? 0,
      tax: _safeInt(data['tax']) ?? 0,
      total: _safeInt(data['total']) ?? 0,
      reason: data['reason']?.toString(),
      status: (data['status'] ?? 'Finalized').toString(),
      lines: await _remoteLines(db, bizId, data),
    );
    final id = await finalizeReturn(ret);
    await db.update('returns', {'uid': uid}, where: 'id = ?', whereArgs: [id]);
  }

  /// Documents that are copied as they are between phones (no stock or
  /// account effect of their own): header table → (items table, link column).
  static const Map<String, (String, String)> _documentItems = {
    'quotations': ('quotation_items', 'quotation_id'),
    'sales_orders': ('sales_order_items', 'order_id'),
    'delivery_challans': ('delivery_challan_items', 'challan_id'),
  };

  /// Keeps this phone's copy of an estimate / sales order / delivery challan
  /// identical to the phone that changed it. A product or customer that has not
  /// arrived yet parks the change for a retry (nothing half-applied).
  Future<void> _applyRemoteDocument(
    Database db, int bizId, String? uid, String op, Map<String, dynamic> data, String table,
  ) async {
    if (uid == null) return;
    final (itemsTable, fk) = _documentItems[table]!;
    final row = await _rowByUid(db, table, bizId, uid, null);
    if (op == 'delete') {
      if (row != null) {
        await db.transaction((txn) async {
          await txn.delete(itemsTable, where: '$fk = ?', whereArgs: [row['id']]);
          await txn.delete(table, where: 'id = ?', whereArgs: [row['id']]);
        });
      }
      return;
    }

    final header = await _remoteColumns(db, table, data);
    final customerUid = data['customer_uid'] ?? data['customerUid'];
    final customerName = data['customer_name'] ?? data['customerName'];
    final customerId = await _localParty(db, 'customers', bizId, customerUid, customerName);
    if (customerId == null && customerUid != null) throw StateError('customer $customerUid not on this phone yet');
    header['customer_id'] = customerId;
    if (table == 'delivery_challans') {
      header['invoice_id'] = await _localIdForUid(db, 'invoices', bizId, data['invoice_uid']);
    }

    // Resolve every item first, so a missing product changes nothing.
    final items = <Map<String, Object?>>[];
    final rawItems = data['items'];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        final values = await _remoteColumns(db, itemsTable, m);
        final productUid = m['product_uid'] ?? m['productUid'];
        final productId = await _localIdForUid(db, 'products', bizId, productUid) ??
            await _localIdByName(db, 'products', bizId, m['name']);
        if (productId == null && productUid != null) throw StateError('product $productUid not on this phone yet');
        values['product_id'] = productId;
        items.add(values);
      }
    }

    await db.transaction((txn) async {
      int id;
      if (row != null) {
        id = row['id'] as int;
        await txn.update(table, header, where: 'id = ?', whereArgs: [id]);
      } else {
        id = await txn.insert(table, {...header, 'business_id': bizId, 'uid': uid});
      }
      if (rawItems is List) {
        await txn.delete(itemsTable, where: '$fk = ?', whereArgs: [id]);
        for (final it in items) {
          await txn.insert(itemsTable, {...it, fk: id});
        }
      }
      // Estimate numbers continue after the highest one seen on any phone.
      if (table == 'quotations') {
        final seq = InvoiceNumbering.extractSequence((header['number'] ?? '').toString());
        if (seq != null) {
          await txn.rawUpdate(
              'UPDATE businesses SET quotation_sequence = ? WHERE id = ? AND COALESCE(quotation_sequence, 0) < ?',
              [seq, bizId, seq]);
        }
      }
    });
  }

  Future<void> _applyRemotePurchaseOrder(
    Database db, int bizId, String? uid, String op, Map<String, dynamic> data,
  ) async {
    if (uid == null) return;
    final row = await _rowByUid(db, 'purchase_orders', bizId, uid, null);
    if (op == 'delete') {
      if (row != null) await deletePurchaseOrder(bizId, row['id'] as int);
      return;
    }
    final supplierName = data['supplier_name'] ?? data['supplierName'];
    final supplierUid = data['supplier_uid'] ?? data['supplierUid'];
    final supplierId = await _localParty(db, 'suppliers', bizId, supplierUid, supplierName);
    if (supplierId == null && supplierUid != null) throw StateError('supplier $supplierUid not on this phone yet');
    final order = PurchaseOrder(
      id: row?['id'] as int?,
      businessId: bizId,
      number: (data['number'] ?? '').toString(),
      supplierId: supplierId,
      supplierName: supplierName?.toString(),
      date: (data['date'] ?? todayIso()).toString(),
      expectedDate: (data['expected_date'] ?? data['expectedDate'])?.toString(),
      status: (data['status'] ?? 'Draft').toString(),
      total: _safeInt(data['total']) ?? 0,
      notes: data['notes']?.toString(),
      lines: await _remoteLines(db, bizId, data),
    );
    // Sent by an older app version: that phone added the stock when the order
    // was saved (and its bill will not add it), so this phone does the same.
    final fromOlderApp = data['stockOnConvert'] != true;
    if (row != null) {
      await updatePurchaseOrder(order, legacyStock: fromOlderApp ? true : null);
    } else {
      final id = await finalizePurchaseOrder(order);
      await db.update('purchase_orders', {'uid': uid}, where: 'id = ?', whereArgs: [id]);
      if (fromOlderApp) {
        await updatePurchaseOrder(
            PurchaseOrder(
              id: id,
              businessId: order.businessId,
              number: order.number,
              supplierId: order.supplierId,
              supplierName: order.supplierName,
              date: order.date,
              expectedDate: order.expectedDate,
              status: order.status,
              total: order.total,
              notes: order.notes,
              lines: order.lines,
            ),
            legacyStock: true);
      }
    }
  }

  Future<void> _applyRemoteTransfer(Database db, int bizId, String? uid, Map<String, dynamic> data) async {
    if (uid == null) return;
    final key = 'applied.txn_transfer.$uid';
    final done = await db.query('sync_meta', where: 'key = ?', whereArgs: [key], limit: 1);
    if (done.isNotEmpty) return; // delivered twice: apply once
    Future<String> local(String? account, Object? bankUid) async {
      final a = (account ?? '').trim();
      if (!a.startsWith('bank:')) return a.isEmpty ? 'cash' : a;
      final id = await _localIdForUid(db, 'bank_accounts', bizId, bankUid);
      if (id == null) throw StateError('bank account $bankUid not on this phone yet');
      return 'bank:$id';
    }
    final from = await local(data['from_account']?.toString(), data['from_bank_uid']);
    final to = await local(data['to_account']?.toString(), data['to_bank_uid']);
    final amount = _safeInt(data['amount']) ?? 0;
    final date = (data['date'] ?? todayIso()).toString();
    final note = data['note']?.toString();
    if ((data['kind'] ?? '') == 'bank') {
      await recordBankTransfer(
        fromAccountId: int.parse(from.substring(5)),
        toAccountId: int.parse(to.substring(5)),
        amount: amount, date: date, note: note,
      );
    } else {
      await recordTransfer(fromAccount: from, toAccount: to, amount: amount, date: date, note: note);
    }
    await db.insert('sync_meta', {'key': key, 'value': timestampNow()}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Keeps a remote change that could not be applied so it is retried later
  /// instead of being lost.
  Future<void> parkRemoteChange(Map<String, dynamic> change, String error) async {
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    await db.insert('sync_remote_failures', {
      'business_id': session.businessId,
      'entity': change['entity']?.toString(),
      'entity_uid': change['entityId']?.toString(),
      'change_json': jsonEncode(change),
      'error': error.length > 500 ? error.substring(0, 500) : error,
      'attempts': 1,
      'created_at': timestampNow(),
      'last_attempt_at': timestampNow(),
    });
  }

  /// Retries parked remote changes (oldest first). Returns how many now applied.
  /// Entries stay in the table (with their error) after many failed attempts so
  /// nothing is ever silently dropped.
  Future<int> retryParkedRemoteChanges({int maxAttempts = 25}) async {
    final db = await _database;
    await AppDatabase.ensureSyncSchema(db);
    final bizId = session.businessId;
    if (bizId == null) return 0;
    final rows = await db.query('sync_remote_failures',
        where: 'business_id = ? AND attempts < ?', whereArgs: [bizId, maxAttempts], orderBy: 'id ASC', limit: 200);
    var applied = 0;
    for (final row in rows) {
      final id = row['id'] as int;
      try {
        final change = Map<String, dynamic>.from(jsonDecode(row['change_json'] as String) as Map);
        await reconcileRemoteChange(change);
        await db.delete('sync_remote_failures', where: 'id = ?', whereArgs: [id]);
        applied++;
      } catch (e) {
        final msg = e.toString();
        await db.update('sync_remote_failures', {
          'attempts': ((row['attempts'] as int?) ?? 1) + 1,
          'error': msg.length > 500 ? msg.substring(0, 500) : msg,
          'last_attempt_at': timestampNow(),
        }, where: 'id = ?', whereArgs: [id]);
      }
    }
    return applied;
  }

  static String _qty(double q) =>
      q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(2);

  Future<Map<String, int>> dashboardTotals(int businessId, {DateTime? day, String? fromDate, String? toDate}) async {
    final date = isoDate(day ?? DateTime.now());
    final db = await _database;
    Future<int> sumOf(String table, String column, String whereClause, List<Object?> args) async {
      final rows = await db.rawQuery(
          'SELECT COALESCE(SUM($column), 0) AS s FROM $table WHERE $whereClause', args);
      return rows.isEmpty ? 0 : (rows.first['s'] as num).toInt();
    }

    final String dateFilter;
    final List<Object?> dateArgs;
    if (fromDate != null && toDate != null) {
      dateFilter = 'date >= ? AND date <= ?';
      dateArgs = [fromDate, toDate];
    } else if (fromDate != null) {
      dateFilter = 'date >= ?';
      dateArgs = [fromDate];
    } else {
      dateFilter = 'date = ?';
      dateArgs = [date];
    }

    final salesToday = await sumOf('invoices', 'total', "business_id = ? AND $dateFilter AND status != 'Cancelled'", [businessId, ...dateArgs]);
    final taxableToday = await sumOf('invoices', 'CASE WHEN taxable > 0 THEN taxable ELSE total END', "business_id = ? AND $dateFilter AND status != 'Cancelled'", [businessId, ...dateArgs]);
    final returnsToday = await sumOf('returns', 'taxable', "business_id = ? AND $dateFilter AND party_type = 'customer'", [businessId, ...dateArgs]);
    final purchasesToday = await sumOf('expenses', 'amount', "business_id = ? AND $dateFilter AND category = 'Purchase' AND (cancelled_at IS NULL OR cancelled_at = '')", [businessId, ...dateArgs]);
    final expensesToday = await sumOf('expenses', 'amount', "business_id = ? AND $dateFilter AND category != 'Purchase' AND (cancelled_at IS NULL OR cancelled_at = '')", [businessId, ...dateArgs]);
    final cogsToday = await sumOf('ledger', 'debit - credit', "business_id = ? AND $dateFilter AND account = 'cogs'", [businessId, ...dateArgs]);
    final receivables = await db.rawQuery(
        "SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND account LIKE 'customer:%'",
        [businessId]);
    final payables = await db.rawQuery(
        "SELECT COALESCE(SUM(credit - debit), 0) AS s FROM ledger WHERE business_id = ? AND account LIKE 'supplier:%'",
        [businessId]);
    final cash = await db.rawQuery(
        "SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND account = 'cash'", [businessId]);
    final bank = await db.rawQuery(
        "SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND (account = 'bank' OR account LIKE 'bank:%')", [businessId]);
    final stockValue = await db.rawQuery(
        'SELECT COALESCE(SUM(MAX(stock, 0) * CASE WHEN cost_average > 0 THEN cost_average ELSE purchase_price END), 0) AS s '
        'FROM products WHERE business_id = ? AND COALESCE(inactive, 0) = 0', [businessId]);

    final receivablePaise = receivables.isEmpty ? 0 : (receivables.first['s'] as num).toInt();
    return {
      'salesToday': salesToday,
      'taxableToday': taxableToday - returnsToday,
      'returnsToday': returnsToday,
      'purchasesToday': purchasesToday,
      'expensesToday': expensesToday,
      'cogsToday': cogsToday,
      'receivables': receivablePaise,
      'payables':
          payables.isEmpty ? 0 : (payables.first['s'] as num).toInt(),
      'cash': cash.isEmpty ? 0 : (cash.first['s'] as num).toInt(),
      'bank': bank.isEmpty ? 0 : (bank.first['s'] as num).toInt(),
      'stockValue': stockValue.isEmpty ? 0 : (stockValue.first['s'] as num).toInt(),
    };
  }

  Future<DashboardPerformance> dashboardPerformance(
    int businessId,
    String timeframe, {
    DateTime? customStart,
    DateTime? customEnd,
  }) async {
    final db = await _database;
    final now = DateTime.now();

    DateTime curStart, curEnd, prevStart, prevEnd;
    String comparisonLabel;

    if (timeframe == 'Custom Range' || (customStart != null && customEnd != null)) {
      final s = customStart ?? now.subtract(const Duration(days: 6));
      final e = customEnd ?? now;
      curStart = DateTime(s.year, s.month, s.day);
      curEnd = DateTime(e.year, e.month, e.day);
      final rangeDays = curEnd.difference(curStart).inDays + 1;
      prevStart = curStart.subtract(Duration(days: rangeDays));
      prevEnd = curStart.subtract(const Duration(days: 1));
      comparisonLabel = 'vs prev $rangeDays d';
    } else if (timeframe == 'This Week') {
      final monday = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
      curStart = monday;
      curEnd = monday.add(const Duration(days: 6));
      prevStart = curStart.subtract(const Duration(days: 7));
      prevEnd = curStart.subtract(const Duration(days: 1));
      comparisonLabel = 'vs last week';
    } else if (timeframe == 'This Month') {
      curStart = DateTime(now.year, now.month, 1);
      curEnd = DateTime(now.year, now.month + 1, 0);
      prevStart = DateTime(now.year, now.month - 1, 1);
      prevEnd = DateTime(now.year, now.month, 0);
      comparisonLabel = 'vs last month';
    } else if (timeframe == 'This Year') {
      curStart = DateTime(now.year, 1, 1);
      curEnd = DateTime(now.year, 12, 31);
      prevStart = DateTime(now.year - 1, 1, 1);
      prevEnd = DateTime(now.year - 1, 12, 31);
      comparisonLabel = 'vs last year';
    } else {
      // Default: 'Today'
      curStart = DateTime(now.year, now.month, now.day);
      curEnd = curStart;
      prevStart = curStart.subtract(const Duration(days: 1));
      prevEnd = prevStart;
      comparisonLabel = 'vs yesterday';
    }

    // Compare like with like: "This Month" on the 3rd is compared with the
    // first 3 days of last month, not the whole of last month (which made
    // every period-to-date figure look like a big drop).
    if (timeframe == 'This Week' || timeframe == 'This Month' || timeframe == 'This Year') {
      final today = DateTime(now.year, now.month, now.day);
      final elapsedDays = today.difference(curStart).inDays;
      final sameSpanEnd = DateTime(prevStart.year, prevStart.month, prevStart.day + elapsedDays);
      if (sameSpanEnd.isBefore(prevEnd)) prevEnd = sameSpanEnd;
    }

    final curFrom = isoDate(curStart);
    final curTo = isoDate(curEnd);
    final prevFrom = isoDate(prevStart);
    final prevTo = isoDate(prevEnd);

    final baseTotals = await dashboardTotals(
      businessId,
      fromDate: timeframe == 'Today' ? null : curFrom,
      toDate: timeframe == 'Today' ? null : curTo,
      day: timeframe == 'Today' ? curStart : null,
    );

    Future<int> sumOf(String table, String column, String whereClause, List<Object?> args) async {
      final rows = await db.rawQuery(
          'SELECT COALESCE(SUM($column), 0) AS s FROM $table WHERE $whereClause', args);
      return rows.isEmpty ? 0 : (rows.first['s'] as num).toInt();
    }

    final prevSales = await sumOf('invoices', 'total', "business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled'", [businessId, prevFrom, prevTo]);
    final prevTaxable = await sumOf('invoices', 'CASE WHEN taxable > 0 THEN taxable ELSE total END', "business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled'", [businessId, prevFrom, prevTo]);
    final prevReturns = await sumOf('returns', 'taxable', "business_id = ? AND date >= ? AND date <= ? AND party_type = 'customer'", [businessId, prevFrom, prevTo]);
    final prevPurchases = await sumOf('expenses', 'amount', "business_id = ? AND date >= ? AND date <= ? AND category = 'Purchase' AND (cancelled_at IS NULL OR cancelled_at = '')", [businessId, prevFrom, prevTo]);
    final prevExpenses = await sumOf('expenses', 'amount', "business_id = ? AND date >= ? AND date <= ? AND category != 'Purchase' AND (cancelled_at IS NULL OR cancelled_at = '')", [businessId, prevFrom, prevTo]);
    final prevCogs = await sumOf('ledger', 'debit - credit', "business_id = ? AND date >= ? AND date <= ? AND account = 'cogs'", [businessId, prevFrom, prevTo]);

    final curSales = baseTotals['salesToday'] ?? 0;
    final curTaxable = baseTotals['taxableToday'] ?? 0;
    final curPurchases = baseTotals['purchasesToday'] ?? 0;
    final curExpenses = baseTotals['expensesToday'] ?? 0;
    final curCogs = baseTotals['cogsToday'] ?? 0;

    // taxableToday already has customer returns taken off (same as the
    // previous period and the graphs); cancelled expenses are not counted.
    final curRevenue = curTaxable;
    final curProfit = curRevenue - curCogs - curExpenses;

    final prevRevenue = prevTaxable - prevReturns;
    final prevProfit = prevRevenue - prevCogs - prevExpenses;

    final salesTrend = TrendInfo.compute(curSales, prevSales);
    final purchasesTrend = TrendInfo.compute(curPurchases, prevPurchases);
    final expensesTrend = TrendInfo.compute(curExpenses, prevExpenses);
    final revenueTrend = TrendInfo.compute(curRevenue, prevRevenue);
    final profitTrend = TrendInfo.compute(curProfit, prevProfit);

    final List<double> salesHistory = [];
    final List<double> profitHistory = [];

    if (timeframe == 'This Year') {
      final curYearStr = curStart.year.toString();
      final salesByMonth = await db.rawQuery(
        "SELECT substr(date, 6, 2) AS m, COALESCE(SUM(total), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY m",
        [businessId, '$curYearStr-01-01', '$curYearStr-12-31'],
      );
      final taxByMonth = await db.rawQuery(
        "SELECT substr(date, 6, 2) AS m, COALESCE(SUM(CASE WHEN taxable > 0 THEN taxable ELSE total END), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY m",
        [businessId, '$curYearStr-01-01', '$curYearStr-12-31'],
      );
      final retByMonth = await db.rawQuery(
        "SELECT substr(date, 6, 2) AS m, COALESCE(SUM(taxable), 0) AS s FROM returns WHERE business_id = ? AND date >= ? AND date <= ? AND party_type = 'customer' GROUP BY m",
        [businessId, '$curYearStr-01-01', '$curYearStr-12-31'],
      );
      final cogsByMonth = await db.rawQuery(
        "SELECT substr(date, 6, 2) AS m, COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND date >= ? AND date <= ? AND account = 'cogs' GROUP BY m",
        [businessId, '$curYearStr-01-01', '$curYearStr-12-31'],
      );
      final expByMonth = await db.rawQuery(
        "SELECT substr(date, 6, 2) AS m, COALESCE(SUM(amount), 0) AS s FROM expenses WHERE business_id = ? AND (cancelled_at IS NULL OR cancelled_at = '') AND date >= ? AND date <= ? AND category != 'Purchase' GROUP BY m",
        [businessId, '$curYearStr-01-01', '$curYearStr-12-31'],
      );

      final salesMap = {for (var r in salesByMonth) r['m'] as String: (r['s'] as num).toDouble() / 100};
      final taxMap = {for (var r in taxByMonth) r['m'] as String: (r['s'] as num).toDouble() / 100};
      final retMap = {for (var r in retByMonth) r['m'] as String: (r['s'] as num).toDouble() / 100};
      final cogsMap = {for (var r in cogsByMonth) r['m'] as String: (r['s'] as num).toDouble() / 100};
      final expMap = {for (var r in expByMonth) r['m'] as String: (r['s'] as num).toDouble() / 100};

      for (var m = 1; m <= 12; m++) {
        final key = m.toString().padLeft(2, '0');
        salesHistory.add(salesMap[key] ?? 0.0);
        final rev = (taxMap[key] ?? 0.0) - (retMap[key] ?? 0.0);
        final p = rev - (cogsMap[key] ?? 0.0) - (expMap[key] ?? 0.0);
        profitHistory.add(p);
      }
    } else if (timeframe == 'This Month') {
      final lastDay = curEnd.day;
      final salesByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(total), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final taxByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(CASE WHEN taxable > 0 THEN taxable ELSE total END), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final retByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(taxable), 0) AS s FROM returns WHERE business_id = ? AND date >= ? AND date <= ? AND party_type = 'customer' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final cogsByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND date >= ? AND date <= ? AND account = 'cogs' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final expByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(amount), 0) AS s FROM expenses WHERE business_id = ? AND (cancelled_at IS NULL OR cancelled_at = '') AND date >= ? AND date <= ? AND category != 'Purchase' GROUP BY date",
        [businessId, curFrom, curTo],
      );

      final salesMap = {for (var r in salesByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final taxMap = {for (var r in taxByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final retMap = {for (var r in retByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final cogsMap = {for (var r in cogsByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final expMap = {for (var r in expByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};

      for (var d = 1; d <= lastDay; d++) {
        final dStr = isoDate(DateTime(curStart.year, curStart.month, d));
        salesHistory.add(salesMap[dStr] ?? 0.0);
        final rev = (taxMap[dStr] ?? 0.0) - (retMap[dStr] ?? 0.0);
        final p = rev - (cogsMap[dStr] ?? 0.0) - (expMap[dStr] ?? 0.0);
        profitHistory.add(p);
      }
    } else if (timeframe == 'This Week') {
      final salesByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(total), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final taxByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(CASE WHEN taxable > 0 THEN taxable ELSE total END), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final retByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(taxable), 0) AS s FROM returns WHERE business_id = ? AND date >= ? AND date <= ? AND party_type = 'customer' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final cogsByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND date >= ? AND date <= ? AND account = 'cogs' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final expByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(amount), 0) AS s FROM expenses WHERE business_id = ? AND (cancelled_at IS NULL OR cancelled_at = '') AND date >= ? AND date <= ? AND category != 'Purchase' GROUP BY date",
        [businessId, curFrom, curTo],
      );

      final salesMap = {for (var r in salesByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final taxMap = {for (var r in taxByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final retMap = {for (var r in retByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final cogsMap = {for (var r in cogsByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final expMap = {for (var r in expByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};

      for (var i = 0; i < 7; i++) {
        final dStr = isoDate(curStart.add(Duration(days: i)));
        salesHistory.add(salesMap[dStr] ?? 0.0);
        final rev = (taxMap[dStr] ?? 0.0) - (retMap[dStr] ?? 0.0);
        final p = rev - (cogsMap[dStr] ?? 0.0) - (expMap[dStr] ?? 0.0);
        profitHistory.add(p);
      }
    } else if (timeframe == 'Custom Range' || (customStart != null && customEnd != null)) {
      final days = curEnd.difference(curStart).inDays + 1;
      final salesByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(total), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final taxByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(CASE WHEN taxable > 0 THEN taxable ELSE total END), 0) AS s FROM invoices WHERE business_id = ? AND date >= ? AND date <= ? AND status != 'Cancelled' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final retByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(taxable), 0) AS s FROM returns WHERE business_id = ? AND date >= ? AND date <= ? AND party_type = 'customer' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final cogsByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND date >= ? AND date <= ? AND account = 'cogs' GROUP BY date",
        [businessId, curFrom, curTo],
      );
      final expByDay = await db.rawQuery(
        "SELECT date, COALESCE(SUM(amount), 0) AS s FROM expenses WHERE business_id = ? AND (cancelled_at IS NULL OR cancelled_at = '') AND date >= ? AND date <= ? AND category != 'Purchase' GROUP BY date",
        [businessId, curFrom, curTo],
      );

      final salesMap = {for (var r in salesByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final taxMap = {for (var r in taxByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final retMap = {for (var r in retByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final cogsMap = {for (var r in cogsByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};
      final expMap = {for (var r in expByDay) r['date'] as String: (r['s'] as num).toDouble() / 100};

      final sampleStep = days > 30 ? (days / 15).ceil() : 1;
      for (var i = 0; i < days; i += sampleStep) {
        final dStr = isoDate(curStart.add(Duration(days: i)));
        salesHistory.add(salesMap[dStr] ?? 0.0);
        final rev = (taxMap[dStr] ?? 0.0) - (retMap[dStr] ?? 0.0);
        final p = rev - (cogsMap[dStr] ?? 0.0) - (expMap[dStr] ?? 0.0);
        profitHistory.add(p);
      }
    } else {
      salesHistory.addAll(await dailyPerformance(businessId, 'sales', days: 7));
      profitHistory.addAll(await dailyPerformance(businessId, 'profit', days: 7));
    }

    return DashboardPerformance(
      totals: baseTotals,
      salesTrend: salesTrend,
      purchasesTrend: purchasesTrend,
      expensesTrend: expensesTrend,
      revenueTrend: revenueTrend,
      profitTrend: profitTrend,
      comparisonLabel: comparisonLabel,
      salesHistory: salesHistory,
      profitHistory: profitHistory,
    );
  }

  Future<List<double>> dailyPerformance(int businessId, String metric, {int days = 7}) async {
    final db = await _database;
    final List<double> data = [];
    final now = DateTime.now();
    for (var i = days - 1; i >= 0; i--) {
      final d = isoDate(now.subtract(Duration(days: i)));
      if (metric == 'sales') {
        final rows = await db.rawQuery(
            'SELECT COALESCE(SUM(total), 0) AS s FROM invoices WHERE business_id = ? AND date = ? AND status != \'Cancelled\'',
            [businessId, d]);
        data.add((rows.first['s'] as num).toDouble() / 100);
      } else if (metric == 'profit') {
        final rev = await db.rawQuery(
            'SELECT COALESCE(SUM(CASE WHEN taxable > 0 THEN taxable ELSE total END), 0) AS s FROM invoices WHERE business_id = ? AND date = ? AND status != \'Cancelled\'',
            [businessId, d]);
        final ret = await db.rawQuery(
            "SELECT COALESCE(SUM(taxable), 0) AS s FROM returns WHERE business_id = ? AND date = ? AND party_type = 'customer'",
            [businessId, d]);
        final cogs = await db.rawQuery(
            "SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE business_id = ? AND date = ? AND account = 'cogs'",
            [businessId, d]);
        final exp = await db.rawQuery(
            "SELECT COALESCE(SUM(amount), 0) AS s FROM expenses WHERE business_id = ? AND (cancelled_at IS NULL OR cancelled_at = '') AND date = ? AND category != 'Purchase'",
            [businessId, d]);
        final profit = (rev.first['s'] as num) - (ret.first['s'] as num) - (cogs.first['s'] as num) - (exp.first['s'] as num);
        data.add(profit.toDouble() / 100);
      }
    }
    return data;
  }

  Future<int> lowStockCount(int businessId) async {
    final db = await _database;
    final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM products WHERE business_id = ? AND inactive = 0 AND stock > 0 AND stock <= low_stock_threshold',
        [businessId]);
    return rows.isEmpty ? 0 : rows.first['c'] as int;
  }

  /// Products whose stock went below zero: more was sold than recorded,
  /// usually two phones selling the last pieces while offline.
  Future<int> negativeStockCount(int businessId) async {
    final db = await _database;
    final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM products WHERE business_id = ? AND inactive = 0 AND stock < 0',
        [businessId]);
    return rows.isEmpty ? 0 : rows.first['c'] as int;
  }

  Future<int> outOfStockCount(int businessId) async {
    final db = await _database;
    final rows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM products WHERE business_id = ? AND inactive = 0 AND stock <= 0',
        [businessId]);
    return rows.isEmpty ? 0 : rows.first['c'] as int;
  }

  Future<List<Product>> lowStockProducts(int businessId) async {
    final db = await _database;
    final rows = await db.query(
      'products',
      where: 'business_id = ? AND inactive = 0 AND stock > 0 AND stock <= low_stock_threshold',
      whereArgs: [businessId],
      orderBy: 'stock ASC',
    );
    return rows.map(Product.fromMap).toList();
  }

  Future<List<Product>> outOfStockProducts(int businessId) async {
    final db = await _database;
    final rows = await db.query(
      'products',
      where: 'business_id = ? AND inactive = 0 AND stock <= 0',
      whereArgs: [businessId],
      orderBy: 'name ASC',
    );
    return rows.map(Product.fromMap).toList();
  }

  Future<int> nearExpiryProductsCount(int businessId, {int daysThreshold = 30}) async {
    final db = await _database;
    final now = DateTime.now();
    final thresholdDate = isoDate(now.add(Duration(days: daysThreshold)));
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM products WHERE business_id = ? AND inactive = 0 AND expiry_date IS NOT NULL AND expiry_date != \'\' AND expiry_date <= ?',
      [businessId, thresholdDate],
    );
    return rows.isEmpty ? 0 : (rows.first['c'] as num).toInt();
  }

  Future<List<Product>> nearExpiryProducts(int businessId, {int daysThreshold = 30}) async {
    final db = await _database;
    final now = DateTime.now();
    final thresholdDate = isoDate(now.add(Duration(days: daysThreshold)));
    final rows = await db.query(
      'products',
      where: 'business_id = ? AND inactive = 0 AND expiry_date IS NOT NULL AND expiry_date != \'\' AND expiry_date <= ?',
      whereArgs: [businessId, thresholdDate],
      orderBy: 'expiry_date ASC',
    );
    return rows.map(Product.fromMap).toList();
  }

  Future<(int count, int total)> overdueInvoicesSummary(int businessId) async {
    final db = await _database;
    final today = todayIso();
    final rows = await db.rawQuery(
      "SELECT COUNT(*) AS c, COALESCE(SUM(total - amount_paid), 0) AS s "
      "FROM invoices WHERE business_id = ? AND status != 'Paid' AND status != 'Cancelled' AND due_date IS NOT NULL AND due_date < ?",
      [businessId, today],
    );
    if (rows.isEmpty) return (0, 0);
    return ((rows.first['c'] as num).toInt(), (rows.first['s'] as num).toInt());
  }

  /// Unpaid customer bills whose payment due date is within [days] days or
  /// already past. Cancelled and fully paid bills are left out.
  Future<List<Invoice>> invoicesDueSoon(int businessId, {int days = 5}) async {
    final db = await _database;
    final limit = isoDate(DateTime.now().add(Duration(days: days)));
    final rows = await db.query(
      'invoices',
      where: "business_id = ? AND status != 'Paid' AND status != 'Cancelled' "
          "AND due_date IS NOT NULL AND due_date != '' AND due_date <= ? AND total > amount_paid",
      whereArgs: [businessId, limit],
      orderBy: 'due_date ASC',
    );
    return rows.map(Invoice.fromMap).toList();
  }

  Future<List<Invoice>> overdueInvoices(int businessId) async {
    final db = await _database;
    final today = todayIso();
    final rows = await db.query(
      'invoices',
      where: "business_id = ? AND status != 'Paid' AND status != 'Cancelled' AND due_date IS NOT NULL AND due_date < ?",
      whereArgs: [businessId, today],
      orderBy: 'due_date ASC',
    );
    return rows.map(Invoice.fromMap).toList();
  }

  Future<List<Invoice>> overdueOrUnpaidInvoices(int businessId) async {
    final db = await _database;
    final rows = await db.query('invoices',
        where: "business_id = ? AND status != 'Paid' AND status != 'Cancelled'", whereArgs: [businessId],
        orderBy: 'date ASC', limit: 30);
    return rows.map(Invoice.fromMap).toList();
  }

  Future<ReceivablesSummary> receivablesSummary(int businessId) async {
    final db = await _database;
    final custList = await customers(businessId);
    final today = todayIso();
    final todayDt = DateTime.now();

    final items = <PartyReceivable>[];
    var totalReceivable = 0;
    var overdueCount = 0;
    var overdueAmount = 0;

    // Two queries for all customers (it used to be two per customer: 66 s
    // with 3,000 customers and 15,000 bills). Same results as partyBalance.
    final balanceByAccount = <String, int>{
      for (final r in await db.rawQuery(
          "SELECT account, COALESCE(SUM(debit - credit), 0) AS s FROM ledger "
          "WHERE business_id = ? AND account LIKE 'customer:%' GROUP BY account",
          [businessId]))
        r['account'] as String: (r['s'] as num?)?.toInt() ?? 0,
    };
    final openRowsByCustomer = <int, List<Map<String, Object?>>>{};
    for (final r in await db.query(
      'invoices',
      where: "business_id = ? AND customer_id IS NOT NULL AND customer_id != 0 AND status != 'Paid' AND status != 'Cancelled'",
      whereArgs: [businessId],
      orderBy: 'due_date ASC, date ASC',
    )) {
      openRowsByCustomer.putIfAbsent(r['customer_id'] as int, () => []).add(r);
    }

    for (final c in custList) {
      if (c.id == null) continue;
      final bal = balanceByAccount['customer:${c.id}'] ?? 0;
      if (bal <= 0) continue;

      totalReceivable += bal;

      final invRows = openRowsByCustomer[c.id!] ?? const <Map<String, Object?>>[];

      final pendingInvoices = <PendingInvoiceItem>[];
      var customerHasOverdue = false;
      var maxOverdueDays = 0;
      String? oldestDueDate;

      for (final r in invRows) {
        final inv = Invoice.fromMap(r);
        final pending = (inv.total - inv.amountPaid);
        if (pending <= 0) continue;

        var isOverdue = false;
        var overdueDays = 0;
        if (inv.dueDate != null && inv.dueDate!.isNotEmpty) {
          if (inv.dueDate!.compareTo(today) < 0) {
            isOverdue = true;
            customerHasOverdue = true;
            final dueDt = DateTime.tryParse(inv.dueDate!);
            if (dueDt != null) {
              overdueDays = todayDt.difference(dueDt).inDays;
              if (overdueDays > maxOverdueDays) maxOverdueDays = overdueDays;
            }
          }
          if (oldestDueDate == null || inv.dueDate!.compareTo(oldestDueDate) < 0) {
            oldestDueDate = inv.dueDate;
          }
        }

        pendingInvoices.add(PendingInvoiceItem(
          invoiceId: inv.id!,
          invoiceNumber: inv.number,
          date: inv.date,
          dueDate: inv.dueDate,
          total: inv.total,
          amountPaid: inv.amountPaid,
          pendingAmount: pending,
          isOverdue: isOverdue,
          overdueDays: overdueDays,
        ));
      }

      if (customerHasOverdue) {
        overdueCount++;
        overdueAmount += bal;
      }

      items.add(PartyReceivable(
        customerId: c.id!,
        customerName: c.name,
        phone: c.phone,
        whatsapp: c.whatsapp,
        balance: bal,
        pendingInvoices: pendingInvoices,
        oldestDueDate: oldestDueDate,
        maxOverdueDays: maxOverdueDays,
      ));
    }

    // Include walk-in/unassigned unpaid invoices if any
    final walkInRows = await db.query(
      'invoices',
      where: "business_id = ? AND (customer_id IS NULL OR customer_id = 0) AND status != 'Paid' AND status != 'Cancelled'",
      whereArgs: [businessId],
      orderBy: 'due_date ASC, date ASC',
    );
    final walkInGroups = <String, List<Invoice>>{};
    for (final r in walkInRows) {
      final inv = Invoice.fromMap(r);
      final pending = inv.total - inv.amountPaid;
      if (pending <= 0) continue;
      final name = (inv.customerName != null && inv.customerName!.trim().isNotEmpty)
          ? inv.customerName!.trim()
          : 'Walk-in Customer';
      walkInGroups.putIfAbsent(name, () => []).add(inv);
    }
    for (final entry in walkInGroups.entries) {
      final name = entry.key;
      final invoices = entry.value;
      var groupBalance = 0;
      final pendingItems = <PendingInvoiceItem>[];
      var customerHasOverdue = false;
      var maxOverdueDays = 0;
      String? oldestDueDate;

      for (final inv in invoices) {
        final pending = inv.total - inv.amountPaid;
        groupBalance += pending;
        var isOverdue = false;
        var overdueDays = 0;
        if (inv.dueDate != null && inv.dueDate!.isNotEmpty) {
          if (inv.dueDate!.compareTo(today) < 0) {
            isOverdue = true;
            customerHasOverdue = true;
            final dueDt = DateTime.tryParse(inv.dueDate!);
            if (dueDt != null) {
              overdueDays = todayDt.difference(dueDt).inDays;
              if (overdueDays > maxOverdueDays) maxOverdueDays = overdueDays;
            }
          }
          if (oldestDueDate == null || inv.dueDate!.compareTo(oldestDueDate) < 0) {
            oldestDueDate = inv.dueDate;
          }
        }
        pendingItems.add(PendingInvoiceItem(
          invoiceId: inv.id!,
          invoiceNumber: inv.number,
          date: inv.date,
          dueDate: inv.dueDate,
          total: inv.total,
          amountPaid: inv.amountPaid,
          pendingAmount: pending,
          isOverdue: isOverdue,
          overdueDays: overdueDays,
        ));
      }

      if (groupBalance > 0) {
        totalReceivable += groupBalance;
        if (customerHasOverdue) {
          overdueCount++;
          overdueAmount += groupBalance;
        }
        items.add(PartyReceivable(
          customerId: 0,
          customerName: name,
          phone: null,
          whatsapp: null,
          balance: groupBalance,
          pendingInvoices: pendingItems,
          oldestDueDate: oldestDueDate,
          maxOverdueDays: maxOverdueDays,
        ));
      }
    }

    items.sort((a, b) {
      if (a.maxOverdueDays != b.maxOverdueDays) {
        return b.maxOverdueDays.compareTo(a.maxOverdueDays);
      }
      return b.balance.compareTo(a.balance);
    });

    return ReceivablesSummary(
      totalReceivable: totalReceivable,
      partyCount: items.length,
      overdueCount: overdueCount,
      overdueAmount: overdueAmount,
      items: items,
    );
  }

  Future<PayablesSummary> payablesSummary(int businessId) async {
    final db = await _database;
    final suppList = await suppliers(businessId);
    final items = <PartyPayable>[];
    var totalPayable = 0;

    for (final s in suppList) {
      if (s.id == null) continue;
      final bal = await partyBalance(businessId, 'supplier', s.id!);
      if (bal <= 0) continue;

      totalPayable += bal;
      items.add(PartyPayable(
        supplierId: s.id!,
        supplierName: s.name,
        phone: s.phone,
        whatsapp: s.whatsapp,
        balance: bal,
      ));
    }

    // Check direct / unassigned purchases on credit under supplier:0
    final directBal = await partyBalance(businessId, 'supplier', 0);
    if (directBal > 0) {
      totalPayable += directBal;
      final expRows = await db.query(
        'expenses',
        columns: ['vendor'],
        where: "business_id = ? AND category = 'Purchase'",
        whereArgs: [businessId],
        orderBy: 'id DESC',
        limit: 1,
      );
      final vendorName = expRows.isNotEmpty && expRows.first['vendor'] != null
          ? expRows.first['vendor'] as String
          : 'Direct Vendor';
      items.add(PartyPayable(
        supplierId: 0,
        supplierName: vendorName,
        phone: null,
        whatsapp: null,
        balance: directBal,
      ));
    }

    items.sort((a, b) => b.balance.compareTo(a.balance));

    return PayablesSummary(
      totalPayable: totalPayable,
      partyCount: items.length,
      items: items,
    );
  }

  Future<Map<String, int>> periodTotals(int businessId, String fromDate, {String? toDate}) async {
    final db = await _database;
    Future<int> sumOf(String table, String column, String whereClause, List<Object?> args) async {
      final rows = await db.rawQuery(
          'SELECT COALESCE(SUM($column), 0) AS s FROM $table WHERE $whereClause', args);
      return rows.isEmpty ? 0 : (rows.first['s'] as num).toInt();
    }

    final dateClause = toDate != null ? 'date >= ? AND date <= ?' : 'date >= ?';
    final dateArgs = toDate != null ? [fromDate, toDate] : [fromDate];

    final sales = await sumOf('invoices', 'total', 'business_id = ? AND $dateClause', [businessId, ...dateArgs]);
    final taxable = await sumOf('invoices', 'taxable', 'business_id = ? AND $dateClause', [businessId, ...dateArgs]);
    final purchases = await sumOf('expenses', 'amount', "business_id = ? AND $dateClause AND category = 'Purchase' AND (cancelled_at IS NULL OR cancelled_at = '')", [businessId, ...dateArgs]);
    final expenses = await sumOf('expenses', 'amount', "business_id = ? AND $dateClause AND category != 'Purchase'", [businessId, ...dateArgs]);
    final cogs = await sumOf('ledger', 'debit', "business_id = ? AND $dateClause AND account = 'cogs'", [businessId, ...dateArgs]);
    final collected = await sumOf('payments', 'amount', "business_id = ? AND $dateClause AND type = 'in' AND (cancelled_at IS NULL OR cancelled_at = '')", [businessId, ...dateArgs]);
    return {
      'sales': sales,
      'taxable': taxable,
      'purchases': purchases,
      'expenses': expenses,
      'cogs': cogs,
      'collected': collected,
      'profit': taxable - cogs - expenses,
    };
  }

  Future<List<(String, int)>> expenseBreakdown(int businessId, String fromDate, {String? toDate}) async {
    final db = await _database;
    final dateClause = toDate != null ? 'date >= ? AND date <= ?' : 'date >= ?';
    final dateArgs = toDate != null ? [fromDate, toDate] : [fromDate];
    final rows = await db.rawQuery(
        'SELECT category, SUM(amount) AS s FROM expenses WHERE business_id = ? AND (cancelled_at IS NULL OR cancelled_at = \'\') AND $dateClause AND category != ? '
        'GROUP BY category ORDER BY s DESC',
        [businessId, ...dateArgs, 'Purchase']);
    return rows
        .map((r) => (r['category'] as String? ?? 'Other', (r['s'] as num).toInt()))
        .toList();
  }

  Future<List<(String, int, int)>> bestProducts(int businessId, String fromDate, {String? toDate, int limit = 5}) async {
    final db = await _database;
    final dateClause = toDate != null ? 'invoices.date >= ? AND invoices.date <= ?' : 'invoices.date >= ?';
    final dateArgs = toDate != null ? [fromDate, toDate] : [fromDate];
    final rows = await db.rawQuery(
        'SELECT invoice_items.name AS name, SUM(invoice_items.quantity) AS qty, '
        'SUM(invoice_items.taxable) AS rev FROM invoice_items '
        'JOIN invoices ON invoices.id = invoice_items.invoice_id '
        'WHERE invoices.business_id = ? AND $dateClause '
        'GROUP BY name ORDER BY qty DESC LIMIT ?',
        [businessId, ...dateArgs, limit]);
    return rows
        .map((r) => (
              r['name'] as String? ?? '',
              (r['qty'] as num).toInt(),
              (r['rev'] as num).toInt(),
            ))
        .toList();
  }

  Future<GstTaxSummary> getGstTaxSummary(int businessId, {DateTime? from, DateTime? to}) async {
    final db = await _database;
    final fromDate = from != null ? isoDate(from) : null;
    final toDate = to != null ? isoDate(to) : null;

    final where = <String>['business_id = ?'];
    final args = <Object?>[businessId];
    if (fromDate != null) {
      where.add('date >= ?');
      args.add(fromDate);
    }
    if (toDate != null) {
      where.add('date <= ?');
      args.add(toDate);
    }

    final invRows = await db.query(
      'invoices',
      where: where.join(' AND '),
      whereArgs: args,
    );

    int totalSalesTaxable = 0;
    int totalOutputCgst = 0;
    int totalOutputSgst = 0;
    int totalOutputIgst = 0;
    int b2bCount = 0;
    int b2cCount = 0;

    final custRows = await db.query('customers', where: 'business_id = ?', whereArgs: [businessId]);
    final custGstMap = <int, String?>{};
    for (final c in custRows) {
      custGstMap[c['id'] as int] = c['gstin'] as String?;
    }

    // Sales returns / credit notes reduce output tax (split like the original bill).
    final cnWhere = <String>[
      "r.business_id = ? AND r.party_type = 'customer'",
      "LOWER(COALESCE(r.status, '')) != 'cancelled'",
    ];
    final cnArgs = <Object?>[businessId];
    if (fromDate != null) {
      cnWhere.add('r.date >= ?');
      cnArgs.add(fromDate);
    }
    if (toDate != null) {
      cnWhere.add('r.date <= ?');
      cnArgs.add(toDate);
    }
    final cnRows = await db.rawQuery('''
      SELECT r.taxable, r.tax, COALESCE(inv.igst, 0) AS inv_igst, inv.gst_type AS inv_gst_type
      FROM returns r LEFT JOIN invoices inv ON inv.id = r.invoice_id
      WHERE ${cnWhere.join(' AND ')}
    ''', cnArgs);
    for (final r in cnRows) {
      final tax = (r['tax'] as num?)?.toInt() ?? 0;
      totalSalesTaxable -= (r['taxable'] as num?)?.toInt() ?? 0;
      if (((r['inv_igst'] as num?)?.toInt() ?? 0) > 0 || r['inv_gst_type']?.toString() == 'inter') {
        totalOutputIgst -= tax;
      } else {
        totalOutputCgst -= tax ~/ 2;
        totalOutputSgst -= tax - tax ~/ 2;
      }
    }

    for (final row in invRows) {
      // A cancelled bill is not a supply: no tax is due on it.
      if ((row['status'] as String?)?.trim().toLowerCase() == 'cancelled') continue;
      totalSalesTaxable += (row['taxable'] as num?)?.toInt() ?? 0;
      totalOutputCgst += (row['cgst'] as num?)?.toInt() ?? 0;
      totalOutputSgst += (row['sgst'] as num?)?.toInt() ?? 0;
      totalOutputIgst += (row['igst'] as num?)?.toInt() ?? 0;

      final custId = row['customer_id'] as int?;
      final gstin = custId != null ? custGstMap[custId] : null;
      if (gstin != null && gstin.trim().length >= 15) {
        b2bCount++;
      } else {
        b2cCount++;
      }
    }

    final totalOutputTax = totalOutputCgst + totalOutputSgst + totalOutputIgst;

    final expWhere = <String>["business_id = ? AND category = 'Purchase' AND (cancelled_at IS NULL OR cancelled_at = '')"];
    final expArgs = <Object?>[businessId];
    if (fromDate != null) {
      expWhere.add('date >= ?');
      expArgs.add(fromDate);
    }
    if (toDate != null) {
      expWhere.add('date <= ?');
      expArgs.add(toDate);
    }

    final expRows = await db.query('expenses', where: expWhere.join(' AND '), whereArgs: expArgs);
    int totalPurchasesTaxable = 0;
    for (final e in expRows) {
      totalPurchasesTaxable += (e['amount'] as num?)?.toInt() ?? 0;
    }

    final itcRows = await db.rawQuery(
      "SELECT COALESCE(SUM(debit), 0) AS itc FROM ledger WHERE business_id = ? AND account = 'gst:input' ${fromDate != null ? "AND date >= '$fromDate'" : ''} ${toDate != null ? "AND date <= '$toDate'" : ''}",
      [businessId],
    );
    int itcFromLedger = itcRows.isEmpty ? 0 : (itcRows.first['itc'] as num).toInt();
    if (itcFromLedger == 0) {
      final pTaxRows = await db.rawQuery('''
        SELECT COALESCE(SUM(
          CASE 
            WHEN pi.tax > 100 THEN pi.tax 
            WHEN pi.tax > 0 THEN (pi.taxable * pi.tax / 100)
            ELSE 0 
          END
        ), 0) AS real_itc
        FROM purchase_items pi
        JOIN expenses e ON pi.purchase_id = e.id
        WHERE e.business_id = ? AND e.category = 'Purchase' AND (e.cancelled_at IS NULL OR e.cancelled_at = '')
        ${fromDate != null ? "AND e.date >= '$fromDate'" : ''}
        ${toDate != null ? "AND e.date <= '$toDate'" : ''}
      ''', [businessId]);
      itcFromLedger = pTaxRows.isEmpty ? 0 : (pTaxRows.first['real_itc'] as num).toInt();
    }

    final totalInputCgst = itcFromLedger ~/ 2;
    final totalInputSgst = itcFromLedger ~/ 2;
    const totalInputIgst = 0;
    final totalInputTaxCredit = totalInputCgst + totalInputSgst + totalInputIgst;

    final netCgst = (totalOutputCgst - totalInputCgst).clamp(0, double.infinity).toInt();
    final netSgst = (totalOutputSgst - totalInputSgst).clamp(0, double.infinity).toInt();
    final netIgst = (totalOutputIgst - totalInputIgst).clamp(0, double.infinity).toInt();
    final netTaxPayable = netCgst + netSgst + netIgst;

    final hsnRows = await db.rawQuery(
      'SELECT COUNT(DISTINCT hsn) AS c FROM invoice_items ii JOIN invoices i ON ii.invoice_id = i.id WHERE i.business_id = ?',
      [businessId],
    );
    final hsnCount = hsnRows.isEmpty ? 0 : (hsnRows.first['c'] as num).toInt();

    return GstTaxSummary(
      totalSalesTaxable: totalSalesTaxable,
      totalOutputCgst: totalOutputCgst,
      totalOutputSgst: totalOutputSgst,
      totalOutputIgst: totalOutputIgst,
      totalOutputTax: totalOutputTax,
      totalPurchasesTaxable: totalPurchasesTaxable,
      totalInputCgst: totalInputCgst,
      totalInputSgst: totalInputSgst,
      totalInputIgst: totalInputIgst,
      totalInputTaxCredit: totalInputTaxCredit,
      netCgstPayable: netCgst,
      netSgstPayable: netSgst,
      netIgstPayable: netIgst,
      netTaxPayable: netTaxPayable,
      totalInvoices: invRows.length,
      b2bCount: b2bCount,
      b2cCount: b2cCount,
      hsnCount: hsnCount > 0 ? hsnCount : 1,
    );
  }

  Future<List<Gstr1Section>> getGstr1Data(int businessId, {DateTime? from, DateTime? to}) async {
    final db = await _database;
    final fromDate = from != null ? isoDate(from) : null;
    final toDate = to != null ? isoDate(to) : null;

    final where = <String>['i.business_id = ?'];
    final args = <Object?>[businessId];
    if (fromDate != null) {
      where.add('i.date >= ?');
      args.add(fromDate);
    }
    if (toDate != null) {
      where.add('i.date <= ?');
      args.add(toDate);
    }

    final query = '''
      SELECT i.*, c.gstin as customer_gstin, c.state as customer_state
      FROM invoices i
      LEFT JOIN customers c ON i.customer_id = c.id
      WHERE ${where.join(' AND ')}
      ORDER BY i.date DESC
    ''';
    final rows = await db.rawQuery(query, args);

    final b2b = <Map<String, dynamic>>[];
    final b2cl = <Map<String, dynamic>>[];
    final b2cs = <Map<String, dynamic>>[];
    final exp = <Map<String, dynamic>>[];
    final cancelled = <Map<String, dynamic>>[];

    for (final r in rows) {
      final status = (r['status'] as String?)?.trim().toLowerCase() ?? '';
      if (status == 'cancelled') {
        cancelled.add(r);
        continue;
      }
      final gstin = (r['customer_gstin'] as String?)?.trim() ?? '';
      final total = (r['total'] as num?)?.toInt() ?? 0;
      final igst = (r['igst'] as num?)?.toInt() ?? 0;
      final state = (r['customer_state'] as String?)?.trim().toLowerCase() ?? '';
      final isExport = state == 'export' || state == 'outside india' || state == 'foreign' || state == '96' || state == 'sez';

      if (isExport) {
        exp.add(r);
      } else if (gstin.length >= 15) {
        b2b.add(r);
      } else if (igst > 0 && total > 10000000) {
        b2cl.add(r);
      } else {
        b2cs.add(r);
      }
    }

    // Credit notes (sales returns): the customer's GSTIN and state and the
    // original bill come from their own tables (the returns table has no
    // GSTIN column), and the tax is split into IGST or CGST+SGST the same
    // way as the original bill.
    final retWhere = <String>[
      "r.business_id = ? AND r.party_type = 'customer'",
      "LOWER(COALESCE(r.status, '')) != 'cancelled'",
    ];
    final retArgs = <Object?>[businessId];
    if (fromDate != null) {
      retWhere.add('r.date >= ?');
      retArgs.add(fromDate);
    }
    if (toDate != null) {
      retWhere.add('r.date <= ?');
      retArgs.add(toDate);
    }
    final retRaw = await db.rawQuery('''
      SELECT r.*, c.gstin AS party_gstin, c.state AS customer_state,
             inv.number AS invoice_number, inv.date AS invoice_date,
             COALESCE(inv.igst, 0) AS inv_igst, inv.gst_type AS inv_gst_type
      FROM returns r
      LEFT JOIN customers c ON c.id = r.party_id
      LEFT JOIN invoices inv ON inv.id = r.invoice_id
      WHERE ${retWhere.join(' AND ')}
      ORDER BY r.date DESC
    ''', retArgs);
    final retRows = <Map<String, dynamic>>[
      for (final r in retRaw)
        () {
          final m = Map<String, dynamic>.from(r);
          final tax = (m['tax'] as num?)?.toInt() ?? 0;
          final inter = ((m['inv_igst'] as num?)?.toInt() ?? 0) > 0 || m['inv_gst_type']?.toString() == 'inter';
          m['igst'] = inter ? tax : 0;
          m['cgst'] = inter ? 0 : tax ~/ 2;
          m['sgst'] = inter ? 0 : tax - tax ~/ 2;
          if (inter) m['gst_type'] = 'inter';
          return m;
        }(),
    ];

    // Each document's lines per GST rate: the portal needs one entry per rate
    // (a bill with 5% and 18% items is two entries, never one "11%" entry).
    Future<List<Map<String, dynamic>>> withRates(
        List<Map<String, dynamic>> list, String itemTable, String fk) async {
      if (list.isEmpty) return list;
      final ids = list.map((r) => r['id']).whereType<int>().toList();
      final byDoc = <int, List<Map<String, dynamic>>>{};
      for (var i = 0; i < ids.length; i += 400) {
        final chunk = ids.sublist(i, min(i + 400, ids.length));
        final rateRows = await db.rawQuery(
          'SELECT $fk AS doc, gst_rate AS rt, SUM(taxable) AS txval, SUM(tax) AS tax '
          'FROM $itemTable WHERE $fk IN (${List.filled(chunk.length, '?').join(',')}) '
          'GROUP BY $fk, gst_rate ORDER BY gst_rate',
          chunk,
        );
        for (final rr in rateRows) {
          byDoc.putIfAbsent(rr['doc'] as int, () => []).add({
            'rt': (rr['rt'] as num?)?.toDouble() ?? 0,
            'txval': (rr['txval'] as num?)?.toInt() ?? 0,
            'tax': (rr['tax'] as num?)?.toInt() ?? 0,
          });
        }
      }
      return [
        for (final r in list) {...r, 'rate_lines': byDoc[r['id']] ?? const <Map<String, dynamic>>[]},
      ];
    }

    final b2bR = await withRates(b2b, 'invoice_items', 'invoice_id');
    final b2clR = await withRates(b2cl, 'invoice_items', 'invoice_id');
    final b2csR = await withRates(b2cs, 'invoice_items', 'invoice_id');
    final expR = await withRates(exp, 'invoice_items', 'invoice_id');
    final retR = await withRates(retRows, 'return_items', 'return_id');

    Gstr1Section buildSection(String code, String title, String subtitle, List<Map<String, dynamic>> list) {
      int taxable = 0;
      int cgst = 0;
      int sgst = 0;
      int igst = 0;
      int totalVal = 0;
      for (final itm in list) {
        taxable += (itm['taxable'] as num?)?.toInt() ?? 0;
        cgst += (itm['cgst'] as num?)?.toInt() ?? 0;
        sgst += (itm['sgst'] as num?)?.toInt() ?? 0;
        igst += (itm['igst'] as num?)?.toInt() ?? 0;
        totalVal += (itm['total'] as num?)?.toInt() ?? 0;
      }
      return Gstr1Section(
        code: code,
        title: title,
        subtitle: subtitle,
        count: list.length,
        taxableAmount: taxable,
        cgst: cgst,
        sgst: sgst,
        igst: igst,
        totalTax: cgst + sgst + igst,
        totalValue: totalVal,
        items: list,
      );
    }

    return [
      buildSection('B2B', '4A, 4B, 6B, 6C - B2B Invoices', 'Registered business clients with GSTIN', b2bR),
      buildSection('B2CL', '5A, 5B - B2C Large Invoices', 'Inter-state unregistered supplies > ₹1 Lakh', b2clR),
      buildSection('EXP', '6A, 6B - Export Invoices', 'Exports under LUT/bond or with tax payment & SEZ supplies', expR),
      buildSection('B2CS', '7 - B2C Small Invoices', 'Intra-state & small inter-state retail supplies', b2csR),
      buildSection('CDNR', '9B - Credit / Debit Notes', 'Registered & unregistered sales returns/refunds', retR),
      buildSection('CANC', '13 - Cancelled Documents', 'Cancelled invoices under MCA compliance', cancelled),
    ];
  }

  /// GST portal unit code (UQC) for a product unit typed in the app.
  static String uqcFor(String? unit, String hsn) {
    if (hsn.startsWith('99')) return 'NA'; // services (SAC) have no quantity unit
    final u = (unit ?? '').trim().toLowerCase().replaceAll('.', '');
    const map = {
      'pcs': 'PCS', 'pc': 'PCS', 'piece': 'PCS', 'pieces': 'PCS',
      'nos': 'NOS', 'no': 'NOS', 'number': 'NOS', 'numbers': 'NOS', 'unit': 'UNT', 'units': 'UNT', 'unt': 'UNT',
      'kg': 'KGS', 'kgs': 'KGS', 'kilogram': 'KGS', 'kilo': 'KGS',
      'g': 'GMS', 'gm': 'GMS', 'gms': 'GMS', 'gram': 'GMS', 'grams': 'GMS',
      'l': 'LTR', 'ltr': 'LTR', 'ltrs': 'LTR', 'litre': 'LTR', 'liter': 'LTR', 'litres': 'LTR',
      'ml': 'MLT', 'mlt': 'MLT', 'millilitre': 'MLT',
      'm': 'MTR', 'mtr': 'MTR', 'mtrs': 'MTR', 'meter': 'MTR', 'metre': 'MTR',
      'box': 'BOX', 'boxes': 'BOX', 'dozen': 'DOZ', 'doz': 'DOZ', 'dz': 'DOZ',
      'pack': 'PAC', 'pac': 'PAC', 'packet': 'PAC', 'pkt': 'PAC',
      'set': 'SET', 'sets': 'SET', 'bottle': 'BTL', 'btl': 'BTL', 'bag': 'BAG', 'bags': 'BAG',
      'pair': 'PRS', 'pairs': 'PRS', 'roll': 'ROL', 'rolls': 'ROL', 'ton': 'TON', 'tonne': 'TON',
      'quintal': 'QTL', 'qtl': 'QTL', 'sqft': 'SQF', 'sq ft': 'SQF', 'sqm': 'SQM', 'can': 'CAN',
      'carton': 'CTN', 'ctn': 'CTN', 'bundle': 'BDL', 'bdl': 'BDL', 'tablet': 'TBS', 'tablets': 'TBS',
    };
    return map[u] ?? (u.isEmpty ? 'NOS' : 'OTH');
  }

  /// HSN summary (GSTR-1 Table 12). [recipient]: 'b2b' = bills to customers
  /// with a GSTIN, 'b2c' = everyone else (the portal wants the two apart);
  /// null = all. Rows are per HSN + GST rate + unit, as the portal needs.
  Future<List<HsnTaxSummaryItem>> getHsnSummary(int businessId,
      {DateTime? from, DateTime? to, String? recipient}) async {
    final db = await _database;
    final fromDate = from != null ? isoDate(from) : null;
    final toDate = to != null ? isoDate(to) : null;

    final where = <String>['i.business_id = ?', "LOWER(COALESCE(i.status, '')) != 'cancelled'"];
    final args = <Object?>[businessId];
    if (fromDate != null) {
      where.add('i.date >= ?');
      args.add(fromDate);
    }
    if (toDate != null) {
      where.add('i.date <= ?');
      args.add(toDate);
    }
    const hasGstin = "LENGTH(TRIM(COALESCE(c.gstin, ''))) >= 15";
    if (recipient == 'b2b') where.add(hasGstin);
    if (recipient == 'b2c') where.add('NOT ($hasGstin)');

    // A missing HSN stays empty so the pre-filing check flags it (never a
    // made-up code).
    final query = '''
      SELECT 
        TRIM(COALESCE(ii.hsn, '')) as hsn,
        MIN(ii.name) as description,
        ii.gst_rate,
        LOWER(TRIM(COALESCE(ii.unit, ''))) as unit,
        SUM(ii.quantity) as qty,
        SUM(ii.taxable) as taxable,
        SUM(CASE WHEN i.gst_type = 'inter' OR (i.igst IS NOT NULL AND i.igst > 0) THEN ii.tax ELSE 0 END) as igst_tax,
        SUM(CASE WHEN i.gst_type != 'inter' AND (i.igst IS NULL OR i.igst = 0) THEN ii.tax ELSE 0 END) as intra_tax
      FROM invoice_items ii
      JOIN invoices i ON ii.invoice_id = i.id
      LEFT JOIN customers c ON c.id = i.customer_id
      WHERE ${where.join(' AND ')}
      GROUP BY TRIM(COALESCE(ii.hsn, '')), ii.gst_rate, LOWER(TRIM(COALESCE(ii.unit, '')))
      ORDER BY taxable DESC
    ''';

    final rows = await db.rawQuery(query, args);
    return rows.map((r) {
      final gstRate = (r['gst_rate'] as num?)?.toDouble() ?? 0;
      final taxable = (r['taxable'] as num?)?.toInt() ?? 0;
      final igst = (r['igst_tax'] as num?)?.toInt() ?? 0;
      final intra = (r['intra_tax'] as num?)?.toInt() ?? 0;
      final cgst = intra ~/ 2;
      final sgst = intra - cgst;
      final totalTax = igst + cgst + sgst;
      final qty = (r['qty'] as num?)?.toDouble() ?? 0.0;
      final hsn = r['hsn'] as String? ?? '';
      final desc = r['description'] as String? ?? 'Goods / Services';

      return HsnTaxSummaryItem(
        hsn: hsn,
        description: desc,
        uqc: uqcFor(r['unit'] as String?, hsn),
        totalQuantity: qty,
        taxableValue: taxable,
        gstRate: gstRate,
        cgst: cgst,
        sgst: sgst,
        igst: igst,
        totalTax: totalTax,
        totalValue: taxable + totalTax,
      );
    }).toList();
  }

  Future<List<Gstr2bEntry>> getGstr2bData(int businessId, {DateTime? from, DateTime? to}) async {
    final db = await _database;
    final where = <String>['business_id = ?', "category = 'Purchase'", "(cancelled_at IS NULL OR cancelled_at = '')"];
    final args = <Object?>[businessId];
    if (from != null) {
      where.add('date >= ?');
      args.add(isoDate(from));
    }
    if (to != null) {
      where.add('date <= ?');
      args.add(isoDate(to));
    }

    final expRows = await db.query(
      'expenses',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC',
    );

    final supplierList = await suppliers(businessId);
    final supplierMap = <String, Supplier>{};
    for (final s in supplierList) {
      supplierMap[s.name.trim().toLowerCase()] = s;
    }

    final biz = await getBusiness(businessId);
    final bizState = biz?.state?.trim().toLowerCase() ?? '';

    final List<Gstr2bEntry> entries = [];
    int idx = 1;
    for (final exp in expRows) {
      final vendor = (exp['vendor'] as String?)?.trim() ?? 'Supplier';
      final totalAmount = (exp['amount'] as num?)?.toInt() ?? 0;
      final date = exp['date'] as String? ?? isoDate(DateTime.now());
      final expId = exp['id'] as int;

      final sup = supplierMap[vendor.toLowerCase()];
      final supplierGstin = sup?.gstin?.trim() ?? '';
      final supState = sup?.state?.trim().toLowerCase() ?? '';
      final isInterstate = supState.isNotEmpty && bizState.isNotEmpty && supState != bizState;

      final pItems = await db.query(
        'purchase_items',
        where: 'purchase_id = ?',
        whereArgs: [expId],
      );

      int taxableValue = 0;
      int totalTax = 0;
      for (final item in pItems) {
        final taxVal = (item['taxable'] as num?)?.toInt() ?? 0;
        final taxRate = (item['tax'] as num?)?.toDouble() ?? 0;
        taxableValue += taxVal;
        if (taxRate > 100) {
          totalTax += taxRate.round();
        } else if (taxRate > 0) {
          totalTax += (taxVal * taxRate / 100).round();
        }
      }

      if (taxableValue == 0) {
        taxableValue = totalAmount;
      }

      int igst = 0;
      int cgst = 0;
      int sgst = 0;
      if (isInterstate) {
        igst = totalTax;
      } else {
        cgst = totalTax ~/ 2;
        sgst = totalTax ~/ 2;
      }

      final hasGstin = supplierGstin.length >= 15;
      final matchStatus = hasGstin ? 'Matched' : 'Missing in 2B';
      final itcEligibility = (hasGstin && totalTax > 0) ? 'Eligible' : 'Ineligible';

      entries.add(Gstr2bEntry(
        id: idx++,
        supplierGstin: supplierGstin,
        supplierName: vendor,
        invoiceNumber: 'PUR-${(100 + expId)}',
        invoiceDate: date,
        invoiceValue: totalAmount,
        taxableValue: taxableValue,
        igst: igst,
        cgst: cgst,
        sgst: sgst,
        itcEligibility: itcEligibility,
        matchStatus: matchStatus,
        expenseId: expId,
        diffTax: 0,
        diffValue: 0,
      ));
    }

    return entries;
  }

  Future<Gstr3bSummary> getGstr3bData(int businessId, {String? period, DateTime? from, DateTime? to}) async {
    final summary = await getGstTaxSummary(businessId, from: from, to: to);
    final selectedPeriod = period ?? 'Current Month';

    return Gstr3bSummary(
      period: selectedPeriod,
      outwardTaxableSupplies: summary.totalSalesTaxable,
      outwardIgst: summary.totalOutputIgst,
      outwardCgst: summary.totalOutputCgst,
      outwardSgst: summary.totalOutputSgst,
      outwardCess: 0,
      itcAvailableIgst: summary.totalInputIgst,
      itcAvailableCgst: summary.totalInputCgst,
      itcAvailableSgst: summary.totalInputSgst,
      itcAvailableCess: 0,
      itcIneligible: 0,
      exemptSupplies: 0,
      netTaxPayableIgst: summary.netIgstPayable,
      netTaxPayableCgst: summary.netCgstPayable,
      netTaxPayableSgst: summary.netSgstPayable,
      totalTaxPayableCash: summary.netTaxPayable,
    );
  }

  Future<List<TransactionRecord>> recentTransactions(
    int businessId, {
    int? limit = 50,
    String? fromDate,
    String? toDate,
    bool includeOrders = false,
  }) async {
    final db = await _database;
    final List<TransactionRecord> list = [];

    final invWhere = <String>['business_id = ?'];
    final invArgs = <Object?>[businessId];
    if (fromDate != null && fromDate.isNotEmpty) {
      invWhere.add('date >= ?');
      invArgs.add(fromDate);
    }
    if (toDate != null && toDate.isNotEmpty) {
      invWhere.add('date <= ?');
      invArgs.add(toDate);
    }
    final invs = await db.query('invoices',
        where: invWhere.join(' AND '), whereArgs: invArgs,
        orderBy: 'date DESC, id DESC', limit: limit);
    for (final r in invs) {
      final total = (r['total'] as num?)?.toInt() ?? 0;
      final paid = (r['amount_paid'] as num?)?.toInt() ?? 0;
      final due = (total - paid) > 0 ? (total - paid) : 0;
      list.add(TransactionRecord(
        id: r['id'] as int,
        type: TransactionType.sale,
        number: r['number'] as String,
        partyName: r['customer_name'] as String?,
        date: r['date'] as String,
        amount: total,
        paidAmount: paid,
        outstandingAmount: due,
        status: r['status'] as String? ?? 'Finalized',
        paymentMode: r['payment_mode'] as String?,
        notes: r['notes'] as String?,
        refId: r['id'] as int,
      ));
    }

    final expWhere = <String>['business_id = ?'];
    final expArgs = <Object?>[businessId];
    if (fromDate != null && fromDate.isNotEmpty) {
      expWhere.add('date >= ?');
      expArgs.add(fromDate);
    }
    if (toDate != null && toDate.isNotEmpty) {
      expWhere.add('date <= ?');
      expArgs.add(toDate);
    }
    final exps = await db.query('expenses',
        where: expWhere.join(' AND '), whereArgs: expArgs,
        orderBy: 'date DESC, id DESC', limit: limit);
    for (final r in exps) {
      final cat = r['category'] as String? ?? 'Expense';
      final isPurchase = cat == 'Purchase';
      final amt = (r['amount'] as num?)?.toInt() ?? 0;
      list.add(TransactionRecord(
        id: r['id'] as int,
        type: isPurchase ? TransactionType.purchase : TransactionType.expense,
        number: isPurchase ? 'PUR-${r['id']}' : 'EXP-${r['id']}',
        partyName: (r['vendor'] as String?)?.isNotEmpty == true
            ? r['vendor'] as String
            : (r['category'] as String?),
        date: r['date'] as String,
        amount: amt,
        paidAmount: amt,
        outstandingAmount: 0,
        // Cancelled bills stay listed (like cancelled sales bills), marked.
        status: (r['cancelled_at'] as String?)?.isNotEmpty == true ? 'Cancelled' : 'Paid',
        paymentMode: r['mode'] as String?,
        notes: r['description'] as String?,
        refId: r['id'] as int,
      ));
    }

    final payWhere = <String>[
      'business_id = ?',
      "(reference IS NULL OR reference != 'initial_sale')",
      "(reference IS NULL OR reference != 'initial_purchase')",
      "(invoice_number NOT LIKE 'PUR-%' OR invoice_number IS NULL)",
      "(type != 'expense' OR type IS NULL)",
    ];
    final payArgs = <Object?>[businessId];
    if (fromDate != null && fromDate.isNotEmpty) {
      payWhere.add('date >= ?');
      payArgs.add(fromDate);
    }
    if (toDate != null && toDate.isNotEmpty) {
      payWhere.add('date <= ?');
      payArgs.add(toDate);
    }
    final pays = await db.query('payments',
        where: payWhere.join(' AND '),
        whereArgs: payArgs,
        orderBy: 'date DESC, id DESC', limit: limit);
    for (final r in pays) {
      final isIn = r['type'] == 'in' || r['party_type'] == 'customer';
      final amt = (r['amount'] as num?)?.toInt() ?? 0;
      final invNum = r['invoice_number'] as String?;
      final displayNum = (invNum != null && invNum.isNotEmpty)
          ? 'PAY-${r['id']} ($invNum)'
          : (r['invoice_number'] as String? ?? 'PAY-${r['id']}');
      final note = (r['notes'] as String?)?.isNotEmpty == true
          ? r['notes'] as String
          : (invNum != null && invNum.isNotEmpty ? 'Payment for $invNum' : null);
      list.add(TransactionRecord(
        id: r['id'] as int,
        type: isIn ? TransactionType.paymentIn : TransactionType.paymentOut,
        number: displayNum,
        partyName: r['party_name'] as String?,
        date: (r['date'] as String?) ?? todayIso(),
        amount: amt,
        paidAmount: amt,
        outstandingAmount: 0,
        status: (r['cancelled_at'] as String?)?.isNotEmpty == true ? 'Cancelled' : 'Completed',
        paymentMode: r['mode'] as String?,
        notes: note,
        refId: r['invoice_id'] as int?,
      ));
    }

    if (includeOrders) {
      final soWhere = <String>['business_id = ?'];
      final soArgs = <Object?>[businessId];
      if (fromDate != null && fromDate.isNotEmpty) {
        soWhere.add('date >= ?');
        soArgs.add(fromDate);
      }
      if (toDate != null && toDate.isNotEmpty) {
        soWhere.add('date <= ?');
        soArgs.add(toDate);
      }
      final soRows = await db.query('sales_orders',
          where: soWhere.join(' AND '), whereArgs: soArgs,
          orderBy: 'date DESC, id DESC', limit: limit);
      for (final r in soRows) {
        final amt = (r['total'] as num?)?.toInt() ?? 0;
        list.add(TransactionRecord(
          id: r['id'] as int,
          type: TransactionType.salesOrder,
          number: r['number'] as String? ?? 'SO-${r['id']}',
          partyName: r['customer_name'] as String?,
          date: (r['date'] as String?) ?? todayIso(),
          amount: amt,
          paidAmount: 0,
          outstandingAmount: amt,
          status: (r['status'] as String?) ?? 'Pending',
          paymentMode: null,
          notes: r['notes'] as String?,
          refId: r['id'] as int,
        ));
      }

      final poWhere = <String>['business_id = ?'];
      final poArgs = <Object?>[businessId];
      if (fromDate != null && fromDate.isNotEmpty) {
        poWhere.add('date >= ?');
        poArgs.add(fromDate);
      }
      if (toDate != null && toDate.isNotEmpty) {
        poWhere.add('date <= ?');
        poArgs.add(toDate);
      }
      final poRows = await db.query('purchase_orders',
          where: poWhere.join(' AND '), whereArgs: poArgs,
          orderBy: 'date DESC, id DESC', limit: limit);
      for (final r in poRows) {
        final amt = (r['total'] as num?)?.toInt() ?? 0;
        list.add(TransactionRecord(
          id: r['id'] as int,
          type: TransactionType.purchaseOrder,
          number: r['number'] as String? ?? 'PO-${r['id']}',
          partyName: r['supplier_name'] as String?,
          date: (r['date'] as String?) ?? todayIso(),
          amount: amt,
          paidAmount: 0,
          outstandingAmount: amt,
          status: (r['status'] as String?) ?? 'Draft',
          paymentMode: null,
          notes: r['notes'] as String?,
          refId: r['id'] as int,
        ));
      }
    }

    final retWhere = <String>['business_id = ?'];
    final retArgs = <Object?>[businessId];
    if (fromDate != null && fromDate.isNotEmpty) {
      retWhere.add('date >= ?');
      retArgs.add(fromDate);
    }
    if (toDate != null && toDate.isNotEmpty) {
      retWhere.add('date <= ?');
      retArgs.add(toDate);
    }
    final retRows = await db.query('returns',
        where: retWhere.join(' AND '),
        whereArgs: retArgs,
        orderBy: 'date DESC, id DESC',
        limit: limit);
    for (final r in retRows) {
      final amt = (r['total'] as num?)?.toInt() ?? 0;
      final isCustomer = (r['party_type'] as String?) == 'customer';
      list.add(TransactionRecord(
        id: r['id'] as int,
        type: isCustomer ? TransactionType.saleReturn : TransactionType.purchaseReturn,
        number: r['number'] as String? ?? (isCustomer ? 'CN-${r['id']}' : 'DN-${r['id']}'),
        partyName: r['party_name'] as String?,
        date: (r['date'] as String?) ?? todayIso(),
        amount: amt,
        paidAmount: amt,
        outstandingAmount: 0,
        status: (r['status'] as String?) ?? 'Finalized',
        paymentMode: null,
        notes: r['reason'] as String?,
        refId: r['id'] as int,
      ));
    }

    list.sort((a, b) {
      final c = b.date.compareTo(a.date);
      if (c != 0) return c;
      return b.id.compareTo(a.id);
    });

    if (limit != null && list.length > limit) {
      return list.sublist(0, limit);
    }
    return list;
  }

  Future<List<BillProfitRecord>> billWiseProfitReport(
    int businessId, {
    String? fromDate,
    String? toDate,
  }) async {
    final db = await _database;
    final where = <String>['business_id = ?', "status != 'Cancelled'"];
    final args = <Object?>[businessId];
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add('date >= ?');
      args.add(fromDate);
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add('date <= ?');
      args.add(toDate);
    }

    final invoiceRows = await db.query(
      'invoices',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC, id DESC',
    );

    final results = <BillProfitRecord>[];

    for (final inv in invoiceRows) {
      final invId = inv['id'] as int;
      final number = inv['number'] as String? ?? 'INV-$invId';
      final customerName = inv['customer_name'] as String? ?? 'Walk-in Customer';
      final customerId = inv['customer_id'] as int?;
      final date = inv['date'] as String? ?? '';
      final taxable = (inv['taxable'] as num?)?.toInt() ?? 0;
      final total = (inv['total'] as num?)?.toInt() ?? 0;

      final itemRows = await db.query(
        'invoice_items',
        where: 'invoice_id = ?',
        whereArgs: [invId],
      );

      int calculatedCogs = 0;
      final items = <BillProfitItemRecord>[];

      for (final it in itemRows) {
        final prodId = it['product_id'] as int?;
        final name = it['name'] as String? ?? 'Product';
        final qty = (it['quantity'] as num?)?.toDouble() ?? 1.0;
        final price = (it['price'] as num?)?.toInt() ?? 0;
        final itemTaxable = (it['taxable'] as num?)?.toInt() ?? (price * qty).round();

        int purchasePrice = 0;
        String unit = 'pc';
        if (prodId != null) {
          final pRows = await db.query('products', where: 'id = ?', whereArgs: [prodId], limit: 1);
          if (pRows.isNotEmpty) {
            final p = pRows.first;
            final pp = (p['purchase_price'] as num?)?.toInt() ?? 0;
            final ca = (p['cost_average'] as num?)?.toInt() ?? 0;
            purchasePrice = pp > 0 ? pp : ca;
            unit = p['unit'] as String? ?? 'pc';
          }
        }

        final lineCost = (purchasePrice * qty).round();
        calculatedCogs += lineCost;
        final lineProfit = itemTaxable - lineCost;
        final lineMargin = itemTaxable > 0 ? (lineProfit / itemTaxable) * 100 : 0.0;

        items.add(BillProfitItemRecord(
          name: name,
          quantity: qty,
          unit: unit,
          salePrice: price,
          costPrice: purchasePrice,
          taxable: itemTaxable,
          totalCost: lineCost,
          profit: lineProfit,
          margin: lineMargin,
        ));
      }

      int finalCogs = calculatedCogs;
      if (finalCogs == 0) {
        final ledgerCogs = await db.rawQuery(
          "SELECT COALESCE(SUM(debit), 0) AS c FROM ledger WHERE business_id = ? AND ref_type = 'invoice' AND ref_id = ? AND account = 'cogs'",
          [businessId, invId],
        );
        if (ledgerCogs.isNotEmpty) {
          final lc = (ledgerCogs.first['c'] as num).toInt();
          if (lc > 0) finalCogs = lc;
        }
      }

      final revenueBase = taxable > 0 ? taxable : total;
      final profit = revenueBase - finalCogs;
      final margin = revenueBase > 0 ? (profit / revenueBase) * 100 : 0.0;

      results.add(BillProfitRecord(
        invoiceId: invId,
        number: number,
        customerName: customerName,
        customerId: customerId,
        date: date,
        total: total,
        taxable: taxable,
        cogs: finalCogs,
        profit: profit,
        margin: margin,
        items: items,
      ));
    }

    return results;
  }

  Future<SalesSummaryReportData> salesSummaryReport(
    int businessId, {
    String? fromDate,
    String? toDate,
  }) async {
    final db = await _database;
    final where = <String>['business_id = ?', "status != 'Cancelled'"];
    final args = <Object?>[businessId];
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add('date >= ?');
      args.add(fromDate);
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add('date <= ?');
      args.add(toDate);
    }

    final invoiceRows = await db.query(
      'invoices',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC, id DESC',
    );

    int totalGross = 0;
    int totalTaxable = 0;
    int totalCgst = 0;
    int totalSgst = 0;
    int totalIgst = 0;
    int totalPaid = 0;
    final paymentModes = <String, int>{};
    final invoices = <Invoice>[];

    for (final row in invoiceRows) {
      final inv = Invoice.fromMap(row);
      invoices.add(inv);
      totalGross += inv.total;
      totalTaxable += inv.taxable;
      totalCgst += inv.cgst;
      totalSgst += inv.sgst;
      totalIgst += inv.igst;
      totalPaid += inv.amountPaid;

      final mode = inv.paymentMode?.trim();
      final effectiveMode = (mode != null && mode.isNotEmpty) ? mode : 'Credit';
      paymentModes[effectiveMode] = (paymentModes[effectiveMode] ?? 0) + inv.total;
    }

    final totalTax = totalCgst + totalSgst + totalIgst;
    final totalDue = totalGross - totalPaid;

    return SalesSummaryReportData(
      totalGrossSales: totalGross,
      totalTaxable: totalTaxable,
      totalTax: totalTax,
      totalCgst: totalCgst,
      totalSgst: totalSgst,
      totalIgst: totalIgst,
      totalPaid: totalPaid,
      totalDue: totalDue > 0 ? totalDue : 0,
      invoiceCount: invoices.length,
      paymentModes: paymentModes,
      invoices: invoices,
    );
  }

  Future<List<StaffMember>> staffMembers(int businessId, {bool includeInactive = false}) async {
    final db = await _database;
    final where = 'business_id = ?${includeInactive ? '' : ' AND is_active = 1'}';
    final rows = await db.query('staff_members', where: where, whereArgs: [businessId], orderBy: 'id ASC');
    return rows.map(StaffMember.fromMap).toList();
  }

  Future<int> upsertStaffMember(StaffMember staff) async {
    final db = await _database;
    await _requireStaffEditAllowed(db, staff);
    final map = staff.toMap();
    if (staff.id == null) {
      await _assertQuota(db, staff.businessId, 'staff');
      final id = await db.insert('staff_members', map);
      await _audit(staff.businessId, action: 'create', entity: 'staff', entityId: id, after: map);
      await _enqueueSync(staff.businessId, entity: 'staff', entityId: id, op: 'create', payload: jsonEncode(map));
      return id;
    }
    await db.update('staff_members', map, where: 'id = ? AND business_id = ?', whereArgs: [staff.id, staff.businessId]);
    await _audit(staff.businessId, action: 'update', entity: 'staff', entityId: staff.id, after: map);
    await _enqueueSync(staff.businessId, entity: 'staff', entityId: staff.id!, op: 'upsert', payload: jsonEncode(map));
    return staff.id!;
  }

  // ===================== Recycle bin (12 hours) =====================

  static const Duration recycleWindow = Duration(hours: 12);

  Future<void> _ensureRecycleBin(DatabaseExecutor db) => db.execute('''
    CREATE TABLE IF NOT EXISTS recycle_bin (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      business_id INTEGER NOT NULL,
      uid TEXT,
      entity TEXT NOT NULL,
      title TEXT,
      subtitle TEXT,
      amount INTEGER DEFAULT 0,
      snapshot TEXT,
      deleted_at TEXT NOT NULL,
      deleted_by TEXT,
      restored_at TEXT,
      restored_as TEXT
    )''');

  Map<String, Object?> _binPayload(Map<String, Object?> row) => {
        for (final k in const ['uid', 'entity', 'title', 'subtitle', 'amount', 'snapshot', 'deleted_at', 'deleted_by', 'restored_at', 'restored_as'])
          k: row[k],
      };

  Future<String?> _uidOf(DatabaseExecutor db, String table, Object? id) async {
    if (id == null) return null;
    final rows = await db.query(table, columns: ['uid'], where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first['uid'] as String?;
  }

  /// Keeps what was deleted for 12 hours (on every phone of the business).
  Future<void> _putInRecycleBin(
    int businessId, {
    required String entity,
    required String title,
    String subtitle = '',
    int amount = 0,
    required Map<String, Object?> snapshot,
  }) async {
    if (_isRemoteApply) return; // the deleting phone sends its own entry
    try {
      final db = await _database;
      await _ensureRecycleBin(db);
      final row = <String, Object?>{
        'business_id': businessId,
        'uid': Repository.newSyncUid(),
        'entity': entity,
        'title': title,
        'subtitle': subtitle,
        'amount': amount,
        'snapshot': jsonEncode(snapshot),
        'deleted_at': DateTime.now().toUtc().toIso8601String(),
        'deleted_by': session.currentUser,
      };
      final id = await db.insert('recycle_bin', row);
      await _enqueueSync(businessId,
          entity: 'txn_recycle_bin', entityId: id, op: 'upsert', payload: jsonEncode(_binPayload(row)));
    } catch (e) {
      // Never block the delete itself.
      ErrorReporter.report(e, where: 'Recycle bin: keep copy');
    }
  }

  Future<void> _applyRemoteRecycleBin(Database db, int bizId, Map<String, dynamic> data) async {
    final uid = data['uid']?.toString();
    if (uid == null || uid.isEmpty) return;
    await _ensureRecycleBin(db);
    final values = <String, Object?>{
      for (final k in const ['entity', 'title', 'subtitle', 'amount', 'snapshot', 'deleted_at', 'deleted_by', 'restored_at', 'restored_as'])
        if (data.containsKey(k)) k: data[k],
    };
    final existing =
        await db.query('recycle_bin', where: 'business_id = ? AND uid = ?', whereArgs: [bizId, uid], limit: 1);
    if (existing.isEmpty) {
      await db.insert('recycle_bin', {...values, 'business_id': bizId, 'uid': uid});
    } else if (existing.first['restored_at'] == null || values['restored_at'] != null) {
      await db.update('recycle_bin', values, where: 'id = ?', whereArgs: [existing.first['id']]);
    }
  }

  /// What was deleted in the last 12 hours, newest first (restored ones too,
  /// marked, so nobody restores the same thing twice).
  Future<List<RecycleBinEntry>> recycleBin(int businessId, {DateTime? now}) async {
    final db = await _database;
    await _ensureRecycleBin(db);
    final since = (now ?? DateTime.now()).toUtc().subtract(recycleWindow).toIso8601String();
    final rows = await db.query('recycle_bin',
        where: 'business_id = ? AND deleted_at >= ?', whereArgs: [businessId, since], orderBy: 'deleted_at DESC');
    return rows.map(RecycleBinEntry.fromRow).toList();
  }

  Future<Map<String, Object?>> _invoiceSnapshot(DatabaseExecutor db, int businessId, int invoiceId) async {
    final inv = (await db.query('invoices',
            where: 'business_id = ? AND id = ?', whereArgs: [businessId, invoiceId], limit: 1))
        .firstOrNull;
    if (inv == null) return {};
    final items = await db.rawQuery(
        'SELECT ii.*, p.uid AS product_uid FROM invoice_items ii LEFT JOIN products p ON p.id = ii.product_id WHERE ii.invoice_id = ?',
        [invoiceId]);
    return {...inv, 'customer_uid': await _uidOf(db, 'customers', inv['customer_id']), 'items': items};
  }

  /// Puts a deleted record back. Returns a short description of the result
  /// (e.g. "Restored as INV-0012"). Throws [StateError] when it can't be.
  Future<String> restoreFromRecycleBin(int businessId, RecycleBinEntry entry) async {
    final db = await _database;
    await _ensureRecycleBin(db);
    final fresh = (await db.query('recycle_bin', where: 'id = ?', whereArgs: [entry.id], limit: 1)).firstOrNull;
    if (fresh == null) throw StateError('This item is no longer in the recycle bin.');
    if (fresh['restored_at'] != null) throw StateError('Already restored.');
    if (entry.timeLeft(DateTime.now()).isNegative) {
      throw StateError('More than 12 hours have passed; this can no longer be restored.');
    }
    final snap = Map<String, dynamic>.from(jsonDecode((fresh['snapshot'] ?? '{}').toString()) as Map);
    // Bringing something back needs the same switch as deleting it.
    switch (entry.entity) {
      case 'invoice':
        _requirePermission(StaffPermission.salesDelete);
      case 'customer' || 'supplier':
        _requirePermission(StaffPermission.partiesDelete);
      case 'product':
        _requirePermission(StaffPermission.itemsDelete);
      case 'purchase':
        _requirePermission(StaffPermission.purchasesDelete);
      case 'payment':
        _requirePermission(snap['type'] == 'out' ? StaffPermission.purchasesDelete : StaffPermission.salesDelete);
      case 'staff':
        _requirePermission(StaffPermission.staffManage);
    }
    String? s(String k) => snap[k]?.toString();
    String result;
    switch (entry.entity) {
      case 'invoice':
        final customerId =
            await _localParty(db, 'customers', businessId, snap['customer_uid'], (snap['customer_name'] ?? '').toString());
        final newId = await finalizeSale(
          businessId: businessId,
          number: (snap['number'] ?? '').toString(),
          customerId: customerId,
          customerName: (snap['customer_name'] ?? 'Walk-in Customer').toString(),
          billingAddress: s('billing_address'),
          customerPhone: s('customer_phone'),
          customerGstin: s('customer_gstin'),
          date: (snap['date'] ?? todayIso()).toString(),
          dueDate: s('due_date'),
          gstType: s('gst_type') ?? 'gst',
          quote: _quoteFromRemote(snap),
          lines: await _linesFromRemote(db, businessId, (snap['items'] as List?) ?? const []),
          paymentMode: s('payment_mode'),
          notes: s('notes'),
          amountPaid: _safeInt(snap['amount_paid']) ?? 0,
          shipToName: s('ship_to_name'),
          shipToAddress: s('ship_to_address'),
          shipToState: s('ship_to_state'),
          shipToPincode: s('ship_to_pincode'),
          placeOfSupply: s('place_of_supply'),
          poNumber: s('po_number'),
          poDate: s('po_date'),
          vehicleNumber: s('vehicle_number'),
          lrRrNumber: s('lr_rr_number'),
          reverseCharge: (_safeInt(snap['reverse_charge']) ?? 0) == 1,
        );
        final number = (await db.query('invoices', columns: ['number'], where: 'id = ?', whereArgs: [newId])).first['number'];
        result = 'Restored as $number';
      case 'customer':
      case 'supplier':
        final table = entry.entity == 'customer' ? 'customers' : 'suppliers';
        final id = await _localIdForUid(db, table, businessId, snap['uid']) ?? _safeInt(snap['id']);
        final row = id == null
            ? null
            : (await db.query(table, where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1)).firstOrNull;
        if (row == null) {
          throw StateError('The ${entry.kindLabel.toLowerCase()} is not on this phone yet. Sync and try again.');
        }
        if (entry.entity == 'customer') {
          await upsertCustomer(Customer.fromMap(row)..inactive = false, businessIdOverride: businessId);
        } else {
          await upsertSupplier(Supplier.fromMap(row)..inactive = false, businessIdOverride: businessId);
        }
        result = 'Restored ${row['name']}';
      case 'product':
        final id = await _localIdForUid(db, 'products', businessId, snap['uid']) ?? _safeInt(snap['id']);
        final row = id == null
            ? null
            : (await db.query('products', where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1)).firstOrNull;
        if (row == null) throw StateError('This item is not on this phone yet. Sync and try again.');
        await db.update('products', {'inactive': 0}, where: 'id = ?', whereArgs: [row['id']]);
        final restored = await db.query('products', where: 'id = ?', whereArgs: [row['id']], limit: 1);
        await _enqueueSync(businessId,
            entity: 'product', entityId: row['id'] as int, op: 'upsert', payload: jsonEncode(restored.first));
        result = 'Restored ${row['name']}';
      case 'staff':
        final id = await _localIdForUid(db, 'staff_members', businessId, snap['uid']) ?? _safeInt(snap['id']);
        final row = id == null
            ? null
            : (await db.query('staff_members', where: 'business_id = ? AND id = ?', whereArgs: [businessId, id], limit: 1))
                .firstOrNull;
        if (row == null) throw StateError('This staff member is not on this phone yet. Sync and try again.');
        final staff = StaffMember.fromMap(row);
        if ((await findStaffByPhone(staff.phone, businessId: businessId)) != null) {
          throw StateError('Another active staff member already uses ${staff.phone}.');
        }
        await upsertStaffMember(staff.copyWith(isActive: true));
        result = 'Restored ${staff.name}';
      case 'payment':
        int? invId = await _localIdForUid(db, 'invoices', businessId, snap['invoice_uid']);
        if (invId == null && snap['invoice_number'] != null) {
          invId = (await db.query('invoices',
                  columns: ['id'], where: 'business_id = ? AND number = ?', whereArgs: [businessId, snap['invoice_number']], limit: 1))
              .firstOrNull?['id'] as int?;
        }
        final partyType = (snap['party_type'] ?? 'customer').toString();
        final partyId =
            await _localIdForUid(db, partyType == 'supplier' ? 'suppliers' : 'customers', businessId, snap['party_uid']);
        await recordPayment(
          businessId: businessId,
          partyType: partyType,
          amount: _safeInt(snap['amount']) ?? 0,
          date: (snap['date'] ?? todayIso()).toString(),
          mode: s('mode'),
          invoiceIds: invId == null ? null : [invId],
          partyId: partyId,
          partyName: s('party_name'),
        );
        result = 'Payment restored';
      case 'purchase':
        final supplierId =
            await _localParty(db, 'suppliers', businessId, snap['supplier_uid'], (snap['vendor'] ?? '').toString());
        final items = <(int?, String, double, int, double)>[];
        for (final raw in (snap['items'] as List? ?? const [])) {
          final it = Map<String, dynamic>.from(raw as Map);
          final name = (it['name'] ?? 'Item').toString();
          final qty = _safeDouble(it['quantity']) ?? 1.0;
          final price = _safeInt(it['price']) ?? 0;
          final tax = _safeInt(it['tax']) ?? 0;
          final base = price * qty;
          final rate = base > 0 ? (tax * 10000 / base).round() / 100 : 0.0;
          final productId = await _localIdForUid(db, 'products', businessId, it['product_uid']) ??
              await _localIdByName(db, 'products', businessId, name);
          items.add((productId, name, qty, price, rate));
        }
        await createPurchase(
          businessId: businessId,
          supplierId: supplierId,
          supplierName: (snap['vendor'] ?? 'Supplier').toString(),
          date: (snap['date'] ?? todayIso()).toString(),
          items: items,
          amountPaid: _safeInt(snap['amount_paid']) ?? 0,
          paymentMode: s('payment_mode'),
          notes: s('notes'),
        );
        result = 'Purchase restored';
      default:
        throw StateError('This item cannot be restored.');
    }
    final done = <String, Object?>{
      'restored_at': DateTime.now().toUtc().toIso8601String(),
      'restored_as': result,
    };
    await db.update('recycle_bin', done, where: 'id = ?', whereArgs: [entry.id]);
    await _enqueueSync(businessId,
        entity: 'txn_recycle_bin', entityId: entry.id, op: 'upsert', payload: jsonEncode(_binPayload({...fresh, ...done})));
    return result;
  }

  Future<void> deleteStaffMember(int businessId, int id) async {
    _requirePermission(StaffPermission.staffManage);
    final db = await _database;
    final syncInfo = await _deleteSyncInfo(db, 'staff_members', id);
    final staffRow = (await db.query('staff_members', where: 'id = ? AND business_id = ?', whereArgs: [id, businessId], limit: 1)).firstOrNull;
    await db.update('staff_members', {'is_active': 0}, where: 'id = ? AND business_id = ?', whereArgs: [id, businessId]);
    if (staffRow != null && staffRow['is_active'] != 0) {
      await _putInRecycleBin(businessId,
          entity: 'staff',
          title: (staffRow['name'] ?? 'Staff').toString(),
          subtitle: '${staffRow['role_title'] ?? staffRow['role'] ?? ''} · ${staffRow['phone'] ?? ''}',
          snapshot: {'id': id, 'uid': staffRow['uid']});
    }
    await _audit(businessId, action: 'delete', entity: 'staff', entityId: id);
    await _enqueueSync(businessId, entity: 'staff', entityId: id, op: 'delete', uid: syncInfo.$1, payload: syncInfo.$2);
  }

  Future<StaffMember?> findStaffByPhone(String phone, {int? businessId}) async {
    final db = await _database;
    final cleanPhone = phone.trim().replaceAll(RegExp(r'[^0-9]'), '');
    if (cleanPhone.isEmpty) return null;
    final last10 = cleanPhone.length >= 10 ? cleanPhone.substring(cleanPhone.length - 10) : cleanPhone;

    final where = businessId != null
        ? '(phone LIKE ? OR phone LIKE ?) AND business_id = ? AND is_active = 1'
        : '(phone LIKE ? OR phone LIKE ?) AND is_active = 1';
    final args = businessId != null
        ? ['%$last10%', '%$cleanPhone%', businessId]
        : ['%$last10%', '%$cleanPhone%'];

    final rows = await db.query('staff_members', where: where, whereArgs: args, limit: 1);
    if (rows.isNotEmpty) {
      return StaffMember.fromMap(rows.first);
    }
    return null;
  }

  /// Each bill line's cost at the time of sale, in line order (null when unknown).
  Future<List<int?>> _lineCosts(DatabaseExecutor ex, int invoiceId) async {
    final rows = await ex.query('invoice_items', columns: ['cost'], where: 'invoice_id = ?', whereArgs: [invoiceId], orderBy: 'id ASC');
    return [for (final r in rows) (r['cost'] as num?)?.toInt()];
  }

  /// Drops changes of [businessId] that have not been uploaded yet. Used only
  /// for the Play reviewer's sample store when the server could not be asked
  /// whether it already has one, so the sample set is never uploaded twice.
  Future<void> discardPendingUploads(int businessId) async {
    final db = await _database;
    await db.delete('sync_queue', where: "business_id = ? AND status != 'synced'", whereArgs: [businessId]);
  }

  Future<void> seedDemoStaffIfEmpty(int businessId) async {
    final existing = await staffMembers(businessId);
    if (existing.isNotEmpty) return;
    final cashier = StaffMember(
      businessId: businessId,
      name: 'Ramesh (Cashier)',
      phone: '9876500001',
      role: UserRole.cashier,
      pin: '1234',
    );
    final salesman = StaffMember(
      businessId: businessId,
      name: 'Priya (Salesman)',
      phone: '9876500002',
      role: UserRole.salesman,
      pin: '1234',
    );
    await upsertStaffMember(cashier);
    await upsertStaffMember(salesman);
  }

  Future<InvoiceCustomizationSettings> getInvoiceCustomizationSettings(int businessId) async {
    final db = await _database;
    final rows = await db.query(
      'invoice_customization_settings',
      where: 'business_id = ?',
      whereArgs: [businessId],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      return InvoiceCustomizationSettings.fromMap(rows.first);
    }
    return InvoiceCustomizationSettings(businessId: businessId);
  }

  Future<void> saveInvoiceCustomizationSettings(InvoiceCustomizationSettings settings) async {
    _requirePermission(StaffPermission.settings);
    final db = await _database;
    final map = settings.toMap();
    await db.insert(
      'invoice_customization_settings',
      map,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _audit(
      settings.businessId,
      action: 'update',
      entity: 'invoice_customization_settings',
      entityId: 0,
      after: map,
    );
    // Bills look the same from every phone of the business.
    await _enqueueSync(settings.businessId,
        entity: 'txn_invoice_settings', entityId: settings.businessId, op: 'upsert', payload: jsonEncode(map));
  }

  /// The owner set, changed or removed the app-lock PIN: the owner's other
  /// phones of this business follow (see Session.applySyncedPinHash).
  Future<void> shareAppLock(int businessId, String? pinHash) => _enqueueSync(businessId,
      entity: 'txn_app_lock',
      entityId: businessId,
      op: 'upsert',
      payload: jsonEncode({'pin_hash': pinHash ?? '', 'changed_at': timestampNow()}));

  Future<void> _applyRemoteInvoiceSettings(Database db, int bizId, Map<String, dynamic> data) async {
    final values = await _remoteColumns(db, 'invoice_customization_settings', data);
    // Pictures (logo, signature) are files on the phone that made them.
    values.remove('logo');
    values.remove('signature');
    final existing = await db.query('invoice_customization_settings',
        where: 'business_id = ?', whereArgs: [bizId], limit: 1);
    if (existing.isNotEmpty) {
      await db.update('invoice_customization_settings', values,
          where: 'business_id = ?', whereArgs: [bizId]);
    } else {
      await db.insert('invoice_customization_settings',
          {...values, 'id': 'biz_$bizId', 'business_id': bizId},
          conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  Future<CashflowReportData> getCashflowReport(
    int businessId, {
    String accountType = 'all',
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final db = await _database;
    final startIso = isoDate(startDate);
    final endIso = isoDate(endDate);

    String accountClause;
    if (accountType == 'cash') {
      accountClause = "l.account = 'cash'";
    } else if (accountType == 'bank') {
      accountClause = "(l.account = 'bank' OR l.account LIKE 'bank:%')";
    } else {
      accountClause = "(l.account = 'cash' OR l.account = 'bank' OR l.account LIKE 'bank:%')";
    }

    final openingRows = await db.rawQuery(
      'SELECT COALESCE(SUM(l.debit - l.credit), 0) AS opening '
      'FROM ledger l '
      'WHERE l.business_id = ? AND $accountClause AND l.date < ?',
      [businessId, startIso],
    );
    final openingCash = openingRows.isEmpty ? 0 : (openingRows.first['opening'] as num).toInt();

    final rows = await db.rawQuery('''
      SELECT
        l.id,
        l.date,
        l.account,
        l.debit,
        l.credit,
        l.ref_type,
        l.ref_id,
        l.note,
        p.party_name AS payment_party_name,
        p.type AS payment_type,
        p.mode AS payment_mode,
        e.vendor AS expense_vendor,
        e.category AS expense_category,
        inv.customer_name AS invoice_customer_name,
        ba.bank_name AS bank_name
      FROM ledger l
      LEFT JOIN payments p ON (l.ref_type = 'payment' AND l.ref_id = p.id)
      LEFT JOIN expenses e ON (l.ref_type = 'expense' AND l.ref_id = e.id)
      LEFT JOIN invoices inv ON (l.ref_type = 'invoice' AND l.ref_id = inv.id)
      LEFT JOIN bank_accounts ba ON (l.account = ('bank:' || ba.id))
      WHERE l.business_id = ?
        AND $accountClause
        AND l.date >= ? AND l.date <= ?
      ORDER BY l.date DESC, l.id DESC
    ''', [businessId, startIso, endIso]);

    final moneyInList = <CashflowEntry>[];
    final moneyOutList = <CashflowEntry>[];
    int totalMoneyIn = 0;
    int totalMoneyOut = 0;

    for (final r in rows) {
      final debit = (r['debit'] as num?)?.toInt() ?? 0;
      final credit = (r['credit'] as num?)?.toInt() ?? 0;
      if (debit == 0 && credit == 0) continue;

      final isMoneyIn = debit > 0;
      final amount = isMoneyIn ? debit : credit;
      final refType = r['ref_type'] as String?;
      final note = r['note'] as String?;
      final paymentParty = (r['payment_party_name'] as String?)?.trim();
      final invoiceCust = (r['invoice_customer_name'] as String?)?.trim();
      final expenseVendor = (r['expense_vendor'] as String?)?.trim();
      final expenseCat = (r['expense_category'] as String?)?.trim();
      final bankName = (r['bank_name'] as String?)?.trim();
      final accountStr = r['account'] as String? ?? 'cash';
      final paymentType = r['payment_type'] as String?;

      String partyName;
      if (paymentParty != null && paymentParty.isNotEmpty) {
        partyName = paymentParty;
      } else if (invoiceCust != null && invoiceCust.isNotEmpty) {
        partyName = invoiceCust;
      } else if (expenseVendor != null && expenseVendor.isNotEmpty) {
        partyName = expenseVendor;
      } else if (refType == 'opening' || (note != null && note.toLowerCase().contains('opening balance'))) {
        partyName = 'Opening Balance';
      } else if (note != null && note.trim().isNotEmpty) {
        partyName = note.trim();
      } else if (expenseCat != null && expenseCat.isNotEmpty) {
        partyName = expenseCat;
      } else {
        partyName = accountStr == 'cash' ? 'Cash in Hand' : (bankName ?? 'Bank Account');
      }

      String txType;
      if (refType == 'invoice') {
        txType = 'Sales';
      } else if (refType == 'purchase' || expenseCat == 'Purchase') {
        txType = 'Purchase';
      } else if (refType == 'expense' || paymentType == 'expense') {
        txType = 'Expense';
      } else if (refType == 'payment') {
        if (paymentType == 'in') {
          txType = 'Sales';
        } else if (paymentType == 'out') {
          txType = 'Payment Out';
        } else {
          txType = isMoneyIn ? 'Sales' : 'Payment Out';
        }
      } else if (refType == 'transfer' || (note != null && note.toLowerCase().contains('transfer'))) {
        txType = 'Transfer';
      } else if (refType == 'opening') {
        txType = 'Opening Balance';
      } else {
        txType = isMoneyIn ? 'Sales' : 'Expense';
      }

      final displayAccount = accountStr == 'cash'
          ? 'Cash'
          : (bankName != null && bankName.isNotEmpty ? bankName : 'Bank');

      final entry = CashflowEntry(
        id: (r['id'] as num).toInt(),
        date: r['date'] as String? ?? todayIso(),
        partyName: partyName,
        transactionType: txType,
        amount: amount,
        isMoneyIn: isMoneyIn,
        account: accountStr,
        accountDisplayName: displayAccount,
        note: note,
        refType: refType,
        refId: (r['ref_id'] as num?)?.toInt(),
      );

      if (isMoneyIn) {
        moneyInList.add(entry);
        totalMoneyIn += amount;
      } else {
        moneyOutList.add(entry);
        totalMoneyOut += amount;
      }
    }

    final closingCash = openingCash + totalMoneyIn - totalMoneyOut;

    return CashflowReportData(
      openingCash: openingCash,
      moneyIn: totalMoneyIn,
      moneyOut: totalMoneyOut,
      closingCash: closingCash,
      moneyInList: moneyInList,
      moneyOutList: moneyOutList,
    );
  }
}

extension on List<Map<String, Object?>> {
  Map<String, Object?>? get firstOrNull => isEmpty ? null : first;
}

/// A plan limit (bills per year, customers, items ...) is used up.
class PlanQuotaExceeded implements Exception {
  const PlanQuotaExceeded({required this.kind, required this.limit, required this.used});

  /// invoice, purchase, customer, supplier, item or staff.
  final String kind;
  final int limit;
  final int used;

  String get label => const {
        'invoice': 'sales bills this year',
        'purchase': 'purchase bills this year',
        'customer': 'customers',
        'supplier': 'suppliers',
        'item': 'items',
        'staff': 'staff users',
      }[kind] ?? kind;

  @override
  String toString() =>
      'Your plan includes $limit $label and all $used are used. Upgrade your plan to add more.';
}
