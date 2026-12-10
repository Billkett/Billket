import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api_client.dart';
import '../../core/auth_service.dart';
import '../../core/legal_links.dart';
import '../../core/session.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../auth/auth_flow.dart';

/// Deletes the signed-in owner account, step by step:
/// what will be deleted → type DELETE → confirm it is you (only if the
/// sign-in is not recent) → delete on the server → wipe this phone.
/// Nothing on the phone is wiped unless the server confirms the deletion.
Future<void> startDeleteAccount(BuildContext context, Session session) async {
  if (session.isStaff) {
    await _showStaffExplanation(context);
    return;
  }

  final preview = await _withProgress<Map<String, dynamic>?>(context, 'Checking your account…', () async {
    try {
      return await ApiClient.instance.deletionPreview();
    } catch (e) {
      if (context.mounted) await _showError(context, '$e');
      return null;
    }
  });
  if (preview == null || !context.mounted) return;

  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DeleteReviewDialog(preview: preview),
  );
  if (confirmed != true || !context.mounted) return;

  final method = preview['signInMethod']?.toString() ?? 'phone';
  _Proof? proof;
  if (preview['recentSignIn'] != true) {
    proof = await _askForProof(context, session, method);
    if (proof == null || !context.mounted) return;
  }

  for (var attempt = 0; attempt < 2; attempt++) {
    final p = proof;
    final outcome = await _withProgress<Object?>(context, 'Deleting your account and data…', () async {
      try {
        return await session.deleteEntireAccount(
          otp: p?.otp, sessionId: p?.sessionId, googleIdToken: p?.googleIdToken, password: p?.password,
        );
      } catch (e) {
        return e;
      }
    });
    if (!context.mounted) return;
    if (outcome is int) {
      Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const AuthFlow()), (route) => false);
      showAppMessage(context, 'Your account and its business data have been permanently deleted.');
      return;
    }
    if (outcome is AccountDeletionException && outcome.needsConfirmation && attempt == 0) {
      proof = await _askForProof(context, session, outcome.signInMethod ?? method);
      if (proof == null || !context.mounted) return;
      continue;
    }
    await _showError(context, outcome is AccountDeletionException ? outcome.message : 'Nothing was deleted. Check your internet and try again.');
    return;
  }
}

class _Proof {
  const _Proof({this.otp, this.sessionId, this.googleIdToken, this.password});
  final String? otp;
  final String? sessionId;
  final String? googleIdToken;
  final String? password;
}

Future<_Proof?> _askForProof(BuildContext context, Session session, String method) async {
  if (method == 'google') {
    try {
      final token = await CloudAuthService().googleIdTokenForConfirmation();
      return _Proof(googleIdToken: token);
    } catch (e) {
      if (context.mounted) await _showError(context, 'Google could not confirm your account. Try again.');
      return null;
    }
  }
  if (method == 'password') {
    final password = await _askText(context, title: 'Confirm it is you', label: 'Your password', obscure: true);
    return password == null || password.isEmpty ? null : _Proof(password: password);
  }
  // Phone accounts: a fresh one-time code.
  final phone = (session.phone ?? '').replaceAll(RegExp(r'\D'), '');
  final ten = phone.length >= 10 ? phone.substring(phone.length - 10) : phone;
  if (ten.length != 10) {
    await _showError(context, 'Sign out and sign in again with your mobile number, then delete your account.');
    return null;
  }
  final sent = await _withProgress<Map<String, dynamic>?>(context, 'Sending a code…', () async {
    try {
      return await ApiClient.instance.requestPhoneOtp(ten);
    } catch (e) {
      if (context.mounted) await _showError(context, 'Could not send the code: $e');
      return null;
    }
  });
  if (sent == null || !context.mounted) return null;
  final otp = await _askText(
    context,
    title: 'Confirm it is you',
    label: 'Code sent to ******${ten.substring(6)}',
    digits: true,
  );
  if (otp == null || otp.length < 4) return null;
  return _Proof(otp: otp, sessionId: sent['sessionId']?.toString());
}

