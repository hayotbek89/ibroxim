import 'package:flutter_blue_plus/flutter_blue_plus.dart' as fbp;
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart' as fbs;

enum BoschDeviceType { classic, ble }

/// Unified view of a discovered Bluetooth device — Classic RFCOMM/SPP or BLE.
///
/// The underlying platform object is kept around so the manager can open the
/// right connection type without re-discovering.
class BoschDevice {
  final BoschDeviceType type;
  final String id; // MAC address (Classic) or remote id (BLE)
  final String name;
  final int? rssi;
  final bool paired;
  final Object platformDevice; // fbs.BluetoothDevice or fbp.BluetoothDevice

  const BoschDevice({
    required this.type,
    required this.id,
    required this.name,
    required this.platformDevice,
    this.rssi,
    this.paired = false,
  });

  factory BoschDevice.fromClassic(fbs.BluetoothDevice d) => BoschDevice(
        type: BoschDeviceType.classic,
        id: d.address,
        name: d.name ?? 'Unknown',
        paired: d.isBonded,
        platformDevice: d,
      );

  factory BoschDevice.fromBle(fbp.ScanResult r) => BoschDevice(
        type: BoschDeviceType.ble,
        id: r.device.remoteId.str,
        name: r.device.platformName.isNotEmpty
            ? r.device.platformName
            : (r.advertisementData.advName.isNotEmpty
                ? r.advertisementData.advName
                : 'Unknown'),
        rssi: r.rssi,
        platformDevice: r.device,
      );

  factory BoschDevice.fromBleDevice(fbp.BluetoothDevice d, {int? rssi}) =>
      BoschDevice(
        type: BoschDeviceType.ble,
        id: d.remoteId.str,
        name: d.platformName.isNotEmpty ? d.platformName : 'Unknown',
        rssi: rssi,
        platformDevice: d,
      );

  String get typeLabel =>
      type == BoschDeviceType.classic ? 'Classic' : 'BLE';

  String get displayTitle {
    final tag = paired ? ' [paired]' : '';
    return '$name ($id)$tag';
  }

  String get displaySubtitle {
    final r = rssi != null ? '  ${rssi!} dBm' : '';
    return '$typeLabel$r';
  }

  @override
  bool operator ==(Object other) =>
      other is BoschDevice && other.id == id && other.type == type;

  @override
  int get hashCode => Object.hash(id, type);
}
