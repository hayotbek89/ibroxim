import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart' as fbp;
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart' as fbs;

import 'bosch_device.dart';
import 'measurement_parser.dart';

/// Unified Bluetooth manager: handles BOTH Classic RFCOMM/SPP and BLE (GATT)
/// Bosch laser devices.
///
/// - Classic: uses `flutter_bluetooth_serial` (Android only). Reads raw bytes
///   from the SPP input stream.
/// - BLE: uses `flutter_blue_plus`. After connect, discovers all services and
///   subscribes to every characteristic that supports notify/indicate, feeding
///   all incoming bytes into [MeasurementParser].
///
/// The parser is best-effort; raw bytes are exposed via [raw] so you can log
/// them and write a model-specific parser if needed.
class BoschBluetoothManager {
  final fbs.FlutterBluetoothSerial _classicAdapter =
      fbs.FlutterBluetoothSerial.instance;

  final StreamController<BoschDevice> _devicesFound =
      StreamController<BoschDevice>.broadcast();
  final StreamController<String> _status =
      StreamController<String>.broadcast();
  final StreamController<Uint8List> _raw =
      StreamController<Uint8List>.broadcast();
  final StreamController<int> _measurementsMm =
      StreamController<int>.broadcast();
  final StreamController<bool> _scanning =
      StreamController<bool>.broadcast();

  Stream<BoschDevice> get devicesFound => _devicesFound.stream;
  Stream<String> get status => _status.stream;
  Stream<Uint8List> get raw => _raw.stream;
  Stream<int> get measurementsMm => _measurementsMm.stream;
  Stream<bool> get scanning => _scanning.stream;

  // Classic state
  fbs.BluetoothConnection? _classicConnection;
  StreamSubscription<Uint8List>? _classicInputSub;
  StreamSubscription<fbs.BluetoothDiscoveryResult>? _classicDiscoverySub;

  // BLE state
  fbp.BluetoothDevice? _bleDevice;
  StreamSubscription<List<fbp.ScanResult>>? _bleScanSub;
  StreamSubscription<fbp.BluetoothConnectionState>? _bleConnStateSub;
  final List<StreamSubscription<List<int>>> _bleValueSubs = [];

  BoschDevice? _connectedDevice;
  bool _readerActive = false;
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;

  // ========== capabilities ==========

