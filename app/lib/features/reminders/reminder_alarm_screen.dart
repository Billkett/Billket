import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/due_alerts.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';

/// Full-screen, alarm-clock style page shown when a reminder notification is
/// tapped (whether the app was closed or open).
class ReminderAlarmScreen extends StatefulWidget {
  const ReminderAlarmScreen({super.key, required this.title, required this.lines});

  final String title;
  final List<String> lines;

  @override
  State<ReminderAlarmScreen> createState() => _ReminderAlarmScreenState();
}

class _ReminderAlarmScreenState extends State<ReminderAlarmScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);
  late DateTime _now = DateTime.now();
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  String get _time {
    final h = _now.hour % 12 == 0 ? 12 : _now.hour % 12;
    final m = _now.minute.toString().padLeft(2, '0');
    return '$h:$m ${_now.hour < 12 ? 'AM' : 'PM'}';
  }

  Future<void> _viewAll() async {
    final session = Repository.instance.session;
    final bizId = session.businessId;
    if (bizId == null || session.locked) {
      Navigator.of(context).pop();
      return;
    }
    final repo = Repository.instance;
    final items = buildDueAlertItems(
      expiring: await repo.nearExpiryProducts(bizId, daysThreshold: kDueAlertDays),
      dueBills: await repo.invoicesDueSoon(bizId, days: kDueAlertDays),
    );
    if (!mounted) return;
    final nav = Navigator.of(context);
    nav.pop();
    if (items.isNotEmpty) {
      await showDialog<void>(context: nav.context, builder: (_) => DueAlertsDialog(items: items));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Details stay hidden behind the app lock.
    final hidden = Repository.instance.session.locked;
    final lines = hidden ? const <String>[] : widget.lines;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF1E1B4B), StitchColors.primary, Color(0xFF4F46E5)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
            child: Column(
              children: [
                Text(_time,
                    style: const TextStyle(color: Colors.white, fontSize: 46, fontWeight: FontWeight.w300, letterSpacing: 1)),
                const SizedBox(height: 4),
                Text('Billket reminder', style: TextStyle(color: Colors.white.withValues(alpha: 0.75), fontSize: 14)),
                const SizedBox(height: 32),
                ScaleTransition(
                  scale: Tween(begin: 0.92, end: 1.08).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
                  child: Container(
                    width: 118,
                    height: 118,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.14),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.35), width: 2),
                    ),
                    child: const Icon(Icons.alarm_rounded, color: Colors.white, size: 60),
                  ),
                ),
                const SizedBox(height: 26),
                Text(widget.title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800, height: 1.3)),
                const SizedBox(height: 18),
                Expanded(
                  child: hidden
                      ? Center(
                          child: Text('Unlock Billket to see the details.',
                              style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 14)),
                        )
                      : ListView.separated(
                          itemCount: lines.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, i) => Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  lines[i].contains('expire') ? Icons.inventory_2_rounded : Icons.currency_rupee_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(lines[i],
                                      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
                                ),
                              ],
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const Key('alarm_view'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: StitchColors.primary,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  onPressed: _viewAll,
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: const Text('Open reminders', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                ),
                const SizedBox(height: 10),
                TextButton(
                  key: const Key('alarm_dismiss'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text('Dismiss',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
