import 'dart:async';
import 'dart:io';

import 'package:app_settings/app_settings.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../bluetooth/bosch_bluetooth_manager.dart';
import '../bluetooth/bosch_device.dart';
import '../widgets/device_picker_dialog.dart';
import '../widgets/measurement_canvas.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final BoschBluetoothManager _bluetooth = BoschBluetoothManager();
  final ImagePicker _picker = ImagePicker();

  StreamSubscription<String>? _statusSub;
  StreamSubscription<int>? _mmSub;

  BoschDevice? _selectedDevice;
  int? _lastMm;
  File? _roomImage;
  String _status = 'Idle';

  @override
  void initState() {
    super.initState();
    _statusSub = _bluetooth.status.listen((s) {
      if (!mounted) return;
      setState(() => _status = s);
      _showSnack(s);
    });
    _mmSub = _bluetooth.measurementsMm.listen((mm) {
      if (!mounted) return;
      setState(() => _lastMm = mm);
    });
  }

  @override
  void dispose() {
    _statusSub?.cancel();
    _mmSub?.cancel();
    _bluetooth.shutdown();
    super.dispose();
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
      );
  }

  /// Request Classic + BLE permissions depending on platform / OS version.
  Future<bool> _ensureBluetoothPermissions() async {
    final perms = <Permission>[];
    if (Platform.isAndroid) {
      // permission_handler handles "Android 12+ vs older" internally,
      // requesting these is safe on all versions — denied perms that don't
      // apply to the current OS come back as granted.
      perms.addAll([
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.bluetoothAdvertise,
        Permission.locationWhenInUse, // needed for BLE scan on Android 11-
      ]);
    } else if (Platform.isIOS) {
      perms.add(Permission.bluetooth);
    }

    if (perms.isEmpty) return true;

    final results = await perms.request();
    final denied = results.entries
        .where((e) =>
            !e.value.isGranted &&
            !e.value.isLimited &&
            !e.value.isRestricted)
        .toList();

    if (denied.isEmpty) return true;

    _showSnack(
      'Permissions denied: ${denied.map((e) => _permName(e.key)).join(', ')}',
    );
    await _showPermissionDialog('Bluetooth');
    return false;
  }

  String _permName(Permission p) =>
      p.toString().replaceAll('Permission.', '');

  Future<bool> _ensureCameraPermission() async {
    final r = await Permission.camera.request();
    if (r.isGranted) return true;
    _showSnack('Camera permission denied');
    await _showPermissionDialog('Camera');
    return false;
  }

  Future<void> _showPermissionDialog(String what) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Permissions required'),
        content: Text(
          'This app needs $what permission to work. Open App Settings and grant it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              AppSettings.openAppSettings();
            },
            child: const Text('Open Settings'),
          ),
        ],
      ),
    );
  }

  Future<void> _onConnect() async {
    if (!await _bluetooth.isBluetoothSupported()) {
      _showSnack('Bluetooth not supported on this device');
      return;
    }
    if (!await _bluetooth.isBluetoothEnabled()) {
      _showSnack('Bluetooth is OFF. Please enable it.');
      await _bluetooth.requestEnable();
      return;
    }
    if (!await _ensureBluetoothPermissions()) return;

    final device = await showDevicePicker(
      context: context,
      bluetooth: _bluetooth,
    );
    if (device == null) return;
    setState(() => _selectedDevice = device);
    await _bluetooth.connect(device);
  }

  Future<void> _onCapture() async {
    if (!await _ensureCameraPermission()) return;
    try {
      final XFile? file = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 85,
      );
      if (file == null) {
        _showSnack('Capture cancelled');
        return;
      }
      setState(() => _roomImage = File(file.path));
    } catch (e) {
      _showSnack('Image error: $e');
    }
  }

  Future<void> _onStart() async {
    if (_selectedDevice == null) {
      _showSnack('Select and connect a Bosch device first');
      return;
    }
    if (!await _ensureBluetoothPermissions()) return;
    await _bluetooth.startMeasurement();
  }

  Future<void> _onDisconnect() async {
    await _bluetooth.disconnect();
    if (!mounted) return;
    setState(() {
      _selectedDevice = null;
      _lastMm = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final mm = _lastMm;
    final selected = _selectedDevice;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Live Measurement'),
        actions: [
          if (selected != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                onPressed: _onDisconnect,
                icon: const Icon(Icons.link_off, size: 18),
                label: const Text('Disconnect'),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: _onConnect,
                    child: const Text('Connect Bosch'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: _onCapture,
                    child: const Text('Capture Image'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: _onStart,
                    child: const Text('Start Measurement'),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _StatusCard(status: _status, device: selected),
                  const SizedBox(height: 12),
                  _MeasureCard(mm: mm),
                  const SizedBox(height: 12),
                  _ImageCard(file: _roomImage),
                  const SizedBox(height: 12),
                  _CanvasCard(mm: mm),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _StatusCard extends StatelessWidget {
  final String status;
  final BoschDevice? device;
  const _StatusCard({required this.status, required this.device});

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Row(
        children: [
          Icon(
            device?.type == BoschDeviceType.ble
                ? Icons.bluetooth_searching
                : Icons.bluetooth,
            size: 18,
            color: const Color(0xFF1976D2),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  status,
                  style: const TextStyle(
                    color: Color(0xFF1A1F36),
                    fontSize: 14,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 2,
                ),
                if (device != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '${device!.typeLabel}  ·  ${device!.name}  ·  ${device!.id}',
                      style: const TextStyle(
                        color: Color(0xFF666677),
                        fontSize: 12,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MeasureCard extends StatelessWidget {
  final int? mm;
  const _MeasureCard({required this.mm});

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            mm == null ? '-- mm' : '$mm mm',
            style: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1A1F36),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Each incoming Bosch measurement updates this instantly.',
            style: TextStyle(color: Color(0xFF666677), fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _ImageCard extends StatelessWidget {
  final File? file;
  const _ImageCard({required this.file});

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'Room photo',
              style: TextStyle(color: Color(0xFF666677), fontSize: 13),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: const Color(0xFFEEF2F7),
                borderRadius: BorderRadius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: file == null
                  ? const SizedBox(
                      height: 140,
                      child: Center(
                        child: Text(
                          'No photo yet',
                          style: TextStyle(color: Color(0xFF888899)),
                        ),
                      ),
                    )
                  : Image.file(file!, fit: BoxFit.contain),
            ),
          ),
        ],
      ),
    );
  }
}

class _CanvasCard extends StatelessWidget {
  final int? mm;
  const _CanvasCard({required this.mm});

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              '2D preview (example)',
              style: TextStyle(color: Color(0xFF666677), fontSize: 13),
            ),
          ),
          MeasurementCanvas(mm: mm),
        ],
      ),
    );
  }
}
