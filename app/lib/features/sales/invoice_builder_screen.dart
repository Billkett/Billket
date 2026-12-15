import '../subscription/plan_gate.dart';
import '../../sync/cloud_save_message.dart';
import '../../sync/sync_engine.dart';
import '../../core/barcode_match.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/billing_engine.dart';
import '../../core/dates.dart';
import '../../core/gst_service.dart';
import '../../core/money.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../core/units.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../customers/customer_form.dart';
import '../inventory/product_form.dart';
import '../inventory/multi_product_picker_sheet.dart';
import 'barcode_scanner_screen.dart';
import 'hardware_scanner_dialog.dart';
import '../../core/physical_barcode_scanner.dart';
import '../../core/subscription_service.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import 'invoice_detail_screen.dart';
import '../../core/compliance_service.dart';
import '../../core/error_reporter.dart';
import '../../core/rate_prompt.dart';

class InvoiceBuilderScreen extends StatefulWidget {
  const InvoiceBuilderScreen({super.key, this.customerId, this.existingInvoiceId});
  final int? customerId;
  final int? existingInvoiceId;
  @override
  State<InvoiceBuilderScreen> createState() => _InvoiceBuilderScreenState();
}

class _LineEdit {
  _LineEdit({
    required this.product,
    required this.qty,
    required this.price,
    required this.discountPercent,
    required this.gstRate,
    required this.taxIncluded,
    this.unit,
    this.batch,
    this.serial,
  });
  Product product;
  double qty;
  int price;
  double discountPercent;
  double gstRate;
  bool taxIncluded;
  String? unit;
  String? batch;
  String? serial;
}

/// A bill line priced below what the item cost to buy.
class BelowCostLine {
  const BelowCostLine(this.name, this.sellPerUnit, this.costPerUnit);
  final String name;
  /// Selling price for one unit after discount, without GST, in paise.
  final int sellPerUnit;
  /// Purchase cost of one unit (average cost, else purchase price), in paise.
  final int costPerUnit;
}

/// Lines sold below their purchase cost. Items with no cost entered, lines in
/// another unit than the item's (box vs piece) and free-typed lines are not
/// checked, so the warning never fires on a guess.
List<BelowCostLine> belowCostLines(Iterable<({Product product, int price, double discountPercent, double gstRate, bool taxIncluded, String? unit})> lines) {
  final out = <BelowCostLine>[];
  for (final l in lines) {
    final p = l.product;
    if (p.id == null) continue;
    if (l.unit != null && l.unit!.isNotEmpty && l.unit != p.unit) continue;
    final cost = p.costAverage > 0 ? p.costAverage : p.purchasePrice;
    if (cost <= 0) continue;
    var net = l.price * (1 - l.discountPercent / 100);
    if (l.taxIncluded && l.gstRate > 0) net = net / (1 + l.gstRate / 100);
    final sell = net.round();
    if (sell < cost) out.add(BelowCostLine(p.name, sell, cost));
  }
  return out;
}

/// Returns a warning when [p] is expired or expires within 5 days, so the
/// cashier notices before selling it. Never blocks the sale.
String? productExpiryWarning(Product p, {DateTime? now}) {
  final raw = p.expiryDate?.trim();
  if (raw == null || raw.isEmpty) return null;
  final exp = DateTime.tryParse(raw);
  if (exp == null) return null;
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(exp.year, exp.month, exp.day);
  final days = day.difference(today).inDays;
  if (days < 0) return '${p.name} expired on ${displayDate(isoDate(day))}';
  if (days == 0) return '${p.name} expires today';
  if (days <= 5) {
    return '${p.name} expires in $days day${days == 1 ? '' : 's'} (${displayDate(isoDate(day))})';
  }
  return null;
}


class _InvoiceBuilderScreenState extends State<InvoiceBuilderScreen> {
  /// Stable id for this save: tapping Save twice, or retrying after an
  /// error, can never create a second record.
  String _saveUid = Repository.newSyncUid();

  List<_LineEdit> lines = [];
  List<InvoiceCharge> charges = [];
  Business? business;
  List<Customer>? customers;
  List<Product>? products;
  int? customerId;
  String? customerName;
  String? customerState;
  String? dueDate;
  String invoiceDiscountType = 'percent';
  double invoiceDiscountValue = 0;
  bool saving = false;
  bool _checkedDraft = false;
  String? invoiceNumber;
  /// True when the person typed the bill number. Otherwise the number shown is
  /// only a preview and the real one is taken from the server on save.
  bool _numberTypedByUser = false;
  /// The number the server reserved for this bill (kept if saving is retried,
  /// so a failed attempt does not use up another number).
  String? _reservedNumber;
  String invoiceDate = todayIso();
  int? initialAmountPaid;
  String? initialPaymentMode;
  String? existingNotes;

  // Billing Address ("Bill To")
  final billingAddressController = TextEditingController();
  final customerPhoneController = TextEditingController();
  final customerGstinController = TextEditingController();

  // Shipping Address ("Ship To")
  bool shipToDifferent = false;
  final shipToNameController = TextEditingController();
  final shipToAddressController = TextEditingController();
  String? shipToState;
  final shipToPincodeController = TextEditingController();

  // Transport & Statutory Metadata
  String? placeOfSupply;
  bool manualPosOverride = false;
  final vehicleNoController = TextEditingController();
  final ewayBillNoController = TextEditingController();
  bool verifyingEway = false;
  EWayBillVerificationResult? ewayVerification;
  final lrRrNoController = TextEditingController();
  final poNumberController = TextEditingController();
  String? poDate;

  // Tax Mode & Reverse Charge
  bool reverseCharge = false;
  bool? manualIntraStateOverride;

  @override
  void dispose() {
    billingAddressController.dispose();
    customerPhoneController.dispose();
    customerGstinController.dispose();
    shipToNameController.dispose();
    shipToAddressController.dispose();
    shipToPincodeController.dispose();
    vehicleNoController.dispose();
    ewayBillNoController.dispose();
    lrRrNoController.dispose();
    poNumberController.dispose();
    super.dispose();
  }

  QuoteResult? get quote => _quoteFor();

  QuoteResult? _quoteFor({bool? intraStateOverride}) {
    if (lines.isEmpty && charges.isEmpty) return null;
    final hasTaxable = lines.any((l) => l.gstRate > 0) || charges.any((c) => c.gstRate > 0);
    final isTaxReg = (business?.taxRegistered ?? false) || hasTaxable;
    final effectivePos = placeOfSupply ?? (shipToDifferent ? shipToState : (customerState ?? business?.state));

    return BillingEngine.calculateQuote(
      lines: lines.map((l) => LineCalcInput(
        quantity: l.qty,
        price: l.price,
        discountPercent: l.discountPercent,
        gstRate: l.gstRate,
        taxIncluded: l.taxIncluded,
      )).toList(),
      charges: charges,
      invoiceDiscount: invoiceDiscountType == 'percent'
          ? InvoiceDiscountInput.percent(invoiceDiscountValue)
          : invoiceDiscountType == 'flat'
              ? InvoiceDiscountInput.flat(invoiceDiscountValue)
              : const InvoiceDiscountInput.none(),
      gstEnabled: isTaxReg,
      businessTaxRegistered: isTaxReg,
      businessState: _clean(business?.state),
      customerState: _clean(effectivePos),
      intraStateOverride: manualIntraStateOverride ?? intraStateOverride,
    );
  }

  Future<void> _load() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final repo = Repository.instance;
    final biz = await repo.getBusiness(businessId);
    final custs = await repo.customers(businessId);
    final prods = await repo.products(businessId);
    if (!mounted) return;
    setState(() {
      business = biz;
      customers = custs;
      products = prods;
    });

    if (widget.existingInvoiceId != null) {
      final inv = await repo.invoice(businessId, widget.existingInvoiceId!);
      // Reported to the GST portal: the bill must stay as filed (every way in
      // to editing ends here, not only the bill screen's Edit button).
      if (inv != null && mounted && (inv.hasEInvoice || inv.hasEWayBill)) {
        showAppMessage(
          context,
          'This bill has ${inv.hasEInvoice ? 'an e-invoice (IRN)' : 'an e-way bill'}, so it can no longer be edited. '
          'To correct it, issue a credit or debit note.',
          error: true,
        );
        Navigator.pop(context);
        return;
      }
      // Staff may change a bill only within 15 minutes of making it (the same
      // rule as the bill screen's Edit button, for every way in).
      if (inv != null && mounted) {
        final session = context.read<Session>();
        final madeAt = await repo.invoiceCreatedAt(businessId, widget.existingInvoiceId!);
        if (!mounted) return;
        if (!session.canEditInvoice(madeAt ?? inv.date)) {
          showAppMessage(
            context,
            'Bill locked: it was made more than 15 minutes ago. Ask the owner to change it.',
            error: true,
          );
          Navigator.pop(context);
          return;
        }
      }
      if (inv != null && mounted) {
        Customer? matchedCust;
        if (inv.customerId != null && custs.isNotEmpty) {
          for (final c in custs) {
            if (c.id == inv.customerId) {
              matchedCust = c;
              break;
            }
          }
        }

        final existingLines = <_LineEdit>[];
        final existingCharges = <InvoiceCharge>[...inv.charges];
        for (final l in inv.lines) {
          if (l.productId == null &&
              (l.name.toLowerCase().contains('tcs') ||
                  l.name.toLowerCase().contains('delivery') ||
                  l.name.toLowerCase().contains('shipping') ||
                  l.name.toLowerCase().contains('packaging') ||
                  l.name.toLowerCase().contains('charge'))) {
            existingCharges.add(InvoiceCharge(
              name: l.name,
              amount: l.taxable,
              gstRate: l.gstRate,
              hsn: l.hsn,
              chargeType: l.name.toLowerCase().contains('tcs') ? 'tcs' : 'charge',
            ));
            continue;
          }
          Product? prod;
          if (l.productId != null && prods.isNotEmpty) {
            for (final p in prods) {
              if (p.id == l.productId) {
                prod = p;
                break;
              }
            }
          }
          prod ??= Product(
            id: l.productId,
            name: l.name,
            hsn: l.hsn,
            salePrice: l.price,
            gstRate: l.gstRate,
            taxIncluded: false,
          );

          final isIncl = prod.taxIncluded || (l.tax > 0 && (l.taxable + l.tax) == (l.price * l.quantity).round());
          existingLines.add(_LineEdit(
            product: prod,
            qty: l.quantity,
            price: l.price,
            discountPercent: l.discountPercent,
            gstRate: l.gstRate,
            taxIncluded: isIncl,
            unit: l.unit ?? prod.unit,
            batch: l.batchNumber,
            serial: l.serialNumber,
          ));
        }

        setState(() {
          invoiceNumber = inv.number;
          invoiceDate = inv.date;
          dueDate = inv.dueDate;
          customerId = inv.customerId;
          customerName = inv.customerName;
          customerState = _clean(matchedCust?.state);
          billingAddressController.text = inv.billingAddress ?? matchedCust?.billingAddress ?? matchedCust?.address ?? '';
          customerPhoneController.text = inv.customerPhone ?? matchedCust?.phone ?? '';
          customerGstinController.text = inv.customerGstin ?? matchedCust?.gstin ?? '';
          shipToNameController.text = inv.shipToName ?? inv.customerName ?? matchedCust?.name ?? '';
          shipToAddressController.text = inv.shipToAddress ?? matchedCust?.shippingAddress ?? matchedCust?.billingAddress ?? matchedCust?.address ?? '';
          shipToState = inv.shipToState ?? matchedCust?.state;
          shipToPincodeController.text = inv.shipToPincode ?? matchedCust?.pin ?? '';
          shipToDifferent = (inv.shipToAddress != null &&
              inv.shipToAddress!.isNotEmpty &&
              inv.shipToAddress != billingAddressController.text);
          placeOfSupply = inv.placeOfSupply;
          manualPosOverride = inv.placeOfSupply != null;
          vehicleNoController.text = inv.vehicleNumber ?? '';
          ewayBillNoController.text = inv.ewayBillNumber ?? '';
          lrRrNoController.text = inv.lrRrNumber ?? '';
          poNumberController.text = inv.poNumber ?? '';
          poDate = inv.poDate;
          reverseCharge = inv.reverseCharge;
          invoiceDiscountType = inv.discountType ?? (inv.discountRate > 0 ? 'percent' : 'flat');
          invoiceDiscountValue = inv.discountRate > 0 ? inv.discountRate : (inv.discount / 100.0);
          initialAmountPaid = inv.amountPaid;
          initialPaymentMode = inv.paymentMode;
          existingNotes = inv.notes;
          lines = existingLines;
          charges = existingCharges;
        });
        return;
      }
    }

