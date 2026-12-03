import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/stitch_theme.dart';

/// A heads-up notification that slides in from the top of the screen, in the
/// app's own style. It never blocks the screen: it hides by itself, can be
/// swiped away, and opens the details only when tapped.
class InAppNotice {
  InAppNotice._();

  static OverlayEntry? _current;
  static Timer? _timer;

  static bool get isShowing => _current != null;

  static void show(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String message,
    Color color = StitchColors.primary,
    String actionLabel = 'View',
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 8),
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    hide();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _NoticeBanner(
        key: const Key('in_app_notice'),
        icon: icon,
        color: color,
        title: title,
        message: message,
        actionLabel: actionLabel,
        onAction: onAction == null
            ? null
            : () {
                hide();
                onAction();
              },
        onClose: hide,
      ),
    );
    _current = entry;
    overlay.insert(entry);
    _timer = Timer(duration, hide);
  }

  static void hide() {
    _timer?.cancel();
    _timer = null;
    final e = _current;
    _current = null;
    if (e != null && e.mounted) e.remove();
  }
}

class _NoticeBanner extends StatefulWidget {
  const _NoticeBanner({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    required this.onClose,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onClose;

  @override
  State<_NoticeBanner> createState() => _NoticeBannerState();
}

class _NoticeBannerState extends State<_NoticeBanner> with SingleTickerProviderStateMixin {
  late final AnimationController _anim =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 320))..forward();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top + 8;
    return Positioned(
      top: top,
      left: 12,
      right: 12,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, -1.4), end: Offset.zero)
            .animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic)),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Dismissible(
              key: const Key('in_app_notice_swipe'),
              direction: DismissDirection.up,
              onDismissed: (_) => widget.onClose(),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: widget.onAction,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: StitchColors.outline),
                      boxShadow: [
                        BoxShadow(
                          color: StitchColors.primary.withValues(alpha: 0.16),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [widget.color, Color.lerp(widget.color, Colors.white, 0.25)!],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(widget.icon, color: Colors.white, size: 22),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 14.5, fontWeight: FontWeight.w800, color: StitchColors.textPrimary)),
                              const SizedBox(height: 2),
                              Text(widget.message,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5, color: StitchColors.textSecondary, height: 1.3)),
                            ],
                          ),
                        ),
                        if (widget.onAction != null)
                          TextButton(
                            key: const Key('in_app_notice_action'),
                            onPressed: widget.onAction,
                            style: TextButton.styleFrom(
                              foregroundColor: StitchColors.primary,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            child: Text(widget.actionLabel, style: const TextStyle(fontWeight: FontWeight.w800)),
                          ),
                        IconButton(
                          key: const Key('in_app_notice_close'),
                          tooltip: 'Dismiss',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close_rounded, size: 18, color: StitchColors.textTertiary),
                          onPressed: widget.onClose,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
