import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'sync_engine.dart';

/// Full-screen transfer to and from Billket Cloud. Bills, products, customers
/// and payments travel as little cards along a glowing path between the phone
/// and the cloud; a ring around the cloud fills as changes are saved, with
/// live counts and a step tracker, then a tick when everything is in.
///
/// Used when the user waits for a transfer: the first time a phone moves its
/// business to the cloud (or brings it down after signing in), and when the
/// user taps the cloud badge. Everyday saves happen in the background.
class SyncProgressScreen extends StatefulWidget {
  const SyncProgressScreen({super.key, this.firstTime = false, @visibleForTesting this.autoStart = true});

  /// First transfer on this phone: worded as moving the business to the cloud.
  final bool firstTime;

  /// Tests show the screen without starting a real transfer.
  final bool autoStart;

  /// Opens the screen, runs a full transfer and closes by itself when done.
  static Future<void> run(BuildContext context, {bool firstTime = false}) {
    return Navigator.of(context).push(PageRouteBuilder<void>(
      opaque: true,
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 320),
      reverseTransitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (_, __, ___) => SyncProgressScreen(firstTime: firstTime),
      transitionsBuilder: (_, animation, __, child) {
        final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(scale: Tween(begin: 1.04, end: 1.0).animate(curved), child: child),
        );
      },
    ));
  }

  @override
  State<SyncProgressScreen> createState() => _SyncProgressScreenState();
}

const _indigoDeep = Color(0xFF141A5E);
const _indigo = Color(0xFF2E3192);
const _indigoLight = Color(0xFF4F5BD5);
const _mint = Color(0xFF34D399);

