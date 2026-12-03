import 'package:flutter/foundation.dart';

/// Where this copy of Billket runs: android, ios, windows, macos, linux or web.
/// Sent to the server with every request (X-Client-Platform).
String get clientPlatform {
  if (kIsWeb) return 'web';
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.iOS:
      return 'ios';
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.macOS:
      return 'macos';
    case TargetPlatform.linux:
      return 'linux';
    case TargetPlatform.fuchsia:
      return 'other';
  }
}

/// Computer or browser (as opposed to a phone or tablet app).
bool get isDesktopOrWeb => const {'web', 'windows', 'macos', 'linux'}.contains(clientPlatform);