  Future<bool> isBluetoothSupported() async {
    // BLE supported check — works on both Android and iOS
    try {
      return await fbp.FlutterBluePlus.isSupported;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isBluetoothEnabled() async {
    try {
      final adapterState =
          await fbp.FlutterBluePlus.adapterState.first.timeout(
        const Duration(seconds: 2),
        onTimeout: () => fbp.BluetoothAdapterState.unknown,
      );
      if (adapterState == fbp.BluetoothAdapterState.on) return true;
    } catch (_) {}
    // Fallback via Classic API (Android)
    return (await _classicAdapter.isEnabled) ?? false;
  }

  Future<void> requestEnable() async {
    try {
      await fbp.FlutterBluePlus.turnOn();
    } catch (_) {
      try {
        await _classicAdapter.requestEnable();
      } catch (_) {}
    }
  }

  /// Paired Classic devices, surfaced as [BoschDevice]s so the picker can
  /// display them alongside freshly discovered ones.
  Future<List<BoschDevice>> getBondedClassicDevices() async {
    try {
      final list = await _classicAdapter.getBondedDevices();
      return list.map(BoschDevice.fromClassic).toList();
    } catch (_) {
      return const <BoschDevice>[];
    }
  }

  /// Already connected / known BLE devices (e.g. system-connected).
  Future<List<BoschDevice>> getKnownBleDevices() async {
    try {
      final list = fbp.FlutterBluePlus.connectedDevices;
      return list.map((d) => BoschDevice.fromBleDevice(d)).toList();
    } catch (_) {
      return const <BoschDevice>[];
    }
  }

  // ========== discovery ==========

  /// Kicks off BOTH Classic discovery and BLE scan in parallel.
  void startDiscovery() {
    stopDiscovery();
    _status.add('Scanning (Classic + BLE)...');
    _scanning.add(true);
    _startClassicDiscovery();
    _startBleScan();
  }

  void _startClassicDiscovery() {
    try {
      _classicDiscoverySub = _classicAdapter.startDiscovery().listen(
        (result) {
          _devicesFound.add(BoschDevice.fromClassic(result.device));
        },
        onError: (Object e) {
          _status.add('Classic scan error: $e');
        },
        onDone: () {
          _status.add('Classic scan finished');
        },
      );
    } catch (e) {
      _status.add('Classic scan failed: $e');
    }
  }

  Future<void> _startBleScan() async {
    try {
      _bleScanSub = fbp.FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          _devicesFound.add(BoschDevice.fromBle(r));
        }
      }, onError: (Object e) {
        _status.add('BLE scan error: $e');
      });

      await fbp.FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 20),
        androidUsesFineLocation: false,
      );
    } catch (e) {
      _status.add('BLE scan failed: $e');
    }
  }

  Future<void> stopDiscovery() async {
    await _classicDiscoverySub?.cancel();
    _classicDiscoverySub = null;
    try {
      await _classicAdapter.cancelDiscovery();
    } catch (_) {}

    await _bleScanSub?.cancel();
    _bleScanSub = null;
    try {
      if (fbp.FlutterBluePlus.isScanningNow) {
        await fbp.FlutterBluePlus.stopScan();
      }
    } catch (_) {}

    _scanning.add(false);
  }

  // ========== connect ==========

  Future<void> connect(BoschDevice device) async {
    _status.add('Connecting to ${device.name} (${device.typeLabel})...');
    await stopDiscovery();
    await _closeInternal();

    try {
      if (device.type == BoschDeviceType.classic) {
        await _connectClassic(device);
      } else {
        await _connectBle(device);
      }
      _connectedDevice = device;
      _reconnectAttempt = 0;
      _status.add('Connected: ${device.name} (${device.typeLabel})');
    } catch (e) {
      _status.add('Connect error: $e');
      _scheduleReconnect(device);
    }
  }

  Future<void> _connectClassic(BoschDevice device) async {
    final conn = await fbs.BluetoothConnection.toAddress(device.id);
    _classicConnection = conn;
  }

  Future<void> _connectBle(BoschDevice device) async {
    final d = device.platformDevice as fbp.BluetoothDevice;
    _bleDevice = d;

    _bleConnStateSub?.cancel();
    _bleConnStateSub = d.connectionState.listen((state) {
      if (state == fbp.BluetoothConnectionState.disconnected) {
        _onStreamClosed();
      }
    });

    await d.connect(
      timeout: const Duration(seconds: 15),
      autoConnect: false,
    );

    // Request larger MTU on Android — many Bosch devices send multi-byte
    // binary packets, 23-byte default is tight.
    try {
      await d.requestMtu(185);
    } catch (_) {}
  }

  // ========== measurement ==========

  /// Starts reading measurement data from the connected device.
  ///  - Classic: listens to the input stream.
  ///  - BLE: discovers services and subscribes to every notifying char.
  Future<void> startMeasurement() async {
    final device = _connectedDevice;
    if (device == null) {
      _status.add('Not connected');
      return;
    }
    if (_readerActive) return;
    _readerActive = true;

    if (device.type == BoschDeviceType.classic) {
      _startClassicReader();
    } else {
      await _startBleReader();
    }
  }

  void _startClassicReader() {
    final conn = _classicConnection;
    if (conn == null || !conn.isConnected) {
      _status.add('Classic: not connected');
      _readerActive = false;
      return;
    }

    _classicInputSub = conn.input?.listen(
      (Uint8List chunk) {
        _raw.add(chunk);
        final mm = MeasurementParser.tryParseMm(chunk);
        if (mm != null) _measurementsMm.add(mm);
      },
      onError: (Object e) {
        _status.add('Read error: $e');
        _onStreamClosed();
      },
      onDone: _onStreamClosed,
      cancelOnError: true,
    );
  }

  Future<void> _startBleReader() async {
    final d = _bleDevice;
    if (d == null) {
      _status.add('BLE: not connected');
      _readerActive = false;
      return;
    }

    final List<fbp.BluetoothService> services;
    try {
      services = await d.discoverServices();
    } catch (e) {
      _status.add('BLE service discovery failed: $e');
      _readerActive = false;
      return;
    }

    int notifyCount = 0;
    for (final s in services) {
      for (final c in s.characteristics) {
        final props = c.properties;
        if (!(props.notify || props.indicate)) continue;
        try {
          await c.setNotifyValue(true);
          final sub = c.lastValueStream.listen((value) {
            final bytes = Uint8List.fromList(value);
            if (bytes.isEmpty) return;
            _raw.add(bytes);
            final mm = MeasurementParser.tryParseMm(bytes);
            if (mm != null) _measurementsMm.add(mm);
          }, onError: (Object e) {
            _status.add('BLE notify error: $e');
          });
          _bleValueSubs.add(sub);
          notifyCount++;
        } catch (_) {
          // Skip characteristics that refuse notify (permissions, etc.)
        }
      }
    }

    if (notifyCount == 0) {
      _status.add(
        'BLE: no notifying characteristics found on this device',
      );
    } else {
      _status.add('BLE: subscribed to $notifyCount characteristic(s)');
    }
  }

  // ========== disconnect / teardown ==========

  Future<void> disconnect() async {
    _status.add('Disconnected');
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _closeInternal();
  }

  Future<void> shutdown() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await stopDiscovery();
    await _closeInternal();
    await _devicesFound.close();
    await _status.close();
    await _raw.close();
    await _measurementsMm.close();
    await _scanning.close();
  }

  void _onStreamClosed() {
    _readerActive = false;
    final device = _connectedDevice;
    unawaited(_closeInternal());
    _status.add('Disconnected');
    if (device != null) {
      _scheduleReconnect(device);
    }
  }

  Future<void> _closeInternal() async {
    // Classic teardown
    await _classicInputSub?.cancel();
    _classicInputSub = null;
    try {
      await _classicConnection?.close();
    } catch (_) {}
    _classicConnection = null;

    // BLE teardown
    for (final s in _bleValueSubs) {
      await s.cancel();
    }
    _bleValueSubs.clear();
    await _bleConnStateSub?.cancel();
    _bleConnStateSub = null;
    try {
      await _bleDevice?.disconnect();
    } catch (_) {}
    _bleDevice = null;

    _connectedDevice = null;
    _readerActive = false;
  }

  void _scheduleReconnect(BoschDevice device) {
    _reconnectTimer?.cancel();
    _reconnectAttempt++;
    final attempt = _reconnectAttempt;
    final backoffMs = math.min(30000, 1000 * attempt * attempt);
    _status.add('Reconnecting in ${backoffMs ~/ 1000}s (attempt $attempt)');
    _reconnectTimer = Timer(Duration(milliseconds: backoffMs), () async {
      if (!(await isBluetoothEnabled())) {
        _scheduleReconnect(device);
        return;
      }
      try {
        await connect(device);
      } catch (_) {
        _scheduleReconnect(device);
      }
    });
  }
}
