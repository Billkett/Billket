import 'package:shared_preferences/shared_preferences.dart';

/// Wrong-attempt limit for anything that unlocks the app or a login on this
/// phone (app PIN, staff PIN, OTP): 3 wrong tries lock it for 30 minutes.
/// The lock is stored on the phone, so closing and reopening the app does not
/// reset it. The server applies the same rule to OTP and password logins.
class LoginGuard {
  LoginGuard._();

  static const int maxAttempts = 3;
  static const Duration lockDuration = Duration(minutes: 30);

  /// The owner's superuser number and the Google Play reviewer account are
  /// never locked (a typo must not block the owner or the Play review).
  static bool isExempt(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    final last10 = digits.length > 10 ? digits.substring(digits.length - 10) : digits;
    return digits == '999999999' || last10 == '9999999999';
  }

  static String _countKey(String key) => 'login_guard.$key.count';
  static String _untilKey(String key) => 'login_guard.$key.until';

  /// How long [key] stays locked, or null when it is not locked.
  static Future<Duration?> lockedFor(String key, {DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final until = prefs.getInt(_untilKey(key));
    if (until == null) return null;
    final left = DateTime.fromMillisecondsSinceEpoch(until).difference(now ?? DateTime.now());
    if (left <= Duration.zero) {
      await prefs.remove(_untilKey(key));
      await prefs.remove(_countKey(key));
      return null;
    }
    return left;
  }

  /// Records a wrong attempt. Returns the tries left (0 = now locked).
  static Future<int> recordFailure(String key, {DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final count = (prefs.getInt(_countKey(key)) ?? 0) + 1;
    if (count >= maxAttempts) {
      final until = (now ?? DateTime.now()).add(lockDuration);
      await prefs.setInt(_untilKey(key), until.millisecondsSinceEpoch);
      await prefs.setInt(_countKey(key), 0);
      return 0;
    }
    await prefs.setInt(_countKey(key), count);
    return maxAttempts - count;
  }

  static Future<void> recordSuccess(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_countKey(key));
    await prefs.remove(_untilKey(key));
  }

  /// "29 minutes" / "1 minute".
  static String describe(Duration d) {
    final m = (d.inSeconds / 60).ceil();
    return '$m minute${m == 1 ? '' : 's'}';
  }

  static String lockedMessage(Duration d) =>
      'Too many wrong attempts. For your security, try again in ${describe(d)}.';

  static String wrongMessage(String what, int left) => left <= 0
      ? 'Too many wrong attempts. For your security, try again in ${describe(lockDuration)}.'
      : '$what is wrong. $left attempt${left == 1 ? '' : 's'} left before a 30-minute lock.';
}
