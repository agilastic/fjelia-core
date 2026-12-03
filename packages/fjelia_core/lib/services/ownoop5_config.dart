/// Ownoop 5 feature-flag payloads from documented wire facts.
/// Persistent flags are opt-in; routine sync never writes them.
library;

import 'ownoop_device_family.dart';
import 'ownoop_framing.dart' show ownoopCommand;

/// A persistent feature flag and the value the official app writes for it.
class Ownoop5Flag {
  const Ownoop5Flag(this.name, this.value);
  final String name;
  final int value; // ASCII digit byte: 0x32 = '2', 0x31 = '1'
}

class Ownoop5Config {
  static const int setConfigCmd = 0x78;
  static const int setDeviceConfigCmd = 0x77;

  static const List<Ownoop5Flag> enableR22Sequence = [
    Ownoop5Flag('enable_r22_packets', 0x32),
    Ownoop5Flag('enable_r22_v2_packets', 0x32),
    Ownoop5Flag('enable_r22_v3_packets', 0x32),
    Ownoop5Flag('enable_r22_v4_packets', 0x31),
    Ownoop5Flag('enable_r22_v5_packets', 0x32),
    Ownoop5Flag('enable_r22_v6_packets', 0x32),
    Ownoop5Flag('enable_r22_v8_packets', 0x32),
    Ownoop5Flag('make_hrfm_visible', 0x32),
    Ownoop5Flag('disable_pip_r26_packets', 0x32),
    Ownoop5Flag('wear_detect_bias', 0x32),
    Ownoop5Flag('hr_ch_switching', 0x32),
    Ownoop5Flag('ir_hw_switching', 0x32),
    Ownoop5Flag('enable_passive_strap_fit_gen5', 0x31),
    Ownoop5Flag('enable_sig11_during_sleep', 0x32),
    Ownoop5Flag('dorset_inhibit_wpt', 0x32),
  ];

  /// 40-byte SET_CONFIG payload body.
  static List<int> payloadBody(String name, int value) {
    final p = List<int>.filled(40, 0);
    final bytes = name.codeUnits;
    for (int i = 0; i < 32 && i < bytes.length; i++) {
      p[i] = bytes[i];
    }
    p[32] = value;
    return p;
  }

  /// 33-byte SET_DEVICE_CONFIG body.
  static List<int> deviceConfigBody(String name, int value) {
    final p = List<int>.filled(33, 0);
    final bytes = name.codeUnits;
    for (int i = 0; i < 32 && i < bytes.length; i++) {
      p[i] = bytes[i];
    }
    p[32] = value;
    return p;
  }

  /// Build a puffin command frame for one flag write.
  static List<int> frame(Ownoop5Flag flag, int seq) {
    return puffinCommandFrame(setConfigCmd, seq, [
      0x01,
      ...payloadBody(flag.name, flag.value),
    ]);
  }

  static List<List<int>> enableSequenceFrames({int firstSeq = 1}) {
    return enableR22Sequence.asMap().entries.map((e) {
      return frame(e.value, (firstSeq + e.key) & 0xFF);
    }).toList();
  }

  /// Build a puffin command frame: [0xAA][0x01][len u16 LE][crc16 header][...inner...][crc32 u32 LE]
  static List<int> puffinCommandFrame(int cmd, int seq, List<int> payload) {
    return ownoopCommand(
      cmd,
      seq,
      family: DeviceFamily.ownoop5,
      payload: payload,
    );
  }
}
