import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/dates.dart';
import '../../core/money.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../../core/subscription_service.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../inventory/multi_product_picker_sheet.dart';
import '../inventory/product_form.dart';
import '../inventory/restock_price_update_sheet.dart';
import '../../core/restock_notification_service.dart';
import '../sales/barcode_scanner_screen.dart';
import '../sales/hardware_scanner_dialog.dart';
import '../../core/physical_barcode_scanner.dart';
import '../sales/sales_order_builder_screen.dart';
import '../suppliers/supplier_form.dart';
import 'purchase_order_detail_screen.dart';
import '../subscription/plan_gate.dart';

class PurchaseOrderBuilderScreen extends StatefulWidget {
  const PurchaseOrderBuilderScreen({super.key, this.businessId, this.supplierId, this.existingOrderId});

  final int? businessId;
  final int? supplierId;
  final int? existingOrderId;

  @override
  State<PurchaseOrderBuilderScreen> createState() => _PurchaseOrderBuilderScreenState();
}

class _LineEdit {
  _LineEdit({
    required this.product,
    required this.qty,
    required this.price,
    int? gstRate,
  }) : gstRate = gstRate ?? product.gstRate;

  final Product product;
  double qty;
  int price;
  int gstRate;

  int get subtotalPaise => (price * qty).round();
  int get taxPaise => (subtotalPaise * (gstRate / 100)).round();
  int get totalPaise => subtotalPaise + taxPaise;
}

class _PurchaseOrderBuilderScreenState extends State<PurchaseOrderBuilderScreen> with RebuildOnPlanChange {
  final List<_LineEdit> lines = [];
  Business? business;
  List<Supplier>? suppliers;
  List<Product>? products;
  int? supplierId;
  String? supplierName;
  Supplier? selectedSupplier;
  final TextEditingController _notesController = TextEditingController();
  bool saving = false;
  String? orderNumber;
  String orderDate = todayIso();
  String? expectedDate;

  @override
  void initState() {
    super.initState();
    if (widget.supplierId != null) {
      supplierId = widget.supplierId;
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
      final sups = await repo.suppliers(businessId);
      final prods = await repo.products(businessId);
      if (!mounted) return;
      setState(() {
        business = biz;
        suppliers = sups;
        products = prods;
        if (supplierId != null && sups.any((s) => s.id == supplierId)) {
          selectedSupplier = sups.firstWhere((s) => s.id == supplierId);
          supplierName = selectedSupplier?.name;
        }
      });

      if (widget.existingOrderId != null) {
        final existing = await repo.purchaseOrder(businessId, widget.existingOrderId!);
        if (existing != null && mounted) {
          setState(() {
            orderNumber = existing.number;
            orderDate = existing.date;
            expectedDate = existing.expectedDate;
            supplierId = existing.supplierId;
            supplierName = existing.supplierName;
            _notesController.text = existing.notes ?? '';
            if (supplierId != null && sups.any((s) => s.id == supplierId)) {
              selectedSupplier = sups.firstWhere((s) => s.id == supplierId);
            }
            lines.clear();
            for (final l in existing.lines) {
              Product? prod;
              if (l.productId != null) {
                prod = prods.where((p) => p.id == l.productId).firstOrNull;
              }
              prod ??= Product(
                id: l.productId,
                name: l.name,
                purchasePrice: l.price,
                salePrice: l.price,
                gstRate: l.gstRate,
                unit: l.unit ?? 'pc',
                stock: 0,
              );
              lines.add(_LineEdit(
                product: prod,
                qty: l.quantity,
                price: l.price,
                gstRate: l.gstRate,
              ));
            }
          });
        }
      } else if (orderNumber == null) {
        final nextNum = await repo.peekNextPurchaseOrderNumber(businessId);
        if (mounted) {
          setState(() => orderNumber = nextNum);
        }
      }
    } catch (_) {}
  }

