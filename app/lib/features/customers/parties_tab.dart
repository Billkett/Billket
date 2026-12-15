import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/money.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../customers/customer_detail_screen.dart';
import '../customers/customer_form.dart';
import '../suppliers/supplier_detail_screen.dart';
import '../suppliers/supplier_form.dart';
import '../../l10n/app_localizations.dart';
import '../../core/staff_permissions.dart';
import '../../utils/delete_action_sheet.dart';
import 'party_excel_export.dart';
import '../subscription/plan_gate.dart';

/// Press and hold a customer or supplier: confirm, then hide it. Old bills
/// keep the party; Recently deleted can bring it back for 12 hours.
Future<bool> _deleteParty(BuildContext context,
    {required bool customer, required int id, required String name, String? phone, required int balance}) async {
  final session = context.read<Session>();
  if (!session.has(StaffPermission.partiesDelete)) {
    await showNoPermission(context, StaffPermission.partiesDelete);
    return false;
  }
  final kind = customer ? 'customer' : 'supplier';
  final String? warning = balance == 0
      ? null
      : customer
          ? (balance > 0
              ? '${formatPaise(balance)} is still to be received from $name. It stays in your reports.'
              : '$name has an advance of ${formatPaise(-balance)}. It stays in your reports.')
          : (balance > 0
              ? 'You still owe $name ${formatPaise(balance)}. It stays in your reports.'
              : '$name holds ${formatPaise(-balance)} of your advance. It stays in your reports.');
  final ok = await showDeleteActionSheet(
    context,
    title: 'Delete $name?',
    subtitle: (phone ?? '').isEmpty ? (customer ? 'Customer' : 'Supplier') : phone,
    icon: customer ? Icons.person_remove_rounded : Icons.store_mall_directory_outlined,
    deleteLabel: 'Delete $kind',
    warning: warning,
    notes: [
      'Removed from your $kind list on all your phones.',
      'Old bills and payments with $name are kept.',
      'Restore within 12 hours from Cloud Backup › Recently deleted.',
    ],
  );
  if (!ok || !context.mounted) return false;
  try {
    final biz = session.businessId!;
    if (customer) {
      await Repository.instance.softDeleteCustomer(biz, id);
    } else {
      await Repository.instance.softDeleteSupplier(biz, id);
    }
    if (context.mounted) showAppMessage(context, '$name deleted');
    return true;
  } catch (e) {
    if (context.mounted) showAppMessage(context, 'Could not delete: $e', error: true);
    return false;
  }
}

class PartiesTab extends StatefulWidget {
  const PartiesTab({super.key});
  @override
  State<PartiesTab> createState() => _PartiesTabState();
}

class _PartiesTabState extends State<PartiesTab> {
  int segment = 0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            expandedInsets: EdgeInsets.zero,
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
            segments: [
              ButtonSegment(
                value: 0,
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    l10n.text('customers'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              ButtonSegment(
                value: 1,
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    l10n.text('suppliers'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            selected: {segment},
            onSelectionChanged: (s) => setState(() => segment = s.first),
          ),
        ),
      ),
      Expanded(
        child: segment == 0 ? const CustomerListTab() : const SupplierListTab(),
      ),
    ]);
  }
}

class CustomerListTab extends StatefulWidget {
  const CustomerListTab({super.key});
  @override
  State<CustomerListTab> createState() => _CustomerListTabState();
}

class _CustomerListTabState extends State<CustomerListTab> {
  final search = TextEditingController();
  List<CustomerLite>? items;
  String query = '';

  Future<void> _load() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final repo = Repository.instance;
    final customers = await repo.customers(businessId);
    final resolved = await Future.wait(customers.map((c) async => CustomerLite(
          c,
          await repo.partyBalance(businessId, 'customer', c.id!),
        )));
    if (!mounted) return;
    setState(() => items = resolved);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _add() {
    final businessId = context.read<Session>().businessId!;
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      builder: (_) => CustomerFormSheet(onSaved: _load, businessId: businessId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = items ?? const <CustomerLite>[];
    final filtered = query.trim().isEmpty
        ? all
        : all.where((c) => (c.name.toLowerCase().contains(query.toLowerCase())) ||
            (c.phone ?? '').contains(query)).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: search,
              onChanged: (v) => setState(() => query = v),
              decoration: InputDecoration(
                hintText: context.l10n.text('search_customers_or_phone'),
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 48,
            height: 48,
            child: OutlinedButton(
              key: const ValueKey('customer-list-download'),
              onPressed: items == null
                  ? null
                  : () => showPartyExportSheet(context,
                      customers: true,
                      rows: [for (final c in items ?? const <CustomerLite>[]) (customer: c.customer, supplier: null, balance: c.balance)]),
              style: OutlinedButton.styleFrom(padding: EdgeInsets.zero),
              child: const Icon(Icons.file_download_outlined, size: 20),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 48,
            height: 48,
            child: FilledButton(
              onPressed: _add,
              style: FilledButton.styleFrom(padding: EdgeInsets.zero),
              child: const Icon(Icons.person_add_alt_1_rounded, size: 20),
            ),
          ),
        ]),
      ),
      Expanded(
        child: items == null
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : filtered.isEmpty
                ? ListView(children: [
                    AppEmptyState(
                      icon: Icons.people_alt_outlined,
                      title: context.l10n.text('no_customers_found'),
                    )
                  ])
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, kFabListClearance),
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final c = filtered[i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _CustomerTile(
                            customer: c,
                            onLongPress: () async {
                              if (await _deleteParty(context,
                                  customer: true, id: c.id, name: c.name, phone: c.phone, balance: c.balance)) {
                                _load();
                              }
                            },
                            onTap: () async {
                          await Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => CustomerDetailScreen(customerId: c.id)));
                          _load();
                        }),
                      );
                    },
                  ),
      ),
    ]);
  }
}