class _SyncProgressScreenState extends State<SyncProgressScreen> with TickerProviderStateMixin {
  /// Drives everything that loops: travelling cards, the path, particles.
  late final AnimationController _loop = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600))..repeat();

  /// Slow breathing glow of the cloud.
  late final AnimationController _breath = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat(reverse: true);

  /// The finishing tick.
  late final AnimationController _tick = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  bool _finished = false;
  Timer? _closeTimer;

  @override
  void initState() {
    super.initState();
    // After the first frame: starting a sync notifies listeners, which must
    // not happen while this screen is being built.
    if (widget.autoStart) WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_run()));
  }

  Future<void> _run() async {
    final sync = SyncEngine.instance;
    setState(() => _finished = false);
    _tick.reset();
    // A background save may be running: let it finish, then run a full one so
    // the numbers on screen belong to this transfer.
    while (sync.syncing) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!mounted) return;
    }
    await sync.syncNow(force: true);
    if (!mounted) return;
    setState(() => _finished = true);
    if (sync.lastError == null) {
      unawaited(_tick.forward());
      _closeTimer = Timer(const Duration(milliseconds: 1900), () {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    _loop.dispose();
    _breath.dispose();
    _tick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncEngine>();
    final failed = _finished && sync.lastError != null;
    final done = _finished && sync.lastError == null;
    final phase = _finished ? (failed ? SyncPhase.failed : SyncPhase.done) : sync.phase;

    final title = switch (phase) {
      SyncPhase.uploading => widget.firstTime ? 'Moving your business to the cloud' : 'Saving to Billket Cloud',
      SyncPhase.downloading => widget.firstTime ? 'Bringing your business to this phone' : 'Getting the latest changes',
      SyncPhase.done => widget.firstTime ? 'Your business is in the cloud' : 'Everything is saved',
      SyncPhase.failed => 'Transfer did not finish',
      _ => 'Connecting to Billket Cloud',
    };
    final detail = switch (phase) {
      SyncPhase.uploading => '${sync.uploadDone} of ${sync.uploadTotal} ${sync.uploadTotal == 1 ? 'record' : 'records'} saved',
      SyncPhase.downloading => sync.downloadDone == 0
          ? 'Checking bills, stock, parties and payments'
          : '${sync.downloadDone} ${sync.downloadDone == 1 ? 'record' : 'records'} received',
      SyncPhase.done => _summary(sync),
      SyncPhase.failed => sync.lastError ?? 'Please try again.',
      _ => 'Making a secure connection',
    };
    final progress = switch (phase) {
      SyncPhase.uploading when sync.uploadTotal > 0 => (sync.uploadDone / sync.uploadTotal).clamp(0.0, 1.0),
      SyncPhase.done => 1.0,
      _ => null,
    };

    return Scaffold(
      backgroundColor: _indigoDeep,
      body: Stack(
        children: [
          // Background: deep gradient with drifting light particles.
          Positioned.fill(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [_indigoDeep, _indigo, Color(0xFF3B47B8)],
                ),
              ),
              child: AnimatedBuilder(
                animation: _loop,
                builder: (context, _) => CustomPaint(painter: _ParticlesPainter(_loop.value)),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
              child: Column(
                children: [
                  Row(
                    children: [
                      const _CloudChip(),
                      const Spacer(),
                      if (_finished)
                        IconButton(
                          tooltip: 'Close',
                          icon: const Icon(Icons.close_rounded, color: Colors.white70),
                          onPressed: () => Navigator.of(context).maybePop(),
                        )
                      else
                        TextButton(
                          onPressed: () => Navigator.of(context).maybePop(),
                          child: const Text('Hide', style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w600)),
                        ),
                    ],
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => AnimatedBuilder(
                        animation: Listenable.merge([_loop, _breath, _tick]),
                        builder: (context, _) => _Scene(
                          size: box.biggest,
                          phase: phase,
                          loop: _loop.value,
                          breath: _breath.value,
                          tick: _tick.value,
                          progress: progress,
                        ),
                      ),
                    ),
                  ),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 280),
                    transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(position: Tween(begin: const Offset(0, 0.15), end: Offset.zero).animate(a), child: child),
                    ),
                    child: Text(
                      title,
                      key: ValueKey(title),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4, height: 1.2),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    detail,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.78), fontSize: 14.5, height: 1.45),
                  ),
                  const SizedBox(height: 18),
                  _Counters(up: sync.uploadDone, down: sync.downloadDone, visible: phase != SyncPhase.connecting && !failed),
                  const SizedBox(height: 18),
                  _Steps(phase: phase, hadUploads: sync.uploadTotal > 0),
                  const SizedBox(height: 20),
                  if (failed)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: const BorderSide(color: Colors.white38),
                              minimumSize: const Size.fromHeight(52),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                            onPressed: () => Navigator.of(context).maybePop(),
                            child: const Text('Close'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: _indigo,
                              minimumSize: const Size.fromHeight(52),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                            onPressed: _run,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('Try again', style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ],
                    )
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(done ? Icons.verified_rounded : Icons.lock_rounded, size: 14, color: Colors.white.withValues(alpha: 0.6)),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            done ? 'Closing…' : 'Encrypted connection · keep the app open',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _summary(SyncEngine sync) {
    final up = sync.lastPushedCount, down = sync.lastPulledCount;
    if (up == 0 && down == 0) return 'Everything was already up to date.';
    final parts = [
      if (up > 0) '$up ${up == 1 ? 'record' : 'records'} saved',
      if (down > 0) '$down received from your other devices',
    ];
    return '${parts.join(' · ')}.';
  }
}