    if (widget.existingInvoiceId == null && (invoiceNumber == null || invoiceNumber!.isEmpty)) {
      if (biz != null) {
        final nextNum = await repo.peekNextInvoiceNumber(businessId, biz.invoicePrefix);
        if (!mounted) return;
        setState(() {
          invoiceNumber = nextNum;
        });
      }
    }

    if (widget.customerId != null) {
      for (final c in custs) {
        if (c.id == widget.customerId) {
          _selectCustomer(c);
          break;
        }
      }
    } else if (!_checkedDraft) {
      _checkedDraft = true;
      await _checkDraft(businessId);
    }
  }

  Future<void> _editInvoiceNumber() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final controller = TextEditingController(text: invoiceNumber ?? '');
    String? validationError;

    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
        scrollable: true,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.edit_note_rounded, color: StitchColors.primary),
              SizedBox(width: 8),
              Text('Edit Invoice Number', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Enter a custom invoice number for this bill:', style: TextStyle(fontSize: 13, color: StitchColors.textSecondary)),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                textCapitalization: TextCapitalization.characters,
                decoration: inputDecoration('Invoice Number', hint: 'e.g. INV-0042 or BILL/24/01').copyWith(
                  errorText: validationError,
                ),
                onChanged: (val) async {
                  if (val.trim().isEmpty) {
                    setDialogState(() => validationError = 'Cannot be empty');
                    return;
                  }
                  final available = await Repository.instance.isInvoiceNumberAvailable(
                    businessId,
                    val.trim(),
                    excludeInvoiceId: widget.existingInvoiceId,
                  );
                  setDialogState(() {
                    validationError = available ? null : 'Invoice number already exists!';
                  });
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final text = controller.text.trim();
                if (text.isEmpty || validationError != null) return;
                Navigator.pop(ctx, text);
              },
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );

    if (updated != null && updated.isNotEmpty && mounted) {
      setState(() {
        invoiceNumber = updated;
        _numberTypedByUser = true;
      });
      _saveDraft();
    }
  }

  static String _draftKey(int bizId) => 'draft_invoice_$bizId';

  Future<void> _saveDraft() async {
    if (widget.existingInvoiceId != null) return;
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (lines.isEmpty && charges.isEmpty && customerId == null) {
      await prefs.remove(_draftKey(businessId));
      return;
    }
    final data = {
      'charges': charges.map((c) => c.toMap()).toList(),
      'customerId': customerId,
      'customerName': customerName,
      'customerState': customerState,
      'billingAddress': billingAddressController.text,
      'customerPhone': customerPhoneController.text,
      'customerGstin': customerGstinController.text,
      'dueDate': dueDate,
      'invoiceDiscountType': invoiceDiscountType,
      'invoiceDiscountValue': invoiceDiscountValue,
      'invoiceNumber': invoiceNumber,
      'invoiceNumberTyped': _numberTypedByUser,
      'invoiceDate': invoiceDate,
      'shipToDifferent': shipToDifferent,
      'shipToName': shipToNameController.text,
      'shipToAddress': shipToAddressController.text,
      'shipToState': shipToState,
      'shipToPincode': shipToPincodeController.text,
      'placeOfSupply': placeOfSupply,
      'manualPosOverride': manualPosOverride,
      'vehicleNumber': vehicleNoController.text,
      'ewayBillNumber': ewayBillNoController.text,
      'lrRrNumber': lrRrNoController.text,
      'poNumber': poNumberController.text,
      'poDate': poDate,
      'reverseCharge': reverseCharge,
      'lines': lines.map((l) => {
        'productId': l.product.id,
        'productName': l.product.name,
        'qty': l.qty,
        'price': l.price,
        'discountPercent': l.discountPercent,
        'gstRate': l.gstRate,
        'taxIncluded': l.taxIncluded,
        'unit': l.unit ?? l.product.unit,
        'batch': l.batch,
        'serial': l.serial,
      }).toList(),
    };
    await prefs.setString(_draftKey(businessId), jsonEncode(data));
  }

  Future<void> _checkDraft(int bizId) async {
    if (widget.existingInvoiceId != null || widget.customerId != null || lines.isNotEmpty || charges.isNotEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_draftKey(bizId));
    if (raw == null || raw.isEmpty) return;

    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final draftLines = (decoded['lines'] as List?) ?? [];
      if (draftLines.isEmpty) return;

      if (!mounted) return;
      final resume = await showModalBottomSheet<bool>(
        useSafeArea: true,
        context: context,
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: StitchColors.primary.withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.restore_page_outlined, color: StitchColors.primary, size: 24),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'Resume Unfinished Draft?',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Found an unfinished invoice draft with ${draftLines.length} ${draftLines.length == 1 ? "item" : "items"}'
                  '${decoded["customerName"] != null ? " for ${decoded["customerName"]}" : ""}. Would you like to restore it?',
                  style: const TextStyle(fontSize: 13.5, color: StitchColors.textSecondary, height: 1.4),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          await prefs.remove(_draftKey(bizId));
                          if (ctx.mounted) Navigator.pop(ctx, false);
                        },
                        child: const Text('Discard Draft'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Resume Draft'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      if (resume == true && mounted) {
        final restored = <_LineEdit>[];
        for (final item in draftLines) {
          final pId = item['productId'] as int?;
          Product? prod;
          if (pId != null && products != null) {
            for (final p in products!) {
              if (p.id == pId) {
                prod = p;
                break;
              }
            }
          }
          prod ??= Product(
            id: pId,
            name: (item['productName'] as String?) ?? 'Item',
            salePrice: (item['price'] as num?)?.toInt() ?? 0,
            gstRate: (item['gstRate'] as num?)?.toDouble() ?? 0,
            taxIncluded: item['taxIncluded'] == true,
          );

          restored.add(_LineEdit(
            product: prod,
            qty: (item['qty'] as num?)?.toDouble() ?? 1.0,
            price: (item['price'] as num?)?.toInt() ?? 0,
            discountPercent: (item['discountPercent'] as num?)?.toDouble() ?? 0.0,
            gstRate: (item['gstRate'] as num?)?.toDouble() ?? 0,
            taxIncluded: item['taxIncluded'] == true,
            unit: item['unit'] as String?,
            batch: item['batch'] as String?,
            serial: item['serial'] as String?,
          ));
        }

        String? resolvedDraftNum;
        if (decoded['invoiceNumber'] != null) {
          final draftNum = decoded['invoiceNumber'] as String;
          final isAvail = await Repository.instance.isInvoiceNumberAvailable(bizId, draftNum);
          if (isAvail) {
            resolvedDraftNum = draftNum;
          } else {
            resolvedDraftNum = await Repository.instance.peekNextInvoiceNumber(bizId, business?.invoicePrefix ?? 'INV');
          }
        }

        final draftCharges = (decoded['charges'] as List?) ?? [];
        final restoredCharges = <InvoiceCharge>[];
        for (final c in draftCharges) {
          if (c is Map) {
            restoredCharges.add(InvoiceCharge.fromMap(Map<String, dynamic>.from(c)));
          }
        }

        setState(() {
          lines = restored;
          charges = restoredCharges;
          customerId = decoded['customerId'] as int?;
          customerName = decoded['customerName'] as String?;
          customerState = decoded['customerState'] as String?;
          billingAddressController.text = (decoded['billingAddress'] as String?) ?? '';
          customerPhoneController.text = (decoded['customerPhone'] as String?) ?? '';
          customerGstinController.text = (decoded['customerGstin'] as String?) ?? '';
          dueDate = decoded['dueDate'] as String?;
          invoiceDiscountType = (decoded['invoiceDiscountType'] as String?) ?? 'percent';
          invoiceDiscountValue = (decoded['invoiceDiscountValue'] as num?)?.toDouble() ?? 0.0;
          if (resolvedDraftNum != null) {
            invoiceNumber = resolvedDraftNum;
            _numberTypedByUser = decoded['invoiceNumberTyped'] == true && resolvedDraftNum == decoded['invoiceNumber'];
          }
          if (decoded['invoiceDate'] != null) {
            invoiceDate = decoded['invoiceDate'] as String;
          }
          shipToDifferent = decoded['shipToDifferent'] == true;
          shipToNameController.text = (decoded['shipToName'] as String?) ?? '';
          shipToAddressController.text = (decoded['shipToAddress'] as String?) ?? '';
          shipToState = decoded['shipToState'] as String?;
          shipToPincodeController.text = (decoded['shipToPincode'] as String?) ?? '';
          placeOfSupply = decoded['placeOfSupply'] as String?;
          manualPosOverride = decoded['manualPosOverride'] == true;
          vehicleNoController.text = (decoded['vehicleNumber'] as String?) ?? '';
          ewayBillNoController.text = (decoded['ewayBillNumber'] as String?) ?? '';
          lrRrNoController.text = (decoded['lrRrNumber'] as String?) ?? '';
          poNumberController.text = (decoded['poNumber'] as String?) ?? '';
          poDate = decoded['poDate'] as String?;
          reverseCharge = decoded['reverseCharge'] == true;
        });
      }
    } catch (e) {
      ErrorReporter.report(e, where: 'Bill draft: restore');
      await prefs.remove(_draftKey(bizId));
    }
  }

  Future<void> _refreshProducts() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final prods = await Repository.instance.products(businessId);
    if (mounted) {
      setState(() {
        products = prods;
        for (final line in lines) {
          if (line.product.id != null) {
            final match = prods.cast<Product?>().firstWhere(
              (p) => p?.id == line.product.id,
              orElse: () => null,
            );
            if (match != null) {
              line.product = match;
            }
          }
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  static String? _clean(String? s) {
    final t = s?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  void _selectCustomer(Customer c) {
    setState(() {
      customerId = c.id;
      customerName = c.name;
      customerState = _clean(c.state);
      billingAddressController.text = c.billingAddress ?? c.address ?? '';
      customerPhoneController.text = c.phone ?? '';
      customerGstinController.text = c.gstin ?? '';

      final effShipping = (c.shippingAddress != null && c.shippingAddress!.trim().isNotEmpty)
          ? c.shippingAddress!.trim()
          : (c.billingAddress != null && c.billingAddress!.trim().isNotEmpty)
              ? c.billingAddress!.trim()
              : (c.address ?? '');
      shipToNameController.text = c.name;
      shipToAddressController.text = effShipping;
      shipToState = _clean(c.state);
      shipToPincodeController.text = c.pin ?? '';
      shipToDifferent = (c.shippingAddress != null &&
          c.shippingAddress!.trim().isNotEmpty &&
          c.shippingAddress != c.billingAddress);

      if (!manualPosOverride) {
        placeOfSupply = shipToDifferent ? (shipToState ?? customerState) : customerState;
      }
      if (c.paymentTermsDays > 0) {
        dueDate = isoDate(DateTime.now().add(Duration(days: c.paymentTermsDays)));
      } else {
        dueDate = null;
      }
    });
    _saveDraft();
  }

  void _onToggleShipTo(bool val) {
    setState(() {
      shipToDifferent = val;
      if (!manualPosOverride) {
        placeOfSupply = shipToDifferent ? (shipToState ?? customerState) : customerState;
      }
    });
    _saveDraft();
  }

  void _onShipToStateChanged(String? newState) {
    setState(() {
      shipToState = newState;
      if (shipToDifferent && !manualPosOverride && newState != null) {
        placeOfSupply = newState;
      }
    });
    _saveDraft();
  }

  void _copyFromBillTo() {
    Customer? c;
    if (customerId != null && customers != null) {
      for (final cust in customers!) {
        if (cust.id == customerId) {
          c = cust;
          break;
        }
      }
    }
    setState(() {
      shipToNameController.text = customerName ?? '';
      shipToAddressController.text = billingAddressController.text.isNotEmpty
          ? billingAddressController.text
          : (c?.billingAddress ?? '');
      shipToState = c?.state ?? customerState;
      shipToPincodeController.text = c?.pin ?? '';
      if (!manualPosOverride && shipToState != null) {
        placeOfSupply = shipToState;
      }
    });
    showAppMessage(context, 'Copied billing details to Ship To');
    _saveDraft();
  }

  void _pickCustomer() {
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (modalContext) {
        String searchQuery = '';
        return StatefulBuilder(
          builder: (context, setModalState) {
            final all = customers ?? const <Customer>[];
            final businessId = context.read<Session>().businessId!;
            final q = searchQuery.trim().toLowerCase();

            final filtered = q.isEmpty
                ? all
                : all.where((c) {
                    final name = c.name.toLowerCase();
                    final phone = (c.phone ?? '').toLowerCase();
                    final gstin = (c.gstin ?? '').toLowerCase();
                    return name.contains(q) || phone.contains(q) || gstin.contains(q);
                  }).toList();

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.85,
              ),
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
              ),
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(
                      child: Container(
                        margin: const EdgeInsets.only(top: 10, bottom: 8),
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.grey.shade300,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 12, 12),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Select Customer',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () async {
                            Navigator.pop(context);
                            await showModalBottomSheet<void>(
                              showDragHandle: false,
                              useSafeArea: true,
                              context: this.context,
                              isScrollControlled: true,
                              builder: (ctx) => CustomerFormSheet(
                                businessId: businessId,
                                onSaved: _load,
                                onSavedCustomer: (newCust) {
                                  _selectCustomer(newCust);
                                },
                              ),
                            );
                          },
                          icon: const Icon(Icons.person_add_rounded, size: 18),
                          label: const Text('Add New Customer', style: TextStyle(fontWeight: FontWeight.w700)),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        autofocus: false,
                        decoration: InputDecoration(
                          hintText: 'Search customer by name or phone...',
                          prefixIcon: const Icon(Icons.search_rounded, size: 20),
                          suffixIcon: searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded, size: 18),
                                  onPressed: () {
                                    setModalState(() => searchQuery = '');
                                  },
                                )
                              : null,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: Colors.grey.shade300),
                          ),
                        ),
                        onChanged: (val) {
                          setModalState(() => searchQuery = val);
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Divider(height: 1),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          if (searchQuery.isEmpty)
                            ListTile(
                              leading: Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: StitchColors.primary.withValues(alpha: 0.1),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(Icons.person_outline_rounded, color: StitchColors.primary, size: 20),
                              ),
                              title: const Text('Walk-in customer', style: TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: const Text('Cash sale / unregistered customer', style: TextStyle(fontSize: 12)),
                              onTap: () {
                                setState(() {
                                  customerId = null;
                                  customerName = null;
                                  customerState = null;
                                });
                                Navigator.pop(context);
                              },
                            ),
                          if (filtered.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                              child: Column(
                                children: [
                                  Icon(Icons.search_off_rounded, size: 40, color: Colors.grey.shade400),
                                  const SizedBox(height: 8),
                                  Text(
                                    'No customer found matching "$searchQuery"',
                                    style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 12),
                                  TextButton.icon(
                                    onPressed: () async {
                                      Navigator.pop(context);
                                      await showModalBottomSheet<void>(
                                        showDragHandle: false,
                                        useSafeArea: true,
                                        context: this.context,
                                        isScrollControlled: true,
                                        builder: (ctx) => CustomerFormSheet(
                                          businessId: businessId,
                                          onSaved: _load,
                                          onSavedCustomer: (newCust) {
                                            _selectCustomer(newCust);
                                          },
                                        ),
                                      );
                                    },
                                    icon: const Icon(Icons.person_add_rounded, size: 18),
                                    label: Text('Create "$searchQuery" as new customer'),
                                  ),
                                ],
                              ),
                            )
                          else
                            ...filtered.map((c) => ListTile(
                                  leading: InitialsAvatar(c.name, size: 38),
                                  title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  subtitle: Text(
                                    [c.phone, if (c.gstin != null && c.gstin!.isNotEmpty) 'GST: ${c.gstin}']
                                        .whereType<String>()
                                        .where((s) => s.isNotEmpty)
                                        .join(' • '),
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  onTap: () {
                                    _selectCustomer(c);
                                    Navigator.pop(context);
                                  },
                                )),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _scanBarcode() async {
    if (!SubscriptionService.instance.canAccessBarcode) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Barcode Scanning & Management',
        description: 'Camera barcode scanning and POS barcode guns are available on the Silver plan and above.',
        requiredTier: SubscriptionTier.silver,
        bulletPoints: const [
          'Scan barcodes with camera & hardware scanner',
          'Fast retail POS billing',
          'Stock tracking with Barcode/SKU',
          'Batch & expiry date management',
        ],
      );
      return;
    }
    final product = await Navigator.push<Product>(
      context,
      MaterialPageRoute(builder: (_) => const BarcodeScannerScreen()),
    );
    if (product == null || !mounted) return;

    _refreshProducts();

    setState(() {
      final existingIndex = lines.indexWhere((l) => l.product.id != null && l.product.id == product.id);
      if (existingIndex >= 0) {
        lines[existingIndex].qty += 1;
        _showAddedMessage('Incremented ${product.name} (Qty: ${_trimNum(lines[existingIndex].qty)})', [product]);
      } else {
        lines.add(_LineEdit(
          product: product,
          qty: 1,
          price: product.salePrice,
          discountPercent: 0,
          gstRate: product.gstRate,
          taxIncluded: product.taxIncluded,
        ));
        _showAddedMessage('Added ${product.name} to bill', [product]);
      }
    });
    _saveDraft();
  }

  /// Shows the usual "added" message, or an expiry warning instead when any
  /// of [added] is expired or about to expire.
  void _showAddedMessage(String message, Iterable<Product> added) {
    // Over the stock on hand: allowed, but say so. Stock will go below zero.
    for (final p in added) {
      if (p.id == null) continue;
      final inCart = lines.where((l) => l.product.id == p.id).fold<double>(0, (a, l) => a + l.qty);
      if (inCart > p.stock) {
        String q(num v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(2);
        showAppMessage(
          context,
          'Only ${q(p.stock)} of ${p.name} in stock. You can still sell; stock will show ${q(p.stock - inCart)}.',
          title: 'Selling more than stock',
          warning: true,
          icon: Icons.inventory_2_outlined,
        );
        return;
      }
    }
    final warnings = added.map((p) => productExpiryWarning(p)).whereType<String>().toList();
    if (warnings.isEmpty) {
      showAppMessage(context, message);
      return;
    }
    showAppMessage(
      context,
      warnings.length == 1 ? warnings.first : '${warnings.first} (+${warnings.length - 1} more expiring)',
      title: 'Expiry warning',
      warning: true,
      icon: Icons.event_busy_rounded,
    );
  }

  Future<void> _handleDirectBarcodeScan(String rawCode) async {
    final clean = rawCode.trim();
    if (clean.isEmpty) return;

    final session = context.read<Session>();
    final bizId = session.businessId;
    if (bizId == null) return;

    await _refreshProducts();
    if (!mounted) return;

    final allProds = products ?? await Repository.instance.products(bizId);
    final Product? found = BarcodeMatch.find(allProds, clean);

    if (!mounted) return;

    if (found != null) {
      final matched = found;
      setState(() {
        final existingIndex = lines.indexWhere((l) => l.product.id != null && l.product.id == matched.id);
        if (existingIndex >= 0) {
          lines[existingIndex].qty += 1;
          _showAddedMessage('Scanned ${matched.name} (Qty: ${_trimNum(lines[existingIndex].qty)})', [matched]);
        } else {
          lines.add(_LineEdit(
            product: matched,
            qty: 1,
            price: matched.salePrice,
            discountPercent: 0,
            gstRate: matched.gstRate,
            taxIncluded: matched.taxIncluded,
          ));
          _showAddedMessage('Scanned and added ${matched.name}', [matched]);
        }
      });
      _saveDraft();
    } else {
      _showBarcodeNotFoundSheet(clean);
    }
  }

  Future<void> _showBarcodeNotFoundSheet(String code) async {
    final session = context.read<Session>();
    final bizId = session.businessId;
    if (bizId == null) return;

    await showModalBottomSheet<void>(
      useSafeArea: true,
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: StitchColors.warning.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.qr_code_scanner_rounded,
                        color: StitchColors.warning, size: 24),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Unrecognized Barcode',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'No product in your catalog matches code "$code".',
                style: const TextStyle(fontSize: 13.5, color: StitchColors.textSecondary),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Dismiss'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add Product'),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await showModalBottomSheet<void>(
                          useSafeArea: true,
                          context: context,
                          isScrollControlled: true,
                          builder: (context) => ProductFormSheet(
                            businessId: bizId,
                            initialBarcode: code,
                            onSaved: _refreshProducts,
                            onSavedProduct: (p) {
                              setState(() {
                                lines.add(_LineEdit(
                                  product: p,
                                  qty: 1,
                                  price: p.salePrice,
                                  discountPercent: 0,
                                  gstRate: p.gstRate,
                                  taxIncluded: p.taxIncluded,
                                ));
                              });
                              _saveDraft();
                              showAppMessage(this.context, 'Added ${p.name} to bill');
                            },
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _addItem() async {
    await _refreshProducts();
    if (!mounted) return;
    final initialMap = <int, double>{};
    for (final l in lines) {
      if (l.product.id != null) {
        initialMap[l.product.id!] = l.qty;
      }
    }

    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => MultiProductPickerSheet(
        products: products ?? const [],
        initialQuantities: initialMap,
        onItemsSelected: (selectedItems) {
          setState(() {
            for (final item in selectedItems) {
              final existingIndex = lines.indexWhere((l) => l.product.id == item.product.id);
              if (existingIndex >= 0) {
                lines[existingIndex].qty = item.quantity;
                lines[existingIndex].price = item.unitPrice;
              } else {
                lines.add(_LineEdit(
                  product: item.product,
                  qty: item.quantity,
                  price: item.unitPrice,
                  discountPercent: 0,
                  gstRate: item.product.gstRate,
                  taxIncluded: item.product.taxIncluded,
                ));
              }
            }
          });
          _saveDraft();
          _showAddedMessage(
            selectedItems.length == 1
                ? 'Added ${selectedItems.first.product.name} to bill'
                : 'Added ${selectedItems.length} items to bill',
            selectedItems.map((i) => i.product),
          );
        },
        onAddNew: () async {
          Navigator.pop(context);
          await showModalBottomSheet<void>(
            useSafeArea: true,
            context: context,
            isScrollControlled: true,
            builder: (context) => ProductFormSheet(
              onSaved: _refreshProducts,
              onSavedProduct: (p) {
                if (!mounted) return;
                setState(() {
                  lines.add(_LineEdit(
                    product: p,
                    qty: 1,
                    price: p.salePrice,
                    discountPercent: 0,
                    gstRate: p.gstRate,
                    taxIncluded: p.taxIncluded,
                  ));
                });
                _saveDraft();
              },
              businessId: context.read<Session>().businessId!,
            ),
          );
        },
        onScanBarcode: () {
          Navigator.pop(context);
          _scanBarcode();
        },
      ),
    );
  }

  void _editLine(_LineEdit line) {
    showModalBottomSheet<void>(
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      builder: (context) => _LineEditorSheet(line: line, onSave: (updated) {
        setState(() {
          final i = lines.indexOf(line);
          if (i >= 0) {
            lines[i] = updated;
          } else {
            lines.add(updated);
          }
        });
        _saveDraft();
        showAppMessage(context, 'Updated ${updated.product.name}');
      }),
    );
  }

  void _removeLine(_LineEdit line) {
    setState(() => lines.remove(line));
    _saveDraft();
  }

  void _removeCharge(InvoiceCharge charge) {
    setState(() => charges.remove(charge));
    _saveDraft();
  }

  Future<void> _addCharge([InvoiceCharge? existingCharge, int? editIndex]) async {
    final q = quote;
    final currentInvoiceBase = q != null && q.taxable.paise > 0
        ? (q.taxable.paise / 100.0)
        : (lines.isNotEmpty ? lines.fold<double>(0.0, (s, l) => s + (l.qty * l.price / 100.0)) : 0.0);

    await showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _ChargeEditorSheet(
        existingCharge: existingCharge,
        editIndex: editIndex,
        currentInvoiceBase: currentInvoiceBase,
        onDelete: (existingCharge != null && editIndex != null)
            ? () {
                setState(() => charges.removeAt(editIndex));
                _saveDraft();
                showAppMessage(context, 'Removed ${existingCharge.name}');
              }
            : null,
        onSave: (charge) {
          setState(() {
            if (existingCharge != null && editIndex != null) {
              charges[editIndex] = charge;
            } else {
              charges.add(charge);
            }
          });
          _saveDraft();
          showAppMessage(
            context,
            existingCharge != null
                ? 'Updated ${charge.name} (${formatPaise(charge.amount)})'
                : 'Added ${charge.name} (${formatPaise(charge.amount)})',
          );
        },
      ),
    );
  }

  Future<void> _verifyEwayBill() async {
    final clean = ewayBillNoController.text.trim().replaceAll(' ', '');
    if (clean.isEmpty) {
      return;
    }
    if (clean.length != 12 || !RegExp(r'^\d{12}$').hasMatch(clean)) {
      showAppMessage(context, 'E-Way Bill Number must be exactly 12 numeric digits', error: true);
      return;
    }
    final stateCode = clean.substring(0, 2);
    if (!GstService.stateCodes.containsKey(stateCode)) {
      showAppMessage(context, 'E-Way Bill starts with invalid state code ($stateCode)', error: true);
      return;
    }

    setState(() => verifyingEway = true);
    try {
      final res = await ComplianceService.instance.verifyEWayBill(ewbNo: clean);
      if (!mounted) return;
      setState(() {
        verifyingEway = false;
        ewayVerification = res;
      });
      if (res.valid && res.isGenuine) {
        // Auto-populate vehicle number if returned from E-Way Bill details
        if (res.vehicleNo != null && res.vehicleNo!.isNotEmpty) {
          vehicleNoController.text = res.vehicleNo!;
        }
        // Auto-populate LR / Transport Document Number if available and field is empty
        if (lrRrNoController.text.trim().isEmpty && res.docNo != null && res.docNo!.isNotEmpty) {
          lrRrNoController.text = res.docNo!;
        }
        // Auto-populate Place of Supply if not already manually chosen
        if (placeOfSupply == null && res.toGstin != null && res.toGstin!.length >= 2) {
          final toStateCode = res.toGstin!.substring(0, 2);
          if (GstService.stateCodes.containsKey(toStateCode)) {
            setState(() {
              placeOfSupply = GstService.stateCodes[toStateCode];
            });
          }
        }
        showAppMessage(context, 'E-Way Bill verified genuine via Sandbox.co.in (${res.status})');
      } else {
        showAppMessage(context, res.error ?? 'Unverified E-Way Bill: Not found on Government Gateway', error: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => verifyingEway = false);
      showAppMessage(context, 'Verification error: $e', error: true);
    }
  }

  Widget _buildComplianceQuickActions() {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FDF4),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFBBF7D0)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded, size: 16, color: Color(0xFF16A34A)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Govt E-Invoice (IRN) and E-Way Bill generation with printable Form EWB-01 will be available on the invoice screen immediately after saving this sale.',
              style: TextStyle(fontSize: 11.5, color: Colors.green.shade900, height: 1.3, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _checkout() async {
    final q = quote;
    final biz = business;
    if (q == null || biz == null) return;

    final ewb = ewayBillNoController.text.trim();
    if (ewb.isNotEmpty) {
      if (ewb.length != 12 || !RegExp(r'^\d{12}$').hasMatch(ewb)) {
        showAppMessage(context, 'E-Way Bill No. must be exactly 12 digits', error: true);
        return;
      }
      final stateCode = ewb.substring(0, 2);
      if (!GstService.stateCodes.containsKey(stateCode)) {
        showAppMessage(context, 'E-Way Bill No. starts with invalid state code ($stateCode)', error: true);
        return;
      }
    }

    String invoiceDate = this.invoiceDate;
    String? checkoutDueDate = dueDate;
    // Intra/inter-state is set on the bill screen (GST mode); checkout uses it.
    final String gstType = q.intraState ? 'intra' : 'inter';
    String? mode = initialPaymentMode ?? 'Cash';
    final initialPaid = initialAmountPaid;
    final paidController = TextEditingController(
      text: initialPaid != null && initialPaid > 0
          ? (initialPaid / 100.0 == (initialPaid / 100.0).roundToDouble()
              ? (initialPaid ~/ 100).toString()
              : (initialPaid / 100.0).toStringAsFixed(2))
          : '',
    );
    final notesController = TextEditingController(text: existingNotes ?? (biz.termsSales ?? ''));
    final isEditing = widget.existingInvoiceId != null;

    final commit = await showModalBottomSheet<bool>(
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(isEditing ? 'Update invoice — ${q.total}' : 'Save invoice — ${q.total}',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                    InkWell(
                      onTap: () async {
                        Navigator.pop(context);
                        await _editInvoiceNumber();
                        _checkout();
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: StitchColors.primaryContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(invoiceNumber ?? 'INV-0001',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: StitchColors.primary)),
                            const SizedBox(width: 4),
                            const Icon(Icons.edit_rounded, size: 12, color: StitchColors.primary),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                AppAmountField(
                  controller: paidController,
                  label: 'Amount paid now',
                  suffix: '0 for credit / unpaid',
                  suffixIcon: TextButton(
                    onPressed: () {
                      final totalRupees = q.total.paise / 100.0;
                      paidController.text = totalRupees == totalRupees.roundToDouble()
                          ? totalRupees.round().toString()
                          : totalRupees.toStringAsFixed(2);
                      setSheetState(() {});
                    },
                    child: const Text('Full', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: mode,
                  decoration: inputDecoration('Payment mode'),
                  items: paymentModes.map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
                  onChanged: (v) => setSheetState(() => mode = v),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final dt = dateTimeFor(invoiceDate);
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: dt,
                            firstDate: DateTime(dt.year - 2),
                            lastDate: DateTime(dt.year + 2),
                          );
                          if (picked != null) setSheetState(() => invoiceDate = isoDate(picked));
                        },
                        icon: const Icon(Icons.calendar_today_rounded, size: 16),
                        label: Text(displayDate(invoiceDate), overflow: TextOverflow.ellipsis),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                          alignment: Alignment.centerLeft,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final dt = checkoutDueDate != null ? dateTimeFor(checkoutDueDate!) : DateTime.now();
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: dt,
                            firstDate: DateTime(dt.year - 1),
                            lastDate: DateTime(dt.year + 2),
                          );
                          if (picked != null) setSheetState(() => checkoutDueDate = isoDate(picked));
                        },
                        icon: const Icon(Icons.event_available_rounded, size: 16),
                        label: Text(checkoutDueDate != null ? 'Due ${displayDate(checkoutDueDate)}' : 'Set due date', overflow: TextOverflow.ellipsis),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                          alignment: Alignment.centerLeft,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                AppTextField(controller: notesController, label: 'Notes (optional)'),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: AsyncButton(
                    label: isEditing ? 'Save Changes' : 'Save & finalize',
                    onPressed: () => Navigator.pop(context, true),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
    if (commit != true || !mounted) return;
    final finalQuote = _quoteFor(intraStateOverride: gstType == 'intra') ?? q;
    final total = finalQuote.total.paise;
    final amountPaid = _toPaise(paidController.text);
    final unpaid = total - amountPaid;

    if (customerId != null && unpaid > 0) {
      if (!mounted) return;
      final session = context.read<Session>();
      final bizId = session.businessId!;
      Customer? cust;
      if (customers != null) {
        for (final c in customers!) {
          if (c.id == customerId) {
            cust = c;
            break;
          }
        }
      }
      if (cust != null && cust.creditLimit > 0) {
        final currentBal = await Repository.instance.partyBalance(bizId, 'customer', customerId!);
        final projectedBal = currentBal + unpaid;
        if (projectedBal > cust.creditLimit) {
          if (!mounted) return;
          final overage = projectedBal - cust.creditLimit;
          final allow = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => AlertDialog(
        scrollable: true,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: StitchColors.warning.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.warning_amber_rounded, color: StitchColors.warning, size: 24),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text('Credit Limit Exceeded', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${cust!.name} has an approved credit limit of ${formatPaise(cust.creditLimit)}. This transaction pushes their balance past the credit limit.',
                    style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary, height: 1.4),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: StitchColors.surfaceVariant,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      children: [
                        _creditLimitRow('Current Outstanding', formatPaise(currentBal)),
                        const SizedBox(height: 6),
                        _creditLimitRow('New Credit (Unpaid)', formatPaise(unpaid)),
                        const Divider(height: 14),
                        _creditLimitRow('Projected Balance', formatPaise(projectedBal), isBold: true),
                        const SizedBox(height: 6),
                        _creditLimitRow('Approved Credit Limit', formatPaise(cust.creditLimit)),
                        const SizedBox(height: 6),
                        _creditLimitRow('Limit Exceeded By', formatPaise(overage), valueColor: StitchColors.error, isBold: true),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text('Do you want to authorize and proceed anyway?', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                ],
              ),
              actions: [
                OutlinedButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel & Adjust'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: StitchColors.warning),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Authorize & Proceed'),
                ),
              ],
            ),
          );
          if (allow != true) return;
        }
      }
    }

    await _save(
      finalQuote,
      biz,
      date: invoiceDate,
      dueDate: checkoutDueDate,
      gstType: gstType,
      mode: mode,
      paidController: paidController,
      notesController: notesController,
    );
  }

  Future<void> _save(
    QuoteResult q,
    Business biz, {
    required String date,
    String? dueDate,
    required String gstType,
    String? mode,
    required TextEditingController paidController,
    required TextEditingController notesController,
  }) async {
    final session = context.read<Session>();
    final businessId = session.businessId!;
    setState(() => saving = true);
    try {
      final ewb = ewayBillNoController.text.trim();
      if (ewb.isNotEmpty && !GstService.isValidEwayBillNumber(ewb)) {
        setState(() => saving = false);
        if (mounted) {
          showAppMessage(context, 'Please enter a valid 12-digit E-Way Bill Number', error: true);
        }
        return;
      }

      // Selling below cost: allowed, but the owner confirms it first.
      final below = belowCostLines(lines.map((l) => (product: l.product, price: l.price, discountPercent: l.discountPercent, gstRate: l.gstRate, taxIncluded: l.taxIncluded, unit: l.unit)));
      if (below.isNotEmpty) {
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: const Icon(Icons.trending_down_rounded, color: StitchColors.error),
            title: const Text('Selling below cost'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final b in below.take(5))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('${b.name}: selling at ${formatPaise(b.sellPerUnit)}, cost ${formatPaise(b.costPerUnit)} each',
                        style: const TextStyle(fontSize: 13.5)),
                  ),
                if (below.length > 5) Text('+${below.length - 5} more items'),
                const SizedBox(height: 6),
                const Text('This bill will show as a loss.', style: TextStyle(fontSize: 12.5, color: StitchColors.textSecondary)),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Change price')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save anyway')),
            ],
          ),
        );
        if (go != true) {
          if (mounted) setState(() => saving = false);
          return;
        }
      }

      var number = (invoiceNumber != null && invoiceNumber!.trim().isNotEmpty)
          ? invoiceNumber!.trim()
          : (widget.existingInvoiceId != null
              ? 'INV-0001'
              : await Repository.instance.nextInvoiceNumber(businessId, biz.invoicePrefix));

      if (widget.existingInvoiceId == null) {
        final currentCount = await Repository.instance.getInvoicesCountThisYear(businessId);
        if (!SubscriptionService.instance.canCreateSalesInvoice(currentCount)) {
          if (!mounted) return;
          setState(() => saving = false);
          if (mounted) {
            showIfQuotaError(
              context,
              PlanQuotaExceeded(
                kind: 'invoice',
                used: currentCount,
                limit: SubscriptionService.instance.isExpired ? 10 : SubscriptionService.instance.limits.salesInvoices,
              ),
            );
          }
          return;
        }

        if (_numberTypedByUser) {
          // A number typed by hand must be free here and on every other device.
          final freeHere = await Repository.instance.isInvoiceNumberAvailable(businessId, number);
          final freeEverywhere = freeHere ? await Repository.instance.isInvoiceNumberFreeEverywhere(businessId, number) : false;
          if (freeHere == false || freeEverywhere == false) {
            if (!mounted) return;
            setState(() => saving = false);
            showAppMessage(
              context,
              '$number is already used by another bill. Choose a different number.',
              error: true,
            );
            return;
          }
        } else {
          // The number on screen was a preview: take the real one now, from
          // the server, so no other phone or the web can issue the same one.
          number = _reservedNumber ??= await Repository.instance.nextInvoiceNumber(businessId, biz.invoicePrefix);
          if (mounted && number != invoiceNumber) {
            setState(() => invoiceNumber = number);
          }
        }
      }
      final invoiceLines = <InvoiceLine>[];
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        final calc = q.lines[i];
        invoiceLines.add(InvoiceLine(
          productId: l.product.id,
          name: l.product.name,
          hsn: l.product.hsn,
          gstRate: l.gstRate,
          quantity: l.qty,
          price: l.price,
          discount: calc.discount.paise,
          discountPercent: l.discountPercent,
          taxable: calc.taxable.paise,
          tax: calc.tax.paise,
          unit: l.unit ?? l.product.unit,
          batchNumber: l.batch,
          serialNumber: l.serial,
        ));
      }
      final amountPaid = _toPaise(paidController.text);
      final effectivePos = placeOfSupply ?? (shipToDifferent ? shipToState : customerState);

      final billAddr = billingAddressController.text.trim().isNotEmpty
          ? billingAddressController.text.trim()
          : null;
      final custPhone = customerPhoneController.text.trim().isNotEmpty
          ? customerPhoneController.text.trim()
          : null;
      final custGstin = customerGstinController.text.trim().isNotEmpty
          ? customerGstinController.text.trim()
          : null;

      final sName = shipToNameController.text.trim().isNotEmpty
          ? shipToNameController.text.trim()
          : (customerName ?? 'Walk-in');
      final sAddr = shipToAddressController.text.trim().isNotEmpty
          ? shipToAddressController.text.trim()
          : billAddr;
      final sState = shipToState ?? customerState;
      final sPin = shipToPincodeController.text.trim().isNotEmpty
          ? shipToPincodeController.text.trim()
          : null;

      if (widget.existingInvoiceId != null) {
        await Repository.instance.updateSale(
          businessId: businessId,
          invoiceId: widget.existingInvoiceId!,
          number: number,
          customerId: customerId,
          customerName: customerName ?? 'Walk-in',
          billingAddress: billAddr,
          customerPhone: custPhone,
          customerGstin: custGstin,
          date: date,
          dueDate: dueDate,
          gstType: gstType,
          quote: q,
          lines: invoiceLines,
          charges: charges,
          paymentMode: amountPaid > 0 ? (mode ?? 'Cash') : null,
          notes: notesController.text.trim().isEmpty ? null : notesController.text.trim(),
          amountPaid: amountPaid,
          shipToName: sName,
          shipToAddress: sAddr,
          shipToState: sState,
          shipToPincode: sPin,
          placeOfSupply: effectivePos,
          poNumber: poNumberController.text.trim().isEmpty ? null : poNumberController.text.trim(),
          poDate: poDate,
          vehicleNumber: vehicleNoController.text.trim().isEmpty ? null : vehicleNoController.text.trim(),
          ewayBillNumber: ewayBillNoController.text.trim().isEmpty ? null : ewayBillNoController.text.trim(),
          lrRrNumber: lrRrNoController.text.trim().isEmpty ? null : lrRrNoController.text.trim(),
          reverseCharge: reverseCharge,
        );

        final cloud = await SyncEngine.instance.confirmCloudSave(
            businessId: businessId, entity: 'invoice', entityId: widget.existingInvoiceId!);
        if (mounted) {
          showCloudSaveMessage(context, cloud, 'Invoice $number', verb: 'updated');
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(
              builder: (_) => InvoiceDetailScreen(invoiceId: widget.existingInvoiceId!, autoPreview: true),
            ),
          );
        }
      } else {
        final invId = await Repository.instance.finalizeSale(
          businessId: businessId,
          number: number,
          customerId: customerId,
          customerName: customerName ?? 'Walk-in',
          billingAddress: billAddr,
          customerPhone: custPhone,
          customerGstin: custGstin,
          date: date,
          dueDate: dueDate,
          gstType: gstType,
          quote: q,
          lines: invoiceLines,
          charges: charges,
          paymentMode: amountPaid > 0 ? (mode ?? 'Cash') : null,
          notes: notesController.text.trim().isEmpty ? null : notesController.text.trim(),
          amountPaid: amountPaid,
          shipToName: sName,
          shipToAddress: sAddr,
          shipToState: sState,
          shipToPincode: sPin,
          placeOfSupply: effectivePos,
          poNumber: poNumberController.text.trim().isEmpty ? null : poNumberController.text.trim(),
          poDate: poDate,
          vehicleNumber: vehicleNoController.text.trim().isEmpty ? null : vehicleNoController.text.trim(),
          ewayBillNumber: ewayBillNoController.text.trim().isEmpty ? null : ewayBillNoController.text.trim(),
          lrRrNumber: lrRrNoController.text.trim().isEmpty ? null : lrRrNoController.text.trim(),
          reverseCharge: reverseCharge,
          requestUid: _saveUid,
        );
        _saveUid = Repository.newSyncUid(); // next save is a new record
        await RatePrompt.billSaved();

        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_draftKey(businessId));

        final cloud = await SyncEngine.instance.confirmCloudSave(
            businessId: businessId, entity: 'invoice', entityId: invId);
        if (mounted) {
          showCloudSaveMessage(context, cloud, number);
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(
              builder: (_) => InvoiceDetailScreen(invoiceId: invId, autoPreview: true),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted && showIfQuotaError(context, e)) { setState(() => saving = false); return; }
      if (mounted) {
        // "Not enough stock for Rice — only 5 in stock" reads better without
        // the "Bad state:" prefix Dart adds to StateError.
        final msg = e is StateError ? e.message : 'Could not save invoice: $e';
        showAppMessage(context, msg, error: true);
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _creditLimitRow(String label, String value, {bool isBold = false, Color? valueColor}) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: StitchColors.textSecondary, fontWeight: isBold ? FontWeight.w700 : FontWeight.w500)),
          Text(value, style: TextStyle(fontSize: 12.5, fontWeight: isBold ? FontWeight.w800 : FontWeight.w600, color: valueColor ?? StitchColors.textPrimary)),
        ],
      );

  static int _toPaise(String s) {
    final v = double.tryParse(s.trim());
    return v == null ? 0 : (v * 100).round();
  }

  static String _trimNum(double v) =>
      v == v.roundToDouble() ? v.round().toString() : v.toString();

  Widget _buildShipToCard() {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: StitchColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Icon(Icons.local_shipping_outlined, size: 18, color: StitchColors.primary),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Ship to different address', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                    Text('Deliver goods to separate address/consignee', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
                  ],
                ),
              ),
              Switch.adaptive(
                value: shipToDifferent,
                onChanged: _onToggleShipTo,
              ),
            ],
          ),
          if (!shipToDifferent) ...[
            const SizedBox(height: 6),
            Text(
              billingAddressController.text.isNotEmpty
                  ? 'Delivering to: ${billingAddressController.text}'
                  : 'Delivering to billing address (Same as Bill To)',
              style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary),
            ),
          ],
          if (shipToDifferent) ...[
            const Divider(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Shipping Details', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
                TextButton.icon(
                  onPressed: _copyFromBillTo,
                  icon: const Icon(Icons.copy_rounded, size: 14),
                  label: const Text('Copy from Bill To', style: TextStyle(fontSize: 11.5)),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            TextField(
              controller: shipToNameController,
              decoration: inputDecoration('Ship-to Recipient / Firm Name'),
              onChanged: (_) => _saveDraft(),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: shipToAddressController,
              maxLines: 2,
              decoration: inputDecoration('Shipping Address'),
              onChanged: (_) => _saveDraft(),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    key: ValueKey('ship-to-state-$shipToState'),
                    initialValue: IndianStates.getName(shipToState),
                    decoration: inputDecoration('State'),
                    isDense: true,
                    items: IndianStates.list
                        .map((s) => DropdownMenuItem(
                            value: s.name,
                            child: Text('${s.name} (${s.code})', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))))
                        .toList(),
                    onChanged: _onShipToStateChanged,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: shipToPincodeController,
                    keyboardType: TextInputType.number,
                    decoration: inputDecoration('PIN Code'),
                    onChanged: (_) => _saveDraft(),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTransportAndStatutoryCard() {
    final effectivePos = placeOfSupply ?? (shipToDifferent ? (shipToState ?? customerState) : customerState);
    final hasDetails = vehicleNoController.text.isNotEmpty ||
        ewayBillNoController.text.isNotEmpty ||
        lrRrNoController.text.isNotEmpty ||
        poNumberController.text.isNotEmpty ||
        manualPosOverride;

    return AppCard(
      padding: EdgeInsets.zero,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          leading: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: StitchColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Icon(Icons.receipt_long_outlined, size: 18, color: StitchColors.primary),
          ),
          title: const Text('Transport & PO Details', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
          subtitle: Text(
            hasDetails
                ? 'POS: ${effectivePos ?? "Default"}${vehicleNoController.text.isNotEmpty ? " • Veh: ${vehicleNoController.text}" : ""}'
                : 'POS, Vehicle No, E-Way Bill, PO Ref',
            style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
            overflow: TextOverflow.ellipsis,
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Divider(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Place of Supply (POS)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Override', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
                          Switch.adaptive(
                            value: manualPosOverride,
                            onChanged: (v) {
                              setState(() {
                                manualPosOverride = v;
                                if (!v) {
                                  placeOfSupply = shipToDifferent ? (shipToState ?? customerState) : customerState;
                                }
                              });
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    key: ValueKey('pos-$effectivePos-$manualPosOverride'),
                    initialValue: IndianStates.getName(effectivePos),
                    decoration: inputDecoration(manualPosOverride ? 'Manual Place of Supply' : 'Auto POS (Sec 10 IGST Act)'),
                    isDense: true,
                    items: IndianStates.list
                        .map((s) => DropdownMenuItem(
                            value: s.name,
                            child: Text('${s.name} (${s.code})', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))))
                        .toList(),
                    onChanged: manualPosOverride
                        ? (v) {
                            setState(() => placeOfSupply = v);
                            _saveDraft();
                          }
                        : null,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: vehicleNoController,
                          decoration: inputDecoration('Vehicle No.', hint: 'e.g. MH12AB1234'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: ewayBillNoController,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(12),
                          ],
                          decoration: inputDecoration('E-Way Bill No.', hint: '12-digit number').copyWith(
                            suffixIcon: () {
                              if (verifyingEway) {
                                return const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  ),
                                );
                              }
                              if (ewayVerification != null && ewayVerification!.valid && ewayVerification!.isGenuine) {
                                return const Tooltip(
                                  message: 'Verified Genuine via Sandbox.co.in',
                                  child: Icon(Icons.verified_rounded, color: Color(0xFF16A34A), size: 22),
                                );
                              }
                              final text = ewayBillNoController.text.trim();
                              if (text.length == 12) {
                                return IconButton(
                                  icon: const Icon(Icons.shield_outlined, color: StitchColors.primary, size: 20),
                                  tooltip: 'Verify on Sandbox.co.in',
                                  onPressed: _verifyEwayBill,
                                );
                              }
                              return null;
                            }(),
                            errorText: () {
                              final text = ewayBillNoController.text.trim();
                              if (text.isEmpty) return null;
                              if (text.length < 12) {
                                return '${12 - text.length} digits left';
                              }
                              final stateCode = text.substring(0, 2);
                              if (!GstService.stateCodes.containsKey(stateCode)) {
                                return 'Invalid state ($stateCode)';
                              }
                              return null;
                            }(),
                          ),
                          onChanged: (val) {
                            final clean = val.trim().replaceAll(' ', '');
                            if (clean.length == 12) {
                              if (!verifyingEway && (ewayVerification == null || ewayVerification!.ewbNo != clean)) {
                                _verifyEwayBill();
                              }
                            } else {
                              if (ewayVerification != null) {
                                setState(() => ewayVerification = null);
                              } else {
                                setState(() {});
                              }
                            }
                          },
                          onSubmitted: (_) {
                            final clean = ewayBillNoController.text.trim().replaceAll(' ', '');
                            if (clean.length == 12 && !verifyingEway) {
                              _verifyEwayBill();
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  if (ewayVerification != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: ewayVerification!.valid
                            ? const Color(0xFFF0FDF4)
                            : const Color(0xFFFEF2F2),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: ewayVerification!.valid
                              ? const Color(0xFF86EFAC)
                              : const Color(0xFFFCA5A5),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                ewayVerification!.valid
                                    ? Icons.verified_user_rounded
                                    : Icons.cancel_outlined,
                                color: ewayVerification!.valid
                                    ? const Color(0xFF16A34A)
                                    : const Color(0xFFDC2626),
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  ewayVerification!.valid
                                      ? 'Genuine E-Way Bill (${ewayVerification!.status}) • ${ewayVerification!.verifiedVia}'
                                      : (ewayVerification!.error ?? 'Unverified E-Way Bill Number'),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: ewayVerification!.valid
                                        ? const Color(0xFF166534)
                                        : const Color(0xFF991B1B),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (ewayVerification!.valid) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                if (ewayVerification!.vehicleNo != null && ewayVerification!.vehicleNo!.isNotEmpty)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.directions_car_filled_outlined, size: 13, color: Color(0xFF15803D)),
                                      const SizedBox(width: 4),
                                      Text('Vehicle: ${ewayVerification!.vehicleNo}',
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF166534))),
                                    ],
                                  ),
                                if (ewayVerification!.docNo != null && ewayVerification!.docNo!.isNotEmpty)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.receipt_outlined, size: 13, color: Color(0xFF15803D)),
                                      const SizedBox(width: 4),
                                      Text('Doc #: ${ewayVerification!.docNo}',
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF166534))),
                                    ],
                                  ),
                                if (ewayVerification!.fromTrdName != null && ewayVerification!.fromTrdName!.isNotEmpty)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.storefront_outlined, size: 13, color: Color(0xFF15803D)),
                                      const SizedBox(width: 4),
                                      Text('Consignor: ${ewayVerification!.fromTrdName}',
                                          style: const TextStyle(fontSize: 11, color: Color(0xFF166534))),
                                    ],
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: lrRrNoController,
                          decoration: inputDecoration('LR / RR / B/L No.', hint: 'Transport doc #'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: poNumberController,
                          decoration: inputDecoration('PO Number', hint: 'Buyer PO #'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  InkWell(
                    onTap: () async {
                      final dt = poDate != null ? dateTimeFor(poDate!) : DateTime.now();
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: dt,
                        firstDate: DateTime(dt.year - 2),
                        lastDate: DateTime(dt.year + 2),
                      );
                      if (picked != null) {
                        setState(() => poDate = isoDate(picked));
                        _saveDraft();
                      }
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        border: Border.all(color: StitchColors.outline.withValues(alpha: 0.5)),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.event_note_outlined, size: 18, color: StitchColors.textSecondary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              poDate != null ? 'PO Date: ${displayDate(poDate!)}' : 'Set Purchase Order Date (Optional)',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: poDate != null ? StitchColors.textPrimary : StitchColors.textSecondary,
                                fontWeight: poDate != null ? FontWeight.w600 : FontWeight.normal,
                              ),
                            ),
                          ),
                          if (poDate != null)
                            IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 16),
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              onPressed: () {
                                setState(() => poDate = null);
                                _saveDraft();
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                  _buildComplianceQuickActions(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTaxModeAndRcmCard() {
    final q = quote;
    final isTaxReg = business?.taxRegistered ?? false;
    final isInterState = (q?.igst.paise ?? 0) > 0;

    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: StitchColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Icon(Icons.account_balance_outlined, size: 18, color: StitchColors.primary),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Reverse Charge (RCM)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    Text('Tax payable by recipient under Sec 9(3)/9(4)', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
                  ],
                ),
              ),
              Switch.adaptive(
                value: reverseCharge,
                onChanged: (v) {
                  setState(() => reverseCharge = v);
                  _saveDraft();
                },
              ),
            ],
          ),
          if (isTaxReg) ...[
            const Divider(height: 12),
            Row(
              children: [
                const Text('GST Mode: ', style: TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: (isInterState ? const Color(0xFF6366F1) : StitchColors.primary).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    isInterState ? 'Inter-state (IGST)' : 'Intra-state (CGST + SGST)',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: isInterState ? const Color(0xFF4338CA) : StitchColors.primary,
                    ),
                  ),
                ),
                const Spacer(),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  ),
                  onPressed: () {
                    setState(() {
                      manualIntraStateOverride = !(manualIntraStateOverride ?? !isInterState);
                    });
                  },
                  child: Text(
                    manualIntraStateOverride == null
                        ? 'Override Mode'
                        : (manualIntraStateOverride! ? 'Mode: Intra (Forced)' : 'Mode: Inter (Forced)'),
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = quote;
    return PhysicalBarcodeScannerListener(
      onBarcodeScanned: _handleDirectBarcodeScan,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.existingInvoiceId != null
              ? (invoiceNumber != null ? 'Edit Invoice $invoiceNumber' : 'Edit Invoice')
              : 'New sale'),
          actions: [
            IconButton(
              tooltip: 'Hardware Barcode Scanner (USB/Bluetooth)',
              icon: const Icon(Icons.qr_code_scanner_rounded),
              onPressed: () => HardwareScannerDialog.show(context),
            ),
            IconButton(
              tooltip: 'Camera barcode scanner',
              icon: const Icon(Icons.camera_alt_outlined),
              onPressed: _scanBarcode,
            ),
          ],
        ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 120), children: [
        // Top Document Meta: Invoice Number & Date
        Row(
          children: [
            Expanded(
              child: AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: InkWell(
                  onTap: _editInvoiceNumber,
                  borderRadius: BorderRadius.circular(8),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: StitchColors.primaryContainer,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: const Icon(Icons.tag_rounded, size: 16, color: StitchColors.primary),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Invoice No.', style: TextStyle(fontSize: 10, color: StitchColors.textSecondary, fontWeight: FontWeight.w600)),
                            Text(
                              invoiceNumber ?? 'INV-0001',
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: StitchColors.primary),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.edit_outlined, size: 14, color: StitchColors.primary),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: InkWell(
                  onTap: () async {
                    final dt = dateTimeFor(invoiceDate);
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: dt,
                      firstDate: DateTime(dt.year - 2),
                      lastDate: DateTime(dt.year + 2),
                    );
                    if (picked != null) setState(() => invoiceDate = isoDate(picked));
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: const Icon(Icons.calendar_today_rounded, size: 16, color: StitchColors.textSecondary),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Invoice Date', style: TextStyle(fontSize: 10, color: StitchColors.textSecondary, fontWeight: FontWeight.w600)),
                            Text(
                              displayDate(invoiceDate),
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        AppCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: _pickCustomer,
                borderRadius: BorderRadius.circular(10),
                child: Row(children: [
                  if (customerName != null)
                    InitialsAvatar(customerName!, size: 38)
                  else
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(color: StitchColors.surfaceVariant, borderRadius: BorderRadius.circular(11)),
                      child: const Icon(Icons.person_outline_rounded, color: StitchColors.primary, size: 20),
                    ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(customerName ?? 'Walk-in customer',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: customerName == null ? StitchColors.textSecondary : StitchColors.textPrimary)),
                      Text(customerName == null ? 'Tap to choose a customer' : 'Tap to change customer',
                          style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                    ]),
                  ),
                  const Icon(Icons.chevron_right_rounded, color: StitchColors.textTertiary),
                ]),
              ),
              const Divider(height: 18),
              const Row(
                children: [
                  Icon(Icons.receipt_long_outlined, size: 14, color: StitchColors.primary),
                  SizedBox(width: 6),
                  Text('Bill To / Buyer Address', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
                ],
              ),
              const SizedBox(height: 6),
              TextField(
                controller: billingAddressController,
                maxLines: 2,
                decoration: inputDecoration('Billing Address (Street, Building, Area)'),
                onChanged: (_) {
                  setState(() {});
                  _saveDraft();
                },
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: customerPhoneController,
                      keyboardType: TextInputType.phone,
                      decoration: inputDecoration('Phone'),
                      onChanged: (_) => _saveDraft(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 4,
                    child: TextField(
                      controller: customerGstinController,
                      textCapitalization: TextCapitalization.characters,
                      decoration: inputDecoration('GSTIN (Optional)'),
                      onChanged: (_) => _saveDraft(),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _buildShipToCard(),
        const SizedBox(height: 10),
        _buildTransportAndStatutoryCard(),
        const SizedBox(height: 10),
        _buildTaxModeAndRcmCard(),
        const SizedBox(height: 14),
        Row(
          children: [
            const Text(
              'Items',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
            ),
            if (lines.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: StitchColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${lines.length}',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: StitchColors.primary),
                ),
              ),
            ],
            const Spacer(),
            IconButton(
              tooltip: 'Scan barcode',
              icon: const Icon(Icons.qr_code_scanner_rounded, size: 20, color: StitchColors.primary),
              onPressed: _scanBarcode,
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (lines.isEmpty && charges.isEmpty)
          AppEmptyState(
            icon: Icons.shopping_cart_outlined,
            title: 'No items yet',
            subtitle: 'Choose a product from inventory, scan barcode, or add charges/TCS',
            action: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: _addItem,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Add Product'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: const Color(0xFF335C8D),
                    side: BorderSide(color: const Color(0xFF335C8D).withValues(alpha: 0.4)),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _addCharge,
                  icon: const Icon(Icons.toll_outlined, size: 16),
                  label: const Text('Add Charge / TCS'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: StitchColors.primary,
                    side: BorderSide(color: StitchColors.primary.withValues(alpha: 0.5)),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _scanBarcode,
                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
                  label: const Text('Scan Barcode'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: StitchColors.textSecondary,
                    side: BorderSide(color: StitchColors.outline.withValues(alpha: 0.6)),
                  ),
                ),
              ],
            ),
          )
        else ...[
          ...lines.map((l) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _LineTile(line: l, onTap: () => _editLine(l), onRemove: () => _removeLine(l)),
              )),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _addItem,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add Product'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    side: BorderSide(color: StitchColors.primary.withValues(alpha: 0.6)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _addCharge,
                  icon: const Icon(Icons.toll_outlined, size: 16),
                  label: const Text('Add Charge / TCS'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    side: BorderSide(color: StitchColors.outline.withValues(alpha: 0.8)),
                  ),
                ),
              ),
            ],
          ),
          if (charges.isNotEmpty) ...[
            const SizedBox(height: 12),
            AppCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.receipt_outlined, size: 16, color: StitchColors.primary),
                      const SizedBox(width: 6),
                      const Text(
                        'Additional Charges & TCS',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.primary),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _addCharge,
                        icon: const Icon(Icons.add_rounded, size: 14),
                        label: const Text('Add', style: TextStyle(fontSize: 12)),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 14),
                  ...charges.asMap().entries.map((entry) {
                    final idx = entry.key;
                    final c = entry.value;
                    return Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => _addCharge(c, idx),
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: (c.isTcs ? const Color(0xFF7C3AED) : StitchColors.primary).withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Icon(
                                  c.isTcs ? Icons.account_balance_outlined : Icons.local_shipping_outlined,
                                  size: 15,
                                  color: c.isTcs ? const Color(0xFF7C3AED) : StitchColors.primary,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            c.name,
                                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (c.isTcs) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF7C3AED).withValues(alpha: 0.1),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: const Text('Sec 206C',
                                                style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: Color(0xFF7C3AED))),
                                          ),
                                        ],
                                        const SizedBox(width: 6),
                                        const Icon(Icons.edit_outlined, size: 13, color: StitchColors.textTertiary),
                                      ],
                                    ),
                                    if (c.gstRate > 0 || c.hsn != null)
                                      Text(
                                        '${c.hsn != null ? "SAC: ${c.hsn} • " : ""}GST: ${gstRateText(c.gstRate)}%',
                                        style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
                                      ),
                                  ],
                                ),
                              ),
                              Text(formatPaise(c.amount), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                              const SizedBox(width: 4),
                              IconButton(
                                icon: const Icon(Icons.close_rounded, size: 16, color: StitchColors.error),
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                onPressed: () => _removeCharge(c),
                                tooltip: 'Remove charge',
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ],
        if (q != null) ...[
          const SizedBox(height: 8),
          AppCard(
            child: Column(children: [
              _summaryRow('Subtotal', formatPaise(q.subtotal.paise)),
              if (q.itemDiscount.paise > 0)
                _summaryRow('Item discounts', '-${formatPaise(q.itemDiscount.paise)}', color: StitchColors.success),
              _invoiceDiscountRow(q),
              _summaryRow('Taxable', formatPaise(q.taxable.paise)),
              if (q.cgst.paise > 0 || q.sgst.paise > 0) ...[
                _summaryRow('CGST', formatPaise(q.cgst.paise)),
                _summaryRow('SGST', formatPaise(q.sgst.paise)),
              ],
              if (q.igst.paise > 0) _summaryRow('IGST', formatPaise(q.igst.paise)),
              if (q.chargesSubtotal.paise > 0)
                _summaryRow('Additional charges', formatPaise(q.chargesSubtotal.paise)),
              if (q.chargesTax.paise > 0)
                _summaryRow('Charges GST', formatPaise(q.chargesTax.paise)),
              if (q.tcsTotal.paise > 0)
                _summaryRow('TCS (Sec 206C)', formatPaise(q.tcsTotal.paise)),
              if (q.roundOff.paise != 0)
                _summaryRow('Round off', '${q.roundOff.paise > 0 ? '+' : '-'}${formatPaise(q.roundOff.paise.abs())}'),
              const Divider(height: 16),
              _summaryRow('Grand total', formatPaise(q.total.paise), bold: true),
              if (customerState == null && business?.state != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Walk-in customer — local intra-state GST applies (${business!.state}).',
                      style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
                ),
            ]),
          ),
        ],
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(formatPaise(q?.total.paise ?? 0), style: moneyStyle(fontSize: 18, weight: FontWeight.w800, color: StitchColors.textPrimary)),
                Text(
                  lines.isEmpty && charges.isEmpty
                      ? 'No items added'
                      : '${lines.length} ${lines.length == 1 ? "item" : "items"}${charges.isNotEmpty ? " • ${charges.length} ${charges.length == 1 ? 'charge' : 'charges'}" : ""}',
                  style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
                ),
              ]),
            ),
            Expanded(
              child: AsyncButton(
                loading: saving,
                icon: (lines.isEmpty && charges.isEmpty)
                    ? Icons.add_rounded
                    : (widget.existingInvoiceId != null ? Icons.save_rounded : Icons.receipt_long_rounded),
                label: (lines.isEmpty && charges.isEmpty)
                    ? 'Add items'
                    : (widget.existingInvoiceId != null ? 'Update invoice' : 'Save & checkout'),
                backgroundColor: (lines.isEmpty && charges.isEmpty) ? const Color(0xFF4A6DA7) : StitchColors.primary,
                onPressed: (lines.isEmpty && charges.isEmpty) ? _addItem : _checkout,
              ),
            ),
          ]),
        ),
      ),
    ),
  );
  }

  Widget _invoiceDiscountRow(QuoteResult q) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Invoice discount', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500)),
            if (invoiceDiscountValue <= 0.0)
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                ),
                onPressed: () => _setDiscount(),
                child: const Text('Add'),
              )
            else
              InkWell(
                onTap: () => _setDiscount(),
                borderRadius: BorderRadius.circular(4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.edit_outlined, size: 14, color: StitchColors.textSecondary),
                    const SizedBox(width: 4),
                    Text(
                      '-${formatPaise(q.invoiceDiscount.paise)}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: StitchColors.success,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );

  Future<void> _setDiscount() async {
    final valueController = TextEditingController(text: invoiceDiscountValue > 0 ? _trimNum(invoiceDiscountValue) : '');
    String discountType = invoiceDiscountType;
    await showModalBottomSheet<void>(
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Invoice discount', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                const SizedBox(height: 12),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'percent', label: Text('%')),
                    ButtonSegment(value: 'flat', label: Text('₹')),
                  ],
                  selected: {discountType},
                  onSelectionChanged: (s) => setSheetState(() => discountType = s.first),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: valueController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: discountType == 'flat' ? 'Discount amount (₹)' : 'Discount percent (%)',
                    prefixText: discountType == 'flat' ? '₹ ' : '',
                  ),
                ),
                const SizedBox(height: 18),
                Row(children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        final value = double.tryParse(valueController.text.trim()) ?? 0;
                        setState(() {
                          invoiceDiscountType = discountType;
                          invoiceDiscountValue = value;
                        });
                        _saveDraft();
                        Navigator.pop(context);
                      },
                      child: const Text('Apply'),
                    ),
                  ),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _summaryRow(String label, String value, {Color color = StitchColors.textPrimary, bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: TextStyle(fontSize: bold ? 14 : 12.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w500)),
            Text(value, style: TextStyle(fontSize: bold ? 15 : 12.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color)),
          ],
        ),
      );
}

