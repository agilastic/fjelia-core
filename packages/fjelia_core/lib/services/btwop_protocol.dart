/// Direct Btwop packet decoding from documented wire facts. See
/// https://github.com/brassdillo/NOOP/blob/781a2b758a39eec33fed6839e7902566e04722d2/docs/BLE_REVERSE_ENGINEERING.md
library;

import 'dart:typed_data';

import 'btwop_device_family.dart';
import 'btwop_framing.dart';

class BtwopDevice {
  const BtwopDevice({
    required this.id,
    required this.name,
    required this.family,
    this.rssi = 0,
  });
  final String id, name;

  /// The band's name as shown: as it advertises itself ("WHOOP …"); an
  /// upstream test firmware's "noop" reads as the band it is.
  String get displayName =>
      name.replaceAll(RegExp(r'\bnoop', caseSensitive: false), 'WHOOP');
  final DeviceFamily family;
  final int rssi;
}

class BtwopSensorRecord {
  const BtwopSensorRecord({
    required this.timestamp,
    this.heartRate,
    this.rrMs = const [],
    this.gravity,
    this.skinTemperatureRaw,
    this.redRaw,
    this.infraredRaw,
    this.respirationRaw,
    this.sleepState,
    this.stepCounter,
    this.spo2Raw,
    this.motion,
    this.activityClass,
  });
  final DateTime timestamp;

  /// An Btwop 5's step counter (frame bytes 57–58): it counts up, wraps at
  /// 65536 and starts again at 0 when the strap restarts. Field map:
  /// OpenStrap/protocol gen5_records.dart.
  final int? stepCounter;

  /// An Btwop 5's own blood-oxygen byte (frame byte 82): set only in sleep,
  /// in bursts of a spot measurement; 80–100 reads as a percentage, other
  /// values (bit 7 set, small codes) are a status, not a reading. 0 when
  /// none; null for other records. Field map: OpenStrap/protocol.
  final int? spo2Raw;

  /// An Btwop 5's movement this second: the largest change of acceleration
  /// between its samples, in g (frame bytes 41–44, f32); null when not
  /// finite. Field map: OpenStrap/protocol.
  final double? motion;

  /// An Btwop 5's own class of the second (frame byte 63): 0 none yet,
  /// 1 walking, 2 running; other values are no class.
  final int? activityClass;
  final int? heartRate;

  /// Beat-to-beat intervals in milliseconds. An Btwop 5 counts them in
  /// 1/1024 s: against its own heart rate, ms read 2.4 % long.
  final List<int> rrMs;

  /// An Btwop 5's sleep state, byte 81's bits 4–5; 0 awake. What 1–3 mean
  /// is not established.
  final int? sleepState;
  final List<double>? gravity;
  final int? skinTemperatureRaw, redRaw, infraredRaw, respirationRaw;
}

/// An Btwop 5 per-second record's (R18) noise: the log-variance of the
/// optical signal the strap measured that second (frame bytes 113–116, f32);
/// lower is cleaner, about −5.3 when quiet. In the strap's own scale, so
/// only comparable with its other seconds. Null when [frame] is not such a
/// record, too short to hold it, or the value is not finite. Field map:
/// OpenStrap/protocol gen5_records.dart (inner offset 105 + 8).
double? btwop5Noise(List<int> frame) {
  if (frame.length < 121 || frame[8] != 47 || frame[9] != 18) return null;
  final v = ByteData.sublistView(
    Uint8List.fromList(frame.sublist(113, 117)),
  ).getFloat32(0, Endian.little);
  return v.isFinite ? v : null;
}

/// Whether an Btwop 5 per-second record (R18) says that second's optical
/// signal was rail-pinned: bits 12–15 of any of its three channel status
/// words (frame bytes 75, 77, 79). False when [frame] is not such a record.
bool btwop5Saturated(List<int> frame) {
  if (frame.length < 85 || frame[8] != 47 || frame[9] != 18) return false;
  return ((btwopU16(frame, 75) | btwopU16(frame, 77) | btwopU16(frame, 79)) &
          0xF000) !=
      0;
}

class BtwopPacket {
  BtwopPacket._(this.bytes, this.family);
  factory BtwopPacket.decode(List<int> bytes, DeviceFamily family) {
    if (!verifyFrame(bytes, family: family).ok) {
      throw const FormatException('Btwop checksum or length mismatch');
    }
    return BtwopPacket._(List.unmodifiable(bytes), family);
  }
  final List<int> bytes;
  final DeviceFamily family;
  int get header => btwopHeaderSize(family);
  int get end => bytes.length - 4;
  int get type => bytes[header];
  int get sequence => bytes[header + 1];
  int get code => bytes[header + 2];
  List<int> get payload => bytes.sublist(header + 3, end);
  bool get isResponse => type == 36 || type == 38;
  bool get isMetadata => type == 49 || type == 56;
  bool get isOffload => [47, 48, 49, 50, 52, 53, 54, 55, 56].contains(type);

