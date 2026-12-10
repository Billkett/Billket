import '../subscription/plan_gate.dart';
import '../../core/staff_permissions.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/session.dart';
import '../../core/subscription_service.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../subscription/upgrade_paywall_sheet.dart';

class StaffFormSheet extends StatefulWidget {
  final StaffMember? staff;
  final int? businessId;
  final VoidCallback onSaved;

  const StaffFormSheet({
    super.key,
    this.staff,
    this.businessId,
    required this.onSaved,
  });

  static Future<void> show(
    BuildContext context, {
    StaffMember? staff,
    int? businessId,
    required VoidCallback onSaved,
  }) {
    return showModalBottomSheet<void>(
      showDragHandle: false,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StaffFormSheet(
        staff: staff,
        businessId: businessId ?? Repository.instance.session.businessId,
        onSaved: onSaved,
      ),
    );
  }

  @override
  State<StaffFormSheet> createState() => _StaffFormSheetState();
}

class _StaffFormSheetState extends State<StaffFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _pinController;
  late final TextEditingController _roleTitleController;
  late UserRole _selectedRole;
  late Set<StaffPermission> _permissions;
  bool _customized = false;
  bool _showPermissions = false;
  bool _isSaving = false;

  /// Roles that can be given to staff (the owner is not one of them).
  static const _staffRoles = [
    UserRole.cashier,
    UserRole.salesman,
    UserRole.deliveryBoy,
    UserRole.accountant,
    UserRole.admin,
    UserRole.custom,
  ];

  @override
  void initState() {
    super.initState();
    final s = widget.staff;
    _nameController = TextEditingController(text: s?.name ?? '');
    _phoneController = TextEditingController(text: s?.phone ?? '');
    _emailController = TextEditingController(text: s?.email ?? '');
    _pinController = TextEditingController(text: s?.pin ?? '');
    _selectedRole = s?.role == UserRole.owner ? UserRole.admin : (s?.role ?? UserRole.cashier);
    _roleTitleController = TextEditingController(text: s?.roleTitle ?? '');
    _permissions = s?.effectivePermissions ?? defaultPermissionsFor(_selectedRole);
    _customized = s?.permissions != null;
    _showPermissions = _selectedRole == UserRole.custom || _customized;
  }

  void _pickRole(UserRole role) {
    setState(() {
      _selectedRole = role;
      // A new role starts from its own defaults.
      _permissions = defaultPermissionsFor(role);
      _customized = role == UserRole.custom;
      if (role == UserRole.custom) _showPermissions = true;
    });
  }

  void _toggle(StaffPermission p, bool on) {
    setState(() {
      on ? _permissions.add(p) : _permissions.remove(p);
      _customized = true;
    });
  }

  Widget _permissionEditor() {
    final locked = _selectedRole == UserRole.admin;
    // Own Material so the switches' tap ripple shows on the white sheet.
    return Material(
      type: MaterialType.transparency,
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final group in StaffPermissionGroup.values) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
            child: Text(group.label.toUpperCase(),
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.6, color: Color(0xFF64748B))),
          ),
          for (final p in StaffPermission.values.where((p) => p.group == group))
            SwitchListTile.adaptive(
              key: Key('perm_${p.key}'),
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: Text(p.label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              subtitle: Text(p.description, style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
              value: locked || _permissions.contains(p),
              activeTrackColor: StitchColors.primary,
              onChanged: locked ? null : (v) => _toggle(p, v),
            ),
        ],
        if (locked)
          const Padding(
            padding: EdgeInsets.only(top: 6, left: 4),
            child: Text('Admin can do everything except delete the account.',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
          ),
      ],
      ),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _pinController.dispose();
    _roleTitleController.dispose();
    super.dispose();
  }

  String _getRoleDescription(UserRole role) {
    switch (role) {
      case UserRole.owner:
        return 'Full unrestricted access to all business features, profits, and staff.';
      case UserRole.admin:
        return 'Can manage all billing, inventory, reports, and staff members.';
      case UserRole.cashier:
        return 'Can create sales bills & collect payments. Cost prices and profit & loss are hidden.';
      case UserRole.salesman:
        return 'Can create orders for assigned customers. Purchase costs and banking are hidden.';
      case UserRole.deliveryBoy:
        return 'Can view delivery orders and record Cash-on-Delivery payments.';
      case UserRole.accountant:
        return 'Full access to ledgers, Daybook, P&L, balance sheet, and Tally Prime XML export.';
      case UserRole.custom:
        return 'Your own role: give it a name and switch on exactly what this person may do.';
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final bizId = widget.businessId ??
        widget.staff?.businessId ??
        Repository.instance.session.businessId ??
        (context.mounted ? context.read<Session>().businessId : null);
    if (bizId == null) {
      showAppMessage(context, 'No active business selected', error: true);
      return;
    }

    setState(() => _isSaving = true);
    try {
      if (widget.staff == null) {
        final currentStaff = await Repository.instance.staffMembers(bizId);
        final currentStaffCount = currentStaff.length + 1; // including owner
        if (!SubscriptionService.instance.canAddStaffUser(currentStaffCount)) {
          if (!mounted) return;
          setState(() => _isSaving = false);
          if (mounted) {
            UpgradePaywallSheet.show(
              context,
              featureName: 'Multi-User & Staff Access',
              description:
                  'Free and Starter plans include 1 user (owner). Upgrade to Silver or higher to invite staff members and set role-based permissions.',
              requiredTier: SubscriptionTier.silver,
              bulletPoints: const [
                'Silver: 2 Users (Owner + 1 Staff)',
                'Gold: 5 Users with Advanced Permissions',
                'Business Pro: Unlimited Staff Members',
                'Role-based permissions (Cashier, Salesman, Accountant, Admin)',
              ],
            );
          }
          return;
        }
      }

      final staff = StaffMember(
        id: widget.staff?.id,
        businessId: bizId,
        name: _nameController.text.trim(),
        phone: _phoneController.text.trim(),
        email: _emailController.text.trim().isEmpty ? null : _emailController.text.trim(),
        role: _selectedRole,
        pin: _pinController.text.trim().isEmpty ? null : _pinController.text.trim(),
        isActive: widget.staff?.isActive ?? true,
        createdAt: widget.staff?.createdAt ?? DateTime.now().toIso8601String(),
        // Saved only when the owner changed them; otherwise the role decides.
        permissions: _customized && _selectedRole != UserRole.admin ? permissionKeys(_permissions) : null,
        roleTitle: _selectedRole == UserRole.custom ? _roleTitleController.text.trim() : null,
      );

      await Repository.instance.upsertStaffMember(staff);
      if (!mounted) return;
      Navigator.pop(context);
      widget.onSaved();
      showAppMessage(
        context,
        widget.staff == null ? 'Staff member added' : 'Staff details updated',
      );
    } catch (e) {
      if (mounted && showIfQuotaError(context, e)) { return; }
      if (!mounted) return;
      setState(() => _isSaving = false);
      showAppMessage(context, 'Error saving staff: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final isEditing = widget.staff != null;

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(20, 16, 20, 24 + bottomInset),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag Handle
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
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    isEditing ? 'Edit Staff Member' : 'Add Staff Member',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Full Name Field
              TextFormField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: 'Full Name *',
                  hintText: 'e.g. Ramesh Kumar',
                  prefixIcon: const Icon(Icons.person_outline_rounded, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Please enter name' : null,
              ),
              const SizedBox(height: 12),

              // Phone Field
              TextFormField(
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: 'Mobile Number *',
                  hintText: '10-digit mobile number',
                  prefixIcon: const Icon(Icons.phone_outlined, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                validator: (v) => (v == null || v.trim().length < 10) ? 'Enter valid 10-digit mobile' : null,
              ),
              const SizedBox(height: 16),

              // Role Selection
              const Text(
                'Assign Role & Permissions',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFF1E293B)),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _staffRoles.map((role) {
                  final isSelected = _selectedRole == role;
                  return ChoiceChip(
                    key: Key('role_${role.name}'),
                    label: Text(role.label),
                    selected: isSelected,
                    onSelected: (_) => _pickRole(role),
                    selectedColor: StitchColors.primary,
                    labelStyle: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: isSelected ? Colors.white : const Color(0xFF475569),
                    ),
                    backgroundColor: const Color(0xFFF1F5F9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                  );
                }).toList(),
              ),
              const SizedBox(height: 8),

              // Role description card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.security_rounded, size: 16, color: StitchColors.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _getRoleDescription(_selectedRole),
                        style: const TextStyle(fontSize: 12, color: Color(0xFF475569), height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
              if (_selectedRole == UserRole.custom) ...[
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('role_title_field'),
                  controller: _roleTitleController,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(
                    labelText: 'Role name *',
                    hintText: 'e.g. Billing Clerk, Store Manager',
                    prefixIcon: const Icon(Icons.badge_outlined, size: 20),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  validator: (v) =>
                      _selectedRole == UserRole.custom && (v == null || v.trim().isEmpty) ? 'Give this role a name' : null,
                ),
              ],
              const SizedBox(height: 6),
              InkWell(
                key: const Key('toggle_permissions'),
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _showPermissions = !_showPermissions),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                  child: Row(
                    children: [
                      const Icon(Icons.tune_rounded, size: 18, color: StitchColors.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Permissions · ${_selectedRole == UserRole.admin ? 'all' : '${_permissions.length} of ${StaffPermission.values.length}'} allowed'
                          '${_customized && _selectedRole != UserRole.custom ? ' (customised)' : ''}',
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.primary),
                        ),
                      ),
                      Icon(_showPermissions ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                          color: StitchColors.primary),
                    ],
                  ),
                ),
              ),
              if (_showPermissions) _permissionEditor(),
              const SizedBox(height: 14),

              // 4-digit PIN the staff member signs in with
              TextFormField(
                controller: _pinController,
                keyboardType: TextInputType.number,
                maxLength: 4,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'Login PIN *',
                  hintText: '4 digits · staff sign in with mobile + this PIN',
                  prefixIcon: const Icon(Icons.pin_outlined, size: 20),
                  counterText: '',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                validator: (v) => RegExp(r'^\d{4}$').hasMatch(v?.trim() ?? '')
                    ? null
                    : 'Set a 4-digit PIN (the staff member signs in with it)',
              ),
              const SizedBox(height: 20),

              // Save Action Button
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed: _isSaving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: StitchColors.primary,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: _isSaving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                      : Text(
                          isEditing ? 'Save Changes' : 'Add Staff Member',
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