class _DeleteReviewDialog extends StatefulWidget {
  const _DeleteReviewDialog({required this.preview});
  final Map<String, dynamic> preview;
  @override
  State<_DeleteReviewDialog> createState() => _DeleteReviewDialogState();
}

class _DeleteReviewDialogState extends State<_DeleteReviewDialog> {
  final _typed = TextEditingController();
  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final businesses = (widget.preview['businesses'] as List? ?? const []).cast<Map>();
    final ready = _typed.text.trim() == 'DELETE';
    return AlertDialog(
      scrollable: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: const Text('Delete account permanently?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Your sign-in account and every business you own will be erased from Billket’s servers and this phone, '
            'with all bills, customers, suppliers, items, payments, staff sign-ins and cloud backups. This cannot be undone.',
            style: TextStyle(fontSize: 13.5, height: 1.4, color: StitchColors.textSecondary),
          ),
          const SizedBox(height: 12),
          for (final b in businesses) _BusinessLine(b),
          const SizedBox(height: 8),
          const Text(
            'Export your records first if you need them (More → Data Export & Archive): your business may be required '
            'by law to keep them. Billket keeps only its own record of plans you paid for, as tax law requires. '
            'Plans do not renew automatically, so you will not be charged again.',
            style: TextStyle(fontSize: 12.5, height: 1.4, color: StitchColors.textSecondary),
          ),
          TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
            onPressed: () => LegalLinks.open(context, LegalLinks.accountDeletion),
            child: const Text('What is deleted and what is kept'),
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _typed,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Type DELETE to confirm', border: OutlineInputBorder()),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep my account')),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: StitchColors.error, foregroundColor: Colors.white),
          onPressed: ready ? () => Navigator.pop(context, true) : null,
          child: const Text('Delete permanently'),
        ),
      ],
    );
  }
}

class _BusinessLine extends StatelessWidget {
  const _BusinessLine(this.b);
  final Map b;
  @override
  Widget build(BuildContext context) {
    final counts = (b['counts'] as Map?) ?? const {};
    final paidUntil = b['paidUntil']?.toString();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: StitchColors.error.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: StitchColors.error.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${b['name'] ?? 'Business'}', style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(
            '${counts['invoices'] ?? 0} bills · ${counts['customers'] ?? 0} customers · ${counts['products'] ?? 0} items · ${counts['staff'] ?? 0} staff',
            style: const TextStyle(fontSize: 12.5, color: StitchColors.textSecondary),
          ),
          if (paidUntil != null)
            Text(
              'Paid plan time left will end.',
              style: const TextStyle(fontSize: 12.5, color: StitchColors.error, fontWeight: FontWeight.w600),
            ),
        ],
      ),
    );
  }
}

Future<void> _showStaffExplanation(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Your staff sign-in'),
      content: const Text(
        'Staff sign-ins are created and controlled by the business that added you, and your details are part of its records. '
        'To have them removed, ask the business owner to remove you in Staff Management; your PIN is erased when they do.\n\n'
        'Signing out removes the business’s data from this phone.',
      ),
      actions: [
        TextButton(onPressed: () => LegalLinks.open(ctx, LegalLinks.accountDeletion), child: const Text('Learn more')),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
      ],
    ),
  );
}

Future<String?> _askText(BuildContext context, {required String title, required String label, bool obscure = false, bool digits = false}) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        obscureText: obscure,
        keyboardType: digits ? TextInputType.number : TextInputType.visiblePassword,
        inputFormatters: digits ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)] : null,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Confirm')),
      ],
    ),
  ).whenComplete(controller.dispose);
}

Future<void> _showError(BuildContext context, String message) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Account not deleted'),
      content: Text(message),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
    ),
  );
}

Future<T> _withProgress<T>(BuildContext context, String label, Future<T> Function() work) async {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: Center(
        child: Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
      ),
    ),
  );
  try {
    return await work();
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }
}
