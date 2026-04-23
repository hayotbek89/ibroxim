import 'dart:async';

import 'package:flutter/material.dart';

import '../bluetooth/bosch_bluetooth_manager.dart';
import '../bluetooth/bosch_device.dart';

/// Unified picker: shows Classic + BLE devices in one list.
/// Pre-populates with paired Classic devices and already-connected BLE devices,
/// then appends results from a live Classic+BLE scan.
Future<BoschDevice?> showDevicePicker({
  required BuildContext context,
  required BoschBluetoothManager bluetooth,
}) async {
  final paired = await bluetooth.getBondedClassicDevices();
  final knownBle = await bluetooth.getKnownBleDevices();
  if (!context.mounted) return null;

  return showDialog<BoschDevice>(
    context: context,
    builder: (ctx) => _DevicePickerDialog(
      bluetooth: bluetooth,
      initial: [...paired, ...knownBle],
    ),
  );
}

class _DevicePickerDialog extends StatefulWidget {
  final BoschBluetoothManager bluetooth;
  final List<BoschDevice> initial;

  const _DevicePickerDialog({
    required this.bluetooth,
    required this.initial,
  });

  @override
  State<_DevicePickerDialog> createState() => _DevicePickerDialogState();
}

class _DevicePickerDialogState extends State<_DevicePickerDialog> {
  final Map<String, BoschDevice> _devices = {};
  StreamSubscription<BoschDevice>? _sub;
  StreamSubscription<bool>? _scanSub;
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    for (final d in widget.initial) {
      _devices[_key(d)] = d;
    }
    _scanSub = widget.bluetooth.scanning.listen((s) {
      if (mounted) setState(() => _scanning = s);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scanSub?.cancel();
    widget.bluetooth.stopDiscovery();
    super.dispose();
  }

  String _key(BoschDevice d) => '${d.type.name}:${d.id}';

  void _startScan() {
    if (_scanning) return;
    _sub ??= widget.bluetooth.devicesFound.listen((dev) {
      final k = _key(dev);
      final existing = _devices[k];
      // Keep the stronger entry (paired/newer rssi)
      if (existing == null ||
          (dev.rssi != null && (existing.rssi ?? -999) < dev.rssi!) ||
          (dev.paired && !existing.paired)) {
        setState(() => _devices[k] = dev);
      }
    });
    widget.bluetooth.startDiscovery();
  }

  @override
  Widget build(BuildContext context) {
    final entries = _devices.values.toList()
      ..sort((a, b) {
        // paired first, then stronger RSSI
        if (a.paired != b.paired) return a.paired ? -1 : 1;
        final ar = a.rssi ?? -999;
        final br = b.rssi ?? -999;
        return br.compareTo(ar);
      });

    return AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('Select Bosch device')),
          if (_scanning)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: entries.isEmpty
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'No devices yet. Tap Scan to discover Classic and BLE '
                  'devices nearby, or pair your Bosch device in Android '
                  'Bluetooth settings first.',
                ),
              )
            : ListView.builder(
                shrinkWrap: true,
                itemCount: entries.length,
                itemBuilder: (_, i) {
                  final d = entries[i];
                  return ListTile(
                    dense: true,
                    leading: _TypeBadge(type: d.type),
                    title: Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      '${d.id}  ·  ${d.displaySubtitle}${d.paired ? "  ·  paired" : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Navigator.of(context).pop(d),
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _startScan,
          child: Text(_scanning ? 'Scanning...' : 'Scan'),
        ),
      ],
    );
  }
}

class _TypeBadge extends StatelessWidget {
  final BoschDeviceType type;
  const _TypeBadge({required this.type});

  @override
  Widget build(BuildContext context) {
    final isClassic = type == BoschDeviceType.classic;
    final bg = isClassic ? const Color(0xFF1976D2) : const Color(0xFF388E3C);
    final label = isClassic ? 'SPP' : 'BLE';
    return Container(
      width: 40,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          fontSize: 11,
        ),
      ),
    );
  }
}
