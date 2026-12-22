/// Btwop wire framing. Protocol facts: NOOP's BLE_REVERSE_ENGINEERING.md,
/// reference revision 781a2b758a39eec33fed6839e7902566e04722d2.
/// Independent Dart implementation; no NOOP implementation code is bundled.
library;

import 'btwop_device_family.dart';

int crc8(List<int> bytes) {
  var crc = 0;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = ((crc << 1) ^ ((crc & 0x80) == 0 ? 0 : 7)) & 255;
    }
  }
  return crc;
}

int crc16Modbus(List<int> bytes) {
  var crc = 0xffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xa001);
    }
  }
  return crc;
}

int crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb88320);
    }
  }
  return crc ^ 0xffffffff;
}

int btwopU16(List<int> b, int i) => b[i] | b[i + 1] << 8;
int btwopU32(List<int> b, int i) =>
    b[i] | b[i + 1] << 8 | b[i + 2] << 16 | b[i + 3] << 24;
List<int> btwopLe32(int n) => [
  for (var i = 0; i < 4; i++) (n >> (8 * i)) & 255,
];

class FrameCheck {
  const FrameCheck({required this.ok, this.length, this.crc8OK, this.crc32OK});
  final bool ok;
  final int? length;

  /// Header checksum result (CRC16 for Btwop 5), retained for draft API compatibility.
  final bool? crc8OK, crc32OK;
}

int btwopHeaderSize(DeviceFamily family) =>
    family == DeviceFamily.btwop4 ? 4 : 8;

bool _headerValid(List<int> bytes, DeviceFamily family) =>
    bytes[0] == 0xaa &&
    (family == DeviceFamily.btwop4
        ? crc8(bytes.sublist(1, 3)) == bytes[3]
        : bytes[1] == 1 &&
              crc16Modbus(bytes.sublist(0, 6)) == btwopU16(bytes, 6));

FrameCheck verifyFrame(
  List<int> frame, {
  DeviceFamily family = DeviceFamily.btwop4,
}) {
  final header = btwopHeaderSize(family);
  if (frame.length < header + 7 || frame.any((b) => b < 0 || b > 255)) {
    return const FrameCheck(ok: false);
  }
  final length = btwopU16(frame, family == DeviceFamily.btwop4 ? 1 : 2);
  final headerOK = _headerValid(frame, family);
  final complete = length >= 7 && frame.length == header + length;
  final bodyOK =
      complete &&
      crc32(frame.sublist(header, frame.length - 4)) ==
          btwopU32(frame, frame.length - 4);
  return FrameCheck(
    ok: headerOK && bodyOK,
    length: length,
    crc8OK: headerOK,
    crc32OK: bodyOK,
  );
}

/// Builds an envelope around an inner record, including non-command test records.
List<int> btwopFrame(
  List<int> record, {
  DeviceFamily family = DeviceFamily.btwop4,
}) {
  if (record.length < 3 ||
      record.length > 8180 ||
      record.any((b) => b < 0 || b > 255)) {
    throw ArgumentError('Invalid Btwop record');
  }
  final length = record.length + 4;
  final len = [length & 255, length >> 8];
  final header = family == DeviceFamily.btwop4
      ? [0xaa, ...len, crc8(len)]
      : [0xaa, 1, ...len, 0, 1];
  if (family == DeviceFamily.btwop5) {
    final checksum = crc16Modbus(header);
    header.addAll([checksum & 255, checksum >> 8]);
  }
  return [...header, ...record, ...btwopLe32(crc32(record))];
}

List<int> btwopCommand(
  int command,
  int sequence, {
  DeviceFamily family = DeviceFamily.btwop4,
  List<int> payload = const [0],
}) {
  final record = [35, sequence & 255, command, ...payload];
  if (family == DeviceFamily.btwop5) {
    while (record.length % 4 != 0) {
      record.add(0);
    }
  }
  return btwopFrame(record, family: family);
}

/// One assembler per notification characteristic; their fragments may interleave.
/// Checks the header before trusting its length and resynchronizes after corrupt data.
class BtwopReassembler {
  BtwopReassembler(this.family);
  final DeviceFamily family;
  final _buffer = <int>[];
  int rejectedFrames = 0;
  static const maxFrameBytes = 8192;

  List<List<int>> feed(List<int> fragment) {
    final frames = <List<int>>[];
    if (fragment.any((b) => b < 0 || b > 255)) {
      rejectedFrames++;
      return frames;
    }
    _buffer.addAll(fragment);
    final header = btwopHeaderSize(family);
    while (_buffer.isNotEmpty) {
      final start = _buffer.indexOf(0xaa);
      if (start < 0) {
        _buffer.clear();
        break;
      }
      if (start > 0) _buffer.removeRange(0, start);
      if (_buffer.length < header) break;
      final length = btwopU16(_buffer, family == DeviceFamily.btwop4 ? 1 : 2);
      if (!_headerValid(_buffer, family) ||
          length < 7 ||
          header + length > maxFrameBytes) {
        rejectedFrames++;
        _buffer.removeAt(0);
        continue;
      }
      final total = header + length;
      if (_buffer.length < total) break;
      final frame = _buffer.sublist(0, total);
      if (verifyFrame(frame, family: family).ok) {
        frames.add(frame);
        _buffer.removeRange(0, total);
      } else {
        rejectedFrames++;
        _buffer.removeAt(0);
      }
    }
    return frames;
  }

  bool get hasPendingBytes => _buffer.isNotEmpty;
}
