import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/compliance_service.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';

class NicCredentialsSheet extends StatefulWidget {
  const NicCredentialsSheet(
      {super.key, this.onSaved, this.initialPortal = 'einvoice'});

  final VoidCallback? onSaved;

  /// 'einvoice' or 'ewb' - which login tab opens first.
  final String initialPortal;

  static Future<void> show(BuildContext context,
      {VoidCallback? onSaved, String portal = 'einvoice'}) {
    return showModalBottomSheet(
      showDragHandle: false,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) =>
          NicCredentialsSheet(onSaved: onSaved, initialPortal: portal),
    );
  }

  @override
  State<NicCredentialsSheet> createState() => _NicCredentialsSheetState();
}

class _NicCredentialsSheetState extends State<NicCredentialsSheet> {
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _obscurePassword = true;
  bool _isLoading = false;
  bool _isFetching = true;
  bool _hasActiveSession = false;
  late String _portal = widget.initialPortal;
  Map<String, dynamic> _creds = const {};

  bool get _isEwb => _portal == 'ewb';

  @override
  void initState() {
    super.initState();
    _loadExistingCredentials();
  }

  /// Fills the username and the Connected tick from what the server has saved for the chosen portal.
  void _applyPortal(String portal) {
    final Map<String, dynamic> src = portal == 'ewb'
        ? ((_creds['ewb'] as Map?)?.cast<String, dynamic>() ?? const {})
        : _creds;
    final user = src['username'];
    _usernameCtrl.text = user is String ? user : '';
    _passwordCtrl.clear();
    _portal = portal;
    _hasActiveSession = src['hasSession'] == true;
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadExistingCredentials() async {
    try {
      final session = context.read<Session>();
      final client = session.token != null ? session.client : null;
      final data =
          await ComplianceService.instance.getNicCredentials(apiClient: client);
      if (mounted) {
        _creds = data;
        setState(() {
          _applyPortal(_portal);
          _isFetching = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isFetching = false);
    }
  }

  Future<void> _save() async {
    final username = _usernameCtrl.text.trim();
    final password = _passwordCtrl.text.trim();

    if (username.isEmpty || password.isEmpty) {
      showAppMessage(context, 'Please enter both NIC Username and Password',
          error: true);
      return;
    }

    setState(() => _isLoading = true);
    try {
      final session = context.read<Session>();
      final client = session.token != null ? session.client : null;
      String? gstin;
      if (session.businessId != null) {
        final b = await Repository.instance.getBusiness(session.businessId!);
        gstin = b?.gstin;
      }

      await ComplianceService.instance.saveNicCredentials(
        username: username,
        password: password,
        gstin: gstin,
        portal: _portal,
        apiClient: client,
      );

      if (mounted) {
        showAppMessage(
            context,
            _isEwb
                ? 'E-way bill login saved successfully ✓'
                : 'E-invoice login saved successfully ✓');
        Navigator.pop(context);
        widget.onSaved?.call();
      }
    } catch (e) {
      if (mounted) {
        showAppMessage(context, e.toString().replaceFirst('StateError: ', ''),
            error: true);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Drag handle
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            // Header Row
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: StitchColors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.verified_user_rounded,
                    color: StitchColors.primary,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isEwb ? 'E-Way Bill API Login' : 'E-Invoice API Login',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: StitchColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _isEwb
                            ? 'Created on ewaybillgst.gov.in'
                            : 'Created on einvoice1.gst.gov.in',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_hasActiveSession)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.green.shade300),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle_rounded,
                            size: 14, color: Colors.green.shade700),
                        const SizedBox(width: 4),
                        Text(
                          'Connected',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Colors.green.shade800,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),

            const SizedBox(height: 14),

            // Two separate logins: the e-invoice and e-way bill portals are different.
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'einvoice', label: Text('E-invoice')),
                ButtonSegment(value: 'ewb', label: Text('E-way bill')),
              ],
              selected: {_portal},
              showSelectedIcon: false,
              onSelectionChanged: _isLoading
                  ? null
                  : (s) => setState(() => _applyPortal(s.first)),
            ),

            const SizedBox(height: 12),

            // Setup Instructions Card
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.info_outline_rounded,
                          size: 16, color: Colors.blue.shade700),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '1-Minute Government Setup (Free)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.blue.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _buildStepRow(
                    '1',
                    _isEwb
                        ? 'Log into ewaybillgst.gov.in'
                        : 'Log into einvoice1.gst.gov.in (only if your business is required to issue e-invoices)',
                  ),
                  _buildStepRow(
                    '2',
                    _isEwb
                        ? 'Go to Registration → For GSP → Add GSP → select "Quicko Infosoft Pvt. Ltd."'
                        : 'Go to API Registration → For GSP → select "Quicko Infosoft Pvt. Ltd."',
                  ),
                  _buildStepRow(
                    '3',
                    'Create an API Username & Password, then enter them below',
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            if (_isFetching)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(24.0),
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              )
            else ...[
              // Username Field
              const Text(
                'NIC Portal Username',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: StitchColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _usernameCtrl,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  hintText: 'e.g. your_nic_api_user',
                  hintStyle:
                      TextStyle(fontSize: 13, color: Colors.grey.shade400),
                  prefixIcon:
                      const Icon(Icons.person_outline_rounded, size: 20),
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                        color: StitchColors.primary, width: 1.5),
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // Password Field
              const Text(
                'NIC Portal Password',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: StitchColors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _passwordCtrl,
                obscureText: _obscurePassword,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  hintText: 'Enter your NIC API password',
                  hintStyle:
                      TextStyle(fontSize: 13, color: Colors.grey.shade400),
                  prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 20,
                      color: Colors.grey.shade600,
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                        color: StitchColors.primary, width: 1.5),
                  ),
                ),
              ),

              const SizedBox(height: 24),

              // Save Button
              ElevatedButton(
                onPressed: _isLoading ? null : _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: StitchColors.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  elevation: 0,
                ),
                child: _isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor:
                              AlwaysStoppedAnimation<Color>(Colors.white),
                        ),
                      )
                    : const Text(
                        'Save & Verify Credentials',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700),
                      ),
              ),

              const SizedBox(height: 8),

              Text(
                'Your credentials are stored securely and only transmitted to the Government IRP gateway via Sandbox.co.in.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.grey.shade500,
                  height: 1.3,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStepRow(String step, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.blue.shade100,
              shape: BoxShape.circle,
            ),
            child: Text(
              step,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: Colors.blue.shade900,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 11.5,
                color: Colors.grey.shade700,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
