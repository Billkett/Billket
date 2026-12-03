import 'package:flutter/material.dart';

import '../theme/stitch_theme.dart';

/// True when [typed] is the business name (spaces at the ends, repeated
/// spaces and upper/lower case do not matter).
bool businessNameMatches(String typed, String businessName) {
  String norm(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  final expected = norm(businessName);
  return expected.isNotEmpty && norm(typed) == expected;
}

/// Asks the user to type the business name before a deletion. Returns true
/// only when the name typed matches; the delete button stays disabled until it
/// does.
Future<bool> confirmByTypingBusinessName(
  BuildContext context, {
  required String businessName,
  required String title,
  required String message,
  String actionLabel = 'Delete permanently',
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _TypeBusinessNameDialog(
      businessName: businessName,
      title: title,
      message: message,
      actionLabel: actionLabel,
    ),
  );
  return result == true;
}

class _TypeBusinessNameDialog extends StatefulWidget {
  const _TypeBusinessNameDialog({
    required this.businessName,
    required this.title,
    required this.message,
    required this.actionLabel,
  });

  final String businessName;
  final String title;
  final String message;
  final String actionLabel;

  @override
  State<_TypeBusinessNameDialog> createState() => _TypeBusinessNameDialogState();
}

class _TypeBusinessNameDialogState extends State<_TypeBusinessNameDialog> {
  final _controller = TextEditingController();
  bool _matches = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final typed = _controller.text.trim();
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(vertical: 20),
              color: StitchColors.errorSoft,
              child: const Icon(Icons.warning_amber_rounded, color: StitchColors.error, size: 44),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.title,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: StitchColors.error)),
                  const SizedBox(height: 8),
                  Text(widget.message,
                      style: const TextStyle(fontSize: 13.5, height: 1.45, color: StitchColors.textSecondary)),
                  const SizedBox(height: 16),
                  Text.rich(
                    TextSpan(
                      style: const TextStyle(fontSize: 13, color: StitchColors.textPrimary),
                      children: [
                        const TextSpan(text: 'To confirm, type your business name '),
                        TextSpan(
                          text: widget.businessName,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        const TextSpan(text: ' below.'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('type_business_name_field'),
                    controller: _controller,
                    autofocus: true,
                    textCapitalization: TextCapitalization.words,
                    onChanged: (v) => setState(() => _matches = businessNameMatches(v, widget.businessName)),
                    decoration: InputDecoration(
                      hintText: 'Business name',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      errorText: typed.isNotEmpty && !_matches ? 'Does not match your business name' : null,
                      suffixIcon: _matches ? const Icon(Icons.check_circle_rounded, color: StitchColors.success) : null,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: () => Navigator.of(context).pop(false),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      key: const Key('type_business_name_confirm'),
                      style: FilledButton.styleFrom(
                        backgroundColor: StitchColors.error,
                        minimumSize: const Size.fromHeight(46),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: _matches ? () => Navigator.of(context).pop(true) : null,
                      child: Text(widget.actionLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
