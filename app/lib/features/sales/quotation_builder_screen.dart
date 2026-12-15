import 'package:flutter/material.dart';
import '../../core/barcode_match.dart';
import 'package:provider/provider.dart';

import '../../core/dates.dart';
import '../../core/money.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../core/subscription_service.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../customers/customer_form.dart';
import '../inventory/multi_product_picker_sheet.dart';
import '../inventory/product_form.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import 'barcode_scanner_screen.dart';
import 'hardware_scanner_dialog.dart';
import '../../core/physical_barcode_scanner.dart';
import 'quotation_detail_screen.dart';
import '../subscription/plan_gate.dart';
import '../../core/error_reporter.dart';
import '../../core/billing_engine.dart';

class QuotationBuilderScreen extends StatefulWidget {
  const QuotationBuilderScreen({super.key, this.businessId, this.customerId, this.existingQuotation});

  final int? businessId;
  final int? customerId;
  final Quotation? existingQuotation;

  @override
  State<QuotationBuilderScreen> createState() => _QuotationBuilderScreenState();
}

class _LineEdit {
  _LineEdit({
    required this.product,
    required this.qty,
    required this.price,
    required this.discountPercent,
    required this.gstRate,
  });

  final Product product;
  double qty;
  int price;
  double discountPercent;
  double gstRate;

  int get subtotalPaise => (price * qty).round();
  int get discountPaise => (subtotalPaise * (discountPercent / 100)).round();
  int get taxablePaise => subtotalPaise - discountPaise;
  int get taxPaise => (taxablePaise * (gstRate / 100)).round();
  int get totalPaise => taxablePaise + taxPaise;
}

class _QuotationBuilderScreenState extends State<QuotationBuilderScreen> with RebuildOnPlanChange {
  final List<_LineEdit> lines = [];
  Business? business;
  List<Customer>? customers;
  List<Product>? products;
  int? customerId;
  String? customerName;
  Customer? selectedCustomer;
  final TextEditingController _notesController = TextEditingController();
  bool saving = false;
  String? quotationNumber;
  String quotationDate = todayIso();

