import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/widgets.dart';
import 'app_navigator.dart';

/// One place where every caught failure goes, so nothing fails silently.
///
/// * Every report is printed to the debug log and kept in a small list on the
///   phone (the last 200, kept across restarts), shown in Sync status →
///   "Problems".
/// * `show: true` also tells the shopkeeper on screen, for failures they must
///   know about (a save or sync that did not happen). Repeats of the same
///   message within 30 s are shown once.
class ErrorReporter extends ChangeNotifier {
  ErrorReporter._();
  static final ErrorReporter instance = ErrorReporter._();

  static const _kLog = 'app.error_log';
  static const _max = 200;
  final List<AppProblem> _problems = [];
  bool _loaded = false;
  final Map<String, DateTime> _lastShown = {};

  List<AppProblem> get problems => List.unmodifiable(_problems.reversed);

  /// Records a failure. [where] says what was being done ("Sync: upload").
  /// [message] is the plain-language text shown to the shopkeeper.
  static void report(
    Object error, {
    StackTrace? stack,
    required String where,
    String? message,
    bool show = false,
  }) {
    instance._add(error, stack, where, message, show);
  }

  /// For an expected, harmless outcome (e.g. "column already exists"): only
  /// written to the debug log, never shown or kept.
  static void note(Object error, {required String where}) {
    debugPrint('[$where] (expected) $error');
  }

  /// Database upgrade steps: "column already exists" is expected on every
  /// start; anything else is a real failure and is recorded.
  static void migration(Object error, {required String where}) {
    final t = error.toString().toLowerCase();
    if (t.contains('duplicate column') || t.contains('already exists')) {
      note(error, where: where);
    } else {
      report(error, where: where);
    }
  }

  void _add(Object error, StackTrace? stack, String where, String? message, bool show) {
    final text = error.toString();
    debugPrint('[ERROR][$where] $text');
    // Also reported to Sentry when crash reporting is switched on (release builds only); a no-op otherwise.
    if (Sentry.isEnabled) {
      Sentry.captureException(error, stackTrace: stack, withScope: (scope) => scope.setTag('where', where));
    }
    if (stack != null) debugPrint(stack.toString().split('\n').take(6).join('\n'));
    _problems.add(AppProblem(DateTime.now(), where, message ?? _plain(text)));
    if (_problems.length > _max) _problems.removeRange(0, _problems.length - _max);
    notifyListeners();
    _persist();
    if (show) _showOnScreen(message ?? '$where failed: ${_plain(text)}');
  }

  static String _plain(String text) {
    final t = text.replaceFirst(RegExp(r'^(Exception|Error|StateError|FormatException|DatabaseException)[:(]\s*'), '');
    return t.length > 220 ? '${t.substring(0, 220)}…' : t;
  }

  void _showOnScreen(String message) {
    final now = DateTime.now();
    final last = _lastShown[message];
    if (last != null && now.difference(last).inSeconds < 30) return;
    _lastShown[message] = now;
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = appNavigatorKey.currentContext;
      if (c != null) showAppMessage(c, message, error: true);
    });
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kLog);
      if (raw == null) return;
      for (final m in (jsonDecode(raw) as List).whereType<Map>()) {
        _problems.add(AppProblem(
          DateTime.tryParse(m['at']?.toString() ?? '') ?? DateTime.now(),
          m['where']?.toString() ?? '',
          m['message']?.toString() ?? '',
        ));
      }
    } catch (e) {
      debugPrint('[ErrorReporter] could not read the saved problem list: $e');
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kLog,
        jsonEncode(_problems
            .map((p) => {'at': p.at.toIso8601String(), 'where': p.where, 'message': p.message})
            .toList()),
      );
    } catch (e) {
      debugPrint('[ErrorReporter] could not save the problem list: $e');
    }
  }

  Future<void> clear() async {
    _problems.clear();
    notifyListeners();
    await _persist();
  }
}

class AppProblem {
  AppProblem(this.at, this.where, this.message);
  final DateTime at;
  final String where;
  final String message;
}
