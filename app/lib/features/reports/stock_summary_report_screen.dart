import 'dart:io';

import 'package:excel/excel.dart' as xl;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/dates.dart';
import '../../core/models.dart';
import '../../core/money.dart';
import '../../core/session.dart';
import '../../core/subscription_service.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../subscription/upgrade_paywall_sheet.dart';

class StockSummaryReportScreen extends StatefulWidget {
  const StockSummaryReportScreen({super.key});

  @override
  State<StockSummaryReportScreen> createState() => _StockSummaryReportScreenState();
}

class _StockSummaryReportScreenState extends State<StockSummaryReportScreen> {
  bool loading = true;
  String? error;
  List<Product> allProducts = [];
  String searchQuery = '';
  String selectedCategory = 'All';
  String statusFilter = 'All'; // 'All', 'In Stock', 'Low Stock', 'Out of Stock'
  String valuationMode = 'cost'; // 'cost' or 'sale'

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final bizId = context.read<Session>().businessId;
    if (bizId == null) return;
    setState(() => loading = true);
    try {
      final prods = await Repository.instance.products(bizId);
      if (!mounted) return;
      setState(() {
        allProducts = prods;
        loading = false;
        error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = '$e';
        loading = false;
      });
    }
  }

  List<String> get categories {
    final set = <String>{'All'};
    for (final p in allProducts) {
      if (p.category != null && p.category!.trim().isNotEmpty) {
        set.add(p.category!.trim());
      }
    }
    return set.toList();
  }

  List<Product> get filteredProducts {
    return allProducts.where((p) {
      if (selectedCategory != 'All' && p.category != selectedCategory) return false;
      if (statusFilter == 'In Stock' && p.stock <= 0) return false;
      if (statusFilter == 'Low Stock' && (p.stock <= 0 || p.stock > p.lowStockThreshold)) return false;
      if (statusFilter == 'Out of Stock' && p.stock > 0) return false;

      if (searchQuery.isNotEmpty) {
        final q = searchQuery.toLowerCase();
        // Name, SKU, HSN/SAC code or barcode.
        final hits = [p.name, p.sku, p.hsn, p.barcode].any((f) => (f ?? '').toLowerCase().contains(q));
        if (!hits) return false;
      }
      return true;
    }).toList();
  }

  int get totalStockUnits => allProducts.fold(0, (s, p) => s + (p.stock > 0 ? p.stock : 0));
  int get totalCostValue => allProducts.fold(0, (s, p) => s + (p.stock > 0 ? (p.stock * p.purchasePrice) : 0));
  int get totalSaleValue => allProducts.fold(0, (s, p) => s + (p.stock > 0 ? (p.stock * p.salePrice) : 0));
  int get potentialProfit => totalSaleValue - totalCostValue;
  double get potentialMargin => totalSaleValue > 0 ? (potentialProfit / totalSaleValue) * 100 : 0.0;
  int get lowStockCount => allProducts.where((p) => p.stock > 0 && p.stock <= p.lowStockThreshold).length;
  int get outOfStockCount => allProducts.where((p) => p.stock <= 0).length;

  Future<void> _exportExcel() async {
    if (!SubscriptionService.instance.canExportExcel) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Excel Export',
        description: 'Export inventory stock valuation statements directly into Microsoft Excel (.xlsx) format.',
        requiredTier: SubscriptionTier.starter,
        bulletPoints: const [
          'Direct .xlsx spreadsheet download & sharing',
          'Pre-formatted headers, formulas & totals',
          'Available on Starter, Silver, Gold, and Business Pro plans',
        ],
      );
      return;
    }

    final biz = await Repository.instance.getBusiness(context.read<Session>().businessId!);
    final bizName = biz?.name ?? 'Business';
    final excel = xl.Excel.createExcel();
    final sheet = excel['Stock Summary'];

    sheet.appendRow([
      'Item',
      'Quantity',
      'Buy/Sell Rate',
      'Stock Value',
    ]);

    for (final p in filteredProducts) {
      final rateStr = 'Rs ${formatPaise(p.purchasePrice)} / ${formatPaise(p.salePrice)}';
      final stockValPaise = valuationMode == 'cost' ? (p.stock * p.purchasePrice) : (p.stock * p.salePrice);
      sheet.appendRow([
        p.name,
        '${p.stock} ${p.unit}',
        rateStr,
        'Rs ${formatPaise(stockValPaise)}',
      ]);
    }

    final bytes = excel.save();
    if (bytes == null) return;
    final tempDir = await getTemporaryDirectory();
    final filename = 'Stock_Summary_${valuationMode == 'cost' ? 'Cost' : 'Sale'}_${todayIso()}.xlsx';
    final file = File('${tempDir.path}/$filename');
    await file.writeAsBytes(bytes);

    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')],
      subject: 'Stock Summary Report - $bizName',
    );
  }

  Future<void> _exportPdf() async {
    final biz = await Repository.instance.getBusiness(context.read<Session>().businessId!);
    final bizName = biz?.name ?? 'Business';
    final doc = pw.Document();

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (pw.Context ctx) => [
          pw.Header(
            level: 0,
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('Stock Summary & Inventory Valuation Report', style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold)),
                    pw.Text(bizName, style: const pw.TextStyle(fontSize: 12, color: PdfColors.grey700)),
                    pw.Text('Date: ${todayIso()} • ${filteredProducts.length} Items Listed', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey600)),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('Cost Value: ${formatPaisePdf(totalCostValue, prefixRs: true)}', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold, color: PdfColors.indigo900)),
                    pw.Text('Retail Value: ${formatPaisePdf(totalSaleValue, prefixRs: true)}', style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                  ],
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: ['Item Name', 'Category', 'Stock', 'Purchase (Rs)', 'Sale (Rs)', 'Cost Val (Rs)', 'Status'],
            data: filteredProducts
                .map((p) => [
                      p.name,
                      p.category ?? '-',
                      '${p.stock} ${p.unit}',
                      formatPaiseClean(p.purchasePrice),
                      formatPaiseClean(p.salePrice),
                      formatPaiseClean(p.stock * p.purchasePrice),
                      p.stock <= 0 ? 'Out of Stock' : (p.stock <= p.lowStockThreshold ? 'Low Stock' : 'In Stock'),
                    ])
                .toList(),
            headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8.5, color: PdfColors.white),
            headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFF3F51B5)),
            cellStyle: const pw.TextStyle(fontSize: 8),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3.5),
          ),
        ],
      ),
    );

    final bytes = await doc.save();
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'Stock_Summary.pdf');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Stock Summary', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
        actions: [
          IconButton(
            icon: const Icon(Icons.table_chart_rounded, size: 20),
            tooltip: 'Export to Excel (.xlsx)',
            onPressed: allProducts.isEmpty ? null : _exportExcel,
          ),
          IconButton(
            icon: const Icon(Icons.print_outlined, size: 20),
            tooltip: 'Print / Export PDF',
            onPressed: allProducts.isEmpty ? null : _exportPdf,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            // Valuation Mode Toggle
            _buildValuationToggle(),
            const SizedBox(height: 12),

            // KPI Summary Header
            _buildValuationBanner(),
            const SizedBox(height: 14),

            // Search Bar
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: StitchColors.outline.withValues(alpha: 0.8)),
              ),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search name, SKU, HSN or barcode',
                  hintStyle: TextStyle(fontSize: 13, color: StitchColors.textSecondary),
                  border: InputBorder.none,
                  icon: Icon(Icons.search_rounded, size: 20, color: StitchColors.textSecondary),
                ),
                onChanged: (val) => setState(() => searchQuery = val.trim()),
              ),
            ),
            const SizedBox(height: 10),

            // Status Filter Chips
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _statusChip('All', 'All (${allProducts.length})', null),
                  const SizedBox(width: 8),
                  _statusChip('In Stock', 'In Stock (${allProducts.where((p) => p.stock > 0).length})', const Color(0xFF16A34A)),
                  const SizedBox(width: 8),
                  _statusChip('Low Stock', 'Low Stock ($lowStockCount)', const Color(0xFFD97706)),
                  const SizedBox(width: 8),
                  _statusChip('Out of Stock', 'Out of Stock ($outOfStockCount)', const Color(0xFFDC2626)),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Category Chips if any
            if (categories.length > 2) ...[
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: categories.map((cat) {
                    final sel = selectedCategory == cat;
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: FilterChip(
                        label: Text(cat),
                        selected: sel,
                        onSelected: (val) {
                          if (val) setState(() => selectedCategory = cat);
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 12),
            ],

            if (loading)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (error != null)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: const Color(0xFFFEE2E2), borderRadius: BorderRadius.circular(12)),
                child: Text('Error loading inventory: $error', style: const TextStyle(color: Color(0xFF991B1B))),
              )
            else if (filteredProducts.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
                alignment: Alignment.center,
                child: Column(
                  children: [
                    Icon(Icons.inventory_2_outlined, size: 48, color: Colors.grey.shade400),
                    const SizedBox(height: 12),
                    Text(
                      searchQuery.isNotEmpty ? 'No products match "$searchQuery"' : 'No items found in this filter',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: StitchColors.textSecondary),
                    ),
                  ],
                ),
              )
            else
              for (final prod in filteredProducts) ...[
                _buildProductTile(prod),
                const SizedBox(height: 8),
              ],
          ],
        ),
      ),
    );
  }

  Widget _buildValuationToggle() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: StitchColors.outline.withValues(alpha: 0.8)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.tune_rounded, size: 18, color: StitchColors.primary),
              SizedBox(width: 8),
              Text(
                'Valuation:',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.textPrimary),
              ),
            ],
          ),
          SegmentedButton<String>(
            showSelectedIcon: false,
            style: ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: WidgetStateProperty.all(const EdgeInsets.symmetric(horizontal: 12, vertical: 0)),
              textStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            ),
            segments: const [
              ButtonSegment(
                value: 'cost',
                label: Text('Cost Price'),
              ),
              ButtonSegment(
                value: 'sale',
                label: Text('Sale Price'),
              ),
            ],
            selected: {valuationMode},
            onSelectionChanged: (val) {
              setState(() {
                valuationMode = val.first;
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildValuationBanner() {
    final isCost = valuationMode == 'cost';
    final activeTotalVal = isCost ? totalCostValue : totalSaleValue;
    final secondaryVal = isCost ? totalSaleValue : totalCostValue;
    final secondaryLabel = isCost ? 'Retail Value' : 'Cost Value';
    final headerLabel = isCost ? 'Total Inventory Value (Cost)' : 'Total Inventory Value (Sale)';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: StitchColors.outline),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(headerLabel, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: StitchColors.textSecondary)),
                    const SizedBox(height: 4),
                    Text(
                      formatPaise(activeTotalVal),
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF1E3A8A)),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCFCE7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.trending_up_rounded, size: 16, color: Color(0xFF16A34A)),
                    const SizedBox(width: 4),
                    Text(
                      '${potentialMargin.toStringAsFixed(1)}% Est. Margin',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFF16A34A)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 24),
          Row(
            children: [
              Expanded(
                child: _valMetric(secondaryLabel, formatPaise(secondaryVal), const Color(0xFF0F172A)),
              ),
              Container(width: 1, height: 28, color: StitchColors.outline),
              Expanded(
                child: _valMetric('Total Units', '$totalStockUnits pcs', const Color(0xFF4F46E5)),
              ),
              Container(width: 1, height: 28, color: StitchColors.outline),
              Expanded(
                child: _valMetric('Low / Out', '$lowStockCount / $outOfStockCount', const Color(0xFFDC2626)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _valMetric(String label, String value, Color color) {
    return Column(
      children: [
        Text(label, style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary, fontWeight: FontWeight.w500)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: color)),
      ],
    );
  }

  Widget _statusChip(String key, String label, Color? activeColor) {
    final sel = statusFilter == key;
    return ChoiceChip(
      label: Text(label),
      selected: sel,
      selectedColor: activeColor?.withValues(alpha: 0.15) ?? StitchColors.primary.withValues(alpha: 0.15),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: sel ? (activeColor ?? StitchColors.primary) : StitchColors.textPrimary,
      ),
      onSelected: (val) {
        if (val) setState(() => statusFilter = key);
      },
    );
  }

  Widget _buildProductTile(Product p) {
    final isOut = p.stock <= 0;
    final isLow = !isOut && p.stock <= p.lowStockThreshold;

    final badgeColor = isOut ? const Color(0xFFDC2626) : (isLow ? const Color(0xFFD97706) : const Color(0xFF16A34A));
    final badgeBg = isOut ? const Color(0xFFFEE2E2) : (isLow ? const Color(0xFFFEF3C7) : const Color(0xFFDCFCE7));
    final badgeText = p.stock < 0 ? 'Below zero' : isOut ? 'Out of Stock' : (isLow ? 'Low Stock' : 'In Stock');

    final isCost = valuationMode == 'cost';
    final selectedRate = isCost ? p.purchasePrice : p.salePrice;
    final stockVal = p.stock * selectedRate;
    final valLabel = isCost ? 'Stock Value (Cost)' : 'Stock Value (Sale)';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: badgeColor.withValues(alpha: 0.35), width: 1.2),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.inventory_2_outlined, size: 24, color: badgeColor),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            p.name,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(color: badgeBg, borderRadius: BorderRadius.circular(6)),
                          child: Text(
                            badgeText,
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: badgeColor),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    const SizedBox(height: 2),
                    Text(
                      [
                        p.category ?? 'General',
                        if ((p.sku ?? '').isNotEmpty) 'SKU ${p.sku}',
                        if ((p.hsn ?? '').isNotEmpty) 'HSN ${p.hsn}',
                      ].join('  •  '),
                      style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('In stock', style: TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                    const SizedBox(height: 1),
                    Text(
                      '${p.stock} ${p.unit}',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: isOut ? const Color(0xFFDC2626) : (isLow ? const Color(0xFFD97706) : StitchColors.textPrimary)),
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Text('Buy / Sell rate', style: TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                    const SizedBox(height: 1),
                    RichText(
                      text: TextSpan(
                        style: const TextStyle(fontSize: 14, color: StitchColors.textPrimary),
                        children: [
                          TextSpan(
                            text: formatPaise(p.purchasePrice),
                            style: TextStyle(
                              fontWeight: isCost ? FontWeight.w800 : FontWeight.w500,
                              color: isCost ? StitchColors.primary : StitchColors.textSecondary,
                            ),
                          ),
                          const TextSpan(text: ' / ', style: TextStyle(color: StitchColors.textSecondary)),
                          TextSpan(
                            text: formatPaise(p.salePrice),
                            style: TextStyle(
                              fontWeight: !isCost ? FontWeight.w800 : FontWeight.w500,
                              color: !isCost ? StitchColors.primary : StitchColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(valLabel, style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                    const SizedBox(height: 1),
                    Text(
                      formatPaise(stockVal),
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: Color(0xFF1E3A8A)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
