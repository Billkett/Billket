import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api_client.dart';
import '../../core/business_service.dart';
import '../../core/gst_service.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../core/subscription_service.dart';
import '../../data/repositories.dart';
import '../../sync/sync_engine.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../../core/error_reporter.dart';

class BusinessEditScreen extends StatefulWidget {
  const BusinessEditScreen({super.key, this.businessId, this.isNew = false});
  final int? businessId;
  final bool isNew;

  @override
  State<BusinessEditScreen> createState() => _BusinessEditScreenState();
}

class _BusinessEditScreenState extends State<BusinessEditScreen> {
  final _name = TextEditingController();
  final _owner = TextEditingController();
  final _gstin = TextEditingController();
  final _address = TextEditingController();
  final _city = TextEditingController();
  final _pinCode = TextEditingController();
  final _state = TextEditingController();
  final _prefix = TextEditingController(text: 'INV');
  final _upiId = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  Business? business;
  bool saving = false;
  bool taxRegistered = true;

  bool fetchingGst = false;
  String? gstStatusMessage;

  Future<void> _load() async {
    if (widget.isNew) {
      // New business default template
      setState(() {
        business = Business(
          name: '',
          invoicePrefix: 'INV',
          taxRegistered: true,
        );
      });
      return;
    }

    final targetId = widget.businessId ?? context.read<Session>().businessId;
    if (targetId == null) return;
    final b = await Repository.instance.getBusiness(targetId);
    if (!mounted) return;
    setState(() {
      business = b;
      if (b != null) {
        _name.text = b.name;
        _owner.text = b.ownerName ?? '';
        _gstin.text = b.gstin ?? '';
        _address.text = b.address ?? '';
        _city.text = b.city ?? '';
        _pinCode.text = b.pinCode ?? '';
        _state.text = b.state ?? '';
        _prefix.text = b.invoicePrefix;
        _upiId.text = b.upiId ?? '';
        _phone.text = b.phone ?? b.invoicePhone ?? '';
        _email.text = b.email ?? b.invoiceEmail ?? '';
        taxRegistered = b.taxRegistered;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [_name, _owner, _gstin, _address, _city, _pinCode, _state, _prefix, _upiId, _phone, _email]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _fetchGstDetails([String? specificGstin]) async {
    final target = (specificGstin ?? _gstin.text).trim().toUpperCase();
    if (target.isEmpty) return;
    if (target.length != 15) {
      showAppMessage(context, 'GSTIN must be 15 characters', error: true);
      return;
    }

    setState(() {
      fetchingGst = true;
      gstStatusMessage = null;
    });

    try {
      final session = context.read<Session>();
      final client = session.token != null ? (ApiClient()..setToken(session.token!)) : null;
      final info = await GstService.instance.lookup(
        target,
        apiClient: client,
        gstnApiKey: session.gstnApiKey.isNotEmpty ? session.gstnApiKey : null,
      );
      if (!mounted) return;

      setState(() {
        // State is always reliably derived from the GSTIN prefix
        if (info.state != null && info.state!.isNotEmpty) {
          _state.text = info.state!;
        }
        taxRegistered = true;

        // Only fill name, owner, city, address, pinCode from real online-fetched data
        if (info.isOnlineFetched) {
          if (info.effectiveName.isNotEmpty) {
            _name.text = info.effectiveName;
          }
          if (info.effectiveOwner.isNotEmpty) {
            _owner.text = info.effectiveOwner;
          }
          if (info.city != null && info.city!.isNotEmpty) {
            _city.text = info.city!;
          }
          if (info.address != null && info.address!.isNotEmpty) {
            _address.text = info.address!;
          }
          if (info.pinCode != null && info.pinCode!.isNotEmpty) {
            _pinCode.text = info.pinCode!;
          }
          gstStatusMessage = '✓ Verified GSTIN (${info.status} • ${info.state ?? "India"})';
        } else {
          gstStatusMessage = '✓ Format valid (${info.constitution ?? "GST Registered"} • ${info.state ?? "India"}) — enter name & address manually';
        }
      });

      if (info.isOnlineFetched && info.effectiveName.isNotEmpty) {
        showAppMessage(
          context,
          'Business details loaded for ${info.effectiveName}',
        );
      } else {
        showAppMessage(
          context,
          'State auto-filled from GSTIN. Please enter business name and address.',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => gstStatusMessage = 'Could not auto-fill: $e');
      }
    } finally {
      if (mounted) setState(() => fetchingGst = false);
    }
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      showAppMessage(context, 'Business name is required', error: true);
      return;
    }
    setState(() => saving = true);
    final session = context.read<Session>();
    try {
      if (widget.isNew) {
        final businesses = await Repository.instance.allBusinesses();
        if (!mounted) return;
        if (!SubscriptionService.instance.canAddCompany(businesses.length)) {
          setState(() => saving = false);
          if (mounted) {
            UpgradePaywallSheet.show(
              context,
              featureName: 'Multi-Company Management',
              description:
                  'You have reached the company limit for your plan (${SubscriptionService.instance.limits.companies} company). Upgrade to create and manage multiple businesses.',
              requiredTier: SubscriptionTier.silver,
              bulletPoints: const [
                'Silver: Manage up to 2 Companies',
                'Gold: Manage up to 5 Companies',
                'Business Pro: Manage up to 10 Companies',
                'Independent GSTIN, books & billing per company',
              ],
            );
          }
          return;
        }
        final newBiz = Business(
          name: _name.text.trim(),
          ownerName: _owner.text.trim().isEmpty ? null : _owner.text.trim(),
          phone: _phone.text.trim().isEmpty ? null : _phone.text.trim(),
          email: _email.text.trim().isEmpty ? null : _email.text.trim(),
          invoicePhone: _phone.text.trim().isEmpty ? null : _phone.text.trim(),
          invoiceEmail: _email.text.trim().isEmpty ? null : _email.text.trim(),
          gstin: _gstin.text.trim().isEmpty ? null : _gstin.text.trim().toUpperCase(),
          address: _address.text.trim().isEmpty ? null : _address.text.trim(),
          city: _city.text.trim().isEmpty ? null : _city.text.trim(),
          pinCode: _pinCode.text.trim().isEmpty ? null : _pinCode.text.trim(),
          state: _state.text.trim().isEmpty ? null : _state.text.trim(),
          industry: 'Retail',
          upiId: _upiId.text.trim().isEmpty ? null : _upiId.text.trim(),
          invoicePrefix: _prefix.text.trim().isEmpty ? 'INV' : _prefix.text.trim(),
          taxRegistered: taxRegistered,
          allowNegativeStock: true,
          invoiceSequence: 1,
          fyStart: '04-01',
          currency: 'INR',
        );
        final newId = await Repository.instance.createBusiness(newBiz);
        // Its own cloud business, so its bills never sync into another one.
        if (session.token != null && session.token!.isNotEmpty) {
          try {
            final client = ApiClient()..setToken(session.token!);
            final created = await BusinessService(client).createBusiness(
              name: newBiz.name,
              ownerName: newBiz.ownerName,
              phone: newBiz.phone,
              email: newBiz.email,
              gstin: newBiz.gstin,
              address: newBiz.address,
              city: newBiz.city,
              state: newBiz.state,
              pinCode: newBiz.pinCode,
              taxRegistered: newBiz.taxRegistered,
              invoicePrefix: newBiz.invoicePrefix,
              upiId: newBiz.upiId,
            ).timeout(const Duration(seconds: 6));
            final linked = await Repository.instance.linkCloudBusiness(newId, created.id);
            if (!linked) debugPrint('Cloud business ${created.id} is already linked to another business');
          } catch (e) {
            ErrorReporter.report(e, where: 'Business: create in cloud', message: 'Business saved on this phone. It could not be created in the cloud yet; it will be linked on a later sync.', show: true);
          }
        }
        if (!mounted) return;
        await context.read<Session>().switchBusiness(newId);
        if (!mounted) return;
        showAppMessage(context, 'Business created successfully');
        Navigator.of(context).pop(true);
      } else {
        final b = business;
        if (b == null) return;
        final updated = b.copyWith(
          name: _name.text.trim(),
          ownerName: _owner.text.trim().isEmpty ? null : _owner.text.trim(),
          phone: _phone.text.trim().isEmpty ? null : _phone.text.trim(),
          email: _email.text.trim().isEmpty ? null : _email.text.trim(),
          invoicePhone: _phone.text.trim().isEmpty ? null : _phone.text.trim(),
          invoiceEmail: _email.text.trim().isEmpty ? null : _email.text.trim(),
          gstin: _gstin.text.trim().isEmpty ? null : _gstin.text.trim().toUpperCase(),
          address: _address.text.trim().isEmpty ? null : _address.text.trim(),
          city: _city.text.trim().isEmpty ? null : _city.text.trim(),
          pinCode: _pinCode.text.trim().isEmpty ? null : _pinCode.text.trim(),
          state: _state.text.trim().isEmpty ? null : _state.text.trim(),
          upiId: _upiId.text.trim().isEmpty ? null : _upiId.text.trim(),
          invoicePrefix: _prefix.text.trim().isEmpty ? 'INV' : _prefix.text.trim(),
          taxRegistered: taxRegistered,
        );
        final session = context.read<Session>();
        await Repository.instance.updateBusiness(updated, businessIdOverride: b.id);

        if (session.token != null && session.token!.isNotEmpty) {
          final client = ApiClient()..setToken(session.token!);
          try {
            // This business's own cloud business (never another business's).
            // Not linked yet: found the same safe way sync does it.
            final cloudBizId = b.id == null
                ? null
                : (await Repository.instance.cloudBusinessIdFor(b.id!) ??
                    await SyncEngine.instance.cloudBusinessFor(b.id!));
            if (cloudBizId != null && cloudBizId.isNotEmpty) {
              await BusinessService(client).updateBusiness(
                cloudBizId,
                name: updated.name,
                ownerName: updated.ownerName,
                phone: updated.phone,
                email: updated.email,
                gstin: updated.gstin,
                pan: updated.pan,
                address: updated.address,
                city: updated.city,
                state: updated.state,
                pinCode: updated.pinCode,
                country: updated.country,
                industry: updated.industry,
                taxRegistered: updated.taxRegistered,
                invoicePrefix: updated.invoicePrefix,
                upiId: updated.upiId,
              ).timeout(const Duration(seconds: 4));
            }
            // Not linked and no clear match: nothing is created or changed in the
            // cloud (a guess could duplicate or overwrite another business).
          } catch (e) {
            ErrorReporter.report(e, where: 'Business: update in cloud', message: 'Saved on this phone, but the cloud copy of the business details could not be updated. Try saving again when online.', show: true);
          }
        }

        if (mounted) {
          showAppMessage(context, 'Business updated ✓');
          Navigator.of(context).pop(true);
        }
      }
    } catch (e) {
      if (mounted) showAppMessage(context, 'Could not save: $e', error: true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.isNew ? 'Create business' : 'Business profile'),
        ),
        body: business == null
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : ListView(padding: const EdgeInsets.all(16), children: [
                if (widget.isNew) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: StitchColors.primary.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: StitchColors.primary.withValues(alpha: 0.2)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.bolt_rounded, color: StitchColors.primary, size: 20),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Enter your GST number below to auto-fill business name, owner & state!',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: StitchColors.primary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                AppTextField(
                  controller: _gstin,
                  label: 'GSTIN (15 characters)',
                  hint: 'e.g. 29AAAAA0000A1Z5',
                  onChanged: (v) {
                    final clean = v.trim().toUpperCase();
                    if (clean.length == 15) {
                      _fetchGstDetails(clean);
                    } else if (gstStatusMessage != null) {
                      setState(() => gstStatusMessage = null);
                    }
                  },
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    return GstService.isValidGstinFormat(v.trim()) ? null : 'Invalid GSTIN format';
                  },
                ),
                if (gstStatusMessage != null) ...[
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Text(
                      gstStatusMessage!,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: StitchColors.success),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                AppTextField(controller: _name, label: 'Business name *'),
                const SizedBox(height: 12),
                AppTextField(controller: _owner, label: 'Owner name'),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: AppTextField(
                      controller: _phone,
                      label: 'Phone / Mobile',
                      hint: 'e.g. +91 98765 43210',
                      icon: Icons.phone_outlined,
                      keyboardType: TextInputType.phone,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppTextField(
                      controller: _email,
                      label: 'Email',
                      hint: 'e.g. contact@business.com',
                      icon: Icons.email_outlined,
                      keyboardType: TextInputType.emailAddress,
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                AppTextField(
                  controller: _address,
                  label: 'Business address',
                  hint: 'Shop / Building, Street, Area',
                  icon: Icons.location_on_outlined,
                  maxLines: 2,
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: AppTextField(controller: _city, label: 'City')),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppTextField(
                      controller: _pinCode,
                      label: 'PIN Code',
                      hint: 'e.g. 560001',
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                AppTextField(controller: _state, label: 'State'),
                const SizedBox(height: 12),
                AppTextField(controller: _prefix, label: 'Invoice prefix', hint: 'INV'),
                const SizedBox(height: 12),
                AppTextField(controller: _upiId, label: 'UPI VPA (for QR payment, e.g. store@upi)'),
                const SizedBox(height: 8),
                Card(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: SwitchListTile(
                    value: taxRegistered,
                    onChanged: (v) => setState(() => taxRegistered = v),
                    title: const Text('GST registered', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    subtitle: const Text('Shows GSTIN and charges tax on invoices', style: TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: AsyncButton(
                    loading: saving,
                    label: widget.isNew ? 'Create business' : 'Save changes',
                    onPressed: _save,
                  ),
                ),
                if (!widget.isNew) ...[
                  const SizedBox(height: 24),
                  TextButton.icon(
                    onPressed: () => context.read<Session>().logout(),
                    icon: const Icon(Icons.logout_rounded, size: 18),
                    label: const Text('Sign out & switch business'),
                    style: TextButton.styleFrom(foregroundColor: StitchColors.error),
                  ),
                ],
              ]),
      );
}