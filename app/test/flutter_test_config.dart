import 'dart:async';

import 'package:billket/core/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs around every test file: each test starts with an empty in-memory
/// encrypted store (sign-in, PIN, plan), like a freshly installed phone.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() => SecureStore.resetForTesting());
  await testMain();
}