/// "Billket Cloud" label at the top.
class _CloudChip extends StatelessWidget {
  const _CloudChip();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_rounded, size: 15, color: Colors.white),
          SizedBox(width: 6),
          Text('Billket Cloud', style: TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

/// Kinds of record shown travelling: each a small card with its own colour.
class _Kind {
  const _Kind(this.icon, this.label, this.color);
  final IconData icon;
  final String label;
  final Color color;
}

const _kinds = [
  _Kind(Icons.receipt_long_rounded, 'Bill', Color(0xFF4F5BD5)),
  _Kind(Icons.inventory_2_rounded, 'Stock', Color(0xFFF59E0B)),
  _Kind(Icons.person_rounded, 'Party', Color(0xFF10B981)),
  _Kind(Icons.currency_rupee_rounded, 'Payment', Color(0xFFEC4899)),
  _Kind(Icons.description_rounded, 'GST', Color(0xFF0EA5E9)),
];

/// Phone at the bottom, cloud at the top, record cards on a curved path.
class _Scene extends StatelessWidget {
  const _Scene({
    required this.size,
    required this.phase,
    required this.loop,
    required this.breath,
    required this.tick,
    required this.progress,
  });

  final Size size;
  final SyncPhase phase;
  final double loop;
  final double breath;
  final double tick;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final w = size.width, h = size.height;
    final cloudR = math.min(66.0, h * 0.16);
    final cloudC = Offset(w / 2, cloudR + 18);
    const phoneW = 74.0, phoneH = 116.0;
    final phoneTop = h - phoneH - 4;
    final phoneC = Offset(w / 2, phoneTop + phoneH / 2);
    // Path from the phone's top to the cloud's bottom, bowing to the side.
    final start = Offset(phoneC.dx, phoneTop - 6);
    final end = Offset(cloudC.dx, cloudC.dy + cloudR + 6);
    final ctrl1 = Offset(w / 2 + w * 0.34, start.dy - (start.dy - end.dy) * 0.25);
    final ctrl2 = Offset(w / 2 - w * 0.34, end.dy + (start.dy - end.dy) * 0.25);
    Offset at(double t) {
      final u = 1 - t;
      return start * (u * u * u) + ctrl1 * (3 * u * u * t) + ctrl2 * (3 * u * t * t) + end * (t * t * t);
    }

    final moving = phase == SyncPhase.uploading || phase == SyncPhase.downloading;
    final down = phase == SyncPhase.downloading;
    final done = phase == SyncPhase.done;
    final failed = phase == SyncPhase.failed;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Path with flowing dashes.
        Positioned.fill(
          child: CustomPaint(
            painter: _PathPainter(
              start: start,
              ctrl1: ctrl1,
              ctrl2: ctrl2,
              end: end,
              flow: down ? loop : 1 - loop,
              active: moving || phase == SyncPhase.connecting,
              done: done,
            ),
          ),
        ),
        // Cloud with progress ring.
        Positioned(
          left: cloudC.dx - cloudR - 22,
          top: cloudC.dy - cloudR - 22,
          width: (cloudR + 22) * 2,
          height: (cloudR + 22) * 2,
          child: CustomPaint(
            painter: _RingPainter(progress: progress, spin: loop, breath: breath, done: done, failed: failed),
            child: Center(
              child: Container(
                width: cloudR * 2,
                height: cloudR * 2,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      Colors.white.withValues(alpha: 0.22 + 0.08 * breath),
                      Colors.white.withValues(alpha: 0.06),
                    ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: (done ? _mint : _indigoLight).withValues(alpha: 0.35 + 0.25 * breath),
                      blurRadius: 40 + 24 * breath,
                      spreadRadius: 2,
                    ),
                  ],
                ),
                child: Center(
                  child: done
                      ? Transform.scale(
                          scale: Curves.elasticOut.transform(tick.clamp(0.0, 1.0)),
                          child: Container(
                            width: cloudR * 1.1,
                            height: cloudR * 1.1,
                            decoration: const BoxDecoration(shape: BoxShape.circle, color: _mint),
                            child: Icon(Icons.check_rounded, size: cloudR * 0.8, color: Colors.white),
                          ),
                        )
                      : failed
                          ? Icon(Icons.cloud_off_rounded, size: cloudR * 0.95, color: Colors.white)
                          : progress != null
                              ? Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.cloud_upload_rounded, size: cloudR * 0.62, color: Colors.white),
                                    Text('${(progress! * 100).round()}%',
                                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
                                  ],
                                )
                              : Icon(down ? Icons.cloud_download_rounded : Icons.cloud_rounded, size: cloudR * 0.95, color: Colors.white),
                ),
              ),
            ),
          ),
        ),
        // Record cards travelling along the path.
        if (moving)
          for (var i = 0; i < 5; i++)
            Builder(builder: (context) {
              final t0 = (loop + i / 5) % 1.0;
              final t = down ? t0 : 1 - t0; // position on the path, 0 = phone
              final p = at(Curves.easeInOut.transform(t));
              final edge = math.sin(t0 * math.pi); // fade in/out at the ends
              final scale = 0.7 + 0.35 * edge;
              final kind = _kinds[i % _kinds.length];
              return Positioned(
                left: p.dx - 30,
                top: p.dy - 22,
                child: Opacity(
                  opacity: edge.clamp(0.0, 1.0),
                  child: Transform.rotate(
                    angle: math.sin((t0 + i) * math.pi * 2) * 0.12,
                    child: Transform.scale(scale: scale, child: _RecordCard(kind: kind)),
                  ),
                ),
              );
            }),
        // Phone with a list of records that light up as they go.
        Positioned(
          left: phoneC.dx - phoneW / 2,
          top: phoneTop,
          width: phoneW,
          height: phoneH,
          child: _Phone(loop: loop, active: moving, done: done),
        ),
      ],
    );
  }
}

