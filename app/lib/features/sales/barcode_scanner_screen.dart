import 'package:flutter/material.dart';
import '../../core/barcode_match.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/session.dart';
import '../../core/permission_service.dart';
import '../../core/physical_barcode_scanner.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../core/subscription_service.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../inventory/product_form.dart';
import 'hardware_scanner_dialog.dart';

/// Camera barcode scanner for rapid counter POS item lookup.
/// What the scanner does with a code.
enum BarcodeScanMode {
  /// Billing: look the code up and return the matching product (or offer to
  /// add a new one).
  findProduct,

  /// Filling a barcode field (e.g. Add product): return the scanned code as a
  /// String straight away. No lookup, no "Unrecognized barcode" sheet, so it
  /// can never loop back into another Add product form.
  captureCode,
}

class BarcodeScannerScreen extends StatefulWidget {
  const BarcodeScannerScreen({super.key, this.mode = BarcodeScanMode.findProduct});

  final BarcodeScanMode mode;

  @override
  State<BarcodeScannerScreen> createState() => _BarcodeScannerScreenState();
}

class _BarcodeScannerScreenState extends State<BarcodeScannerScreen>
    with SingleTickerProviderStateMixin {
  late final MobileScannerController _controller;
  late final AnimationController _animController;
  final TextEditingController _manualInputController = TextEditingController();
  bool _isProcessing = false;
  bool _torchOn = false;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      facing: CameraFacing.back,
      torchEnabled: false,
    );
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!SubscriptionService.instance.canAccessBarcode && mounted) {
        Navigator.pop(context);
        UpgradePaywallSheet.show(
          context,
          featureName: 'Barcode Scanning & Management',
          description: 'Camera barcode scanning and POS barcode guns are available on Silver and higher plans.',
          requiredTier: SubscriptionTier.silver,
          bulletPoints: const [
            'Scan barcodes with camera & hardware scanner',
            'Fast retail POS billing',
            'Stock tracking with Barcode/SKU',
            'Batch & expiry date management',
          ],
        );
      }
    });
  }

  @override
  void dispose() {
    _animController.dispose();
    _controller.dispose();
    _manualInputController.dispose();
    super.dispose();
  }

  Future<void> _handleBarcode(String rawCode) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);

    // Audio click & haptic feedback for real POS hardware feel
    SystemSound.play(SystemSoundType.click);
    HapticFeedback.mediumImpact();

    final cleanCode = rawCode.trim();
    if (widget.mode == BarcodeScanMode.captureCode) {
      if (cleanCode.isEmpty) {
        setState(() => _isProcessing = false);
        return;
      }
      Navigator.pop(context, cleanCode);
      return;
    }
    final session = context.read<Session>();
    final bizId = session.businessId;

    if (bizId == null) {
      setState(() => _isProcessing = false);
      return;
    }

    try {
      final all = await Repository.instance.products(bizId);
      final Product? found = BarcodeMatch.find(all, cleanCode);

      if (!mounted) return;

      if (found != null) {
        // Product matched
        Navigator.pop(context, found);
      } else {
        // Unrecognized barcode — offer quick product registration
        await _showNotFoundSheet(cleanCode);
        if (mounted) setState(() => _isProcessing = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _showNotFoundSheet(String code) async {
    await showModalBottomSheet<void>(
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
                'No product in your catalogue matches code "$code".',
                style: const TextStyle(
                  fontSize: 13.5,
                  color: StitchColors.textSecondary,
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Scan Again'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add Product'),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _registerNewWithBarcode(code);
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

  Future<void> _registerNewWithBarcode(String code) async {
    final session = context.read<Session>();
    final bizId = session.businessId!;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => ProductFormSheet(
        businessId: bizId,
        initialBarcode: code,
        onSaved: () async {},
        onSavedProduct: (newProd) {
          Navigator.pop(ctx);
          if (mounted) {
            Navigator.pop(context, newProd);
          }
        },
      ),
    );
  }

  void _manualSearch() {
    final code = _manualInputController.text.trim();
    if (code.isNotEmpty) {
      _handleBarcode(code);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          widget.mode == BarcodeScanMode.captureCode ? 'Scan barcode for this product' : 'Barcode Scanner',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 18,
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Physical Scanner (USB/Bluetooth)',
            icon: const Icon(Icons.qr_code_scanner_rounded, color: Colors.white),
            onPressed: () => HardwareScannerDialog.show(context),
          ),
          IconButton(
            tooltip: 'Toggle Flashlight',
            icon: Icon(
              _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
              color: _torchOn ? Colors.amber : Colors.white,
            ),
            onPressed: () async {
              await _controller.toggleTorch();
              if (!mounted) return;
              setState(() => _torchOn = !_torchOn);
            },
          ),
          IconButton(
            tooltip: 'Switch Camera',
            icon: const Icon(Icons.cameraswitch_rounded, color: Colors.white),
            onPressed: () => _controller.switchCamera(),
          ),
        ],
      ),
      body: PhysicalBarcodeScannerListener(
        onBarcodeScanned: (code) => _handleBarcode(code),
        child: Stack(
          children: [
            // Live Camera Stream
            MobileScanner(
              controller: _controller,
              errorBuilder: (context, error, child) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.videocam_off_rounded, color: Colors.white70, size: 52),
                        const SizedBox(height: 14),
                        Text(
                          error.errorCode == MobileScannerErrorCode.permissionDenied
                              ? 'Camera Permission Required'
                              : 'Camera Error: ${error.errorCode.name}',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          error.errorCode == MobileScannerErrorCode.permissionDenied
                              ? 'Please allow camera permission in phone Settings to scan product barcodes.'
                              : (error.errorDetails?.message ?? 'Could not start camera feed.'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                        const SizedBox(height: 16),
                        if (error.errorCode == MobileScannerErrorCode.permissionDenied) ...[
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: StitchColors.primary),
                            icon: const Icon(Icons.security_rounded, size: 18),
                            label: const Text('Grant Camera Permission'),
                            onPressed: () async {
                              final granted = await PermissionService.requestCameraPermission(context);
                              if (granted) _controller.start();
                            },
                          ),
                          const SizedBox(height: 10),
                        ],
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry Camera'),
                          onPressed: () => _controller.start(),
                        ),
                      ],
                    ),
                  ),
                );
              },
              onDetect: (capture) {
                final barcodes = capture.barcodes;
                for (final b in barcodes) {
                  if (b.rawValue != null && b.rawValue!.isNotEmpty) {
                    _handleBarcode(b.rawValue!);
                    break;
                  }
                }
              },
            ),

            // Reticle Overlay
            Positioned.fill(
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    color: Colors.black.withValues(alpha: 0.6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.crop_free_rounded, color: Colors.white70, size: 18),
                            SizedBox(width: 8),
                            Text(
                              'Align barcode within frame',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        GestureDetector(
                          onTap: () => HardwareScannerDialog.show(context),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.usb_rounded, color: Color(0xFF4ADE80), size: 14),
                                SizedBox(width: 4),
                                Icon(Icons.bluetooth_rounded, color: Color(0xFF60A5FA), size: 14),
                                SizedBox(width: 6),
                                Text(
                                  'Physical Scanner Ready (USB / Bluetooth)',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const Spacer(),
                // Centered Viewfinder Window
                Center(
                  child: SizedBox(
                    width: 270,
                    height: 200,
                    child: Stack(
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            border: Border.all(color: StitchColors.primary, width: 2),
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        // Animated Scanning Line
                        AnimatedBuilder(
                          animation: _animController,
                          builder: (context, child) {
                            return Positioned(
                              top: _animController.value * 180 + 10,
                              left: 10,
                              right: 10,
                              child: Container(
                                height: 2,
                                decoration: BoxDecoration(
                                  color: StitchColors.primary,
                                  boxShadow: [
                                    BoxShadow(
                                      color: StitchColors.primary.withValues(alpha: 0.8),
                                      blurRadius: 8,
                                      spreadRadius: 2,
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),

                // Manual Input Fallback Dock
                Container(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    14,
                    16,
                    MediaQuery.of(context).padding.bottom + 14,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.85),
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _manualInputController,
                          style: const TextStyle(color: Colors.white),
                          keyboardType: TextInputType.text,
                          decoration: InputDecoration(
                            hintText: widget.mode == BarcodeScanMode.captureCode ? 'Or type the barcode' : 'Enter barcode or SKU manually',
                            hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
                            prefixIcon: const Icon(Icons.keyboard_outlined, color: Colors.white70, size: 20),
                            isDense: true,
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.12),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                          ),
                          onSubmitted: (_) => _manualSearch(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _manualSearch,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        child: const Text('Add'),
                      ),
                    ],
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
