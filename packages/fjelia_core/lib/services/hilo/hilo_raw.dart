import 'dart:math' as math;
import 'dart:typed_data';

/// The Hilo (Aktiia) bracelet's raw transfer, read for research: optical
/// pulse recordings (PPG), not blood pressure. The format is worked out from
/// captures, not from documentation, so [hiloRawDecoderVersion] goes with
/// everything decoded.
///
/// A raw notification is a frame: flags (bit 7 set on a recording's first
/// frame), a sequence byte, the payload's length and the payload. A
/// recording's payloads together are its time (Unix seconds, big-endian),
/// six header bytes (bytes 2–3 the sample rate in Hz), signed 24-bit
/// big-endian samples and a 13-byte trailer (a counter, and what looks like
/// the battery in millivolts). A transfer ends with a frame of 5 bytes, the
/// same in every capture, which belongs to no recording.
const hiloRawDecoderVersion = 'hilo-raw-1';

/// One raw notification as captured: its place in the capture and its bytes.
class HiloRawFrame {
  const HiloRawFrame(this.sequence, this.bytes);
  final int sequence;
  final Uint8List bytes;
}

/// Where a recording's bytes are: [start] to [end] (exclusive) of the frame
/// captured as [sequence].
class HiloRawPart {
  const HiloRawPart(this.sequence, this.start, this.end);
  final int sequence, start, end;
}

/// A recording's bytes and the frames they came from.
class HiloRawTransfer {
  const HiloRawTransfer(this.parts, this.payload);
  final List<HiloRawPart> parts;
  final Uint8List payload;
}

/// The recordings in a capture's raw frames, in order. Frames before the
/// first start frame, or too short to read, are passed over.
const _transferEnd = 5;

List<HiloRawTransfer> splitHiloRaw(Iterable<HiloRawFrame> frames) {
  final found = <HiloRawTransfer>[];
  List<HiloRawPart>? parts;
  BytesBuilder? payload;
  void close() {
    if (parts case final p? when p.isNotEmpty) {
      found.add(HiloRawTransfer(p, payload!.takeBytes()));
    }
  }

  for (final f in frames) {
    final b = f.bytes;
    if (b.length < 3) continue;
    final end = math.min(b.length, 3 + b[2]);
    if (b[0] & 0x80 == 0 && end - 3 == _transferEnd) continue;
    if (b[0] & 0x80 != 0) {
      close();
      parts = [];
      payload = BytesBuilder(copy: false);
    }
    if (parts == null) continue;
    parts.add(HiloRawPart(f.sequence, 3, end));
    payload!.add(b.sublist(3, end));
  }
  close();
  return found;
}

/// A decoded recording; null from [HiloRecording.parse] when the bytes are
/// too short to be one.
class HiloRecording {
  const HiloRecording({
    required this.start,
    required this.sampleRateHz,
    required this.header,
    required this.samples,
    required this.trailer,
  });

  static const _headerBytes = 10, _trailerBytes = 13;

  static HiloRecording? parse(Uint8List payload) {
    if (payload.length < _headerBytes + 3 + _trailerBytes) return null;
    final data = ByteData.sublistView(payload);
    final rate = data.getUint16(6);
    if (rate == 0) return null;
    final count = (payload.length - _headerBytes - _trailerBytes) ~/ 3;
    final samples = Int32List(count);
    for (var i = 0; i < count; i++) {
      final o = _headerBytes + 3 * i;
      final v = payload[o] << 16 | payload[o + 1] << 8 | payload[o + 2];
      samples[i] = v & 0x800000 != 0 ? v - 0x1000000 : v;
    }
    return HiloRecording(
      start: DateTime.fromMillisecondsSinceEpoch(
        data.getUint32(0) * 1000,
        isUtc: true,
      ),
      sampleRateHz: rate,
      header: payload.sublist(4, _headerBytes),
      samples: samples,
      trailer: payload.sublist(_headerBytes + 3 * count),
    );
  }

  final DateTime start;
  final int sampleRateHz;

  /// The six bytes after the time, for research; their meaning beyond the
  /// sample rate is unknown.
  final Uint8List header;
  final Int32List samples;

  /// The bytes after the samples, for research.
  final Uint8List trailer;

  Duration get duration =>
      Duration(milliseconds: samples.length * 1000 ~/ sampleRateHz);

  /// The pulse in the recording; null when no clear pulse is in it (motion,
  /// a loose band).
  HiloPulse? get pulse => pulseOf(samples, sampleRateHz);
}

/// A pulse rate and how clearly it repeats (the autocorrelation at its
/// period, 0 to 1).
class HiloPulse {
  const HiloPulse(this.bpm, this.clarity);
  final double bpm, clarity;
}

/// The pulse rate in an optical signal, 35 to 180 per minute: the signal
/// without its slow drift, at 25 Hz, compared with itself one beat later.
/// The first period that repeats nearly as well as the best is taken, so a
/// beat is not mistaken for two. Null below [minClarity].
HiloPulse? pulseOf(List<int> samples, int rateHz, {double minClarity = .3}) {
  final step = math.max(1, rateHz ~/ 25);
  final rate = rateHz / step;
  final n = samples.length ~/ step;
  if (n < rate * 6) return null;
  final x = Float64List(n);
  for (var i = 0; i < n; i++) {
    var s = 0;
    for (var j = 0; j < step; j++) {
      s += samples[i * step + j];
    }
    x[i] = s / step;
  }
  // Drift out: less the mean of the 1.5 s around each point.
  final half = (rate * .75).round();
  final sums = Float64List(n + 1);
  for (var i = 0; i < n; i++) {
    sums[i + 1] = sums[i] + x[i];
  }
  final y = Float64List(n);
  for (var i = 0; i < n; i++) {
    final a = math.max(0, i - half), b = math.min(n, i + half + 1);
    y[i] = x[i] - (sums[b] - sums[a]) / (b - a);
  }
  double corr(int lag) {
    var xy = 0.0, xx = 0.0, yy = 0.0;
    for (var i = 0; i + lag < n; i++) {
      xy += y[i] * y[i + lag];
      xx += y[i] * y[i];
      yy += y[i + lag] * y[i + lag];
    }
    return xx == 0 || yy == 0 ? 0 : xy / math.sqrt(xx * yy);
  }

  final shortest = (rate * 60 / 180).floor();
  final longest = (rate * 60 / 35).ceil();
  final c = [for (var lag = 0; lag <= longest + 1; lag++) corr(lag)];
  var best = 0.0;
  for (var lag = shortest; lag <= longest; lag++) {
    best = math.max(best, c[lag]);
  }
  if (best < minClarity) return null;
  for (var lag = shortest; lag <= longest; lag++) {
    final peak = c[lag] >= c[lag - 1] && c[lag] >= c[lag + 1];
    if (!peak || c[lag] < best * .85) continue;
    // Between the samples: the top of a parabola through three.
    final d = c[lag - 1] - 2 * c[lag] + c[lag + 1];
    final at = d == 0
        ? lag.toDouble()
        : lag + (c[lag - 1] - c[lag + 1]) / (2 * d);
    return HiloPulse(60 * rate / at, c[lag]);
  }
  return null;
}
