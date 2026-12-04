import 'dart:typed_data';

/// The Hilo (Aktiia) bracelet's context transfer, read for research: what
/// the bracelet notes besides its pulse recordings. The format is worked out
/// from captures, not from documentation.
///
/// A context notification is a frame: 0x02, a little-endian 16-bit sequence
/// number, 0x00 and the payload. A transfer's payloads together are a stream
/// of records: a tag (0x80 to 0x83), the length of the rest, the time
/// (little-endian Unix seconds) and the data. A record may run on into the
/// next frame.
///
/// Every 10 minutes a 0x80 record splits the window before its time into
/// six counts of seconds that add up to 600. The second is the time asleep
/// (it is 600 all night and matches the sleep of a watch within minutes),
/// the third time moving, the sixth time awake at rest; the others are not
/// known.
class HiloContextRecord {
  const HiloContextRecord(this.tag, this.time, this.data);
  final int tag;
  final DateTime time;
  final Uint8List data;
}

/// The records of one transfer's [frames], in the order they were received.
List<HiloContextRecord> parseHiloContext(List<Uint8List> frames) {
  final stream = BytesBuilder(copy: false);
  for (final f in frames) {
    if (f.length > 4 && f[0] == 0x02) stream.add(Uint8List.sublistView(f, 4));
  }
  final s = stream.takeBytes();
  final records = <HiloContextRecord>[];
  var i = 0;
  while (i + 6 <= s.length) {
    final tag = s[i], length = s[i + 1];
    if (tag >= 0x80 &&
        tag <= 0x83 &&
        length >= 4 &&
        length <= 40 &&
        i + 2 + length <= s.length) {
      final seconds = ByteData.sublistView(
        s,
        i + 2,
        i + 6,
      ).getUint32(0, Endian.little);
      // A plausible time (2026 to 2030): otherwise this is no record start.
      if (seconds > 1767225600 && seconds < 1893456000) {
        records.add(
          HiloContextRecord(
            tag,
            DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true),
            Uint8List.fromList(s.sublist(i + 6, i + 2 + length)),
          ),
        );
        i += 2 + length;
        continue;
      }
    }
    i++;
  }
  return records;
}

/// Ten minutes of the bracelet's day, ending at [end].
class HiloActivityWindow {
  const HiloActivityWindow(this.end, this.seconds);
  final DateTime end;

  /// The six counts of seconds of the window.
  final List<int> seconds;

  int get asleep => seconds[1];
  int get moving => seconds[2];
  bool get mostlyAsleep => asleep >= 300;
}

/// The activity windows among [records] (0x80), each once, in time order.
List<HiloActivityWindow> hiloActivityWindows(
  Iterable<HiloContextRecord> records,
) {
  final byEnd = <int, HiloActivityWindow>{};
  for (final r in records) {
    if (r.tag != 0x80 || r.data.length < 12) continue;
    final d = ByteData.sublistView(r.data);
    byEnd[r.time.millisecondsSinceEpoch] = HiloActivityWindow(r.time, [
      for (var k = 0; k < 6; k++) d.getUint16(2 * k, Endian.little),
    ]);
  }
  return [for (final k in byEnd.keys.toList()..sort()) byEnd[k]!];
}

/// One night as the bracelet saw it: asleep from [start] to [end].
class HiloSleepNight {
  const HiloSleepNight({
    required this.start,
    required this.end,
    required this.asleepSeconds,
  });
  final DateTime start, end;
  final int asleepSeconds;

  /// The time awake between falling asleep and waking up.
  int get awakeSeconds {
    final awake = end.difference(start).inSeconds - asleepSeconds;
    return awake < 0 ? 0 : awake;
  }
}

/// Up to this much time awake still belongs to the same night (a watch, too,
/// counts a long waking as part of the night).
const hiloSleepGap = Duration(minutes: 90);

/// Shorter sleep is a nap, not a night.
const hiloMinNight = Duration(hours: 3);

/// The nights in [windows]: runs of windows mostly asleep, joined across
/// short wakings (up to [hiloSleepGap]), at least [hiloMinNight] long. A
/// night starts where the sleep of its first window starts and ends where
/// the sleep of its last window ends, assuming the sleep lies at the window's
/// end and start respectively.
List<HiloSleepNight> hiloSleepNights(List<HiloActivityWindow> windows) {
  const window = Duration(minutes: 10);
  final nights = <HiloSleepNight>[];
  List<HiloActivityWindow>? run;
  void close() {
    if (run == null) return;
    final first = run!.first, last = run!.last;
    final start = first.end.subtract(Duration(seconds: first.asleep));
    final end = last.end.subtract(window).add(Duration(seconds: last.asleep));
    if (end.difference(start) >= hiloMinNight) {
      nights.add(
        HiloSleepNight(
          start: start,
          end: end,
          asleepSeconds: run!.fold(0, (s, w) => s + w.asleep),
        ),
      );
    }
    run = null;
  }

  for (final w in windows) {
    if (!w.mostlyAsleep) continue;
    final current = run;
    if (current != null &&
        w.end.difference(current.last.end) > hiloSleepGap + window) {
      close();
    }
    // The windows between belong to the night: their sleep counts too.
    if (run != null) {
      run!.addAll(
        windows.where(
          (x) =>
              x.end.isAfter(run!.last.end) &&
              x.end.isBefore(w.end) &&
              !x.mostlyAsleep,
        ),
      );
    }
    (run ??= []).add(w);
  }
  close();
  return nights;
}
