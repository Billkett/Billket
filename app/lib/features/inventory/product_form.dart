import '../subscription/plan_gate.dart';
import '../../core/barcode_match.dart';
import '../../core/reminder_notifications.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/dates.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../core/units.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../../core/subscription_service.dart';
import '../../core/physical_barcode_scanner.dart';
import '../sales/barcode_scanner_screen.dart';
import '../subscription/upgrade_paywall_sheet.dart';

class ProductFormSheet extends StatefulWidget {
  const ProductFormSheet({
    super.key,
    required this.onSaved,
    required this.onSavedProduct,
    required this.businessId,
    this.product,
    this.initialBarcode,
  });
  final Future<void> Function() onSaved;
  final ValueChanged<Product> onSavedProduct;
  final int businessId;
  final Product? product;
  final String? initialBarcode;
  @override
  State<ProductFormSheet> createState() => _ProductFormSheetState();
}

class _ProductFormSheetState extends State<ProductFormSheet> {
  final _name = TextEditingController();
  final _sku = TextEditingController();
  final _category = TextEditingController();
  final _hsn = TextEditingController();
  final _barcode = TextEditingController();
  final _barcodeFocus = FocusNode();
  final _purchasePrice = TextEditingController();
  final _salePrice = TextEditingController();
  final _wholesale = TextEditingController();
  final _retail = TextEditingController();
  final _mrp = TextEditingController();
  final _minSelling = TextEditingController();
  final _brand = TextEditingController();
  final _description = TextEditingController();
  final _openingStock = TextEditingController(text: '0');
  final _addStock = TextEditingController();
  final _lowStockThreshold = TextEditingController(text: '5');
  String? unit;
  int gstRate = 0;
  bool taxIncluded = false;
  bool hasBatch = false;
  bool hasSerial = false;
  bool saving = false;
  bool barcodeEnabled = false;
  String? _expiryDate;

  @override
  void initState() {
    super.initState();
    unit = widget.product?.unit ?? 'PCS';
    gstRate = widget.product?.gstRate ?? 0;
    taxIncluded = widget.product?.taxIncluded ?? false;
    hasBatch = widget.product?.hasBatch ?? false;
    hasSerial = widget.product?.hasSerial ?? false;
    _expiryDate = widget.product?.expiryDate;
    if (_expiryDate != null && _expiryDate!.isNotEmpty) {
      hasBatch = true;
    }
    barcodeEnabled = widget.product != null
        ? (widget.product!.barcodeEnabled || (widget.product!.barcode?.trim().isNotEmpty == true))
        : false;
    final p = widget.product;
    if (p != null) {
      _name.text = p.name;
      _sku.text = p.sku ?? '';
      _brand.text = p.brand ?? '';
      _category.text = p.category ?? '';
      _hsn.text = p.hsn ?? '';
      _barcode.text = p.barcode ?? '';
      _purchasePrice.text = _rupees(p.purchasePrice);
      _salePrice.text = _rupees(p.salePrice);
      _wholesale.text = _rupees(p.wholesalePrice);
      _retail.text = _rupees(p.retailPrice);
      _mrp.text = _rupees(p.mrp);
      _minSelling.text = _rupees(p.minSellingPrice);
      _description.text = p.description ?? '';
      _lowStockThreshold.text = p.lowStockThreshold.toString();
    } else if (widget.initialBarcode != null && widget.initialBarcode!.isNotEmpty) {
      if (SubscriptionService.instance.canAccessBarcode) {
        barcodeEnabled = true;
        _barcode.text = widget.initialBarcode!;
      }
    }
  }

  @override
  void dispose() {
    _barcodeFocus.dispose();
    _name.dispose();
    _sku.dispose();
    _category.dispose();
    _hsn.dispose();
    _barcode.dispose();
    _purchasePrice.dispose();
    _salePrice.dispose();
    _wholesale.dispose();
    _retail.dispose();
    _mrp.dispose();
    _minSelling.dispose();
    _brand.dispose();
    _description.dispose();
    _openingStock.dispose();
    _addStock.dispose();
    _lowStockThreshold.dispose();
    super.dispose();
  }

  static String _rupees(int paise) => paise == 0 ? '' : (paise / 100).toStringAsFixed(2);
  static int _toPaise(String s) {
    final v = double.tryParse(s.trim());
    return v == null ? 0 : (v * 100).round();
  }

  /// The other product that already uses [code] as its barcode / SKU /
  /// item code, if any (this product itself does not count).
  Future<Product?> _barcodeOwner(String code) async {
    final clean = code.trim();
    if (clean.isEmpty) return null;
    final all = await Repository.instance.products(widget.businessId, includeInactive: true);
    return BarcodeMatch.find(all, clean, excludeId: widget.product?.id);
  }