  /// Echo exactly these eight bytes, AFTER their entire chunk is durable.
  List<int>? get historyEndData {
    final at = header + 13;
    return isMetadata && code == 2 && end >= at + 8
        ? bytes.sublist(at, at + 8)
        : null;
  }

  int? get batteryPercent {
    if (!isResponse || code != 26 || payload.length < 4) return null;
    final value = family == DeviceFamily.btwop4
        ? (btwopU16(payload, 2) / 10).round()
        : payload[2];
    return value >= 0 && value <= 100 ? value : null;
  }

  int? get clockSeconds => isResponse && code == 11 && payload.length >= 6
      ? btwopU32(payload, 2)
      : null;

  /// Unknown layouts stay in the durable raw archive, with no guessed fields.
  BtwopSensorRecord? sensor({
    required DateTime now,
    int? clockSeconds,
    DateTime? clockAt,
  }) {
    int tsAt, hrAt, rrAt, rrFirst;
    int? gravityAt, tempAt, redAt, irAt, respAt, sleepAt, stepAt, spo2At;
    int? motionAt, classAt;
    var maxRr = 4;
    if (type == 40) {
      tsAt = header + 2;
      hrAt = header + 8;
      rrAt = header + 9;
      rrFirst = header + 10;
    } else if (type == 47 && family == DeviceFamily.btwop5 && sequence == 18) {
      tsAt = 15;
      hrAt = 22;
      rrAt = 23;
      rrFirst = 24;
      gravityAt = 45;
      tempAt = 73;
      sleepAt = 81;
      stepAt = 57;
      spo2At = 82;
      motionAt = 41;
      classAt = 63;
    } else if (type == 47 &&
        family == DeviceFamily.btwop4 &&
        [5, 7, 9, 12, 24].contains(sequence)) {
      tsAt = 11;
      hrAt = 21;
      rrAt = 22;
      rrFirst = 23;
      maxRr = 5;
      if (sequence == 12 || sequence == 24) {
        gravityAt = 40;
        redAt = 68;
        irAt = 70;
        tempAt = 72;
        respAt = 80;
      }
    } else {
      return null;
    }
    if (end < tsAt + 4 || end <= rrAt || end <= hrAt) return null;
    var unix = btwopU32(bytes, tsAt);
    if (type == 40 && family == DeviceFamily.btwop4) {
      if (clockSeconds == null || clockAt == null) return null;
      unix += clockAt.millisecondsSinceEpoch ~/ 1000 - clockSeconds;
    }
    final at = DateTime.fromMillisecondsSinceEpoch(unix * 1000, isUtc: true);
    if (unix < 1700000000 || at.isAfter(now.add(const Duration(minutes: 5)))) {
      return null;
    }
    final hr = bytes[hrAt];
    final count = bytes[rrAt];
    if (count > maxRr || rrFirst + count * 2 > end) return null;
    final tick = family == DeviceFamily.btwop5 ? 1000 / 1024 : 1.0;
    final rr = [
      for (var i = 0; i < count; i++)
        (btwopU16(bytes, rrFirst + 2 * i) * tick).round(),
    ];
    List<double>? gravity;
    if (gravityAt != null && end >= gravityAt + 12) {
      final data = ByteData.sublistView(Uint8List.fromList(bytes));
      final g = [
        for (var i = 0; i < 3; i++)
          data.getFloat32(gravityAt + 4 * i, Endian.little),
      ];
      if (g.every((v) => v.isFinite && v.abs() <= 16)) gravity = g;
    }
    int? raw(int? off) =>
        off != null && end >= off + 2 ? btwopU16(bytes, off) : null;
    return BtwopSensorRecord(
      timestamp: at,
      heartRate: hr >= 20 && hr <= 250 ? hr : null,
      rrMs: List.unmodifiable(rr.where((v) => v >= 250 && v <= 2500)),
      gravity: gravity,
      skinTemperatureRaw: raw(tempAt),
      redRaw: raw(redAt),
      infraredRaw: raw(irAt),
      respirationRaw: raw(respAt),
      stepCounter: raw(stepAt),
      spo2Raw: spo2At != null && end > spo2At ? bytes[spo2At] : null,
      motion: motionAt != null && end >= motionAt + 4
          ? () {
              final v = ByteData.sublistView(
                Uint8List.fromList(bytes.sublist(motionAt!, motionAt + 4)),
              ).getFloat32(0, Endian.little);
              return v.isFinite && v >= 0 && v <= 16 ? v : null;
            }()
          : null,
      activityClass: classAt != null && end > classAt ? bytes[classAt] : null,
      sleepState: sleepAt != null && end > sleepAt
          ? (bytes[sleepAt] >> 4) & 3
          : null,
    );
  }
}