class _RecordCard extends StatelessWidget {
  const _RecordCard({required this.kind});
  final _Kind kind;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 60,
      height: 44,
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.25), blurRadius: 14, offset: const Offset(0, 6))],
      ),
      child: Row(
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(color: kind.color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(6)),
            child: Icon(kind.icon, size: 13, color: kind.color),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(kind.label,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    style: const TextStyle(fontSize: 8.5, fontWeight: FontWeight.w800, color: Color(0xFF1D2939))),
                const SizedBox(height: 3),
                Container(height: 3, width: 22, decoration: BoxDecoration(color: const Color(0xFFD0D5DD), borderRadius: BorderRadius.circular(3))),
                const SizedBox(height: 2),
                Container(height: 3, width: 14, decoration: BoxDecoration(color: const Color(0xFFE4E7EC), borderRadius: BorderRadius.circular(3))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Phone extends StatelessWidget {
  const _Phone({required this.loop, required this.active, required this.done});
  final double loop;
  final bool active;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final lit = (loop * 4).floor() % 4;
    return Container(
      padding: const EdgeInsets.fromLTRB(7, 12, 7, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0F1446),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.55), width: 2.4),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.3), blurRadius: 24, offset: const Offset(0, 12))],
      ),
      child: Column(
        children: [
          for (var i = 0; i < 4; i++)
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                margin: const EdgeInsets.symmetric(vertical: 2.5),
                decoration: BoxDecoration(
                  color: done
                      ? _mint.withValues(alpha: 0.85)
                      : active && i == lit
                          ? Colors.white.withValues(alpha: 0.9)
                          : Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(5),
                ),
              ),
            ),
          const SizedBox(height: 4),
          Container(width: 18, height: 3, decoration: BoxDecoration(color: Colors.white38, borderRadius: BorderRadius.circular(3))),
        ],
      ),
    );
  }
}

/// Live "↑ saved / ↓ received" counters.
class _Counters extends StatelessWidget {
  const _Counters({required this.up, required this.down, required this.visible});
  final int up;
  final int down;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: const Duration(milliseconds: 250),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _counter(Icons.north_rounded, up, 'saved'),
            const SizedBox(width: 10),
            _counter(Icons.south_rounded, down, 'received'),
          ],
        ),
      ),
    );
  }

  Widget _counter(IconData icon, int value, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: Colors.white70),
          const SizedBox(width: 6),
          TweenAnimationBuilder<double>(
            tween: Tween(end: value.toDouble()),
            duration: const Duration(milliseconds: 400),
            builder: (context, v, _) => Text('${v.round()}',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14, fontFeatures: [FontFeature.tabularFigures()])),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12.5)),
        ],
      ),
    );
  }
}

/// Connect → Save → Receive → Done.
class _Steps extends StatelessWidget {
  const _Steps({required this.phase, required this.hadUploads});
  final SyncPhase phase;
  final bool hadUploads;

