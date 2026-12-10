import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../sync/sync_engine.dart';
import 'connection_monitor.dart';

/// Covers the whole app (every screen, dialog and sheet) while there is no
/// connection to Billket Cloud. Billket works online only, so nothing can be
/// viewed or changed until the connection is back; it lets the user in again
/// by itself.
class NoInternetGate extends StatelessWidget {
  const NoInternetGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final online = context.select<ConnectionMonitor, bool>((m) => m.online);
    return Stack(
      children: [
        // The app stays underneath (a bill being typed is kept) but cannot be used.
        ExcludeSemantics(excluding: !online, child: AbsorbPointer(absorbing: !online, child: child)),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: online,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: online ? const SizedBox.shrink() : const NoInternetScreen(),
            ),
          ),
        ),
      ],
    );
  }
}

class NoInternetScreen extends StatefulWidget {
  const NoInternetScreen({super.key});

  @override
  State<NoInternetScreen> createState() => _NoInternetScreenState();
}

class _NoInternetScreenState extends State<NoInternetScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _wave = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final monitor = context.watch<ConnectionMonitor>();
    final waiting = context.select<SyncEngine, int>((s) => s.pendingCount);
    return Material(
      color: const Color(0xFFF7F8FC),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 24, 28, 28),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 220,
                      height: 220,
                      child: AnimatedBuilder(
                        animation: _wave,
                        builder: (context, _) => CustomPaint(
                          painter: _RipplePainter(_wave.value),
                          child: Center(
                            child: Container(
                              width: 104,
                              height: 104,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: const LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [Color(0xFF2E3192), Color(0xFF4F5BD5)],
                                ),
                                boxShadow: [
                                  BoxShadow(color: const Color(0xFF2E3192).withValues(alpha: 0.28), blurRadius: 30, offset: const Offset(0, 14)),
                                ],
                              ),
                              child: const Icon(Icons.wifi_off_rounded, size: 48, color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      monitor.noNetwork ? 'No internet connection' : 'Can’t reach Billket',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Color(0xFF101828), letterSpacing: -0.3),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      monitor.noNetwork
                          ? 'Billket requires an internet connection. Turn on Wi-Fi or mobile data to continue.'
                          : 'Your phone is connected, but Billket isn’t answering. Your internet may not be working, '
                              'or Billket may be down for a moment. Nothing can be saved until it is back.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15, height: 1.5, color: Color(0xFF475467)),
                    ),
                    if (waiting > 0) ...[
                      const SizedBox(height: 18),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEFF4FF),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFC7D7FE)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.cloud_upload_outlined, size: 18, color: Color(0xFF2E3192)),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                '$waiting ${waiting == 1 ? 'change is' : 'changes are'} ready and will be saved the moment you are back online.',
                                style: const TextStyle(fontSize: 13, color: Color(0xFF2E3192), height: 1.35),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 28),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF2E3192),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        onPressed: monitor.checking ? null : () => monitor.check(),
                        icon: monitor.checking
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                            : const Icon(Icons.refresh_rounded),
                        label: Text(monitor.checking ? 'Checking…' : 'Try again',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _Dot(animation: _wave),
                        const SizedBox(width: 8),
                        const Flexible(
                          child: Text('Reconnecting automatically',
                              overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: Color(0xFF667085))),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Dot extends AnimatedWidget {
  const _Dot({required Animation<double> animation}) : super(listenable: animation);

  @override
  Widget build(BuildContext context) {
    final t = (listenable as Animation<double>).value;
    return Opacity(
      opacity: 0.35 + 0.65 * (0.5 + 0.5 * math.sin(t * math.pi * 4)),
      child: Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFFF79009), shape: BoxShape.circle)),
    );
  }
}

/// Soft rings spreading out from the icon, like a signal searching.
class _RipplePainter extends CustomPainter {
  const _RipplePainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final maxR = size.shortestSide / 2;
    for (var i = 0; i < 3; i++) {
      final p = (t + i / 3) % 1.0;
      final r = 52 + (maxR - 52) * p;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFF2E3192).withValues(alpha: (1 - p) * 0.22);
      canvas.drawCircle(center, r, paint);
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.t != t;
}
