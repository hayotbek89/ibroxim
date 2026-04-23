import 'dart:convert';
import 'dart:typed_data';

/// Best-effort Bosch measurement parser.
///
/// Strategy (in order):
///  1. ASCII with unit — "1234 mm", "123 cm", "1.23 m"
///  2. ASCII bare number (2..6 digits)
///  3. Binary Little-Endian float32 window scan (plausible mm range)
///  4. Binary Little-Endian uint32 / uint16 window scan (plausible mm range)
///
/// If your specific Bosch model uses a framed binary protocol (header + length
/// + payload + CRC), replace this with a model-specific parser — but this
/// fallback handles many devices that send plain mm/float values.
class MeasurementParser {
  static final RegExp _withUnit = RegExp(
    r'(\d+(?:\.\d+)?)\s*(mm|cm|m)\b',
    caseSensitive: false,
  );
  static final RegExp _digitsOnly = RegExp(r'(\d{2,6})');

  static const int _minMm = 10;
  static const int _maxMm = 200000;

  static int? tryParseMm(Uint8List bytes) {
    if (bytes.isEmpty) return null;
    return _tryAscii(bytes) ?? _tryBinary(bytes);
  }

  static int? _tryAscii(Uint8List bytes) {
    // ascii.decode is fine because allowInvalid keeps bytes that are not ASCII
    // as replacement chars; the regex just won't match them.
    final text = ascii.decode(bytes, allowInvalid: true);

    double? v;
    final m1 = _withUnit.firstMatch(text);
    if (m1 != null) {
      final num = double.tryParse(m1.group(1)!);
      if (num == null) return null;
      switch (m1.group(2)!.toLowerCase()) {
        case 'mm':
          v = num;
          break;
        case 'cm':
          v = num * 10.0;
          break;
        case 'm':
          v = num * 1000.0;
          break;
        default:
          return null;
      }
    } else {
      final m2 = _digitsOnly.firstMatch(text);
      if (m2 == null) return null;
      final n = int.tryParse(m2.group(1)!);
      if (n == null) return null;
      v = n.toDouble();
    }

    return _clamp(v.toInt());
  }

  static int? _tryBinary(Uint8List bytes) {
    if (bytes.length < 2) return null;
    final bd = ByteData.sublistView(bytes);

    // 1. Float32 LE sliding window — common for Bosch BLE notifications that
    //    carry the distance in meters as IEEE float.
    for (int i = 0; i + 4 <= bytes.length; i++) {
      final f = bd.getFloat32(i, Endian.little);
      if (!f.isFinite) continue;
      // meters → mm
      final mmFromMeters = (f * 1000).round();
      final candidate = _clamp(mmFromMeters);
      if (candidate != null) return candidate;
      // or already in mm
      final direct = _clamp(f.round());
      if (direct != null) return direct;
    }

    // 2. uint32 LE as mm
    for (int i = 0; i + 4 <= bytes.length; i++) {
      final u = bd.getUint32(i, Endian.little);
      final candidate = _clamp(u);
      if (candidate != null) return candidate;
    }

    // 3. uint16 LE as mm
    for (int i = 0; i + 2 <= bytes.length; i++) {
      final u = bd.getUint16(i, Endian.little);
      final candidate = _clamp(u);
      if (candidate != null) return candidate;
    }

    return null;
  }

  static int? _clamp(int mm) {
    if (mm < _minMm || mm > _maxMm) return null;
    return mm;
  }
}