  @override
  void initState() {
    super.initState();
    if (widget.customerId != null) {
      customerId = widget.customerId;
    }
    _load();
  }

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final businessId = widget.businessId ?? context.read<Session>().businessId;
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
        if (customerId != null && custs.any((c) => c.id == customerId)) {
          selectedCustomer = custs.firstWhere((c) => c.id == customerId);
          customerName = selectedCustomer?.name;
        }
        if (_notesController.text.trim().isEmpty && biz?.termsQuotation != null) {
          _notesController.text = biz!.termsQuotation!;
        }
      });
      if (widget.existingQuotation != null) {
        final eq = widget.existingQuotation!;
        if (mounted) {
          setState(() {
            quotationNumber = eq.number;
            quotationDate = eq.date;
            customerId = eq.customerId;
            customerName = eq.customerName;
            _notesController.text = eq.notes ?? '';
            if (customerId != null && custs.any((c) => c.id == customerId)) {
              selectedCustomer = custs.firstWhere((c) => c.id == customerId);
            }
            lines.clear();
            for (final item in eq.lines) {
              Product? prod;
              if (item.productId != null) {
                for (final p in prods) {
                  if (p.id == item.productId) {
                    prod = p;
                    break;
                  }
                }
              }
              prod ??= Product(
                id: item.productId,
                name: item.name,
                purchasePrice: item.price,
                salePrice: item.price,
                gstRate: item.gstRate,
                hsn: item.hsn,
                unit: item.unit ?? 'pc',
                stock: 0,
              );
              lines.add(_LineEdit(
                product: prod,
                qty: item.quantity,
                price: item.price,
                discountPercent: item.discountPercent,
                gstRate: item.gstRate,
              ));
            }
          });
        }
      } else if (quotationNumber == null && biz != null) {
        final nextQuote = await repo.peekNextQuotationNumber(businessId, biz.quotationPrefix);
        if (mounted) {
          setState(() => quotationNumber = nextQuote);
        }
      }
    } catch (e) { ErrorReporter.report(e, where: 'Quotation: next number'); }
  }

  Future<void> _editQuotationNumber() async {
    final controller = TextEditingController(text: quotationNumber ?? '');
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.edit_note_rounded, color: Color(0xFFD97706)),
            SizedBox(width: 8),
            Text('Edit Quotation Number', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Enter a custom quotation number:', style: TextStyle(fontSize: 13, color: StitchColors.textSecondary)),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: inputDecoration('Quotation Number', hint: 'e.g. EST-0001'),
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
              if (text.isEmpty) return;
              Navigator.pop(ctx, text);
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );

    if (updated != null && updated.isNotEmpty && mounted) {
      setState(() => quotationNumber = updated);
    }
  }

  /// Adds a product to the estimate draft or merges and auto-increments quantity
  /// if the product already exists in the current draft.
  void _addOrMergeProduct(
    Product product, {
    double quantity = 1,
    int? price,
    double? gstRate,
    double? discountPercent,
  }) {
    final existingIndex = lines.indexWhere((l) =>
        (l.product.id != null && product.id != null && l.product.id == product.id) ||
        (l.product.name.trim().toLowerCase() == product.name.trim().toLowerCase() &&
            l.product.name.trim().isNotEmpty));

    if (existingIndex >= 0) {
      lines[existingIndex].qty += quantity;
      if (price != null) {
        lines[existingIndex].price = price;
      }
    } else {
      lines.add(_LineEdit(
        product: product,
        qty: quantity,
        price: price ?? product.salePrice,
        discountPercent: discountPercent ?? 0,
        gstRate: gstRate ?? product.gstRate,
      ));
    }
  }

  static String _formatQty(num q) =>
      q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(2);

  int _subtotal() {
    int total = 0;
    for (final l in lines) {
      total += l.taxablePaise;
    }
    return total;
  }

  int _totalTax() {
    int tax = 0;
    for (final l in lines) {
      tax += l.taxPaise;
    }
    return tax;
  }

  int _total() => _subtotal() + _totalTax();

  Future<void> _showAddCustomerSheet() async {
    final bizId = widget.businessId ?? context.read<Session>().businessId;
    if (bizId == null) return;

    await showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => CustomerFormSheet(
        businessId: bizId,
        onSaved: () async {
          await _load();
        },
        onSavedCustomer: (newCustomer) async {
          await _load();
          if (mounted) {
            setState(() {
              customerId = newCustomer.id;
              customerName = newCustomer.name;
              selectedCustomer = newCustomer;
            });
            showAppMessage(context, 'Customer "${newCustomer.name}" added and selected');
          }
        },
      ),
    );
  }

  Future<void> _showProductPicker() async {
    if (products == null || products!.isEmpty) {
      await _load();
    }
    if (!mounted) return;
    final all = products ?? const <Product>[];
    if (all.isEmpty) {
      showAppMessage(context, 'No products found. Add products first', error: true);
      return;
    }

    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => MultiProductPickerSheet(
        products: all,
        title: 'Select Quotation Items',
        actionLabel: 'Add to Quotation',
        onScanBarcode: _scanBarcode,
        onItemsSelected: (selectedItems) {
          int addedCount = 0;
          int mergedCount = 0;

          setState(() {
            for (final item in selectedItems) {
              final existingIndex = lines.indexWhere((l) =>
                  (l.product.id != null && item.product.id != null && l.product.id == item.product.id) ||
                  (l.product.name.trim().toLowerCase() == item.product.name.trim().toLowerCase() &&
                      l.product.name.trim().isNotEmpty));

              if (existingIndex >= 0) {
                lines[existingIndex].qty += item.quantity;
                lines[existingIndex].price = item.unitPrice;
                mergedCount++;
              } else {
                lines.add(_LineEdit(
                  product: item.product,
                  qty: item.quantity,
                  price: item.unitPrice,
                  discountPercent: 0,
                  gstRate: item.product.gstRate,
                ));
                addedCount++;
              }
            }
          });

          if (mergedCount > 0 && addedCount > 0) {
            showAppMessage(
              context,
              'Added $addedCount item(s) and merged $mergedCount existing item(s)',
            );
          } else if (mergedCount > 0) {
            showAppMessage(
              context,
              'Merged and incremented quantity for $mergedCount item(s)',
            );
          } else if (addedCount > 0) {
            showAppMessage(
              context,
              addedCount == 1
                  ? 'Added ${selectedItems.first.product.name} to quotation'
                  : 'Added $addedCount items to quotation',
            );
          }
        },
        onAddNew: () async {
          Navigator.pop(context);
          await showModalBottomSheet<void>(
            useSafeArea: true,
            context: context,
            isScrollControlled: true,
            builder: (context) => ProductFormSheet(
              onSaved: _load,
              onSavedProduct: (p) {
                if (!mounted) return;
                setState(() {
                  _addOrMergeProduct(p, quantity: 1, price: p.salePrice);
                });
                showAppMessage(context, 'Added ${p.name} to quotation');
              },
              businessId: widget.businessId ?? context.read<Session>().businessId!,
            ),
          );
        },
      ),
    );
  }

  Future<void> _scanBarcode() async {
    if (!SubscriptionService.instance.canAccessBarcode) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Barcode Scanning & Management',
        description: 'Barcode scanning and inventory management is available on Silver and higher plans.',
        requiredTier: SubscriptionTier.silver,
        bulletPoints: const [
          'Scan barcodes with camera & hardware scanner',
          'Faster billing with auto product detection',
          'Batch & Expiry date management',
          'Low stock alerts & Stock transfer',
        ],
      );
      return;
    }
    final product = await Navigator.push<Product>(
      context,
      MaterialPageRoute(builder: (_) => const BarcodeScannerScreen()),
    );
    if (product == null || !mounted) return;

    setState(() {
      _addOrMergeProduct(product, quantity: 1);
    });
    showAppMessage(context, 'Added ${product.name} to quotation');
  }

  void _handleDirectBarcodeScan(String rawCode) {
    final clean = rawCode.trim();
    if (clean.isEmpty) return;
    final allProds = products ?? const <Product>[];
    final Product? found = BarcodeMatch.find(allProds, clean);
    if (found != null) {
      setState(() {
        _addOrMergeProduct(found, quantity: 1);
      });
      showAppMessage(context, 'Scanned: ${found.name}');
    } else {
      showAppMessage(context, 'No product with barcode "$clean" found', error: true);
    }
  }

  void _editLine(int index) {
    final l = lines[index];
    final qtyCtrl = TextEditingController(text: _formatQty(l.qty));
    final priceCtrl = TextEditingController(text: (l.price / 100).toStringAsFixed(2));
    final discCtrl = TextEditingController(text: l.discountPercent > 0 ? l.discountPercent.toString() : '');
    double selectedGst = l.gstRate;

    showModalBottomSheet<void>(
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) {
          final qVal = double.tryParse(qtyCtrl.text.trim()) ?? 0.0;
          final pVal = double.tryParse(priceCtrl.text.trim()) ?? 0.0;
          final dVal = double.tryParse(discCtrl.text.trim()) ?? 0.0;
          final subtotalP = (pVal * 100 * qVal).round();
          final discP = (subtotalP * (dVal / 100)).round();
          final taxableP = subtotalP - discP;
          final taxP = (taxableP * (selectedGst / 100)).round();
          final totalP = taxableP + taxP;

          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
            child: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            l.product.name,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          'Unit: ${l.product.unit}',
                          style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: qtyCtrl,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: inputDecoration('Quantity', hint: '1'),
                            onChanged: (_) => setSheetState(() {}),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: priceCtrl,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: inputDecoration('Unit Rate (₹)', hint: '0.00'),
                            onChanged: (_) => setSheetState(() {}),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: discCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: inputDecoration('Discount % (Optional)', hint: '0'),
                      onChanged: (_) => setSheetState(() {}),
                    ),
                    const SizedBox(height: 16),
                    const Text('GST Rate (%)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: kGstRateChoices.map((rate) {
                        final isSel = selectedGst == rate;
                        return ChoiceChip(
                          label: Text('${gstRateText(rate)}%'),
                          selected: isSel,
                          selectedColor: StitchColors.primary.withValues(alpha: 0.15),
                          labelStyle: TextStyle(
                            color: isSel ? StitchColors.primary : StitchColors.textPrimary,
                            fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                          ),
                          onSelected: (val) {
                            if (val) setSheetState(() => selectedGst = rate);
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: StitchColors.surface,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Taxable: ${formatPaise(taxableP)}', style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                              Text('Tax (${gstRateText(selectedGst)}%): ${formatPaise(taxP)}', style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                            ],
                          ),
                          Text(
                            formatPaise(totalP),
                            style: moneyStyle(fontSize: 16, weight: FontWeight.w800),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () {
                          final q = double.tryParse(qtyCtrl.text.trim());
                          final p = double.tryParse(priceCtrl.text.trim());
                          final d = double.tryParse(discCtrl.text.trim()) ?? 0.0;
                          if (q == null || q <= 0 || p == null || p < 0) return;
                          setState(() {
                            l.qty = q;
                            l.price = (p * 100).round();
                            l.discountPercent = d;
                            l.gstRate = selectedGst;
                          });
                          Navigator.pop(context);
                        },
                        child: const Text('Apply Changes'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showCustomQtyDialog(int index) async {
    final l = lines[index];
    final controller = TextEditingController(text: _formatQty(l.qty));

    final res = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Quantity for ${l.product.name}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Unit: ${l.product.unit.toUpperCase()} • Price: ${formatPaise(l.price)}',
              style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Enter Quantity',
                suffixText: l.product.unit,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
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
              final val = double.tryParse(controller.text.trim());
              Navigator.pop(ctx, val);
            },
            child: const Text('Set'),
          ),
        ],
      ),
    );

    if (res != null && res > 0 && mounted) {
      setState(() => l.qty = res);
    }
  }

  Future<void> _save() async {
    if (!SubscriptionService.instance.canAccessEstimates) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Estimates & Quotations',
        description: 'Estimates and Quotations are available on the Starter plan and above.',
        requiredTier: SubscriptionTier.starter,
        bulletPoints: const [
          'Create professional Estimates & Quotations',
          'Convert estimates to sales invoices with one tap',
          'Sales & Purchase Returns (Credit/Debit Notes)',
          'Unlimited Sales & Purchase Bills',
        ],
      );
      return;
    }
    if (customerId == null) {
      showAppMessage(context, 'Please select or add a customer', error: true);
      return;
    }
    if (lines.isEmpty) {
      showAppMessage(context, 'Add at least one item to the quotation', error: true);
      return;
    }

    setState(() => saving = true);
    try {
      final bizId = widget.businessId ?? context.read<Session>().businessId!;
      final subtotal = _subtotal();
      final totalTax = _totalTax();
      final grandTotal = subtotal + totalTax;

      final isInterState = business?.state != null &&
          selectedCustomer?.state != null &&
          business!.state!.trim().toLowerCase() != selectedCustomer!.state!.trim().toLowerCase();

      final cgst = isInterState ? 0 : (totalTax / 2).round();
      final sgst = isInterState ? 0 : (totalTax - cgst);
      final igst = isInterState ? totalTax : 0;

      final quoteNumber = (quotationNumber != null && quotationNumber!.trim().isNotEmpty)
          ? quotationNumber!.trim()
          : await Repository.instance.nextQuotationNumber(bizId, business?.quotationPrefix ?? 'EST');

      if (widget.existingQuotation != null) {
        final quote = Quotation(
          id: widget.existingQuotation!.id,
          businessId: bizId,
          number: quoteNumber,
          customerId: customerId,
          customerName: customerName,
          date: quotationDate,
          subtotal: subtotal,
          taxable: subtotal,
          cgst: cgst,
          sgst: sgst,
          igst: igst,
          total: grandTotal,
          status: widget.existingQuotation!.status,
          notes: _notesController.text.trim().isEmpty ? null : _notesController.text.trim(),
          lines: lines
              .map((l) => InvoiceLine(
                    productId: l.product.id,
                    name: l.product.name,
                    hsn: l.product.hsn,
                    quantity: l.qty,
                    price: l.price,
                    gstRate: l.gstRate,
                    discount: l.discountPaise,
                    discountPercent: l.discountPercent,
                    taxable: l.taxablePaise,
                    tax: l.taxPaise,
                    unit: l.product.unit,
                  ))
              .toList(),
        );

        await Repository.instance.updateQuotation(quote);

        if (mounted) {
          showAppMessage(context, 'Quotation $quoteNumber updated successfully');
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(
              builder: (_) => QuotationDetailScreen(quotationId: widget.existingQuotation!.id!, autoPreview: true),
            ),
          );
        }
      } else {
        final quote = Quotation(
          businessId: bizId,
          number: quoteNumber,
          customerId: customerId,
          customerName: customerName,
          date: quotationDate,
          subtotal: subtotal,
          taxable: subtotal,
          cgst: cgst,
          sgst: sgst,
          igst: igst,
          total: grandTotal,
          status: 'Open',
          notes: _notesController.text.trim().isEmpty ? null : _notesController.text.trim(),
          lines: lines
              .map((l) => InvoiceLine(
                    productId: l.product.id,
                    name: l.product.name,
                    hsn: l.product.hsn,
                    quantity: l.qty,
                    price: l.price,
                    gstRate: l.gstRate,
                    discount: l.discountPaise,
                    discountPercent: l.discountPercent,
                    taxable: l.taxablePaise,
                    tax: l.taxPaise,
                    unit: l.product.unit,
                  ))
              .toList(),
        );

        final quoteId = await Repository.instance.finalizeQuotation(quote);

        if (mounted) {
          showAppMessage(context, 'Quotation $quoteNumber saved successfully');
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(
              builder: (_) => QuotationDetailScreen(quotationId: quoteId, autoPreview: true),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) showAppMessage(context, 'Error saving quotation: $e', error: true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Plan check inside the screen itself: no shortcut can bypass it.
    if (!SubscriptionService.instance.canAccessEstimates) {
      return const PlanLockedScreen(
        featureName: 'Estimates & Quotations',
        description: 'Create estimates and quotations for your customers on the Starter plan and above.',
        requiredTier: SubscriptionTier.starter,
      );
    }
    final validCustomerId = (customers != null && customerId != null && customers!.any((c) => c.id == customerId))
        ? customerId
        : null;

    return PhysicalBarcodeScannerListener(
      onBarcodeScanned: _handleDirectBarcodeScan,
      child: Scaffold(
        backgroundColor: StitchColors.surface,
        appBar: AppBar(
          title: Text(widget.existingQuotation != null ? 'Edit Quotation' : 'New Quotation', style: const TextStyle(fontWeight: FontWeight.w700)),
          actions: [
            IconButton(
              tooltip: 'Hardware Barcode Scanner (USB/Bluetooth)',
              icon: const Icon(Icons.qr_code_scanner_rounded),
              onPressed: () => HardwareScannerDialog.show(context),
            ),
            IconButton(
              tooltip: 'Camera Barcode Scanner',
              icon: const Icon(Icons.camera_alt_outlined),
              onPressed: _scanBarcode,
            ),
          ],
        ),
      body: Column(
        children: [
          // Top Document Meta: Estimate Number & Date
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: Colors.white,
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: _editQuotationNumber,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF3C7),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFFDE68A)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.request_quote_rounded, size: 16, color: Color(0xFFD97706)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Quotation No.', style: TextStyle(fontSize: 10, color: Color(0xFF92400E), fontWeight: FontWeight.w600)),
                                Text(
                                  quotationNumber ?? 'EST-0001',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFFB45309)),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.edit_outlined, size: 14, color: Color(0xFFB45309)),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InkWell(
                    onTap: () async {
                      final dt = dateTimeFor(quotationDate);
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: dt,
                        firstDate: DateTime(dt.year - 2),
                        lastDate: DateTime(dt.year + 2),
                      );
                      if (picked != null) setState(() => quotationDate = isoDate(picked));
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: StitchColors.outline),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.calendar_today_rounded, size: 16, color: StitchColors.textSecondary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Quotation Date', style: TextStyle(fontSize: 10, color: StitchColors.textSecondary, fontWeight: FontWeight.w600)),
                                Text(
                                  displayDate(quotationDate),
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
          ),
          const Divider(height: 1),
          // Customer Selection Card with Inline Add Customer button
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(bottom: BorderSide(color: StitchColors.outline.withValues(alpha: 0.8))),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.person_outline_rounded, size: 16, color: StitchColors.primary),
                    const SizedBox(width: 6),
                    Text(
                      'CLIENT / CUSTOMER',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<int>(
                        key: ValueKey(validCustomerId),
                        initialValue: validCustomerId,
                        decoration: InputDecoration(
                          hintText: customers == null ? 'Loading clients...' : 'Select Client',
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          prefixIcon: const Icon(Icons.badge_outlined, size: 20),
                        ),
                        isExpanded: true,
                        items: customers?.map((c) {
                          return DropdownMenuItem<int>(
                            value: c.id,
                            child: Text(
                              c.name,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                            ),
                          );
                        }).toList(),
                        onChanged: (v) {
                          setState(() {
                            customerId = v;
                            selectedCustomer = customers?.firstWhere((c) => c.id == v);
                            customerName = selectedCustomer?.name;
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: _showAddCustomerSheet,
                      icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                      label: const Text('Add'),
                      style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ],
                ),
                if (selectedCustomer != null && selectedCustomer!.phone != null && selectedCustomer!.phone!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 4),
                    child: Text(
                      'Phone: ${selectedCustomer!.phone}${selectedCustomer!.state != null ? ' • State: ${selectedCustomer!.state}' : ''}',
                      style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                    ),
                  ),
              ],
            ),
          ),

          // Items Header Row
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Text(
                  'ITEMS (${lines.length})',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    color: StitchColors.textSecondary,
                  ),
                ),
                const Spacer(),
                FilledButton.icon(
                  onPressed: _showProductPicker,
                  icon: const Icon(Icons.add_shopping_cart_rounded, size: 16),
                  label: const Text('Add Items'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              ],
            ),
          ),

          // Line Items List or Empty State
          Expanded(
            child: lines.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: StitchColors.primary.withValues(alpha: 0.08),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.playlist_add_rounded, size: 40, color: StitchColors.primary),
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              'No items added to quotation',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Check off multiple products at once with bulk addition.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13, color: StitchColors.textSecondary),
                            ),
                            const SizedBox(height: 14),
                            ElevatedButton.icon(
                              onPressed: _showProductPicker,
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('Add Items from Catalog'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    itemCount: lines.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final l = lines[index];
                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: StitchColors.outline.withValues(alpha: 0.8)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: InkWell(
                                    onTap: () => _editLine(index),
                                    borderRadius: BorderRadius.circular(8),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          l.product.name,
                                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${formatPaise(l.price)} / ${l.product.unit}${l.discountPercent > 0 ? " • ${l.discountPercent}% off" : ""}${l.gstRate > 0 ? ' • GST ${gstRateText(l.gstRate)}%' : ''}',
                                          style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.edit_outlined, size: 18, color: StitchColors.primary),
                                  tooltip: 'Edit rate & tax',
                                  onPressed: () => _editLine(index),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.delete_outline_rounded, size: 20, color: StitchColors.error),
                                  onPressed: () => setState(() => lines.removeAt(index)),
                                ),
                              ],
                            ),
                            const Divider(height: 16),
                            Row(
                              children: [
                                // Stepper controls: [-] [qty] [+]
                                Container(
                                  decoration: BoxDecoration(
                                    color: StitchColors.surfaceVariant.withValues(alpha: 0.5),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: StitchColors.outline.withValues(alpha: 0.6)),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      InkWell(
                                        onTap: () {
                                          setState(() {
                                            if (l.qty > 1) {
                                              l.qty -= 1;
                                            } else {
                                              lines.removeAt(index);
                                            }
                                          });
                                        },
                                        borderRadius: const BorderRadius.horizontal(left: Radius.circular(8)),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                          child: Icon(
                                            l.qty <= 1 ? Icons.delete_outline_rounded : Icons.remove_rounded,
                                            size: 16,
                                            color: l.qty <= 1 ? StitchColors.error : StitchColors.primary,
                                          ),
                                        ),
                                      ),
                                      InkWell(
                                        onTap: () => _showCustomQtyDialog(index),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                          child: Text(
                                            '${_formatQty(l.qty)} ${l.product.unit}',
                                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                      ),
                                      InkWell(
                                        onTap: () => setState(() => l.qty += 1),
                                        borderRadius: const BorderRadius.horizontal(right: Radius.circular(8)),
                                        child: const Padding(
                                          padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                          child: Icon(Icons.add_rounded, size: 16, color: StitchColors.primary),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const Spacer(),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      formatPaise(l.totalPaise),
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                        color: StitchColors.primary,
                                      ),
                                    ),
                                    if (l.taxPaise > 0)
                                      Text(
                                        'Tax: ${formatPaise(l.taxPaise)}',
                                        style: const TextStyle(fontSize: 10, color: StitchColors.textSecondary),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),

          // Total Summary & Save Action Bar
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: StitchColors.outline.withValues(alpha: 0.8))),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  offset: const Offset(0, -2),
                  blurRadius: 8,
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${lines.length} ${lines.length == 1 ? 'item' : 'items'} • Tax: ${formatPaise(_totalTax())}',
                          style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                        ),
                        Text(
                          'Total: ${formatPaise(_total())}',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: StitchColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(
                      height: 44,
                      child: AsyncButton(
                        label: widget.existingQuotation != null ? 'Update Quotation' : 'Save Quotation',
                        expand: false,
                        loading: saving,
                        onPressed: _save,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
  }
}