  @override
  Widget build(BuildContext context) {
    const labels = ['Connect', 'Save', 'Receive', 'Done'];
    final current = switch (phase) {
      SyncPhase.connecting || SyncPhase.idle => 0,
      SyncPhase.uploading => 1,
      SyncPhase.downloading => 2,
      SyncPhase.done => 4,
      SyncPhase.failed => -1,
    };
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0)
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                height: 2,
                margin: const EdgeInsets.only(bottom: 18),
                color: i <= current ? Colors.white : Colors.white.withValues(alpha: 0.2),
              ),
            ),
          _step(labels[i], done: i < current || current == 4, active: i == current),
        ],
      ],
    );
  }

  Widget _step(String label, {required bool done, required bool active}) {
    return Column(
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: done ? _mint : active ? Colors.white : Colors.transparent,
            border: Border.all(color: done ? _mint : Colors.white.withValues(alpha: active ? 1 : 0.35), width: 2),
          ),
          child: done
              ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
              : active
                  ? const Padding(
                      padding: EdgeInsets.all(4),
                      child: CircularProgressIndicator(strokeWidth: 2, color: _indigo),
                    )
                  : null,
        ),
        const SizedBox(height: 6),
        Text(label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: Colors.white.withValues(alpha: active || done ? 0.95 : 0.5),
            )),
      ],
    );
  }
}

class _PathPainter extends CustomPainter {
  const _PathPainter({
    required this.start,
    required this.ctrl1,
    required this.ctrl2,
    required this.end,
    required this.flow,
    required this.active,
    required this.done,
  });

  final Offset start, ctrl1, ctrl2, end;
  final double flow;
  final bool active;
  final bool done;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(start.dx, start.dy)
      ..cubicTo(ctrl1.dx, ctrl1.dy, ctrl2.dx, ctrl2.dy, end.dx, end.dy);
    // Soft glow under the path.
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10
        ..color = (done ? _mint : _indigoLight).withValues(alpha: active || done ? 0.18 : 0.08)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    // Flowing dashes.
    final dash = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withValues(alpha: active ? 0.55 : 0.22);
    const on = 6.0, gap = 9.0;
    for (final metric in path.computeMetrics()) {
      var d = flow * (on + gap);
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, math.min(d + on, metric.length)), dash);
        d += on + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_PathPainter old) => old.flow != flow || old.active != active || old.done != done || old.start != start;
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.progress, required this.spin, required this.breath, required this.done, required this.failed});

  final double? progress;
  final double spin;
  final double breath;
  final bool done;
  final bool failed;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 8;
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = Colors.white.withValues(alpha: 0.12);
    canvas.drawCircle(c, r, track);
    if (failed) return;
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = done ? _mint : Colors.white;
    final rect = Rect.fromCircle(center: c, radius: r);
    if (done) {
      canvas.drawArc(rect, -math.pi / 2, math.pi * 2, false, arc);
    } else if (progress != null) {
      canvas.drawArc(rect, -math.pi / 2, math.max(0.02, progress!) * math.pi * 2, false, arc);
    } else {
      // Unknown length: a sweeping arc.
      canvas.drawArc(rect, spin * math.pi * 2 - math.pi / 2, math.pi * (0.45 + 0.2 * breath), false, arc);
    }
    // Orbiting spark.
    if (!done) {
      final a = spin * math.pi * 2 * 1.5;
      final p = c + Offset(math.cos(a), math.sin(a)) * (r + 10);
      canvas.drawCircle(p, 3, Paint()..color = Colors.white.withValues(alpha: 0.85));
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.spin != spin || old.breath != breath || old.done != done || old.failed != failed;
}

/// Small light points drifting upwards in the background.
class _ParticlesPainter extends CustomPainter {
  const _ParticlesPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(7);
    final paint = Paint();
    for (var i = 0; i < 28; i++) {
      final x = rnd.nextDouble() * size.width;
      final speed = 0.3 + rnd.nextDouble() * 0.7;
      final y0 = rnd.nextDouble();
      final y = ((y0 - t * speed) % 1.0) * size.height;
      final r = 0.8 + rnd.nextDouble() * 1.8;
      paint.color = Colors.white.withValues(alpha: 0.05 + rnd.nextDouble() * 0.12);
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  @override
  bool shouldRepaint(_ParticlesPainter old) => old.t != t;
}