class _LineTile extends StatelessWidget {
  const _LineTile({required this.line, required this.onTap, required this.onRemove});
  final _LineEdit line;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  @override
  Widget build(BuildContext context) {
    final calc = BillingEngine.calculateLine(LineCalcInput(
      quantity: line.qty,
      price: line.price,
      discountPercent: line.discountPercent,
      gstRate: line.gstRate,
      taxIncluded: line.taxIncluded,
    ));
    final isCustomCharge = line.product.id == null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(
                children: [
                  Flexible(
                    child: Text(line.product.name,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis),
                  ),
                  if (isCustomCharge) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: StitchColors.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Text('CHARGE / TCS',
                          style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: StitchColors.primary)),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              Builder(builder: (context) {
                final unitStr = line.unit ?? line.product.unit;
                final qtyWithUnit = unitStr.isNotEmpty
                    ? '${_qty(line.qty)} $unitStr'
                    : _qty(line.qty);
                final gstStr = line.gstRate > 0
                    ? (line.taxIncluded ? '· GST ${gstRateText(line.gstRate)}% (Incl.)' : '· GST ${gstRateText(line.gstRate)}%')
                    : '· GST 0%';
                return Text('$qtyWithUnit × ${formatPaise(line.price)}  ${line.discountPercent > 0 ? '· ${_qty(line.discountPercent)}% off  ' : ''}$gstStr',
                    style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary));
              }),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(formatPaise(calc.taxable.paise + calc.tax.paise), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            IconButton(onPressed: onRemove, icon: const Icon(Icons.close_rounded, size: 17), visualDensity: VisualDensity.compact, color: StitchColors.textTertiary),
          ]),
        ]),
      ),
    );
  }

  static String _qty(num q) => q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(2);
}

