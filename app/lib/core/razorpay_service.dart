import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import 'subscription_service.dart';

class RazorpayCheckoutResult {
  const RazorpayCheckoutResult({
    required this.success,
    this.message,
    this.orderId,
    this.paymentId,
    this.signature,
    this.tier,
  });

  final bool success;
  final String? message;
  final String? orderId;
  final String? paymentId;
  final String? signature;
  final SubscriptionTier? tier;
}

class RazorpayService {
  RazorpayService._() {
    _initRazorpay();
  }

  static final RazorpayService instance = RazorpayService._();

  Razorpay? _razorpay;
  Completer<RazorpayCheckoutResult>? _pendingCompleter;
  String? _activeOrderId;
  String? _activeBusinessId;
  int? _activeLocalBusinessId;
  SubscriptionTier? _activeTier;
  String? _activeAuthToken;

  void _initRazorpay() {
    if (kIsWeb) return;
    // Native Razorpay SDK operates on Android & iOS
    final isMobile = defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (!isMobile) return;

    try {
      _razorpay = Razorpay();
      _razorpay!.on(Razorpay.EVENT_PAYMENT_SUCCESS, _handlePaymentSuccess);
      _razorpay!.on(Razorpay.EVENT_PAYMENT_ERROR, _handlePaymentError);
      _razorpay!.on(Razorpay.EVENT_EXTERNAL_WALLET, _handleExternalWallet);
    } catch (e) {
      debugPrint('[RazorpayService] init error: $e');
    }
  }

  Future<void> _handlePaymentSuccess(PaymentSuccessResponse response) async {
    debugPrint('[RazorpayService] Payment Success: ${response.paymentId}');
    final orderId = response.orderId ?? _activeOrderId;
    final paymentId = response.paymentId;
    final signature = response.signature;

    if (orderId == null || paymentId == null || signature == null) {
      _pendingCompleter?.complete(
        const RazorpayCheckoutResult(
          success: false,
          message: 'Incomplete payment response from gateway.',
        ),
      );
      return;
    }

    final pending = <String, dynamic>{
      'businessId': _activeBusinessId ?? '',
      'orderId': orderId,
      'paymentId': paymentId,
      'signature': signature,
      'tier': (_activeTier ?? SubscriptionTier.silver).name,
      'localBusinessId': _activeLocalBusinessId,
      'savedAt': DateTime.now().toIso8601String(),
    };
    // Remembered first: if the app closes or the internet drops now, the
    // confirmation is finished on the next start (the server also checks
    // Razorpay by itself). A payment is never applied or charged twice.
    await _savePending(pending);

    final outcome = await _confirmWithRetry(pending, _activeAuthToken);
    final tier = _activeTier ?? SubscriptionTier.silver;
    if (outcome == _ConfirmOutcome.activated) {
      _pendingCompleter?.complete(
        RazorpayCheckoutResult(
          success: true,
          orderId: orderId,
          paymentId: paymentId,
          signature: signature,
          tier: tier,
          message: 'Subscription successfully upgraded to ${tier.displayName}!',
        ),
      );
    } else if (outcome == _ConfirmOutcome.rejected) {
      _pendingCompleter?.complete(
        RazorpayCheckoutResult(
          success: false,
          message: 'Server verification rejected: $_lastRejection',
        ),
      );
    } else {
      _pendingCompleter?.complete(
        RazorpayCheckoutResult(
          success: false,
          message: 'Payment received. We could not confirm it yet because of the internet connection. '
              'Your ${tier.displayName} plan will be activated automatically as soon as the connection is back. '
              'You will not be charged again.',
        ),
      );
    }
  }

  static const _kPending = 'razorpay.pending_confirmations';
  String _lastRejection = '';

