import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../theme/stitch_theme.dart';
import '../utils/widgets.dart';
import 'other_devices_banner.dart';
import 'sync_engine.dart';

/// Every phone and computer of this business with its last sync, and the name
/// of this phone as the others see it.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late Future<List<OtherDevice>?> _devices = SyncEngine.instance.allDevices();

  Future<void> _reload() async {
    await SyncEngine.instance.syncNow(force: true);
    setState(() => _devices = SyncEngine.instance.allDevices());
    await _devices;
  }

  Future<void> _rename() async {
    final sync = SyncEngine.instance;
    final automatic = await sync.automaticDeviceName();
    if (!mounted) return;
    final controller = TextEditingController(text: sync.customDeviceName ?? '');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Name this phone'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(hintText: automatic, helperText: 'For example "Counter 1" or "Ramesh\'s phone"'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: const Text('Save')),
        ],
      ),
    );
    if (name == null) return;
    await sync.setDeviceName(name);
    if (!mounted) return;
    showAppMessage(context, name.trim().isEmpty ? 'Using the automatic name' : 'This phone is now "${name.trim()}"');
    setState(() => _devices = SyncEngine.instance.allDevices());
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncEngine>();
    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            Card(
              child: ListTile(
                leading: const Icon(Icons.smartphone_rounded, color: StitchColors.primary),
                title: Text(sync.customDeviceName ?? 'This phone', style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(sync.lastOkSyncAt == null
                    ? 'Not synced yet'
                    : 'Last uploaded ${whenText(sync.lastOkSyncAt!)}'),
                trailing: TextButton(onPressed: _rename, child: const Text('Rename')),
              ),
            ),
            const SizedBox(height: 18),
            const Text('All devices of this business',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
            const SizedBox(height: 8),
            FutureBuilder<List<OtherDevice>?>(
              future: _devices,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
                }
                final list = snap.data;
                if (list == null) {
                  return const _Note('Connect to the internet to see your other devices.');
                }
                if (list.isEmpty) return const _Note('No device has reported yet.');
                return Column(children: [for (final d in list) _DeviceTile(d)]);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile(this.d);

  final OtherDevice d;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (d.state) {
      'waiting' => ('${d.pendingCount} not uploaded', const Color(0xFFB26A00)),
      'error' => ('${d.failedCount} refused', const Color(0xFFB42318)),
      'offline' => ('Offline', const Color(0xFF475467)),
      _ => ('Up to date', const Color(0xFF047857)),
    };
    final detail = d.state == 'synced'
        ? 'Last online ${d.lastSeenAt == null ? '—' : whenText(d.lastSeenAt!)}'
        : describeOtherDevice(d);
    return Card(
      child: ListTile(
        leading: Icon(
          d.name.contains('PC') || d.name.contains('Mac') ? Icons.computer_rounded : Icons.smartphone_rounded,
          color: StitchColors.primary,
        ),
        title: Text(d.isThisDevice ? '${d.name} (this phone)' : d.name, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Padding(padding: const EdgeInsets.only(top: 2), child: Text(detail)),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
          child: Text(label, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
        ),
        isThreeLine: d.state != 'synced',
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.all(24), child: Text(text, textAlign: TextAlign.center));
}