class CustomerLite {
  CustomerLite(this.customer, this.balance);
  final Customer customer;
  final int balance;
  int get id => customer.id!;
  String get name => customer.name;
  String? get phone => customer.phone;
  int get creditLimit => customer.creditLimit;
}

class _CustomerTile extends StatelessWidget {
  const _CustomerTile({required this.customer, required this.onTap, this.onLongPress});
  final CustomerLite customer;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  @override
  Widget build(BuildContext context) {
    final balance = customer.balance;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(12),
      child: AppCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          InitialsAvatar(customer.name, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(customer.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(customer.phone ?? 'No phone', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(formatPaise(balance),
                style: moneyStyle(
                    fontSize: 13,
                    color: balance > 0
                        ? StitchColors.warning
                        : balance < 0
                            ? StitchColors.success
                            : StitchColors.textSecondary)),
            const SizedBox(height: 3),
            Text(balance > 0 ? 'To receive' : balance < 0 ? 'Advance' : 'Clear',
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: balance > 0 ? StitchColors.warning : StitchColors.textSecondary)),
          ]),
        ]),
      ),
    );
  }
}

class SupplierListTab extends StatefulWidget {
  const SupplierListTab({super.key});
  @override
  State<SupplierListTab> createState() => _SupplierListTabState();
}

class _SupplierListTabState extends State<SupplierListTab> {
  final search = TextEditingController();
  List<SupplierLite>? items;
  String query = '';

  Future<void> _load() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final repo = Repository.instance;
    final suppliers = await repo.suppliers(businessId);
    final resolved = await Future.wait(suppliers.map((s) async => SupplierLite(
          s,
          await repo.partyBalance(businessId, 'supplier', s.id!),
        )));
    if (!mounted) return;
    setState(() => items = resolved);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _add() {
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      builder: (_) => SupplierFormSheet(
        onSaved: _load,
        businessId: context.read<Session>().businessId!,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = items ?? const <SupplierLite>[];
    final filtered = query.trim().isEmpty
        ? all
        : all.where((s) => s.name.toLowerCase().contains(query.toLowerCase())).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: search,
              onChanged: (v) => setState(() => query = v),
              decoration: InputDecoration(
                hintText: context.l10n.text('search_suppliers'),
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 48,
            height: 48,
            child: OutlinedButton(
              key: const ValueKey('supplier-list-download'),
              onPressed: items == null
                  ? null
                  : () => showPartyExportSheet(context,
                      customers: false,
                      rows: [for (final s in items ?? const <SupplierLite>[]) (customer: null, supplier: s.supplier, balance: s.balance)]),
              style: OutlinedButton.styleFrom(padding: EdgeInsets.zero),
              child: const Icon(Icons.file_download_outlined, size: 20),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 48,
            height: 48,
            child: FilledButton(
              onPressed: _add,
              style: FilledButton.styleFrom(padding: EdgeInsets.zero),
              child: const Icon(Icons.storefront_outlined, size: 20),
            ),
          ),
        ]),
      ),
      Expanded(
        child: items == null
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : filtered.isEmpty
                ? ListView(children: [
                    AppEmptyState(
                      icon: Icons.storefront_outlined,
                      title: context.l10n.text('no_suppliers_found'),
                    )
                  ])
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, kFabListClearance),
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final s = filtered[i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: InkWell(
                          onTap: () => Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => SupplierDetailScreen(supplierId: s.id))),
                          onLongPress: () async {
                            if (await _deleteParty(context,
                                customer: false, id: s.id, name: s.name, phone: s.phone, balance: s.balance)) {
                              _load();
                            }
                          },
                          borderRadius: BorderRadius.circular(12),
                          child: AppCard(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            child: Row(children: [
                              InitialsAvatar(s.name, size: 40),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(s.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                                  const SizedBox(height: 2),
                                  Text(s.phone ?? 'No phone',
                                      style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                                ]),
                              ),
                              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                                Text(formatPaise(s.balance),
                                    style: moneyStyle(fontSize: 13, color: s.balance > 0 ? StitchColors.error : StitchColors.success)),
                                const SizedBox(height: 3),
                                Text(s.balance > 0 ? 'We owe' : 'Clear',
                                    style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: StitchColors.textSecondary)),
                              ]),
                            ]),
                          ),
                        ),
                      );
                    },
                  ),
      ),
    ]);
  }
}

class SupplierLite {
  SupplierLite(this.supplier, this.balance);
  final Supplier supplier;
  final int balance;
  int get id => supplier.id!;
  String get name => supplier.name;
  String? get phone => supplier.phone;
}