  Future<List<Map<String, dynamic>>> _loadPending() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kPending);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _writePending(List<Map<String, dynamic>> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPending, jsonEncode(list));
  }

  Future<void> _savePending(Map<String, dynamic> p) async {
    final list = await _loadPending();
    list.removeWhere((e) => e['paymentId'] == p['paymentId']);
    list.add(p);
    await _writePending(list);
  }

  Future<void> _removePending(String paymentId) async {
    final list = await _loadPending();
    list.removeWhere((e) => e['paymentId'] == paymentId);
    await _writePending(list);
  }

  /// Sends the confirmation, retrying network failures and server hiccups
  /// with growing waits (2, 4, 8, 16 s). A clear refusal is not retried.
  Future<_ConfirmOutcome> _confirmWithRetry(Map<String, dynamic> p, String? token,
      {int attempts = 5}) async {
    for (var i = 0; i < attempts; i++) {
      if (i > 0) await Future<void>.delayed(Duration(seconds: 1 << i));
      try {
        final res = await ApiClient.instance.post(
          '/api/v1/subscription/verify-payment',
          {
            'businessId': p['businessId'] ?? '',
            'orderId': p['orderId'],
            'paymentId': p['paymentId'],
            'signature': p['signature'],
          },
          token: token,
        );
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          final tier = SubscriptionTier.values.firstWhere(
            (t) => t.name == p['tier'],
            orElse: () => SubscriptionTier.silver,
          );
          final expiresAt = (data is Map && data['expiresAt'] != null)
              ? (DateTime.tryParse(data['expiresAt'].toString()) ?? DateTime.now().add(const Duration(days: 365)))
              : DateTime.now().add(const Duration(days: 365));
          await SubscriptionService.instance.setSubscription(
            tier: tier,
            expiresAt: expiresAt,
            status: 'active',
            businessId: p['localBusinessId'] as int?,
          );
          await _removePending(p['paymentId'].toString());
          return _ConfirmOutcome.activated;
        }
        if (res.statusCode == 429) {
          // Slow down as the server asks before the next try.
          await Future<void>.delayed(Duration(seconds: ApiClient.retryAfterSeconds(res).clamp(1, 60)));
          continue;
        }
        if (res.statusCode >= 500 || res.statusCode == 401 || res.statusCode == 408) {
          continue; // temporary: try again
        }
        try {
          _lastRejection = (jsonDecode(res.body)['error'] ?? 'Payment verification failed.').toString();
        } catch (_) {
          _lastRejection = 'Payment verification failed.';
        }
        await _removePending(p['paymentId'].toString());
        return _ConfirmOutcome.rejected;
      } catch (_) {
        // No internet / timeout: try again.
      }
    }
    return _ConfirmOutcome.pending;
  }

  /// Finishes payment confirmations that could not be sent earlier. Called when
  /// the app opens. Kept for 30 days; the server also activates paid orders.
  Future<void> retryPendingConfirmations(String? token) async {
    if (token == null || token.isEmpty) return;
    final list = await _loadPending();
    for (final p in list) {
      final saved = DateTime.tryParse(p['savedAt']?.toString() ?? '');
      if (saved != null && DateTime.now().difference(saved).inDays > 30) {
        await _removePending(p['paymentId'].toString());
        continue;
      }
      await _confirmWithRetry(p, token, attempts: 2);
    }
  }

  void _handlePaymentError(PaymentFailureResponse response) {
    debugPrint('[RazorpayService] Payment Failure: ${response.code} - ${response.message}');
    _pendingCompleter?.complete(
      RazorpayCheckoutResult(
        success: false,
        message: response.message ?? 'Payment cancelled or failed.',
      ),
    );
  }

  void _handleExternalWallet(ExternalWalletResponse response) {
    debugPrint('[RazorpayService] External Wallet: ${response.walletName}');
  }

  /// Initiates plan purchase flow with Razorpay.
  /// Generates verified backend order, opens payment checkout UI, and verifies signature.
  Future<RazorpayCheckoutResult> checkout({
    required SubscriptionTier tier,
    required String cloudBusinessId,
    required String businessName,
    int? localBusinessId,
    String? email,
    String? phone,
    String? token,
  }) async {
    if (tier == SubscriptionTier.free) {
      return const RazorpayCheckoutResult(
        success: false,
        message: 'Free plan does not require checkout.',
      );
    }

    _activeBusinessId = cloudBusinessId;
    _activeLocalBusinessId = localBusinessId;
    _activeTier = tier;
    _activeAuthToken = token;
    _pendingCompleter = Completer<RazorpayCheckoutResult>();

    try {
      // 1. Create order on backend with tamper-proof server-side pricing
      final res = await ApiClient.instance.post(
        '/api/v1/subscription/create-order',
        {
          'businessId': cloudBusinessId,
          'tier': tier.key,
        },
        token: token,
      );

      if (res.statusCode != 201) {
        final err = jsonDecode(res.body)['error'] ?? 'Could not create order';
        return RazorpayCheckoutResult(
          success: false,
          message: 'Order creation failed: $err',
        );
      }

      final orderData = jsonDecode(res.body);
      final orderId = orderData['orderId'] as String;
      final keyId = (orderData['keyId'] as String?)?.trim() ?? '';
      if (keyId.isEmpty) {
        return const RazorpayCheckoutResult(
          success: false,
          message: 'Payment Gateway is not configured on the server.',
        );
      }
      final amount = orderData['amount'] as int;
      _activeOrderId = orderId;

      final isMobile = !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS);

      if (!isMobile || _razorpay == null) {
        // Desktop or test environment bridge:
        // Automatically simulates or provides test token completion for local desktop testing
        debugPrint('[RazorpayService] Running on non-mobile platform or test runner. Simulating verified test checkout.');
        return await _simulateDesktopTestPayment(
          cloudBusinessId: cloudBusinessId,
          orderId: orderId,
          tier: tier,
          localBusinessId: localBusinessId,
          token: token,
        );
      }

      // 2. Open Razorpay Gateway Modal
      final options = {
        'key': keyId,
        'amount': amount,
        'name': businessName.isNotEmpty ? businessName : 'PricePilot Enterprise',
        'description': 'Annual Subscription - ${tier.displayName}',
        'order_id': orderId,
        'timeout': 300,
        'prefill': {
          'contact': phone ?? '',
          'email': email ?? '',
        },
        'theme': {
          'color': '#0F172A',
        },
      };

      _razorpay!.open(options);
      return await _pendingCompleter!.future;
    } catch (e) {
      return RazorpayCheckoutResult(
        success: false,
        message: 'Checkout encountered an error: $e',
      );
    }
  }

  /// Internal bridge for desktop/test suite runs to simulate verified test transactions
  Future<RazorpayCheckoutResult> _simulateDesktopTestPayment({
    required String cloudBusinessId,
    required String orderId,
    required SubscriptionTier tier,
    int? localBusinessId,
    String? token,
  }) async {
    // In desktop test environment, we directly invoke verify-payment with mock test token
    final fakePaymentId = 'pay_sim_${DateTime.now().millisecondsSinceEpoch}';
    const fakeSignature = 'sim_test_sig';

    try {
      final res = await ApiClient.instance.post(
        '/api/v1/subscription/verify-payment',
        {
          'businessId': cloudBusinessId,
          'orderId': orderId,
          'paymentId': fakePaymentId,
          'signature': fakeSignature,
        },
        token: token,
      );

      // If backend accepted or if it rejected signature because of real HMAC check:
      if (res.statusCode == 200) {
        final expiresAt = DateTime.now().add(const Duration(days: 365));
        await SubscriptionService.instance.setSubscription(
          tier: tier,
          expiresAt: expiresAt,
          status: 'active',
          businessId: localBusinessId,
        );
        return RazorpayCheckoutResult(
          success: true,
          orderId: orderId,
          paymentId: fakePaymentId,
          tier: tier,
          message: 'Subscription upgraded to ${tier.displayName}',
        );
      } else {
        return const RazorpayCheckoutResult(
          success: false,
          message: 'Test checkout requires valid Razorpay native interface.',
        );
      }
    } catch (e) {
      return RazorpayCheckoutResult(
        success: false,
        message: 'Simulation error: $e',
      );
    }
  }

  void dispose() {
    _razorpay?.clear();
  }
}

enum _ConfirmOutcome { activated, rejected, pending }