  /// Puts a scanned code in the barcode box, unless another product already
  /// has it (two products with one barcode would bill the wrong item).
  Future<void> _useScannedCode(String raw) async {
    final code = raw.trim();
    if (code.isEmpty) return;
    final owner = await _barcodeOwner(code);
    if (!mounted) return;
    if (owner != null) {
      showAppMessage(context, 'Barcode $code already belongs to "${owner.name}". Each product needs its own barcode.',
          error: true);
      return;
    }
    setState(() => _barcode.text = code);
    showAppMessage(context, 'Barcode scanned: $code');
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      showAppMessage(context, 'Product name is required', error: true);
      return;
    }
    // A typed barcode gets the same check as a scanned one. An existing
    // product keeping the barcode it already had is never blocked.
    final typedBarcode = _barcode.text.trim();
    if (barcodeEnabled && typedBarcode.isNotEmpty && !BarcodeMatch.same(typedBarcode, widget.product?.barcode)) {
      final owner = await _barcodeOwner(typedBarcode);
      if (!mounted) return;
      if (owner != null) {
        showAppMessage(context, 'Barcode $typedBarcode already belongs to "${owner.name}". Each product needs its own barcode.',
            error: true);
        return;
      }
    }
    final canViewCosts = context.read<Session>().canViewCosts;
    setState(() => saving = true);
    try {
      if (widget.product == null) {
        final currentCount = await Repository.instance.getProductsCount(widget.businessId);
        if (!SubscriptionService.instance.canAddItem(currentCount)) {
          if (!mounted) return;
          setState(() => saving = false);
          if (mounted) {
            UpgradePaywallSheet.show(
              context,
              featureName: 'Product Catalog Limit Reached',
              description:
                  'You have added $currentCount items. Upgrade your plan to expand your catalog and enable barcode tools.',
              requiredTier: SubscriptionTier.starter,
              bulletPoints: const [
                'Starter: Up to 1,000 Items',
                'Silver: Up to 5,000 Items + Barcode Scanning',
                'Gold: Up to 25,000 Items Catalog',
                'Business Pro: Unlimited Items',
              ],
            );
          }
          return;
        }
      }

      final hasMultiplePricing = _toPaise(_wholesale.text) > 0 ||
          _toPaise(_retail.text) > 0 ||
          _toPaise(_mrp.text) > 0 ||
          _toPaise(_minSelling.text) > 0;
      if (hasMultiplePricing && !SubscriptionService.instance.canAccessMultiplePricing) {
        setState(() => saving = false);
        if (mounted) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Multiple Pricing (Wholesale / Retail / MRP)',
            description: 'Custom wholesale, retail, and minimum selling price lists are available on Starter and higher plans.',
            requiredTier: SubscriptionTier.starter,
            bulletPoints: const [
              'Multiple pricing tiers (Wholesale, Retail, MRP)',
              'Minimum selling price safeguards',
              'Estimates & Quotations',
              'Unlimited Sales & Purchase Bills',
            ],
          );
        }
        return;
      }

      final hasBarcode = barcodeEnabled && _barcode.text.trim().isNotEmpty;
      if (hasBarcode && !SubscriptionService.instance.canAccessBarcode) {
        setState(() => saving = false);
        if (mounted) {
          UpgradePaywallSheet.show(
            context,
            featureName: 'Barcode Management',
            description: 'Assigning barcodes and SKU tracking is available on Silver and higher plans.',
            requiredTier: SubscriptionTier.silver,
            bulletPoints: const [
              'Assign & scan product barcodes',
              'Fast POS billing integration',
              'Low stock alerts & Stock transfer',
              'E-Way Bill & E-Invoice integration',
            ],
          );
        }
        return;
      }

      final currentStock = widget.product?.stock ?? 0;
      final addedStock = int.tryParse(_addStock.text.trim()) ?? 0;
      final openingStock = int.tryParse(_openingStock.text.trim()) ?? 0;
      final finalStock = widget.product != null ? (currentStock + addedStock) : openingStock;
      final lowStock = int.tryParse(_lowStockThreshold.text.trim()) ?? 5;

      final product = Product(
        id: widget.product?.id,
        name: _name.text.trim(),
        sku: _sku.text.trim().isEmpty ? null : _sku.text.trim().toUpperCase(),
        brand: _brand.text.trim().isEmpty ? null : _brand.text.trim(),
        category: _category.text.trim().isEmpty ? null : _category.text.trim(),
        hsn: _hsn.text.trim().isEmpty ? null : _hsn.text.trim(),
        barcodeEnabled: barcodeEnabled,
        barcode: (barcodeEnabled && _barcode.text.trim().isNotEmpty) ? _barcode.text.trim() : null,
        unit: unit ?? 'PCS',
        gstRate: gstRate,
        purchasePrice: canViewCosts
            ? _toPaise(_purchasePrice.text)
            : (widget.product?.purchasePrice ?? 0),
        salePrice: _toPaise(_salePrice.text),
        wholesalePrice: _toPaise(_wholesale.text),
        retailPrice: _toPaise(_retail.text),
        mrp: _toPaise(_mrp.text),
        minSellingPrice: _toPaise(_minSelling.text),
        taxIncluded: taxIncluded,
        hasBatch: hasBatch,
        hasSerial: hasSerial,
        // Whatever date is on screen is saved (it used to keep the old date
        // for items without batches, so edited expiry dates never took effect).
        expiryDate: (_expiryDate?.trim().isEmpty ?? true) ? null : _expiryDate,
        description: _description.text.trim(),
        stock: finalStock,
        costAverage: widget.product?.costAverage ??
            (canViewCosts ? _toPaise(_purchasePrice.text) : 0),
        lowStockThreshold: lowStock,
      );
      await Repository.instance.upsertProduct(product, businessIdOverride: widget.businessId);
      ReminderNotifications.instance.productSaved(widget.businessId, product);
      if (mounted) Navigator.of(context).pop();
      await widget.onSaved();
      widget.onSavedProduct(product);
    } catch (e) {
      if (mounted && showIfQuotaError(context, e)) { setState(() => saving = false); return; }
      if (mounted) showAppMessage(context, 'Could not save: $e', error: true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.product != null;
    return PhysicalBarcodeScannerListener(
      // Barcode switched off on a plan without barcodes: scans are ignored,
      // no popup.
      // Barcode switched off: scans are ignored completely (it is never
      // switched back on by itself).
      enabled: barcodeEnabled && SubscriptionService.instance.canAccessBarcode,
      onBarcodeScanned: (code) {
        if (!barcodeEnabled) return;
        // Typing in another box (price, stock ...): the keys belong to that
        // box, never to the barcode.
        if (PhysicalBarcodeScanner.isEditableFocused() && !_barcodeFocus.hasFocus) return;
        _useScannedCode(code);
      },
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text(editing ? 'Edit product' : 'Add product',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                const Spacer(),
                IconButton(onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.close_rounded)),
              ]),
              const SizedBox(height: 6),
              AppTextField(controller: _name, label: 'Product / item name *'),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: AppTextField(controller: _brand, label: 'Brand')),
                const SizedBox(width: 12),
                Expanded(child: AppTextField(controller: _sku, label: 'SKU')),
              ]),
              const SizedBox(height: 12),
              AppTextField(controller: _category, label: 'Category'),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: AppTextField(controller: _hsn, label: 'HSN code')),
                const SizedBox(width: 12),
                Expanded(
                  child: InkWell(
                    onTap: () async {
                      final picked = await showUnitPicker(context, currentUnit: unit);
                      if (picked != null) {
                        if (!mounted) return;
                        setState(() => unit = picked);
                      }
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: InputDecorator(
                      decoration: inputDecoration('Unit').copyWith(
                        suffixIcon: const Icon(Icons.arrow_drop_down_rounded, size: 22),
                      ),
                      child: Text(
                        formatUnitDisplay(unit ?? 'PCS'),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.qr_code_scanner_rounded, size: 20, color: StitchColors.primary),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Enable Barcode',
                                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                              ),
                              Text(
                                'Assign barcode for fast POS scanning',
                                style: TextStyle(fontSize: 11, color: Colors.grey),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: barcodeEnabled,
                          activeThumbColor: StitchColors.primary,
                          onChanged: (val) {
                            if (val) {
                              if (!SubscriptionService.instance.canAccessBarcode) {
                                UpgradePaywallSheet.show(
                                  context,
                                  featureName: 'Barcode Scanning & Management',
                                  description: 'Assigning barcodes requires Silver or higher plans.',
                                  requiredTier: SubscriptionTier.silver,
                                  bulletPoints: const [
                                    'Assign & scan product barcodes',
                                    'Fast POS billing integration',
                                    'Low stock alerts & Stock transfer',
                                    'E-Way Bill & E-Invoice integration',
                                  ],
                                );
                                return;
                              }
                              setState(() => barcodeEnabled = true);
                            } else {
                              setState(() {
                                barcodeEnabled = false;
                                _barcode.clear();
                              });
                            }
                          },
                        ),
                      ],
                    ),
                    if (barcodeEnabled) ...[
                      const SizedBox(height: 10),
                      // Knows when the barcode box (or its contents) has focus.
                      Focus(
                        focusNode: _barcodeFocus,
                        canRequestFocus: false,
                        skipTraversal: true,
                        child: AppTextField(
                        controller: _barcode,
                        label: 'Barcode value',
                        suffix: IconButton(
                          tooltip: 'Scan Barcode',
                          icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
                          onPressed: () async {
                            // Only read the code: never look it up or offer
                            // to add another product from here.
                            final res = await Navigator.push<String>(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => const BarcodeScannerScreen(mode: BarcodeScanMode.captureCode)),
                            );
                            if (res == null || !mounted) return;
                            await _useScannedCode(res);
                          },
                        ),
                      ),
                      ),
                    ],
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<int>(
                    isExpanded: true,
                    initialValue: gstRate,
                    decoration: inputDecoration('GST %'),
                    items: const [
                      DropdownMenuItem(value: 0, child: Text('0%')),
                      DropdownMenuItem(value: 5, child: Text('5%')),
                      DropdownMenuItem(value: 12, child: Text('12%')),
                      DropdownMenuItem(value: 18, child: Text('18%')),
                      DropdownMenuItem(value: 28, child: Text('28%')),
                    ],
                    onChanged: (v) => gstRate = v ?? 0,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: CheckboxListTile(
                    value: taxIncluded,
                    onChanged: (v) => setState(() => taxIncluded = v ?? false),
                    title: const Text('Tax-incl.', style: TextStyle(fontSize: 13)),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(children: [
              if (context.watch<Session>().canViewCosts) ...[
                Expanded(child: AppAmountField(controller: _purchasePrice, label: 'Purchase price')),
                const SizedBox(width: 12),
              ],
              Expanded(child: AppAmountField(controller: _salePrice, label: 'Sale price')),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: AppAmountField(controller: _wholesale, label: 'Wholesale price')),
              const SizedBox(width: 12),
              Expanded(child: AppAmountField(controller: _retail, label: 'Retail price')),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: AppAmountField(controller: _mrp, label: 'MRP')),
              const SizedBox(width: 12),
              Expanded(child: AppAmountField(controller: _minSelling, label: 'Min. selling price')),
            ]),
            const SizedBox(height: 12),
            if (editing)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0FDF4),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFBBF7D0)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.inventory_2_outlined, size: 18, color: StitchColors.success),
                        const SizedBox(width: 8),
                        Text(
                          'Current Stock: ${widget.product!.stock} ${widget.product!.unit}',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: StitchColors.textPrimary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: AppTextField(
                            controller: _addStock,
                            label: 'Add to stock (+ units)',
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: AppTextField(
                            controller: _lowStockThreshold,
                            label: 'Low stock alert at',
                            keyboardType: TextInputType.number,
                          ),
                        ),
                      ],
                    ),
                    if ((int.tryParse(_addStock.text.trim()) ?? 0) > 0) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Additive Update: ${widget.product!.stock} + ${_addStock.text.trim()} = ${widget.product!.stock + (int.tryParse(_addStock.text.trim()) ?? 0)} ${widget.product!.unit}',
                        style: const TextStyle(color: StitchColors.success, fontWeight: FontWeight.w700, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              )
            else
              Row(children: [
                Expanded(
                  child: AppTextField(
                    controller: _openingStock,
                    label: 'Opening stock',
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: AppTextField(
                    controller: _lowStockThreshold,
                    label: 'Low stock alert at',
                    keyboardType: TextInputType.number,
                  ),
                ),
              ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: CheckboxListTile(
                  value: hasBatch,
                  onChanged: (v) => setState(() => hasBatch = v ?? false),
                  title: const Text('Batch/Expiry', style: TextStyle(fontSize: 13)),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              ),
              Expanded(
                child: CheckboxListTile(
                  value: hasSerial,
                  onChanged: (v) => setState(() => hasSerial = v ?? false),
                  title: const Text('Serial/IMEI', style: TextStyle(fontSize: 13)),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              ),
            ]),
            ...[
              const SizedBox(height: 8),
              InkWell(
                onTap: () async {
                  final now = DateTime.now();
                  final initial = _expiryDate != null
                      ? (DateTime.tryParse(_expiryDate!) ?? now)
                      : now.add(const Duration(days: 180));
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: initial,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2035),
                  );
                  if (picked != null) {
                    setState(() => _expiryDate = isoDate(picked));
                  }
                },
                borderRadius: BorderRadius.circular(10),
                child: InputDecorator(
                  decoration: inputDecoration('Expiry Date (optional)').copyWith(
                    suffixIcon: _expiryDate != null
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded, size: 18),
                            onPressed: () => setState(() => _expiryDate = null),
                          )
                        : const Icon(Icons.calendar_today_rounded, size: 18),
                  ),
                  child: Text(
                    _expiryDate != null ? displayDate(_expiryDate) : 'Select Expiry Date',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: _expiryDate != null ? FontWeight.w600 : FontWeight.normal,
                      color: _expiryDate != null ? StitchColors.textPrimary : StitchColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            AppTextField(controller: _description, label: 'Description', maxLines: 2),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: AsyncButton(loading: saving, label: editing ? 'Save changes' : 'Add product', onPressed: _save),
            ),
          ]),
        ),
      ),
    ),
  );
  }
}
