/// Port of NOOP's `DeviceFamily.swift` — Ownoop hardware generation metadata.
library;

enum DeviceFamily {
  ownoop4,
  ownoop5;

  /// Stable persisted identifiers: old pairings and raw archives stay readable.
  String get storageName => switch (this) {
    DeviceFamily.ownoop4 => 'whoop4',
    DeviceFamily.ownoop5 => 'whoop5',
  };

  static DeviceFamily fromStorageName(String value) => switch (value) {
    'whoop4' || 'ownoop4' => DeviceFamily.ownoop4,
    'whoop5' || 'ownoop5' => DeviceFamily.ownoop5,
    _ => throw FormatException('Unknown Ownoop device family'),
  };
}

enum HeaderCrcKind { crc8, crc16Modbus }

extension DeviceFamilyX on DeviceFamily {
  HeaderCrcKind get headerCrcKind {
    switch (this) {
      case DeviceFamily.ownoop4:
        return HeaderCrcKind.crc8;
      case DeviceFamily.ownoop5:
        return HeaderCrcKind.crc16Modbus;
    }
  }

  String get serviceUuidString {
    switch (this) {
      case DeviceFamily.ownoop4:
        return '61080001-8d6d-82b8-614a-1c8cb0f8dcc6';
      case DeviceFamily.ownoop5:
        return 'fd4b0001-cce1-4033-93ce-002d5875f58a';
    }
  }

  /// The memory-fault characteristic (Ownoop 5 only): the strap's own
  /// diagnostics, not sensor history. Not an Ownoop protocol stream.
  String? get memFaultCharacteristicUuidString => switch (this) {
    DeviceFamily.ownoop4 => null,
    DeviceFamily.ownoop5 => 'fd4b0007-cce1-4033-93ce-002d5875f58a',
  };

  List<String> get characteristicUuidStrings {
    switch (this) {
      case DeviceFamily.ownoop4:
        return const [
          '61080002-8d6d-82b8-614a-1c8cb0f8dcc6',
          '61080003-8d6d-82b8-614a-1c8cb0f8dcc6',
          '61080004-8d6d-82b8-614a-1c8cb0f8dcc6',
          '61080005-8d6d-82b8-614a-1c8cb0f8dcc6',
        ];
      case DeviceFamily.ownoop5:
        return const [
          'fd4b0002-cce1-4033-93ce-002d5875f58a',
          'fd4b0003-cce1-4033-93ce-002d5875f58a',
          'fd4b0004-cce1-4033-93ce-002d5875f58a',
          'fd4b0005-cce1-4033-93ce-002d5875f58a',
          'fd4b0007-cce1-4033-93ce-002d5875f58a',
        ];
    }
  }

  String get commandCharacteristicUuidString {
    switch (this) {
      case DeviceFamily.ownoop4:
        return '61080002-8d6d-82b8-614a-1c8cb0f8dcc6';
      case DeviceFamily.ownoop5:
        return 'fd4b0002-cce1-4033-93ce-002d5875f58a';
    }
  }

  List<int>? get clientHello {
    switch (this) {
      case DeviceFamily.ownoop4:
        return null;
      case DeviceFamily.ownoop5:
        return const [
          0xAA,
          0x01,
          0x08,
          0x00,
          0x00,
          0x01,
          0xE6,
          0x71,
          0x23,
          0x01,
          0x91,
          0x01,
          0x36,
          0x3E,
          0x5C,
          0x8D,
        ];
    }
  }
}

class PuffinPacketType {
  static const int puffinCommandResponse = 38;
  static const int puffinMetadata = 56;
}

String canonicalTypeName(int t, {String Function(int)? schemaTypeName}) {
  switch (t) {
    case PuffinPacketType.puffinCommandResponse:
      return 'COMMAND_RESPONSE';
    case PuffinPacketType.puffinMetadata:
      return 'METADATA';
    default:
      return schemaTypeName?.call(t) ?? 'type$t';
  }
}