  void _scanBarcode() async {
    if (!SubscriptionService.instance.canAccessBarcode) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Barcode Scanning & Management',
        description: 'Barcode scanning is available on Silver and higher plans.',
        requiredTier: SubscriptionTier.silver,
        bulletPoints: const [
          'Scan barcodes with camera & hardware scanner',
          'Fast order creation',
          'Batch & expiry date tracking',
          'Low stock alerts & Stock transfer',
        ],
      );
      return;
    }
    final res = await Navigator.push<dynamic>(
      context,
      MaterialPageRoute(builder: (_) => const BarcodeScannerScreen()),
    );
    if (res == null || !mounted) return;

    if (res is Product) {
      _addProduct(res);
      return;
    }

    if (res is String && res.trim().isNotEmpty) {
      _handleDirectBarcodeScan(res.trim());
    }
  }

  void _addProduct(Product match) {
    final existingIndex = lines.indexWhere((l) => l.product.id == match.id);
    setState(() {
      if (existingIndex >= 0) {
        lines[existingIndex].qty += 1;
      } else {
        lines.add(_LineEdit(
          product: match,
          qty: 1,
          price: match.purchasePrice,
        ));
      }
    });
    if (mounted) showAppMessage(context, 'Scanned: ${match.name}');
  }

  void _handleDirectBarcodeScan(String rawCode) {
    final trimmed = rawCode.trim();
    if (trimmed.isEmpty) return;
    final allProds = products ?? const <Product>[];
    final lower = trimmed.toLowerCase();
    final match = allProds.cast<Product?>().firstWhere(
          (p) => (p?.barcode?.trim().toLowerCase() == lower) ||
              (p?.sku?.trim().toLowerCase() == lower) ||
              (p?.itemCode?.trim().toLowerCase() == lower),
          orElse: () => null,
        );

    if (match == null) {
      if (mounted) showAppMessage(context, 'No product with barcode "$trimmed" found', error: true);
      return;
    }

    _addProduct(match);
  }

  void _showSupplierPickerSheet() {
    final bizId = widget.businessId ?? context.read<Session>().businessId;
    if (bizId == null) return;

    String searchQuery = '';

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (bottomSheetContext) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final allSups = suppliers ?? const <Supplier>[];
          final q = searchQuery.trim().toLowerCase();
          final filtered = q.isEmpty
              ? allSups
              : allSups.where((s) {
                  return s.name.toLowerCase().contains(q) ||
                      (s.phone != null && s.phone!.contains(q));
                }).toList();

          return Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.75,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      const Text(
                        'Select Supplier / Vendor',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                // + Add New Supplier Button at Top
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          builder: (subCtx) => SupplierFormSheet(
                            businessId: bizId,
                            onSaved: _load,
                            onSavedSupplier: (newSup) {
                              setState(() {
                                supplierId = newSup.id;
                                supplierName = newSup.name;
                                selectedSupplier = newSup;
                              });
                              showAppMessage(context, 'Selected ${newSup.name}');
                            },
                          ),
                        );
                      },
                      icon: const Icon(Icons.local_shipping_outlined, size: 18),
                      label: const Text('Add New Supplier', style: TextStyle(fontWeight: FontWeight.w700)),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    autofocus: false,
                    decoration: InputDecoration(
                      hintText: 'Search by name or phone...',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      suffixIcon: searchQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 18),
                              onPressed: () => setModalState(() => searchQuery = ''),
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onChanged: (val) => setModalState(() => searchQuery = val),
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
                            child: const Icon(Icons.storefront_outlined, color: StitchColors.primary, size: 20),
                          ),
                          title: const Text('Direct Vendor', style: TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: const Text('Direct market / unregistered supplier', style: TextStyle(fontSize: 12)),
                          onTap: () {
                            setState(() {
                              supplierId = null;
                              supplierName = 'Direct Vendor';
                              selectedSupplier = null;
                            });
                            Navigator.pop(ctx);
                          },
                        ),
                      ...filtered.map((s) => ListTile(
                            leading: CircleAvatar(
                              backgroundColor: const Color(0xFF00838F).withValues(alpha: 0.1),
                              child: Text(
                                s.name.isNotEmpty ? s.name[0].toUpperCase() : '?',
                                style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF00838F)),
                              ),
                            ),
                            title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text(
                              s.phone ?? (s.state != null ? 'State: ${s.state}' : 'Supplier'),
                              style: const TextStyle(fontSize: 12),
                            ),
                            onTap: () {
                              setState(() {
                                supplierId = s.id;
                                supplierName = s.name;
                                selectedSupplier = s;
                              });
                              Navigator.pop(ctx);
                            },
                          )),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showProductPicker() async {
    if (products == null || products!.isEmpty) {
      await _load();
    }
    if (!mounted) return;
    final all = products ?? const <Product>[];
    if (all.isEmpty) {
      showAppMessage(context, 'No products found. Add products first', error: true);
      return;
    }

    final initialMap = <int, double>{};
    for (final l in lines) {
      if (l.product.id != null) {
        initialMap[l.product.id!] = l.qty;
      }
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => MultiProductPickerSheet(
        products: all,
        isPurchase: true,
        title: 'Select Purchase Order Items',
        actionLabel: 'Add to Order',
        initialQuantities: initialMap,
        onItemsSelected: (selectedItems) {
          setState(() {
            for (final item in selectedItems) {
              final existingIndex = lines.indexWhere((l) => l.product.id == item.product.id);
              if (existingIndex >= 0) {
                lines[existingIndex].qty = item.quantity;
                lines[existingIndex].price = item.product.purchasePrice;
              } else {
                lines.add(_LineEdit(
                  product: item.product,
                  qty: item.quantity,
                  price: item.product.purchasePrice,
                ));
              }
            }
          });
          showAppMessage(
            context,
            selectedItems.length == 1
                ? 'Added ${selectedItems.first.product.name} to order'
                : 'Added ${selectedItems.length} items to order',
          );
        },
        onAddNew: () async {
          Navigator.pop(context);
          final bizId = widget.businessId ?? context.read<Session>().businessId!;
          await showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (context) => ProductFormSheet(
              onSaved: _load,
              onSavedProduct: (p) {
                setState(() {
                  lines.add(_LineEdit(
                    product: p,
                    qty: 1,
                    price: p.purchasePrice,
                  ));
                });
              },
              businessId: bizId,
            ),
          );
        },
      ),
    );
  }

  void _editLine(int index) {
    final l = lines[index];
    final qtyCtrl = TextEditingController(text: l.qty == l.qty.roundToDouble() ? '${l.qty.round()}' : '${l.qty}');
    final priceCtrl = TextEditingController(text: (l.price / 100).toStringAsFixed(2));
    int selectedGst = l.gstRate;

    showModalBottomSheet<void>(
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
          final subtotalP = (pVal * 100 * qVal).round();
          final taxP = (subtotalP * (selectedGst / 100)).round();
          final totalP = subtotalP + taxP;

          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
            child: SafeArea(
              child: Padding(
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
                    const SizedBox(height: 16),
                    const Text('GST Rate (%)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [0, 5, 12, 18, 28].map((rate) {
                        final isSel = selectedGst == rate;
                        return ChoiceChip(
                          label: Text('$rate%'),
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
                              Text('Taxable: ${formatPaise(subtotalP)}', style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                              Text('Tax ($selectedGst%): ${formatPaise(taxP)}', style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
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
                          if (q == null || q <= 0 || p == null || p < 0) return;
                          setState(() {
                            l.qty = q;
                            l.price = (p * 100).round();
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

  Future<void> _save() async {
    if (!SubscriptionService.instance.canAccessPurchaseOrders) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Purchase Orders',
        description: 'Purchase Orders are available on Silver and higher plans.',
        requiredTier: SubscriptionTier.silver,
        bulletPoints: const [
          'Issue Purchase Orders to suppliers',
          'Auto convert PO to purchase bill upon delivery',
          'Track supplier order fulfillment',
          'Multi-device sync',
        ],
      );
      return;
    }
    if (lines.isEmpty) {
      showAppMessage(context, 'Add at least one item to save the order', error: true);
      return;
    }

    setState(() => saving = true);
    try {
      final bizId = widget.businessId ?? context.read<Session>().businessId!;
      final repo = Repository.instance;
      final finalNumber = orderNumber ?? await repo.nextPurchaseOrderNumber(bizId);

      final total = lines.fold(0, (sum, l) => sum + l.totalPaise);

      if (widget.existingOrderId != null) {
        final order = PurchaseOrder(
          id: widget.existingOrderId,
          businessId: bizId,
          number: finalNumber,
          supplierId: supplierId,
          supplierName: supplierName ?? 'Direct Vendor',
          date: orderDate,
          expectedDate: expectedDate,
          status: 'Draft',
          total: total,
          notes: _notesController.text.trim().isNotEmpty ? _notesController.text.trim() : null,
          lines: lines
              .map((l) => InvoiceLine(
                    productId: l.product.id,
                    name: l.product.name,
                    quantity: l.qty,
                    price: l.price,
                    unit: l.product.unit,
                    gstRate: l.gstRate,
                    taxable: l.subtotalPaise,
                    tax: l.taxPaise,
                    hsn: l.product.hsn,
                  ))
              .toList(),
        );

        final reviewItems = <RestockReviewItem>[];
        for (final l in lines) {
          if (l.product.id != null) {
            reviewItems.add(RestockReviewItem(
              productId: l.product.id!,
              productName: l.product.name,
              restockedQty: l.qty,
              unit: l.product.unit,
              oldPurchasePrice: l.product.purchasePrice,
              newPurchasePrice: l.price,
              currentSalePrice: l.product.salePrice,
              hasBatch: l.product.hasBatch,
              currentExpiryDate: l.product.expiryDate,
              sourceRef: finalNumber,
              date: orderDate,
            ));
          }
        }

        if (reviewItems.isNotEmpty) {
          await RestockNotificationService.instance.recordRestock(
            businessId: bizId,
            sourceRef: finalNumber,
            items: reviewItems,
          );
        }

        await repo.updatePurchaseOrder(order);

        if (mounted) {
          showAppMessage(context, 'Purchase Order $finalNumber updated successfully ✓ (Stock restocked)');
          if (reviewItems.isNotEmpty) {
            await RestockPriceUpdateSheet.show(
              context,
              businessId: bizId,
              items: reviewItems,
              sourceRef: finalNumber,
            );
          }
          if (mounted) {
            Navigator.of(context).pushReplacement(
              MaterialPageRoute(
                builder: (_) => PurchaseOrderDetailScreen(orderId: widget.existingOrderId!, autoPreview: true),
              ),
            );
          }
        }
      } else {
        final order = PurchaseOrder(
          businessId: bizId,
          number: finalNumber,
          supplierId: supplierId,
          supplierName: supplierName ?? 'Direct Vendor',
          date: orderDate,
          expectedDate: expectedDate,
          status: 'Draft',
          total: total,
          notes: _notesController.text.trim().isNotEmpty ? _notesController.text.trim() : null,
          lines: lines
              .map((l) => InvoiceLine(
                    productId: l.product.id,
                    name: l.product.name,
                    quantity: l.qty,
                    price: l.price,
                    unit: l.product.unit,
                    gstRate: l.gstRate,
                    taxable: l.subtotalPaise,
                    tax: l.taxPaise,
                    hsn: l.product.hsn,
                  ))
              .toList(),
        );

        final reviewItems = <RestockReviewItem>[];
        for (final l in lines) {
          if (l.product.id != null) {
            reviewItems.add(RestockReviewItem(
              productId: l.product.id!,
              productName: l.product.name,
              restockedQty: l.qty,
              unit: l.product.unit,
              oldPurchasePrice: l.product.purchasePrice,
              newPurchasePrice: l.price,
              currentSalePrice: l.product.salePrice,
              hasBatch: l.product.hasBatch,
              currentExpiryDate: l.product.expiryDate,
              sourceRef: finalNumber,
              date: orderDate,
            ));
          }
        }

        if (reviewItems.isNotEmpty) {
          await RestockNotificationService.instance.recordRestock(
            businessId: bizId,
            sourceRef: finalNumber,
            items: reviewItems,
          );
        }

        final orderId = await repo.finalizePurchaseOrder(order);

        if (mounted) {
          showAppMessage(context, 'Purchase Order $finalNumber saved successfully ✓ (Stock restocked)');
          if (reviewItems.isNotEmpty) {
            await RestockPriceUpdateSheet.show(
              context,
              businessId: bizId,
              items: reviewItems,
              sourceRef: finalNumber,
            );
          }
          if (mounted) {
            Navigator.of(context).pushReplacement(
              MaterialPageRoute(
                builder: (_) => PurchaseOrderDetailScreen(orderId: orderId, autoPreview: true),
              ),
            );
          }
        }
      }
    } catch (e) {
      if (mounted) showAppMessage(context, 'Error saving Purchase Order: $e', error: true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Plan check inside the screen itself: no shortcut can bypass it.
    if (!SubscriptionService.instance.canAccessPurchaseOrders) {
      return const PlanLockedScreen(
        featureName: 'Purchase Orders',
        description: 'Purchase orders are available on the Silver plan and above.',
        requiredTier: SubscriptionTier.silver,
      );
    }
    final totalPaise = lines.fold<int>(0, (sum, l) => sum + l.totalPaise);

    return PhysicalBarcodeScannerListener(
      onBarcodeScanned: _handleDirectBarcodeScan,
      child: Scaffold(
        backgroundColor: StitchColors.surface,
        appBar: AppBar(
          title: Text(widget.existingOrderId != null ? 'Edit Purchase Order' : 'New Purchase Order', style: const TextStyle(fontWeight: FontWeight.w700)),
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
          // Order Type Selector (BillBook Style: Sell Order vs Purchase Order)
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: 'sale',
                    label: Text('Sell Order', style: TextStyle(fontWeight: FontWeight.w700)),
                    icon: Icon(Icons.assignment_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: 'purchase',
                    label: Text('Purchase Order', style: TextStyle(fontWeight: FontWeight.w700)),
                    icon: Icon(Icons.inventory_2_outlined, size: 16),
                  ),
                ],
                selected: const {'purchase'},
                onSelectionChanged: (s) {
                  if (s.first == 'sale') {
                    Navigator.of(context).pushReplacement(
                      MaterialPageRoute(
                        builder: (_) => SalesOrderBuilderScreen(businessId: widget.businessId),
                      ),
                    );
                  }
                },
              ),
            ),
          ),
          const Divider(height: 1),

          // Order Header Bar (Number & Dates)
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () async {
                      final ctrl = TextEditingController(text: orderNumber ?? '');
                      final result = await showDialog<String>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Edit Purchase Order Number'),
                          content: TextField(
                            controller: ctrl,
                            autofocus: true,
                            decoration: const InputDecoration(labelText: 'PO No.'),
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                            FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
                          ],
                        ),
                      );
                      if (result != null && result.isNotEmpty) {
                        setState(() => orderNumber = result);
                      }
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0F7FA),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFB2EBF2)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.inventory_2_outlined, size: 16, color: Color(0xFF00838F)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('PO No.', style: TextStyle(fontSize: 10, color: Color(0xFF00838F), fontWeight: FontWeight.w600)),
                                Text(
                                  orderNumber ?? 'PO-001',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF00838F)),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.edit_outlined, size: 14, color: Color(0xFF00838F)),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InkWell(
                    onTap: () async {
                      final dt = dateTimeFor(orderDate);
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: dt,
                        firstDate: DateTime(dt.year - 2),
                        lastDate: DateTime(dt.year + 2),
                      );
                      if (picked != null) setState(() => orderDate = isoDate(picked));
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
                                const Text('PO Date', style: TextStyle(fontSize: 10, color: StitchColors.textSecondary, fontWeight: FontWeight.w600)),
                                Text(
                                  displayDate(orderDate),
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

          // Supplier Selector Card
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: InkWell(
              onTap: _showSupplierPickerSheet,
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: StitchColors.outline),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: const Color(0xFF00838F).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.storefront_rounded, color: Color(0xFF00838F), size: 20),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            supplierName ?? 'Select Supplier / Vendor',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: supplierName != null ? FontWeight.w700 : FontWeight.w500,
                              color: supplierName != null ? StitchColors.textPrimary : StitchColors.textSecondary,
                            ),
                          ),
                          if (selectedSupplier?.phone != null && selectedSupplier!.phone!.isNotEmpty)
                            Text(
                              selectedSupplier!.phone!,
                              style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
                            ),
                        ],
                      ),
                    ),
                    const Icon(Icons.arrow_drop_down_rounded, color: StitchColors.textSecondary),
                  ],
                ),
              ),
            ),
          ),
          const Divider(height: 1),

          // Items List & Add Items
          Expanded(
            child: lines.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 64,
                          height: 64,
                          decoration: const BoxDecoration(
                            color: Color(0xFFE0F7FA),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.inventory_2_outlined, size: 32, color: Color(0xFF00838F)),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'No items added yet',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Add items to order from your supplier',
                          style: TextStyle(fontSize: 13, color: StitchColors.textSecondary),
                        ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: _showProductPicker,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add Items'),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF00838F),
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    itemCount: lines.length + 1,
                    itemBuilder: (context, index) {
                      if (index == lines.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: OutlinedButton.icon(
                            onPressed: _showProductPicker,
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('Add More Items'),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        );
                      }

                      final l = lines[index];
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: StitchColors.outline),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: () => _editLine(index),
                                borderRadius: BorderRadius.circular(8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      l.product.name,
                                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      '${formatPaise(l.price)} / ${l.product.unit}${l.gstRate > 0 ? ' • GST ${l.gstRate}%' : ''}',
                                      style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.all(4),
                              constraints: const BoxConstraints(),
                              icon: const Icon(Icons.edit_outlined, size: 18, color: StitchColors.primary),
                              tooltip: 'Edit rate & tax',
                              onPressed: () => _editLine(index),
                            ),
                            const SizedBox(width: 6),
                            // Qty controls
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.all(4),
                                  constraints: const BoxConstraints(),
                                  icon: const Icon(Icons.remove_circle_outline, size: 22, color: StitchColors.error),
                                  onPressed: () {
                                    setState(() {
                                      if (l.qty > 1) {
                                        l.qty -= 1;
                                      } else {
                                        lines.removeAt(index);
                                      }
                                    });
                                  },
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  l.qty == l.qty.roundToDouble() ? '${l.qty.round()}' : '${l.qty}',
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                                ),
                                const SizedBox(width: 4),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.all(4),
                                  constraints: const BoxConstraints(),
                                  icon: const Icon(Icons.add_circle_outline, size: 22, color: StitchColors.primary),
                                  onPressed: () {
                                    setState(() => l.qty += 1);
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(width: 10),
                            Text(
                              formatPaise(l.totalPaise),
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),

          // Expected Delivery Date & Notes
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: expectedDate != null ? dateTimeFor(expectedDate!) : DateTime.now().add(const Duration(days: 7)),
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (picked != null) {
                        setState(() => expectedDate = isoDate(picked));
                      }
                    },
                    child: Row(
                      children: [
                        const Icon(Icons.local_shipping_outlined, size: 16, color: StitchColors.textSecondary),
                        const SizedBox(width: 6),
                        Text(
                          expectedDate != null ? 'Exp: ${displayDate(expectedDate!)}' : 'Expected Date',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: expectedDate != null ? const Color(0xFF00838F) : StitchColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _notesController,
                    decoration: const InputDecoration(
                      hintText: 'Notes / PO Terms...',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      border: OutlineInputBorder(),
                    ),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // Bottom Bar (Total & Save)
          Container(
            color: Colors.white,
            padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.of(context).padding.bottom),
            child: Row(
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${lines.length} ${lines.length == 1 ? 'item' : 'items'}',
                      style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary, fontWeight: FontWeight.w600),
                    ),
                    Text(
                      formatPaise(totalPaise),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Color(0xFF00838F)),
                    ),
                  ],
                ),
                const Spacer(),
                FilledButton.icon(
                  onPressed: saving ? null : _save,
                  icon: saving
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check_circle_outline_rounded, size: 18),
                  label: const Text('Save PO', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF00838F),
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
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
