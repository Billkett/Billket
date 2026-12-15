import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;
import '../core/error_reporter.dart';

class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();

  /// Tables whose rows are synced between devices and carry a global `uid`.
  static const List<String> syncUidTables = [
    'customers',
    'suppliers',
    'products',
    'invoices',
    'payments',
    'expenses',
    'stock_moves',
    'cheques',
    'bank_accounts',
    'staff_members',
    // Added 2026-12-03: returns and purchase orders now sync between phones.
    'returns',
    'purchase_orders',
    // Added 2026-12-03 (release 1.0.18): estimates, sales orders, challans.
    'quotations',
    'sales_orders',
    'delivery_challans',
  ];

  Database? _db;
  bool get _supportsSqlite =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Future<Database> get database async {
    if (_db != null) return _db!;
    if (kIsWeb) return _connectWeb();
    if (_supportsSqlite) return _connect();
    return _connectFfi();
  }

  Future<Database> _connectWeb() async {
    if (_db != null) return _db!;
    ffi.sqfliteFfiInit();
    _db = await ffi.databaseFactoryFfi.openDatabase(
      ffi.inMemoryDatabasePath,
      options: ffi.OpenDatabaseOptions(version: 1, onCreate: createSchema),
    );
    return _db!;
  }

  Future<Database> _connect() async {
    return _db ??= await openDatabase(
      '${await getDatabasesPath()}/ledger_pilot.db',
      version: 1,
      onConfigure: _configureDurability,
      onCreate: createSchema,
      onOpen: _migrate,
    );
  }

  /// A saved bill must survive a crash, the app being killed or the battery
  /// dying right after "Saved". FULL makes SQLite wait until each commit is
  /// really on the phone's storage before it reports success.
  static Future<void> _configureDurability(Database db) async {
    try {
      await db.rawQuery('PRAGMA synchronous = FULL');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
  }

  Future<Database> _connectFfi() async {
    if (_db != null) return _db!;
    ffi.sqfliteFfiInit();
    final dir = await getApplicationSupportDirectory();
    _db = await ffi.databaseFactoryFfi.openDatabase(
      '${dir.path}/ledger_pilot.db',
      options: ffi.OpenDatabaseOptions(
          version: 1, onConfigure: _configureDurability, onCreate: createSchema, onOpen: _migrate),
    );
    return _db!;
  }

  static Future<void> _addColumnIfNotExists(
    DatabaseExecutor db,
    String table,
    String column,
    String typeDefinition,
  ) async {
    try {
      final info = await db.rawQuery('PRAGMA table_info($table)');
      final exists = info.any((col) => col['name'] == column);
      if (!exists) {
        await db.execute('ALTER TABLE $table ADD COLUMN $column $typeDefinition;');
      }
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
  }

  static final Expando<Future<void>> _syncSchemaReady = Expando<Future<void>>();

  /// Adds the multi-device sync columns/tables if missing. Idempotent and cached per
  /// database handle, so sync code can call it before every use regardless of how the
  /// database was opened.
  /// Purchase bills and payments are cancelled, never deleted: the record
  /// stays (for GST and the audit trail) with when and why it was cancelled.
  /// Additive only.
  static Future<void> ensureVoidColumns(DatabaseExecutor db) async {
    for (final table in const ['expenses', 'payments']) {
      await _addColumnIfNotExists(db, table, 'cancelled_at', 'TEXT');
      await _addColumnIfNotExists(db, table, 'cancel_reason', 'TEXT');
    }
  }

  static Future<void> ensureSyncSchema(Database db) {
    return _syncSchemaReady[db] ??= _createSyncSchema(db);
  }

  static Future<void> _createSyncSchema(Database db) async {
    // Multi-device sync: every synced row gets a device-generated global id. Local
    // integer ids clash across phones (both phones have an invoice #5), so sync
    // matches records by uid. Existing rows keep NULL and receive a uid lazily the
    // first time they are synced. Additive only — no existing data is touched.
    for (final table in syncUidTables) {
      await _addColumnIfNotExists(db, table, 'uid', 'TEXT');
      try {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_${table}_uid ON $table (uid);');
      } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    }
    // Lookups by customer / bill / product. Without these, Home and reports
    // read whole tables (found with 15,000 bills). Additive only.
    for (final sql in const [
      'CREATE INDEX IF NOT EXISTS idx_ledger_biz_account ON ledger (business_id, account)',
      'CREATE INDEX IF NOT EXISTS idx_invoices_biz_customer ON invoices (business_id, customer_id)',
      'CREATE INDEX IF NOT EXISTS idx_invoices_biz_date ON invoices (business_id, date)',
      'CREATE INDEX IF NOT EXISTS idx_invoice_items_invoice ON invoice_items (invoice_id)',
      'CREATE INDEX IF NOT EXISTS idx_stock_moves_product ON stock_moves (product_id)',
      'CREATE INDEX IF NOT EXISTS idx_payments_biz_date ON payments (business_id, date)',
      'CREATE INDEX IF NOT EXISTS idx_expenses_biz_date ON expenses (business_id, date)',
    ]) {
      try {
        await db.execute(sql);
      } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    }
    // Remember which rows existed before uids were introduced. Their uids get an
    // `L-` prefix so the server and other phones know they may hold the same record
    // under a different uid and can still match it by number / name.
    try {
      await db.execute(
          'CREATE TABLE IF NOT EXISTS sync_meta (key TEXT PRIMARY KEY, value TEXT)');
      for (final table in syncUidTables) {
        await db.execute(
            "INSERT OR IGNORE INTO sync_meta (key, value) SELECT 'legacy_max_id.$table', CAST(COALESCE(MAX(id), 0) AS TEXT) FROM $table");
      }
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    // Remote changes that could not be applied are parked here and retried, instead
    // of blocking every later change or being silently skipped.
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS sync_remote_failures (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          business_id INTEGER,
          entity TEXT,
          entity_uid TEXT,
          change_json TEXT NOT NULL,
          error TEXT,
          attempts INTEGER DEFAULT 1,
          created_at TEXT NOT NULL,
          last_attempt_at TEXT
        );
      ''');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
  }

  static Future<void> _migrate(Database db) async {
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN upi_id TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS cheques (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          business_id INTEGER NOT NULL,
          cheque_number TEXT NOT NULL,
          bank_name TEXT,
          bank_account_id INTEGER,
          party_type TEXT,
          party_id INTEGER,
          party_name TEXT,
          amount INTEGER DEFAULT 0,
          date TEXT NOT NULL,
          clearing_date TEXT,
          type TEXT NOT NULL,
          status TEXT DEFAULT 'Pending',
          bounce_reason TEXT,
          notes TEXT
        );
      ''');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await _addColumnIfNotExists(db, 'products', 'barcode_enabled', 'INTEGER DEFAULT 0');
      await db.execute("UPDATE products SET barcode_enabled = 1 WHERE barcode IS NOT NULL AND TRIM(barcode) != '';");
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE bank_accounts ADD COLUMN ifsc TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute("ALTER TABLE bank_accounts ADD COLUMN account_type TEXT DEFAULT 'Current';");
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE quotations ADD COLUMN is_proforma INTEGER DEFAULT 0;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE quotation_items ADD COLUMN discount_percent REAL DEFAULT 0;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE quotation_items ADD COLUMN unit TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN invoice_phone TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN invoice_email TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN terms_sales TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN terms_quotation TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN terms_purchase TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN terms_challan TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute("ALTER TABLE businesses ADD COLUMN signature_text TEXT DEFAULT 'Authorised Signatory';");
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN show_empty_signature_box INTEGER DEFAULT 1;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN show_payment_qr INTEGER DEFAULT 1;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN bank_account_id INTEGER;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute("ALTER TABLE businesses ADD COLUMN quotation_prefix TEXT DEFAULT 'EST';");
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN quotation_sequence INTEGER DEFAULT 0;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute("ALTER TABLE businesses ADD COLUMN purchase_prefix TEXT DEFAULT 'PUR';");
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE businesses ADD COLUMN purchase_sequence INTEGER DEFAULT 0;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE delivery_challans ADD COLUMN invoice_id INTEGER;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE delivery_challans ADD COLUMN invoice_number TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE delivery_challans ADD COLUMN vehicle_no TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE delivery_challans ADD COLUMN notes TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE delivery_challan_items ADD COLUMN price INTEGER DEFAULT 0;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE delivery_challan_items ADD COLUMN unit TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS purchase_items (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          purchase_id INTEGER NOT NULL,
          product_id INTEGER,
          name TEXT NOT NULL,
          quantity REAL DEFAULT 1,
          price INTEGER DEFAULT 0,
          tax INTEGER DEFAULT 0,
          unit TEXT DEFAULT 'pc'
        );
      ''');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS staff_members (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          business_id INTEGER NOT NULL,
          name TEXT NOT NULL,
          phone TEXT NOT NULL,
          email TEXT,
          role TEXT NOT NULL,
          pin TEXT,
          is_active INTEGER DEFAULT 1,
          created_at TEXT NOT NULL,
          permissions TEXT,
          role_title TEXT
        );
      ''');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    try {
      await db.execute('ALTER TABLE products ADD COLUMN expiry_date TEXT;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    // Release 1.0.18: per-staff permissions and custom role names (additive).
    await _addColumnIfNotExists(db, 'staff_members', 'permissions', 'TEXT');
    await _addColumnIfNotExists(db, 'staff_members', 'role_title', 'TEXT');
    try {
      await db.execute('UPDATE businesses SET allow_negative_stock = 1 WHERE allow_negative_stock = 0 OR allow_negative_stock IS NULL;');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }

    // Commercial Invoice Overhaul Migration (Idempotent)
    await _addColumnIfNotExists(db, 'invoices', 'billing_address', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'customer_phone', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'customer_gstin', 'TEXT');
    await _addColumnIfNotExists(db, 'quotations', 'billing_address', 'TEXT');
    await _addColumnIfNotExists(db, 'sales_orders', 'billing_address', 'TEXT');
    await _addColumnIfNotExists(db, 'delivery_challans', 'billing_address', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'ship_to_name', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'ship_to_address', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'ship_to_state', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'ship_to_pincode', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'place_of_supply', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'po_number', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'po_date', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'vehicle_number', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'eway_bill_number', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'lr_rr_number', 'TEXT');
    await _addColumnIfNotExists(db, 'invoices', 'reverse_charge', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'invoices', 'custom_fields_json', "TEXT DEFAULT '{}'");
    await _addColumnIfNotExists(db, 'invoices', 'charges_json', "TEXT DEFAULT '[]'");
    await _addColumnIfNotExists(db, 'invoice_items', 'unit', 'TEXT');
    // Cost of the line at the time of sale (paise), for the web's profit figure.
    await _addColumnIfNotExists(db, 'invoice_items', 'cost', 'INTEGER');

    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS invoice_customization_settings (
          id TEXT PRIMARY KEY,
          business_id INTEGER NOT NULL,
          theme_style TEXT NOT NULL DEFAULT 'classic_grid',
          primary_color_hex TEXT NOT NULL DEFAULT '#1E3A8A',
          show_hsn_column INTEGER NOT NULL DEFAULT 1,
          show_unit_column INTEGER NOT NULL DEFAULT 1,
          show_discount_column INTEGER NOT NULL DEFAULT 1,
          show_tax_column INTEGER NOT NULL DEFAULT 1,
          show_hsn_summary_table INTEGER NOT NULL DEFAULT 1,
          show_bank_details INTEGER NOT NULL DEFAULT 1,
          show_upi_qr INTEGER NOT NULL DEFAULT 1,
          show_signature_box INTEGER NOT NULL DEFAULT 1,
          show_ship_to INTEGER NOT NULL DEFAULT 1,
          show_po_details INTEGER NOT NULL DEFAULT 0,
          show_vehicle_details INTEGER NOT NULL DEFAULT 0,
          show_pan INTEGER NOT NULL DEFAULT 1,
          show_phone INTEGER NOT NULL DEFAULT 1,
          show_email INTEGER NOT NULL DEFAULT 1,
          show_address INTEGER NOT NULL DEFAULT 1,
          show_gstin INTEGER NOT NULL DEFAULT 1,
          show_terms INTEGER NOT NULL DEFAULT 1,
          show_declaration INTEGER NOT NULL DEFAULT 1,
          bank_qr_placement TEXT NOT NULL DEFAULT 'left',
          signature_placement TEXT NOT NULL DEFAULT 'right',
          logo_placement TEXT NOT NULL DEFAULT 'left',
          signature_image_path TEXT,
          declaration_text TEXT NOT NULL DEFAULT 'We declare that this invoice shows the actual price of the goods/services described and that all particulars are true and correct.',
          custom_title_override TEXT,
          business_name_override TEXT,
          updated_at TEXT NOT NULL
        );
      ''');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'show_email', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'show_address', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'show_gstin', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'show_terms', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'show_declaration', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'bank_qr_placement', "TEXT NOT NULL DEFAULT 'left'");
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'signature_placement', "TEXT NOT NULL DEFAULT 'right'");
    await _addColumnIfNotExists(db, 'invoice_customization_settings', 'business_name_override', 'TEXT');

    await _addColumnIfNotExists(db, 'businesses', 'subscription_tier', "TEXT DEFAULT 'free'");
    await _addColumnIfNotExists(db, 'businesses', 'subscription_status', "TEXT DEFAULT 'active'");
    await _addColumnIfNotExists(db, 'businesses', 'subscription_expires_at', 'TEXT');

    await _addColumnIfNotExists(db, 'sales_order_items', 'unit', 'TEXT');
    await _addColumnIfNotExists(db, 'sales_order_items', 'gst_rate', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'sales_order_items', 'taxable', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'sales_order_items', 'tax', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'sales_order_items', 'discount', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'sales_order_items', 'hsn', 'TEXT');

    await _addColumnIfNotExists(db, 'purchase_order_items', 'unit', 'TEXT');
    await _addColumnIfNotExists(db, 'purchase_order_items', 'gst_rate', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'purchase_order_items', 'taxable', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'purchase_order_items', 'tax', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'purchase_order_items', 'discount', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'purchase_order_items', 'hsn', 'TEXT');

    await _addColumnIfNotExists(db, 'purchase_items', 'taxable', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'purchase_items', 'discount', 'INTEGER DEFAULT 0');
    await _addColumnIfNotExists(db, 'purchase_items', 'hsn', 'TEXT');

    await ensureVoidColumns(db);
    await ensureSyncSchema(db);

    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS subscription_orders (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          order_id TEXT NOT NULL UNIQUE,
          tier TEXT NOT NULL,
          amount INTEGER NOT NULL,
          currency TEXT NOT NULL DEFAULT 'INR',
          status TEXT NOT NULL DEFAULT 'created',
          payment_id TEXT UNIQUE,
          signature TEXT,
          created_at TEXT NOT NULL,
          paid_at TEXT
        );
      ''');
    } catch (e) { ErrorReporter.migration(e, where: 'Database upgrade'); }
  }

  /// Lets tests drive the real repository against an in-memory database.
  @visibleForTesting
  void useDatabaseForTesting(Database db) => _db = db;

  @visibleForTesting
  Future<void> migrateForTesting(Database db) => _migrate(db);

  Future<void> createSchema(Database db, int version) async {
    await db.execute('''
      CREATE TABLE businesses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        owner_name TEXT,
        business_phone TEXT,
        email TEXT,
        address TEXT,
        state TEXT,
        city TEXT,
        pin_code TEXT,
        country TEXT DEFAULT 'India',
        logo TEXT,
        signature TEXT,
        website TEXT,
        gstin TEXT,
        pan TEXT,
        industry TEXT,
        upi_id TEXT,
        tax_registered INTEGER DEFAULT 0,
        composition_scheme INTEGER DEFAULT 0,
        invoice_prefix TEXT DEFAULT 'INV',
        invoice_sequence INTEGER DEFAULT 0,
        allow_negative_stock INTEGER DEFAULT 1,
        fy_start TEXT DEFAULT '2026-04-01',
        currency TEXT DEFAULT 'INR',
        invoice_phone TEXT,
        invoice_email TEXT,
        terms_sales TEXT,
        terms_quotation TEXT,
        terms_purchase TEXT,
        terms_challan TEXT,
        signature_text TEXT DEFAULT 'Authorised Signatory',
        show_empty_signature_box INTEGER DEFAULT 1,
        show_payment_qr INTEGER DEFAULT 1,
        bank_account_id INTEGER,
        quotation_prefix TEXT DEFAULT 'EST',
        quotation_sequence INTEGER DEFAULT 0,
        purchase_prefix TEXT DEFAULT 'PUR',
        purchase_sequence INTEGER DEFAULT 0,
        subscription_tier TEXT DEFAULT 'free',
        subscription_status TEXT DEFAULT 'active',
        subscription_expires_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE customers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        name TEXT NOT NULL,
        phone TEXT,
        whatsapp TEXT,
        email TEXT,
        billing_address TEXT,
        shipping_address TEXT,
        gstin TEXT,
        pan TEXT,
        state TEXT,
        city TEXT,
        pin TEXT,
        opening_balance INTEGER DEFAULT 0,
        credit_limit INTEGER DEFAULT 0,
        payment_terms INTEGER DEFAULT 0,
        customer_type TEXT DEFAULT 'Retail',
        customer_group TEXT,
        notes TEXT,
        loyalty_points INTEGER DEFAULT 0,
        inactive INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE suppliers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        name TEXT NOT NULL,
        phone TEXT,
        whatsapp TEXT,
        email TEXT,
        address TEXT,
        gstin TEXT,
        pan TEXT,
        state TEXT,
        opening_balance INTEGER DEFAULT 0,
        credit_period INTEGER DEFAULT 0,
        supplier_group TEXT,
        notes TEXT,
        inactive INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        name TEXT NOT NULL,
        sku TEXT,
        item_code TEXT,
        category TEXT,
        brand TEXT,
        hsn TEXT,
        barcode TEXT,
        unit TEXT DEFAULT 'pc',
        gst_rate INTEGER DEFAULT 0,
        purchase_price INTEGER DEFAULT 0,
        sale_price INTEGER DEFAULT 0,
        wholesale_price INTEGER DEFAULT 0,
        retail_price INTEGER DEFAULT 0,
        mrp INTEGER DEFAULT 0,
        min_selling_price INTEGER DEFAULT 0,
        stock INTEGER DEFAULT 0,
        cost_average INTEGER DEFAULT 0,
        low_stock_threshold INTEGER DEFAULT 5,
        tax_included INTEGER DEFAULT 0,
        has_batch INTEGER DEFAULT 0,
        has_serial INTEGER DEFAULT 0,
        image_path TEXT,
        description TEXT,
        expiry_date TEXT,
        barcode_enabled INTEGER DEFAULT 0,
        inactive INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE invoices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        number TEXT NOT NULL,
        customer_id INTEGER,
        customer_name TEXT,
        billing_address TEXT,
        customer_phone TEXT,
        customer_gstin TEXT,
        date TEXT NOT NULL,
        due_date TEXT,
        gst_type TEXT DEFAULT 'gst',
        subtotal INTEGER DEFAULT 0,
        discount INTEGER DEFAULT 0,
        discount_type TEXT,
        discount_rate REAL DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        cgst INTEGER DEFAULT 0,
        sgst INTEGER DEFAULT 0,
        igst INTEGER DEFAULT 0,
        cess INTEGER DEFAULT 0,
        round_off INTEGER DEFAULT 0,
        total INTEGER DEFAULT 0,
        amount_paid INTEGER DEFAULT 0,
        payment_mode TEXT,
        status TEXT DEFAULT 'Finalized',
        notes TEXT,
        ship_to_name TEXT,
        ship_to_address TEXT,
        ship_to_state TEXT,
        ship_to_pincode TEXT,
        place_of_supply TEXT,
        po_number TEXT,
        po_date TEXT,
        vehicle_number TEXT,
        eway_bill_number TEXT,
        lr_rr_number TEXT,
        reverse_charge INTEGER DEFAULT 0,
        custom_fields_json TEXT DEFAULT '{}',
        charges_json TEXT DEFAULT '[]'
      )
    ''');

    await db.execute(
        'CREATE UNIQUE INDEX idx_invoices_number\n  ON invoices (business_id, number)');

    await db.execute('''
      CREATE TABLE invoice_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        product_id INTEGER,
        name TEXT,
        hsn TEXT,
        gst_rate INTEGER DEFAULT 0,
        quantity REAL DEFAULT 0,
        price INTEGER DEFAULT 0,
        discount INTEGER DEFAULT 0,
        discount_percent REAL DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        tax INTEGER DEFAULT 0,
        unit TEXT,
        cost INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE stock_moves (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        product_id INTEGER NOT NULL,
        change_qty REAL DEFAULT 0,
        qty_after REAL DEFAULT 0,
        move_type TEXT,
        ref_type TEXT,
        ref_id INTEGER,
        date TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        party_type TEXT,
        party_id INTEGER,
        party_name TEXT,
        invoice_id INTEGER,
        invoice_number TEXT,
        amount INTEGER DEFAULT 0,
        mode TEXT,
        date TEXT,
        reference TEXT,
        type TEXT,
        notes TEXT,
        cancelled_at TEXT,
        cancel_reason TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE expenses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        category TEXT,
        amount INTEGER DEFAULT 0,
        mode TEXT,
        date TEXT,
        description TEXT,
        vendor TEXT,
        cancelled_at TEXT,
        cancel_reason TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE ledger (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        date TEXT,
        account TEXT,
        debit INTEGER DEFAULT 0,
        credit INTEGER DEFAULT 0,
        ref_type TEXT,
        ref_id INTEGER,
        note TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE audit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        actor TEXT DEFAULT 'owner',
        action TEXT,
        entity TEXT,
        entity_id INTEGER,
        before TEXT,
        after TEXT,
        timestamp TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE quotations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        number TEXT NOT NULL,
        customer_id INTEGER,
        customer_name TEXT,
        billing_address TEXT,
        customer_phone TEXT,
        customer_gstin TEXT,
        date TEXT NOT NULL,
        expiry_date TEXT,
        gst_type TEXT DEFAULT 'gst',
        subtotal INTEGER DEFAULT 0,
        discount INTEGER DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        cgst INTEGER DEFAULT 0,
        sgst INTEGER DEFAULT 0,
        igst INTEGER DEFAULT 0,
        total INTEGER DEFAULT 0,
        status TEXT DEFAULT 'Open',
        notes TEXT,
        is_proforma INTEGER DEFAULT 0
      )
    ''');

    await db.execute(
        'CREATE UNIQUE INDEX idx_quotations_number ON quotations (business_id, number)');

    await db.execute('''
      CREATE TABLE quotation_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        quotation_id INTEGER NOT NULL,
        product_id INTEGER,
        name TEXT,
        hsn TEXT,
        gst_rate INTEGER DEFAULT 0,
        quantity REAL DEFAULT 0,
        price INTEGER DEFAULT 0,
        discount INTEGER DEFAULT 0,
        discount_percent REAL DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        tax INTEGER DEFAULT 0,
        unit TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE returns (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        number TEXT NOT NULL,
        invoice_id INTEGER,
        party_id INTEGER,
        party_name TEXT,
        party_type TEXT,
        date TEXT NOT NULL,
        subtotal INTEGER DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        tax INTEGER DEFAULT 0,
        total INTEGER DEFAULT 0,
        reason TEXT,
        status TEXT DEFAULT 'Finalized'
      )
    ''');

    await db.execute('''
      CREATE TABLE return_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        return_id INTEGER NOT NULL,
        product_id INTEGER,
        name TEXT,
        hsn TEXT,
        gst_rate INTEGER DEFAULT 0,
        quantity REAL DEFAULT 0,
        price INTEGER DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        tax INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE sales_orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        number TEXT NOT NULL,
        customer_id INTEGER,
        customer_name TEXT,
        billing_address TEXT,
        customer_phone TEXT,
        customer_gstin TEXT,
        date TEXT NOT NULL,
        due_date TEXT,
        status TEXT DEFAULT 'Pending',
        total INTEGER DEFAULT 0,
        notes TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE sales_order_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL,
        product_id INTEGER,
        name TEXT,
        quantity REAL DEFAULT 0,
        price INTEGER DEFAULT 0,
        unit TEXT,
        gst_rate INTEGER DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        tax INTEGER DEFAULT 0,
        discount INTEGER DEFAULT 0,
        hsn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE purchase_orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        number TEXT NOT NULL,
        supplier_id INTEGER,
        supplier_name TEXT,
        date TEXT NOT NULL,
        expected_date TEXT,
        status TEXT DEFAULT 'Draft',
        total INTEGER DEFAULT 0,
        notes TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE purchase_order_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_id INTEGER NOT NULL,
        product_id INTEGER,
        name TEXT,
        quantity REAL DEFAULT 0,
        price INTEGER DEFAULT 0,
        unit TEXT,
        gst_rate INTEGER DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        tax INTEGER DEFAULT 0,
        discount INTEGER DEFAULT 0,
        hsn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE purchase_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        purchase_id INTEGER NOT NULL,
        product_id INTEGER,
        name TEXT NOT NULL,
        quantity REAL DEFAULT 1,
        price INTEGER DEFAULT 0,
        tax INTEGER DEFAULT 0,
        taxable INTEGER DEFAULT 0,
        discount INTEGER DEFAULT 0,
        unit TEXT DEFAULT 'pc',
        hsn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE delivery_challans (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        number TEXT NOT NULL,
        customer_id INTEGER,
        customer_name TEXT,
        billing_address TEXT,
        customer_phone TEXT,
        customer_gstin TEXT,
        date TEXT NOT NULL,
        address TEXT,
        transport_details TEXT,
        status TEXT DEFAULT 'Pending',
        invoice_id INTEGER,
        invoice_number TEXT,
        vehicle_no TEXT,
        notes TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE delivery_challan_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        challan_id INTEGER NOT NULL,
        product_id INTEGER,
        name TEXT,
        quantity REAL DEFAULT 0,
        price INTEGER DEFAULT 0,
        unit TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE bank_accounts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        bank_name TEXT NOT NULL,
        account_name TEXT,
        account_number TEXT,
        ifsc TEXT,
        account_type TEXT DEFAULT 'Current',
        opening_balance INTEGER DEFAULT 0,
        inactive INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE cheques (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER NOT NULL,
        cheque_number TEXT NOT NULL,
        bank_name TEXT,
        bank_account_id INTEGER,
        party_type TEXT,
        party_id INTEGER,
        party_name TEXT,
        amount INTEGER DEFAULT 0,
        date TEXT NOT NULL,
        clearing_date TEXT,
        type TEXT NOT NULL,
        status TEXT DEFAULT 'Pending',
        bounce_reason TEXT,
        notes TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE unit_conversions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        product_id INTEGER NOT NULL,
        from_unit TEXT NOT NULL,
        to_unit TEXT NOT NULL,
        multiplier REAL NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE batches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        product_id INTEGER NOT NULL,
        batch_number TEXT NOT NULL,
        mfg_date TEXT,
        expiry_date TEXT,
        quantity REAL DEFAULT 0,
        purchase_price INTEGER DEFAULT 0,
        sale_price INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE serial_numbers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        product_id INTEGER NOT NULL,
        serial_number TEXT NOT NULL,
        status TEXT DEFAULT 'Available',
        purchase_ref TEXT,
        sale_ref TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE sync_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER,
        entity TEXT,
        entity_id INTEGER,
        op TEXT,
        payload TEXT,
        idempotency_key TEXT UNIQUE,
        status TEXT DEFAULT 'pending',
        attempts INTEGER DEFAULT 0,
        last_error TEXT,
        created_at TEXT,
        synced_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE staff_members (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        business_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        phone TEXT NOT NULL,
        email TEXT,
        role TEXT NOT NULL,
        pin TEXT,
        is_active INTEGER DEFAULT 1,
        created_at TEXT NOT NULL,
        permissions TEXT,
        role_title TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_customization_settings (
        id TEXT PRIMARY KEY,
        business_id INTEGER NOT NULL,
        theme_style TEXT NOT NULL DEFAULT 'classic_grid',
        primary_color_hex TEXT NOT NULL DEFAULT '#1E3A8A',
        show_hsn_column INTEGER NOT NULL DEFAULT 1,
        show_unit_column INTEGER NOT NULL DEFAULT 1,
        show_discount_column INTEGER NOT NULL DEFAULT 1,
        show_tax_column INTEGER NOT NULL DEFAULT 1,
        show_hsn_summary_table INTEGER NOT NULL DEFAULT 1,
        show_bank_details INTEGER NOT NULL DEFAULT 1,
        show_upi_qr INTEGER NOT NULL DEFAULT 1,
        show_signature_box INTEGER NOT NULL DEFAULT 1,
        show_ship_to INTEGER NOT NULL DEFAULT 1,
        show_po_details INTEGER NOT NULL DEFAULT 0,
        show_vehicle_details INTEGER NOT NULL DEFAULT 0,
        show_pan INTEGER NOT NULL DEFAULT 1,
        show_phone INTEGER NOT NULL DEFAULT 1,
        show_email INTEGER NOT NULL DEFAULT 1,
        show_address INTEGER NOT NULL DEFAULT 1,
        show_gstin INTEGER NOT NULL DEFAULT 1,
        show_terms INTEGER NOT NULL DEFAULT 1,
        show_declaration INTEGER NOT NULL DEFAULT 1,
        bank_qr_placement TEXT NOT NULL DEFAULT 'left',
        signature_placement TEXT NOT NULL DEFAULT 'right',
        logo_placement TEXT NOT NULL DEFAULT 'left',
        signature_image_path TEXT,
        declaration_text TEXT NOT NULL DEFAULT 'We declare that this invoice shows the actual price of the goods/services described and that all particulars are true and correct.',
        custom_title_override TEXT,
        business_name_override TEXT,
        updated_at TEXT NOT NULL
      )
    ''');
  }

  void resetConnection() {
    _db?.close();
    _db = null;
  }

  /// Closes the database and waits until it is fully closed.
  Future<void> closeConnection() async {
    final db = _db;
    _db = null;
    if (db != null) await db.close();
  }

  Future<File> databaseFile() async {
    final db = await database;
    return File(db.path);
  }

  Future<File> tempExportFile() async {
    final dir = await getTemporaryDirectory();
    return File('${dir.path}/ledger_pilot_backup.db');
  }

  Future<void> reset() async {
    final db = await database;
    await db.delete('sync_queue');
    await db.delete('ledger');
    await db.delete('invoice_customization_settings');
    await db.delete('invoice_items');
    await db.delete('invoices');
    await db.delete('stock_moves');
    await db.delete('payments');
    await db.delete('expenses');
    await db.delete('products');
    await db.delete('customers');
    await db.delete('suppliers');
    await db.delete('audit_log');
    await db.delete('quotations');
    await db.delete('quotation_items');
    await db.delete('returns');
    await db.delete('return_items');
    await db.delete('sales_orders');
    await db.delete('sales_order_items');
    await db.delete('purchase_orders');
    await db.delete('purchase_order_items');
    await db.delete('delivery_challans');
    await db.delete('delivery_challan_items');
    await db.delete('bank_accounts');
    await db.delete('cheques');
    await db.delete('unit_conversions');
    await db.delete('batches');
    await db.delete('serial_numbers');
    await db.delete('businesses');
  }
}

Future<void> copyDatabaseFile(Database db, String destPath) async {
  final source = db.path;
  AppDatabase.instance.resetConnection();
  await File(source).copy(destPath);
}