import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/pdf_invoice.dart';
import '../../utils/widgets.dart';
import 'signature_crop_screen.dart';
import '../../core/error_reporter.dart';

class InvoiceCustomizationScreen extends StatefulWidget {
  const InvoiceCustomizationScreen({super.key});

  @override
  State<InvoiceCustomizationScreen> createState() => _InvoiceCustomizationScreenState();
}

class _InvoiceCustomizationScreenState extends State<InvoiceCustomizationScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  InvoiceCustomizationSettings? _settings;
  Business? _business;
  List<BankAccount> _bankAccounts = [];
  bool _loading = true;
  bool _saving = false;

  // Controllers
  final _titleController = TextEditingController();
  final _declarationController = TextEditingController();
  final _brandNameController = TextEditingController();

  static const List<Map<String, String>> _curatedColors = [
    {'name': 'Navy Blue', 'hex': '#1E3A8A'},
    {'name': 'Royal Indigo', 'hex': '#4338CA'},
    {'name': 'Emerald Green', 'hex': '#065F46'},
    {'name': 'Teal Ocean', 'hex': '#0F766E'},
    {'name': 'Wine Crimson', 'hex': '#831843'},
    {'name': 'Ruby Maroon', 'hex': '#991B1B'},
    {'name': 'Sunset Amber', 'hex': '#D97706'},
    {'name': 'Charcoal Slate', 'hex': '#1E293B'},
    {'name': 'Deep Violet', 'hex': '#6B21A8'},
  ];

  static const List<_InvoiceTemplateOption> _templateOptions = [
    _InvoiceTemplateOption(
      id: 'tally',
      name: 'Tally Standard',
      tag: 'TALLY ERP/PRIME',
      description: 'Exact Tally ERP 9 / Prime standard format with crisp grid, dispatch details, party boxes & statutory HSN summary.',
      icon: Icons.table_chart_rounded,
      accentColor: Color(0xFF0F172A),
    ),
    _InvoiceTemplateOption(
      id: 'a5_landscape',
      name: 'A5 Landscape Billbook',
      tag: 'A5 LANDSCAPE',
      description: 'Exact Balaji Enterprises A5 landscape layout with lavender accents, metadata grid & multi-page support.',
      icon: Icons.horizontal_split_rounded,
      accentColor: Color(0xFF840BB2),
    ),
    _InvoiceTemplateOption(
      id: 'billbook_stylish',
      name: 'Billbook Modern',
      tag: 'POPULAR',
      description: 'Vibrant branded header banner, colored table header, rounded party cards & highlighted totals.',
      icon: Icons.auto_awesome_rounded,
      accentColor: Color(0xFF1E3A8A),
    ),
    _InvoiceTemplateOption(
      id: 'classic_grid',
      name: 'Classic GST Grid',
      tag: 'STANDARD',
      description: 'Traditional boxed grid layout with outer boundary border & boxed cells.',
      icon: Icons.grid_view_rounded,
      accentColor: Color(0xFF334155),
    ),
    _InvoiceTemplateOption(
      id: 'modern_minimal',
      name: 'Modern Minimalist',
      tag: 'SLEEK',
      description: 'Borderless clean design with 4px vertical brand stripe & airy modern typography.',
      icon: Icons.crop_portrait_rounded,
      accentColor: Color(0xFF0F766E),
    ),
    _InvoiceTemplateOption(
      id: 'gst_tax_pro',
      name: 'GST Enterprise Pro',
      tag: 'B2B AUDIT',
      description: 'Explicit CGST & SGST columns per line item, statutory totals & auditor compliance.',
      icon: Icons.account_balance_rounded,
      accentColor: Color(0xFF4338CA),
    ),
    _InvoiceTemplateOption(
      id: 'compact_pos',
      name: 'Compact Retail POS',
      tag: 'SPACE SAVER',
      description: 'Condensed single-page slip layout for retail & high-volume counter billing.',
      icon: Icons.receipt_long_rounded,
      accentColor: Color(0xFFD97706),
    ),
  ];

  static Color _parseHexColorSafe(String hex) {
    try {
      final clean = hex.replaceAll('#', '').trim();
      if (clean.length == 6) {
        return Color(int.parse('FF$clean', radix: 16));
      } else if (clean.length == 8) {
        return Color(int.parse(clean, radix: 16));
      }
    } catch (e) { ErrorReporter.note(e, where: 'Invoice colour'); }
    return const Color(0xFF1E3A8A);
  }

  Future<void> _showCustomHexColorDialog() async {
    final hexCtrl = TextEditingController(text: _settings?.primaryColorHex ?? '#1E3A8A');
    Color previewCol = _parseHexColorSafe(hexCtrl.text);

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          return AlertDialog(
        scrollable: true,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Row(
              children: [
                Icon(Icons.palette_rounded, color: StitchColors.primary),
                SizedBox(width: 8),
                Text('Custom Brand Hex Color', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Enter your company brand hex code or tap a vibrant tone below:',
                  style: TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: previewCol,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: StitchColors.outline),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: hexCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Hex Color Code',
                          hintText: '#1E3A8A',
                          border: OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        ),
                        onChanged: (val) {
                          setDlgState(() {
                            previewCol = _parseHexColorSafe(val);
                          });
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text('Quick Vibrant Presets:', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    '#2563EB', '#0D9488', '#059669', '#E11D48', '#EA580C', '#7C3AED', '#4B5563', '#0284C7'
                  ].map((hex) {
                    final c = _parseHexColorSafe(hex);
                    return InkWell(
                      onTap: () {
                        setDlgState(() {
                          hexCtrl.text = hex;
                          previewCol = c;
                        });
                      },
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 1.5),
                          boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 2)],
                        ),
                      ),
                    );
                  }).toList(),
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
                  final cleaned = hexCtrl.text.trim();
                  if (cleaned.isNotEmpty) {
                    final formattedHex = cleaned.startsWith('#') ? cleaned : '#$cleaned';
                    setState(() {
                      _settings = _settings?.copyWith(primaryColorHex: formattedHex);
                    });
                  }
                  Navigator.pop(ctx);
                },
                style: FilledButton.styleFrom(backgroundColor: StitchColors.primary),
                child: const Text('Apply Color'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _loadData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _titleController.dispose();
    _declarationController.dispose();
    _brandNameController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final repo = Repository.instance;
    final biz = await repo.getBusiness(businessId);
    final settings = await repo.getInvoiceCustomizationSettings(businessId);
    final banks = await repo.bankAccounts(businessId);

    if (!mounted) return;
    setState(() {
      _business = biz;
      _settings = settings;
      _bankAccounts = banks.where((b) => !b.inactive).toList();
      _titleController.text = settings.customTitleOverride ?? '';
      _declarationController.text = settings.declarationText;
      _brandNameController.text = settings.businessNameOverride?.isNotEmpty == true
          ? settings.businessNameOverride!
          : (biz?.name ?? '');
      _loading = false;
    });
  }

  Future<void> _pickSignatureFromCamera() async {
    final croppedPath = await pickAndCropSignatureDirect(context, ImageSource.camera);
    if (croppedPath != null && mounted) {
      setState(() {
        _settings = _settings?.copyWith(signatureImagePath: croppedPath);
      });
      showAppMessage(context, 'Signature captured and cropped ✓');
    }
  }

  Future<void> _pickSignatureFromGallery() async {
    final croppedPath = await pickAndCropSignatureDirect(context, ImageSource.gallery);
    if (croppedPath != null && mounted) {
      setState(() {
        _settings = _settings?.copyWith(signatureImagePath: croppedPath);
      });
      showAppMessage(context, 'Signature uploaded and cropped ✓');
    }
  }

  Future<void> _reCropSignature() async {
    final path = _settings?.signatureImagePath;
    if (path == null) return;
    final croppedPath = await cropExistingSignature(context, path);
    if (croppedPath != null && mounted) {
      setState(() {
        _settings = _settings?.copyWith(signatureImagePath: croppedPath);
      });
      showAppMessage(context, 'Signature re-cropped ✓');
    }
  }

  Future<void> _pickBusinessLogo() async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1200,
        maxHeight: 1200,
        imageQuality: 90,
      );
      if (picked != null && _business != null) {
        final newBiz = _business!.copyWith(logoPath: picked.path);
        await Repository.instance.updateBusiness(newBiz);
        if (!mounted) return;
        setState(() {
          _business = newBiz;
        });
        showAppMessage(context, 'Business logo updated ✓');
      }
    } catch (e) {
      if (mounted) {
        showAppMessage(context, 'Failed to pick logo: $e', error: true);
      }
    }
  }

  Future<void> _removeBusinessLogo() async {
    if (_business == null) return;
    final newBiz = _business!.copyWith(logoPath: null);
    await Repository.instance.updateBusiness(newBiz);
    if (!mounted) return;
    setState(() {
      _business = newBiz;
    });
  }

  Future<void> _showEditBusinessDetailsSheet() async {
    if (_business == null) return;
    final biz = _business!;

    final nameCtrl = TextEditingController(text: biz.name);
    final phoneCtrl = TextEditingController(text: biz.phone ?? biz.invoicePhone ?? '');
    final emailCtrl = TextEditingController(text: biz.email ?? biz.invoiceEmail ?? '');
    final addressCtrl = TextEditingController(text: biz.address ?? '');
    final cityCtrl = TextEditingController(text: biz.city ?? '');
    final stateCtrl = TextEditingController(text: biz.state ?? '');
    final pinCtrl = TextEditingController(text: biz.pinCode ?? '');
    final gstinCtrl = TextEditingController(text: biz.gstin ?? '');
    final panCtrl = TextEditingController(text: biz.pan ?? '');

    bool savingBiz = false;

    await showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 16,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.88,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.business_rounded, color: StitchColors.primary, size: 22),
                      SizedBox(width: 8),
                      Text(
                        'Edit Business Details',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'These details appear on your invoice header, e-way bills, and commercial documents.',
                  style: TextStyle(fontSize: 11.5, color: StitchColors.textSecondary),
                ),
              ),
              const Divider(height: 16),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      AppTextField(
                        controller: nameCtrl,
                        label: 'Business Name *',
                        icon: Icons.storefront_outlined,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: AppTextField(
                              controller: phoneCtrl,
                              label: 'Mobile / Phone No.',
                              hint: '+91 98765 43210',
                              icon: Icons.phone_outlined,
                              keyboardType: TextInputType.phone,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: AppTextField(
                              controller: emailCtrl,
                              label: 'Email Address',
                              hint: 'contact@store.com',
                              icon: Icons.email_outlined,
                              keyboardType: TextInputType.emailAddress,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      AppTextField(
                        controller: addressCtrl,
                        label: 'Building / Street Address',
                        icon: Icons.location_on_outlined,
                        maxLines: 2,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: AppTextField(
                              controller: cityCtrl,
                              label: 'City',
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: AppTextField(
                              controller: stateCtrl,
                              label: 'State',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: AppTextField(
                              controller: pinCtrl,
                              label: 'PIN Code',
                              keyboardType: TextInputType.number,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: AppTextField(
                              controller: panCtrl,
                              label: 'PAN Number',
                              hint: 'e.g. ABCDE1234F',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      AppTextField(
                        controller: gstinCtrl,
                        label: 'GSTIN Number (15 Characters)',
                        hint: 'e.g. 29AAAAA0000A1Z5',
                        icon: Icons.receipt_long_outlined,
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: FilledButton.icon(
                          onPressed: savingBiz
                              ? null
                              : () async {
                                  if (nameCtrl.text.trim().isEmpty) {
                                    showAppMessage(context, 'Business name is required', error: true);
                                    return;
                                  }
                                  setModalState(() => savingBiz = true);
                                  try {
                                    final updatedBiz = biz.copyWith(
                                      name: nameCtrl.text.trim(),
                                      phone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                                      invoicePhone: phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
                                      email: emailCtrl.text.trim().isEmpty ? null : emailCtrl.text.trim(),
                                      invoiceEmail: emailCtrl.text.trim().isEmpty ? null : emailCtrl.text.trim(),
                                      address: addressCtrl.text.trim().isEmpty ? null : addressCtrl.text.trim(),
                                      city: cityCtrl.text.trim().isEmpty ? null : cityCtrl.text.trim(),
                                      state: stateCtrl.text.trim().isEmpty ? null : stateCtrl.text.trim(),
                                      pinCode: pinCtrl.text.trim().isEmpty ? null : pinCtrl.text.trim(),
                                      pan: panCtrl.text.trim().isEmpty ? null : panCtrl.text.trim().toUpperCase(),
                                      gstin: gstinCtrl.text.trim().isEmpty ? null : gstinCtrl.text.trim().toUpperCase(),
                                    );
                                    await Repository.instance.updateBusiness(updatedBiz);
                                    if (ctx.mounted) {
                                      Navigator.pop(ctx);
                                    }
                                    if (mounted) {
                                      setState(() {
                                        _business = updatedBiz;
                                      });
                                      showAppMessage(context, 'Business details updated successfully');
                                    }
                                  } catch (e) {
                                    if (ctx.mounted) {
                                      setModalState(() => savingBiz = false);
                                    }
                                    if (mounted) {
                                      showAppMessage(context, 'Failed to update business: $e', error: true);
                                    }
                                  }
                                },
                          icon: savingBiz
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.check_circle_rounded),
                          label: const Text('Save Business Details', style: TextStyle(fontWeight: FontWeight.w700)),
                          style: FilledButton.styleFrom(
                            backgroundColor: StitchColors.primary,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _saveSettings() async {
    if (_settings == null || _business == null) return;
    setState(() => _saving = true);
    try {
      final brandText = _brandNameController.text.trim();
      final updated = _settings!.copyWith(
        customTitleOverride: _titleController.text.trim().isEmpty ? null : _titleController.text.trim(),
        declarationText: _declarationController.text.trim(),
        businessNameOverride: brandText.isEmpty ? null : brandText,
      );
      await Repository.instance.saveInvoiceCustomizationSettings(updated);
      if (brandText.isNotEmpty && _business != null && _business!.name != brandText) {
        final updatedBiz = _business!.copyWith(name: brandText);
        await Repository.instance.updateBusiness(updatedBiz);
        _business = updatedBiz;
      }
      setState(() => _settings = updated);
      if (mounted) {
        showAppMessage(context, 'Invoice customization settings saved successfully');
      }
    } catch (e) {
      if (mounted) {
        showAppMessage(context, 'Failed to save settings: $e', error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<Uint8List> _generatePreviewPdf() async {
    if (_business == null || _settings == null) {
      return Uint8List(0);
    }
    final brandText = _brandNameController.text.trim();
    final currentSettings = _settings!.copyWith(
      customTitleOverride: _titleController.text.trim().isEmpty ? null : _titleController.text.trim(),
      declarationText: _declarationController.text.trim(),
      businessNameOverride: brandText.isEmpty ? null : brandText,
    );

    BankAccount? primaryBank;
    if (_bankAccounts.isNotEmpty) {
      if (_business!.bankAccountId != null) {
        primaryBank = _bankAccounts.firstWhere((b) => b.id == _business!.bankAccountId, orElse: () => _bankAccounts.first);
      } else {
        primaryBank = _bankAccounts.first;
      }
    }

    return generateCommercialSamplePdf(
      business: _business!,
      settings: currentSettings,
      bankAccount: primaryBank,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    final isDesktop = MediaQuery.of(context).size.width >= 900;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Invoice Customization'),
        actions: [
          TextButton.icon(
            onPressed: _saving ? null : _saveSettings,
            icon: _saving
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.check_circle_outline_rounded),
            label: const Text('Save Template', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 8),
        ],
        bottom: isDesktop
            ? null
            : TabBar(
                controller: _tabController,
                tabs: const [
                  Tab(icon: Icon(Icons.tune_rounded), text: 'Controls'),
                  Tab(icon: Icon(Icons.picture_as_pdf_outlined), text: 'Live Preview'),
                ],
              ),
      ),
      body: isDesktop ? _buildSplitScreen() : _buildMobileTabs(),
    );
  }

  Widget _buildSplitScreen() {
    return Row(
      children: [
        Expanded(
          flex: 5,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: _buildControlsList(),
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          flex: 6,
          child: Container(
            color: const Color(0xFFF1F5F9),
            padding: const EdgeInsets.all(16),
            child: _buildPdfPreviewWidget(),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileTabs() {
    final activeTemplate = _templateOptions.firstWhere(
      (t) => t.id == _settings?.themeStyle || (t.id == 'billbook_stylish' && _settings?.themeStyle == 'modern_band'),
      orElse: () => _templateOptions.first,
    );

    return TabBarView(
      controller: _tabController,
      children: [
        Stack(
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 85),
              child: _buildControlsList(),
            ),
            Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              child: Material(
                elevation: 4,
                borderRadius: BorderRadius.circular(12),
                color: StitchColors.primary,
                child: InkWell(
                  onTap: () => _tabController.animateTo(1),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: _parseHexColorSafe(_settings?.primaryColorHex ?? '#1E3A8A'),
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white, width: 1.5),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              activeTemplate.name,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
                            ),
                          ],
                        ),
                        const Row(
                          children: [
                            Text('View Live Preview', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
                            SizedBox(width: 4),
                            Icon(Icons.arrow_forward_ios_rounded, color: Colors.white, size: 12),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        Container(
          color: const Color(0xFFF1F5F9),
          padding: const EdgeInsets.all(8),
          child: _buildPdfPreviewWidget(),
        ),
      ],
    );
  }

  Widget _buildPdfPreviewWidget() {
    final settingsKey = '${_settings?.themeStyle}_${_settings?.primaryColorHex}_${_settings?.showHsnColumn}_${_settings?.showUnitColumn}_${_settings?.showDiscountColumn}_${_settings?.showTaxColumn}_${_settings?.showShipTo}_${_settings?.showBankDetails}_${_settings?.showUpiQr}_${_settings?.showSignatureBox}_${_settings?.bankQrPlacement}_${_settings?.signaturePlacement}_${_settings?.logoPlacement}_${_settings?.showHsnSummaryTable}_${_settings?.showTerms}_${_settings?.showDeclaration}_${_settings?.signatureImagePath}_${_business?.logoPath}_${_titleController.text}_${_declarationController.text}_${_brandNameController.text}';

    return PdfPreview(
      key: ValueKey(settingsKey),
      build: (format) => _generatePreviewPdf(),
      allowPrinting: true,
      allowSharing: true,
      canChangePageFormat: false,
      canChangeOrientation: false,
      canDebug: false,
      previewPageMargin: const EdgeInsets.all(8),
      dynamicLayout: false,
    );
  }

  Widget _buildTemplateGallery(InvoiceCustomizationSettings settings) {
    final currentStyle = settings.themeStyle;

    return SizedBox(
      height: 124,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        itemCount: _templateOptions.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (ctx, i) {
          final opt = _templateOptions[i];
          final isSelected = currentStyle == opt.id || (opt.id == 'billbook_stylish' && currentStyle == 'modern_band');

          return InkWell(
            onTap: () {
              setState(() {
                _settings = _settings?.copyWith(themeStyle: opt.id);
              });
            },
            borderRadius: BorderRadius.circular(12),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 210,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isSelected ? StitchColors.primaryContainer.withValues(alpha: 0.35) : Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isSelected ? StitchColors.primary : StitchColors.outline.withValues(alpha: 0.6),
                  width: isSelected ? 2 : 1,
                ),
                boxShadow: isSelected
                    ? [
                        BoxShadow(
                          color: StitchColors.primary.withValues(alpha: 0.12),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        )
                      ]
                    : null,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: isSelected ? StitchColors.primary : opt.accentColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          opt.tag,
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: isSelected ? Colors.white : opt.accentColor,
                          ),
                        ),
                      ),
                      if (isSelected)
                        const Icon(Icons.check_circle_rounded, color: StitchColors.primary, size: 20)
                      else
                        Icon(opt.icon, color: StitchColors.textSecondary, size: 18),
                    ],
                  ),
                  Text(
                    opt.name,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: isSelected ? StitchColors.primary : StitchColors.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    opt.description,
                    style: const TextStyle(fontSize: 10, color: StitchColors.textSecondary, height: 1.25),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildControlsList() {
    final settings = _settings!;
    final biz = _business!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ==========================================
        // 1. TEMPLATE SELECTION & BRAND PALETTE
        // ==========================================
        _sectionHeader(Icons.palette_outlined, '1. Template Style & Brand Palette'),
        AppCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Select Invoice Template:', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: StitchColors.textPrimary)),
                  Text('Swipe to choose', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
                ],
              ),
              const SizedBox(height: 10),
              _buildTemplateGallery(settings),
              const Divider(height: 24),
              const Text('Theme Accent Color:', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: StitchColors.textPrimary)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ..._curatedColors.map((c) {
                    final isSelected = settings.primaryColorHex.toUpperCase() == c['hex']!.toUpperCase();
                    final col = _parseHexColorSafe(c['hex']!);
                    return InkWell(
                      onTap: () {
                        setState(() {
                          _settings = _settings?.copyWith(primaryColorHex: c['hex']!);
                        });
                      },
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: isSelected ? col.withValues(alpha: 0.15) : Colors.transparent,
                          border: Border.all(color: isSelected ? col : StitchColors.outline, width: isSelected ? 2 : 1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(color: col, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 6),
                            Text(c['name']!, style: TextStyle(fontSize: 11.5, fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500)),
                          ],
                        ),
                      ),
                    );
                  }),
                  ActionChip(
                    onPressed: _showCustomHexColorDialog,
                    avatar: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: _parseHexColorSafe(settings.primaryColorHex),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1),
                      ),
                    ),
                    label: const Text('Custom Hex', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                    backgroundColor: StitchColors.surfaceVariant,
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 20),

        // ==========================================
        // 2. BUSINESS DETAILS & BRANDING
        // ==========================================
        _sectionHeader(Icons.business_rounded, '2. Business Details & Header Branding'),
        AppCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Logo and Business Overview
              AppTextField(
                controller: _brandNameController,
                label: 'Brand / Business Name on Invoices',
                hint: 'e.g. Balaji Enterprises, Apex Store',
                icon: Icons.storefront_rounded,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      Container(
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          border: Border.all(color: StitchColors.outline),
                          borderRadius: BorderRadius.circular(10),
                          color: StitchColors.surfaceVariant,
                        ),
                        child: biz.logoPath != null && File(biz.logoPath!).existsSync()
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(9),
                                child: Image.file(
                                  File(biz.logoPath!),
                                  fit: BoxFit.cover,
                                  cacheWidth: 200,
                                  cacheHeight: 200,
                                ),
                              )
                            : const Icon(Icons.storefront_rounded, color: StitchColors.textSecondary, size: 30),
                      ),
                      if (biz.logoPath != null)
                        Positioned(
                          top: -4,
                          right: -4,
                          child: InkWell(
                            onTap: _removeBusinessLogo,
                            child: Container(
                              padding: const EdgeInsets.all(2),
                              decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                              child: const Icon(Icons.close, size: 12, color: Colors.white),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _brandNameController.text.trim().isNotEmpty ? _brandNameController.text.trim() : biz.name,
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                        ),
                        const SizedBox(height: 2),
                        if (biz.displayInvoicePhone.isNotEmpty)
                          Text('📞 ${biz.displayInvoicePhone}', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                        if (biz.displayInvoiceEmail.isNotEmpty)
                          Text('✉️ ${biz.displayInvoiceEmail}', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                        if (biz.gstin != null && biz.gstin!.isNotEmpty)
                          Text('GSTIN: ${biz.gstin}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: StitchColors.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _showEditBusinessDetailsSheet,
                      icon: const Icon(Icons.edit_note_rounded, size: 18),
                      label: const Text('Edit Business Details'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _pickBusinessLogo,
                    icon: const Icon(Icons.upload_file_rounded, size: 16),
                    label: Text(biz.logoPath != null ? 'Change Logo' : 'Upload Logo'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
              const Divider(height: 24),
              // Header Visibility Toggles
              const Text('Invoice Header Fields Visibility:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
              const SizedBox(height: 6),
              _buildCompactToggle('Show Business Address', settings.showAddress, (v) => setState(() => _settings = _settings?.copyWith(showAddress: v))),
              _buildCompactToggle('Show Phone / Mobile No.', settings.showPhone, (v) => setState(() => _settings = _settings?.copyWith(showPhone: v))),
              _buildCompactToggle('Show Email Address', settings.showEmail, (v) => setState(() => _settings = _settings?.copyWith(showEmail: v))),
              _buildCompactToggle('Show GSTIN Number', settings.showGstin, (v) => setState(() => _settings = _settings?.copyWith(showGstin: v))),
              _buildCompactToggle('Show PAN Number', settings.showPan, (v) => setState(() => _settings = _settings?.copyWith(showPan: v))),
              const Divider(height: 20),
              // Logo Placement Selector
              const Text('Logo Alignment:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: StitchColors.textSecondary)),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'left', label: Text('Left'), icon: Icon(Icons.format_align_left_rounded, size: 16)),
                  ButtonSegment(value: 'center', label: Text('Center'), icon: Icon(Icons.format_align_center_rounded, size: 16)),
                  ButtonSegment(value: 'right', label: Text('Right'), icon: Icon(Icons.format_align_right_rounded, size: 16)),
                ],
                selected: {settings.logoPlacement},
                onSelectionChanged: (val) {
                  setState(() {
                    _settings = _settings?.copyWith(logoPlacement: val.first);
                  });
                },
              ),
              const SizedBox(height: 16),
              // Document Title Override
              TextField(
                controller: _titleController,
                onChanged: (_) => setState(() {}),
                decoration: inputDecoration(
                  'Document Title Override',
                  hint: 'TAX INVOICE / BILL OF SUPPLY / ORIGINAL',
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 20),

        // ==========================================
        // 3. ITEM TABLE COLUMN VISIBILITY TOGGLES
        // ==========================================
        _sectionHeader(Icons.table_chart_outlined, '3. Line Items Table Columns'),
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
          child: Column(
            children: [
              _buildCompactToggle('HSN / SAC Code Column', settings.showHsnColumn, (v) => setState(() => _settings = _settings?.copyWith(showHsnColumn: v))),
              const Divider(height: 1),
              _buildCompactToggle('Quantity & Unit (UOM) Column', settings.showUnitColumn, (v) => setState(() => _settings = _settings?.copyWith(showUnitColumn: v))),
              const Divider(height: 1),
              _buildCompactToggle('Discount Column', settings.showDiscountColumn, (v) => setState(() => _settings = _settings?.copyWith(showDiscountColumn: v))),
              const Divider(height: 1),
              _buildCompactToggle('Tax Rate (%) Column', settings.showTaxColumn, (v) => setState(() => _settings = _settings?.copyWith(showTaxColumn: v))),
            ],
          ),
        ),

        const SizedBox(height: 20),

        // ==========================================
        // 4. PARTY & STATUTORY FIELDS
        // ==========================================
        _sectionHeader(Icons.business_center_outlined, '4. Party & Statutory Details'),
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
          child: Column(
            children: [
              _buildCompactToggle('Dedicated "SHIP TO" Address Block', settings.showShipTo, (v) => setState(() => _settings = _settings?.copyWith(showShipTo: v))),
              const Divider(height: 1),
              _buildCompactToggle('Customer PAN Display', settings.showPan, (v) => setState(() => _settings = _settings?.copyWith(showPan: v))),
              const Divider(height: 1),
              _buildCompactToggle('Customer Phone Number', settings.showPhone, (v) => setState(() => _settings = _settings?.copyWith(showPhone: v))),
              const Divider(height: 1),
              _buildCompactToggle('Purchase Order (PO) Details', settings.showPoDetails, (v) => setState(() => _settings = _settings?.copyWith(showPoDetails: v))),
              const Divider(height: 1),
              _buildCompactToggle('Transport & E-Way Bill Strip', settings.showVehicleDetails, (v) => setState(() => _settings = _settings?.copyWith(showVehicleDetails: v))),
            ],
          ),
        ),

        const SizedBox(height: 20),

        // ==========================================
        // 5. BANK DETAILS & UPI PAYMENT QR
        // ==========================================
        _sectionHeader(Icons.account_balance_outlined, '5. Bank Details & UPI Payment QR'),
        AppCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Bank Details & Payment QR Placement:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'left', label: Text('Left Column'), icon: Icon(Icons.align_horizontal_left_rounded, size: 16)),
                  ButtonSegment(value: 'right', label: Text('Right Column'), icon: Icon(Icons.align_horizontal_right_rounded, size: 16)),
                  ButtonSegment(value: 'bottom', label: Text('Full Width'), icon: Icon(Icons.table_rows_rounded, size: 16)),
                ],
                selected: {settings.bankQrPlacement},
                onSelectionChanged: (val) {
                  setState(() {
                    _settings = _settings?.copyWith(bankQrPlacement: val.first);
                  });
                },
              ),
              const SizedBox(height: 6),
              const Text('Choose where Bank Details and UPI QR appear in relation to invoice totals.', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
              const SizedBox(height: 12),
              _buildCompactToggle('Show Bank Account Details', settings.showBankDetails, (v) => setState(() => _settings = _settings?.copyWith(showBankDetails: v))),
              _buildCompactToggle('Show Dynamic NPCI UPI QR Code', settings.showUpiQr, (v) => setState(() => _settings = _settings?.copyWith(showUpiQr: v))),
            ],
          ),
        ),

        const SizedBox(height: 20),

        // ==========================================
        // 6. SIGNATORY, STAMP & DECLARATIONS
        // ==========================================
        _sectionHeader(Icons.dashboard_customize_outlined, '6. Signatory, Stamp & Declarations'),
        AppCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Authorized Signatory Placement:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'right', label: Text('Right Aligned'), icon: Icon(Icons.format_align_right_rounded, size: 16)),
                  ButtonSegment(value: 'left', label: Text('Left Aligned'), icon: Icon(Icons.format_align_left_rounded, size: 16)),
                ],
                selected: {settings.signaturePlacement},
                onSelectionChanged: (val) {
                  setState(() {
                    _settings = _settings?.copyWith(signaturePlacement: val.first);
                  });
                },
              ),
              const SizedBox(height: 10),
              _buildCompactToggle('Show Signatory Container', settings.showSignatureBox, (v) => setState(() => _settings = _settings?.copyWith(showSignatureBox: v))),
              const SizedBox(height: 10),
              // Signature image upload
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 70,
                        height: 44,
                        decoration: BoxDecoration(
                          border: Border.all(color: StitchColors.outline),
                          borderRadius: BorderRadius.circular(8),
                          color: StitchColors.surfaceVariant,
                        ),
                        child: settings.signatureImagePath != null && File(settings.signatureImagePath!).existsSync()
                            ? Image.file(
                                File(settings.signatureImagePath!),
                                fit: BoxFit.contain,
                                cacheWidth: 300,
                                cacheHeight: 150,
                              )
                            : const Center(child: Icon(Icons.draw_rounded, size: 22, color: StitchColors.textSecondary)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Digital Signature Stamp', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                            const SizedBox(height: 2),
                            Text(
                              settings.signatureImagePath != null
                                  ? 'Signature loaded ✓'
                                  : 'Take photo or upload image (with crop tool)',
                              style: TextStyle(
                                fontSize: 11,
                                color: settings.signatureImagePath != null ? StitchColors.success : StitchColors.textSecondary,
                                fontWeight: settings.signatureImagePath != null ? FontWeight.w600 : FontWeight.normal,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (settings.signatureImagePath != null) ...[
                        IconButton(
                          tooltip: 'Remove Signature',
                          onPressed: () {
                            setState(() {
                              _settings = _settings?.copyWith(signatureImagePath: null);
                            });
                            showAppMessage(context, 'Signature removed');
                          },
                          icon: const Icon(Icons.delete_outline_rounded, size: 20, color: StitchColors.error),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _pickSignatureFromCamera,
                          icon: const Icon(Icons.camera_alt_rounded, size: 16),
                          label: const Text('Camera', style: TextStyle(fontSize: 12.5)),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _pickSignatureFromGallery,
                          icon: const Icon(Icons.upload_file_rounded, size: 16),
                          label: const Text('Upload', style: TextStyle(fontSize: 12.5)),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ),
                      if (settings.signatureImagePath != null) ...[
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: _reCropSignature,
                          icon: const Icon(Icons.crop_rounded, size: 16),
                          label: const Text('Crop', style: TextStyle(fontSize: 12.5)),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
              const Divider(height: 24),
              // Terms & Declarations
              const Text('Terms & Declarations Visibility:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
              const SizedBox(height: 6),
              _buildCompactToggle('Show Terms & Conditions', settings.showTerms, (v) => setState(() => _settings = _settings?.copyWith(showTerms: v))),
              _buildCompactToggle('Show Statutory Declaration', settings.showDeclaration, (v) => setState(() => _settings = _settings?.copyWith(showDeclaration: v))),
              _buildCompactToggle('Show HSN/SAC Breakdown Table', settings.showHsnSummaryTable, (v) => setState(() => _settings = _settings?.copyWith(showHsnSummaryTable: v))),
              const SizedBox(height: 14),
              TextField(
                controller: _declarationController,
                maxLines: 3,
                onChanged: (_) => setState(() {}),
                decoration: inputDecoration(
                  'Custom Declaration / Disclaimer Override',
                  hint: 'Leave blank to use default commercial declaration or business terms...',
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: FilledButton.icon(
            onPressed: _saving ? null : _saveSettings,
            icon: _saving
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.check_circle_rounded),
            label: const Text('Save Customization Settings', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            style: FilledButton.styleFrom(
              backgroundColor: StitchColors.primary,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
        const SizedBox(height: 40),
      ],
    );
  }

  Widget _sectionHeader(IconData icon, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: StitchColors.primary),
          const SizedBox(width: 8),
          Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: StitchColors.textPrimary)),
        ],
      ),
    );
  }

  Widget _buildCompactToggle(String title, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile(
      value: value,
      onChanged: onChanged,
      title: Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      dense: true,
      contentPadding: EdgeInsets.zero,
      activeThumbColor: StitchColors.primary,
    );
  }
}

class _InvoiceTemplateOption {
  final String id;
  final String name;
  final String tag;
  final String description;
  final IconData icon;
  final Color accentColor;

  const _InvoiceTemplateOption({
    required this.id,
    required this.name,
    required this.tag,
    required this.description,
    required this.icon,
    required this.accentColor,
  });
}