class _LineEditorSheet extends StatefulWidget {
  const _LineEditorSheet({required this.line, required this.onSave});
  final _LineEdit line;
  final ValueChanged<_LineEdit> onSave;
  @override
  State<_LineEditorSheet> createState() => _LineEditorSheetState();
}

class _LineEditorSheetState extends State<_LineEditorSheet> {
  late final TextEditingController nameController;
  late final TextEditingController qtyController;
  late final TextEditingController priceController;
  late final TextEditingController discountController;
  late final TextEditingController batchController;
  late final TextEditingController serialController;
  late double gstRate;
  late bool taxIncluded;
  String? unit;
  String? qtyError;
  String? priceError;

  @override
  void initState() {
    super.initState();
    final line = widget.line;
    nameController = TextEditingController(text: line.product.name);
    qtyController = TextEditingController(text: _qty(line.qty));
    priceController = TextEditingController(text: line.price == 0 ? '' : (line.price / 100).toStringAsFixed(2));
    discountController = TextEditingController(text: line.discountPercent == 0 ? '' : _qty(line.discountPercent));
    batchController = TextEditingController(text: line.batch ?? '');
    serialController = TextEditingController(text: line.serial ?? '');
    gstRate = line.gstRate;
    taxIncluded = line.taxIncluded;
    unit = line.unit ?? line.product.unit;

    qtyController.addListener(_onFieldChanged);
    priceController.addListener(_onFieldChanged);
    discountController.addListener(_onFieldChanged);
  }

  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    qtyController.removeListener(_onFieldChanged);
    priceController.removeListener(_onFieldChanged);
    discountController.removeListener(_onFieldChanged);
    nameController.dispose();
    qtyController.dispose();
    priceController.dispose();
    discountController.dispose();
    batchController.dispose();
    serialController.dispose();
    super.dispose();
  }

  void _apply() {
    final cleanQty = qtyController.text.replaceAll(',', '').trim();
    final qty = double.tryParse(cleanQty);
    final price = _toPaise(priceController.text);
    var hasError = false;
    if (qty == null || qty <= 0) {
      setState(() => qtyError = 'Enter valid qty');
      hasError = true;
    }
    if (price <= 0) {
      setState(() => priceError = 'Enter valid price/amount');
      hasError = true;
    }
    if (hasError) return;

    final updatedProduct = widget.line.product.id == null
        ? Product(
            id: null,
            name: nameController.text.trim().isEmpty ? widget.line.product.name : nameController.text.trim(),
            hsn: widget.line.product.hsn,
            salePrice: price,
            gstRate: gstRate,
            taxIncluded: taxIncluded,
          )
        : widget.line.product;
    final update = _LineEdit(
      product: updatedProduct,
      qty: qty!,
      price: price,
      discountPercent: double.tryParse(discountController.text.replaceAll('%', '').trim()) ?? 0,
      gstRate: gstRate,
      taxIncluded: taxIncluded,
      unit: unit,
      batch: batchController.text.trim().isEmpty ? null : batchController.text.trim(),
      serial: serialController.text.trim().isEmpty ? null : serialController.text.trim(),
    );
    widget.onSave(update);
    Navigator.of(context).pop();
  }

  static int _toPaise(String s) {
    final clean = s.replaceAll('₹', '').replaceAll(',', '').replaceAll(' ', '').trim();
    final v = double.tryParse(clean);
    return v == null ? 0 : (v * 100).round();
  }

  static String _qty(num q) => q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final line = widget.line;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: StitchColors.outline.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            if (line.product.id == null) ...[
              TextField(controller: nameController, decoration: inputDecoration('Charge / Description')),
              const SizedBox(height: 12),
            ] else ...[
              Text(line.product.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
            ],
            if (line.product.hasBatch) ...[
              AppTextField(
                controller: batchController,
                label: 'Batch number',
              ),
              const SizedBox(height: 12),
            ],
            if (line.product.hasSerial) ...[
              AppTextField(
                controller: serialController,
                label: 'Serial / IMEI',
              ),
              const SizedBox(height: 12),
            ],
            Row(children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: qtyController,
                  keyboardType: TextInputType.number,
                  onChanged: (_) {
                    if (qtyError != null) setState(() => qtyError = null);
                  },
                  decoration: inputDecoration('Quantity').copyWith(errorText: qtyError),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  key: ValueKey('unit-$unit'),
                  initialValue: (unit != null && kStandardUnits.any((u) => u.code == unit)) ? unit : null,
                  decoration: inputDecoration('Unit'),
                  isDense: true,
                  selectedItemBuilder: (context) {
                    return [
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text('None', style: TextStyle(fontSize: 13, color: StitchColors.textSecondary), overflow: TextOverflow.ellipsis),
                      ),
                      ...kStandardUnits.map((u) => Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              u.code,
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                              overflow: TextOverflow.ellipsis,
                            ),
                          )),
                    ];
                  },
                  items: [
                    const DropdownMenuItem(value: null, child: Text('None', style: TextStyle(fontSize: 13))),
                    ...kStandardUnits.map((u) => DropdownMenuItem(
                          value: u.code,
                          child: Text('${u.code}  ·  ${u.name}', style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis),
                        )),
                  ],
                  onChanged: (val) => setState(() => unit = val),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: TextField(
                  controller: priceController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) {
                    if (priceError != null) setState(() => priceError = null);
                  },
                  decoration: inputDecoration(line.product.id == null ? 'Amount (₹)' : 'Unit price').copyWith(errorText: priceError),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(controller: discountController, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: inputDecoration('Discount %'))),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<double>(
                  isExpanded: true,
                  key: ValueKey('edit-line-gst-${gstRateText(gstRate)}'),
                  initialValue: gstRate,
                  decoration: inputDecoration('GST %'),
                  items: [
                    for (final r in kGstRateChoices)
                      DropdownMenuItem(value: r, child: Text('${gstRateText(r)}%')),
                  ],
                  onChanged: (v) => setState(() => gstRate = v ?? 0),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: StitchColors.surfaceVariant.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: StitchColors.outline.withValues(alpha: 0.3)),
              ),
              padding: const EdgeInsets.all(3),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () => setState(() => taxIncluded = false),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          color: !taxIncluded ? Colors.white : Colors.transparent,
                          borderRadius: BorderRadius.circular(7),
                          boxShadow: !taxIncluded
                              ? [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 4, offset: const Offset(0, 1))]
                              : null,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '+ GST (Excl. Tax)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: !taxIncluded ? FontWeight.w700 : FontWeight.w500,
                            color: !taxIncluded ? StitchColors.primary : StitchColors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: InkWell(
                      onTap: () => setState(() => taxIncluded = true),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          color: taxIncluded ? Colors.white : Colors.transparent,
                          borderRadius: BorderRadius.circular(7),
                          boxShadow: taxIncluded
                              ? [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 4, offset: const Offset(0, 1))]
                              : null,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          'Inc. GST (Incl. Tax)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: taxIncluded ? FontWeight.w700 : FontWeight.w500,
                            color: taxIncluded ? StitchColors.primary : StitchColors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Builder(builder: (context) {
              final cleanQty = qtyController.text.replaceAll(',', '').trim();
              final qty = double.tryParse(cleanQty) ?? 0;
              final price = _toPaise(priceController.text);
              final disc = double.tryParse(discountController.text.replaceAll('%', '').trim()) ?? 0;
              final calc = BillingEngine.calculateLine(LineCalcInput(
                quantity: qty,
                price: price,
                discountPercent: disc,
                gstRate: gstRate,
                taxIncluded: taxIncluded,
              ));
              final totalPaise = calc.taxable.paise + calc.tax.paise;

              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: StitchColors.primary.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: StitchColors.primary.withValues(alpha: 0.15)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Taxable: ${formatPaise(calc.taxable.paise)}',
                            style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                        if (gstRate > 0)
                          Text(
                            'GST (${gstRateText(gstRate)}%): +${formatPaise(calc.tax.paise)} ${taxIncluded ? "(incl.)" : ""}',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: StitchColors.primary),
                          ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        const Text('Line Total', style: TextStyle(fontSize: 10.5, color: StitchColors.textSecondary)),
                        Text(
                          formatPaise(totalPaise),
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: StitchColors.primary),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton(onPressed: _apply, child: const Text('Apply')),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ChargeEditorSheet extends StatefulWidget {
  const _ChargeEditorSheet({
    this.existingCharge,
    this.editIndex,
    required this.currentInvoiceBase,
    this.onDelete,
    required this.onSave,
  });

  final InvoiceCharge? existingCharge;
  final int? editIndex;
  final double currentInvoiceBase;
  final VoidCallback? onDelete;
  final ValueChanged<InvoiceCharge> onSave;

  @override
  State<_ChargeEditorSheet> createState() => _ChargeEditorSheetState();
}

class _ChargeEditorSheetState extends State<_ChargeEditorSheet> {
  late final TextEditingController nameController;
  late final TextEditingController amountController;
  late final TextEditingController baseAmountController;
  late final TextEditingController percentController;
  late final TextEditingController hsnController;

  late bool isPercentMode;
  late String selectedPreset;
  late double gstRate;
  String? amountError;
  bool _isRecalculating = false;

  static const List<Map<String, dynamic>> _presets = [
    {
      'name': 'Delivery / Shipping',
      'label': 'Shipping',
      'icon': Icons.local_shipping_outlined,
      'hsn': '9965',
      'gst': 18,
      'isPercent': false,
    },
    {
      'name': 'TCS (Tax Collected at Source)',
      'label': 'TCS (Sec 206C)',
      'icon': Icons.account_balance_outlined,
      'hsn': '9999',
      'gst': 0,
      'isPercent': true,
    },
    {
      'name': 'Packaging & Forwarding',
      'label': 'Packaging',
      'icon': Icons.inventory_2_outlined,
      'hsn': '9968',
      'gst': 18,
      'isPercent': false,
    },
    {
      'name': 'Installation / Labour',
      'label': 'Labour / Service',
      'icon': Icons.build_circle_outlined,
      'hsn': '9987',
      'gst': 18,
      'isPercent': false,
    },
    {
      'name': 'Handling Fee',
      'label': 'Handling',
      'icon': Icons.handshake_outlined,
      'hsn': '9997',
      'gst': 18,
      'isPercent': false,
    },
    {
      'name': 'Custom Charge',
      'label': 'Custom',
      'icon': Icons.edit_note_rounded,
      'hsn': '',
      'gst': 0,
      'isPercent': false,
    },
  ];

  @override
  void initState() {
    super.initState();
    final existing = widget.existingCharge;
    final isEditing = existing != null;

    final initialName = isEditing ? existing.name : 'Delivery / Shipping';
    final initialAmt = isEditing && existing.amount > 0 ? (existing.amount / 100.0).toStringAsFixed(2) : '';
    final initialHsn = isEditing ? (existing.hsn ?? '') : '9965';
    gstRate = isEditing ? existing.gstRate : 18;

    selectedPreset = isEditing
        ? (existing.isTcs ? 'TCS (Tax Collected at Source)' : existing.name)
        : 'Delivery / Shipping';

    isPercentMode = isEditing && existing.isTcs;

    final baseStr = widget.currentInvoiceBase > 0 ? widget.currentInvoiceBase.toStringAsFixed(2) : '';
    final defaultPct = (selectedPreset.contains('TCS') || initialName.toLowerCase().contains('tcs')) ? '0.1' : '1.0';

    nameController = TextEditingController(text: initialName);
    amountController = TextEditingController(text: initialAmt);
    baseAmountController = TextEditingController(text: baseStr);
    percentController = TextEditingController(text: defaultPct);
    hsnController = TextEditingController(text: initialHsn);

    if (isPercentMode && initialAmt.isEmpty) {
      _recalculatePercent();
    }

    baseAmountController.addListener(_onPercentInputsChanged);
    percentController.addListener(_onPercentInputsChanged);
  }

  void _onPercentInputsChanged() {
    if (!isPercentMode || _isRecalculating) return;
    _recalculatePercent();
  }

  void _recalculatePercent() {
    final base = double.tryParse(baseAmountController.text.trim()) ?? 0.0;
    final pct = double.tryParse(percentController.text.trim()) ?? 0.0;
    if (base > 0 && pct > 0) {
      final calc = (base * pct) / 100.0;
      final rounded = (calc * 100).round() / 100.0;
      _isRecalculating = true;
      amountController.text = rounded.toStringAsFixed(2);
      _isRecalculating = false;
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    baseAmountController.removeListener(_onPercentInputsChanged);
    percentController.removeListener(_onPercentInputsChanged);
    nameController.dispose();
    amountController.dispose();
    baseAmountController.dispose();
    percentController.dispose();
    hsnController.dispose();
    super.dispose();
  }

  void _selectPreset(Map<String, dynamic> p) {
    setState(() {
      selectedPreset = p['name'] as String;
      if (selectedPreset == 'Custom Charge') {
        nameController.text = '';
        hsnController.text = '';
        gstRate = 0;
        isPercentMode = false;
        amountController.text = '';
      } else {
        nameController.text = p['name'] as String;
        hsnController.text = p['hsn'] as String;
        gstRate = (p['gst'] as num).toDouble();
        isPercentMode = p['isPercent'] == true;
        if (isPercentMode) {
          percentController.text = selectedPreset.contains('TCS') ? '0.1' : '1.0';
          if (baseAmountController.text.isEmpty && widget.currentInvoiceBase > 0) {
            baseAmountController.text = widget.currentInvoiceBase.toStringAsFixed(2);
          }
          _recalculatePercent();
        }
      }
    });
  }

  void _submit() {
    final rawName = nameController.text.trim();
    final effectiveName = rawName.isNotEmpty
        ? rawName
        : (selectedPreset != 'Custom Charge' ? selectedPreset : 'Extra Charge');
    final cleanAmtStr = amountController.text
        .replaceAll('₹', '')
        .replaceAll(',', '')
        .replaceAll(' ', '')
        .trim();
    final amt = double.tryParse(cleanAmtStr);
    if (amt == null || amt <= 0) {
      setState(() {
        amountError = 'Enter a valid amount';
      });
      return;
    }
    final pricePaise = (amt * 100).round();
    final isTcsCharge = selectedPreset.contains('TCS') || effectiveName.toLowerCase().contains('tcs');
    final newCharge = InvoiceCharge(
      name: effectiveName,
      amount: pricePaise,
      gstRate: gstRate,
      hsn: hsnController.text.trim().isEmpty ? null : hsnController.text.trim(),
      chargeType: isTcsCharge ? 'tcs' : 'charge',
    );

    widget.onSave(newCharge);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.existingCharge != null;
    final isTcs = selectedPreset.contains('TCS') || nameController.text.toLowerCase().contains('tcs');
    final accentColor = isTcs ? const Color(0xFF7C3AED) : StitchColors.primary;

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE2E8F0),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                // Header Row
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: accentColor.withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        isTcs ? Icons.account_balance_outlined : Icons.toll_outlined,
                        color: accentColor,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isEditing ? 'Edit Additional Charge / TCS' : 'Add Additional Charge / TCS',
                            style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
                          ),
                          Text(
                            isEditing ? 'Update amount, percentage or tax details' : 'Shipping, packaging, labour, or statutory TCS',
                            style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    if (isEditing && widget.onDelete != null)
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, size: 20, color: StitchColors.error),
                        tooltip: 'Remove Charge',
                        onPressed: () {
                          widget.onDelete!();
                          Navigator.of(context).pop();
                        },
                      ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20, color: StitchColors.textSecondary),
                      onPressed: () => Navigator.of(context).pop(),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Presets Horizontal Row
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: _presets.map((p) {
                      final isSelected = selectedPreset == p['name'];
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          avatar: Icon(p['icon'] as IconData, size: 14, color: isSelected ? Colors.white : StitchColors.textSecondary),
                          label: Text(p['label'] as String),
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                            color: isSelected ? Colors.white : StitchColors.textPrimary,
                          ),
                          selected: isSelected,
                          selectedColor: (p['name'] as String).contains('TCS') ? const Color(0xFF7C3AED) : StitchColors.primary,
                          backgroundColor: const Color(0xFFF1F5F9),
                          showCheckmark: false,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide.none),
                          onSelected: (val) {
                            if (val) _selectPreset(p);
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 16),

                // Charge Name Field
                TextField(
                  controller: nameController,
                  decoration: inputDecoration('Charge Name / Description', hint: 'e.g. Delivery Charge, TCS @ 0.1%'),
                ),
                const SizedBox(height: 14),

                // Mode Selector Toggle (Fixed vs Percent)
                Container(
                  height: 40,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: StitchColors.outline),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => setState(() => isPercentMode = false),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: !isPercentMode ? Colors.white : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: !isPercentMode
                                  ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 3, offset: const Offset(0, 1))]
                                  : null,
                            ),
                            child: Text(
                              'Fixed Amount (₹)',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: !isPercentMode ? FontWeight.w700 : FontWeight.w500,
                                color: !isPercentMode ? StitchColors.primary : StitchColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: () {
                            setState(() {
                              isPercentMode = true;
                              if (baseAmountController.text.isEmpty && widget.currentInvoiceBase > 0) {
                                baseAmountController.text = widget.currentInvoiceBase.toStringAsFixed(2);
                              }
                              _recalculatePercent();
                            });
                          },
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: isPercentMode ? Colors.white : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: isPercentMode
                                  ? [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 3, offset: const Offset(0, 1))]
                                  : null,
                            ),
                            child: Text(
                              '% Calculate from Amount',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: isPercentMode ? FontWeight.w700 : FontWeight.w500,
                                color: isPercentMode ? accentColor : StitchColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // If in Percent Mode: Base Amount & Rate (%) inputs
                if (isPercentMode) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: baseAmountController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: inputDecoration('Main / Bill Amount (₹)', hint: '0.00'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: percentController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: inputDecoration('Rate (%)', hint: '0.1'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  // Helper buttons and quick rate chips
                  Row(
                    children: [
                      if (widget.currentInvoiceBase > 0 &&
                          baseAmountController.text.trim() != widget.currentInvoiceBase.toStringAsFixed(2))
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: InkWell(
                            onTap: () {
                              baseAmountController.text = widget.currentInvoiceBase.toStringAsFixed(2);
                              _recalculatePercent();
                            },
                            borderRadius: BorderRadius.circular(6),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: StitchColors.primary.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.sync_rounded, size: 13, color: StitchColors.primary),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Use Bill Total (₹${widget.currentInvoiceBase.toStringAsFixed(2)})',
                                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: StitchColors.primary),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: (isTcs
                                    ? ['0.075', '0.1', '0.5', '1.0', '2.0']
                                    : ['0.5', '1.0', '2.0', '5.0', '10.0', '18.0'])
                                .map((pct) {
                              final isSelected = percentController.text.trim() == pct;
                              return Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: InkWell(
                                  onTap: () {
                                    percentController.text = pct;
                                    _recalculatePercent();
                                  },
                                  borderRadius: BorderRadius.circular(16),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: isSelected ? accentColor : const Color(0xFFF1F5F9),
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    child: Text(
                                      '$pct%',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                                        color: isSelected ? Colors.white : StitchColors.textPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Live Calculated Result Banner
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: isTcs ? const Color(0xFFFAF5FF) : const Color(0xFFF0FDF4),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: isTcs ? const Color(0xFFE9D5FF) : const Color(0xFFBBF7D0)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.calculate_outlined, color: accentColor, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Calculated: ₹${amountController.text.isEmpty ? "0.00" : amountController.text}',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: isTcs ? const Color(0xFF6B21A8) : const Color(0xFF15803D),
                            ),
                          ),
                        ),
                        Text(
                          '${percentController.text}% of ₹${baseAmountController.text.isEmpty ? "0" : baseAmountController.text}',
                          style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],

                // Charge Amount Field
                TextField(
                  controller: amountController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                  ),
                  onChanged: (_) {
                    if (amountError != null) {
                      setState(() => amountError = null);
                    }
                  },
                  decoration: inputDecoration(
                    isPercentMode ? 'Final Charge Amount (₹)' : 'Charge Amount (₹)',
                    hint: '0.00',
                  ).copyWith(
                    errorText: amountError,
                  ),
                ),

                // If in Fixed Mode: Show quick amount chips
                if (!isPercentMode) ...[
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: ['50', '100', '150', '200', '250', '500'].map((amt) {
                        final isSelected = amountController.text.trim() == amt || amountController.text.trim() == '$amt.00';
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: InkWell(
                            onTap: () {
                              setState(() {
                                amountController.text = amt;
                                amountError = null;
                              });
                            },
                            borderRadius: BorderRadius.circular(16),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: isSelected ? StitchColors.primary : const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Text(
                                '₹$amt',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                                  color: isSelected ? Colors.white : StitchColors.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
                const SizedBox(height: 14),

                // Tax & SAC Code Row
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: DropdownButtonFormField<double>(
                        key: ValueKey('charge-gst-${gstRateText(gstRate)}'),
                        initialValue: gstRate,
                        isExpanded: true,
                        decoration: inputDecoration('GST Rate'),
                        items: [
                          for (final r in kGstRateChoices)
                            DropdownMenuItem(value: r, child: Text(r == 0 ? '0% (Exempt / TCS)' : '${gstRateText(r)}% GST', style: const TextStyle(fontSize: 13))),
                        ],
                        onChanged: (v) => setState(() => gstRate = v ?? 0),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: hsnController,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(8),
                        ],
                        decoration: inputDecoration('SAC Code', hint: '9965'),
                      ),
                    ),
                  ],
                ),
                if (isTcs) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFAF5FF),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFE9D5FF)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline_rounded, color: Color(0xFF7C3AED), size: 16),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'TCS (Sec 206C) is treated as a statutory tax liability, strictly separate from sales income.',
                            style: TextStyle(fontSize: 11.5, color: Color(0xFF6B21A8), fontWeight: FontWeight.w500),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 20),

                // Action Buttons
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 48,
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text('Cancel', style: TextStyle(fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 48,
                        child: FilledButton(
                          onPressed: _submit,
                          style: FilledButton.styleFrom(
                            backgroundColor: accentColor,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          child: Text(
                            isEditing ? 'Update Charge' : 'Add Charge',
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
