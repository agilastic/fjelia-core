/// Sleep staging from an Ownoop strap's per-second records, using the vendored
/// OpenStrap cardiorespiratory stager (AGPL-3.0, see lib/src/openstrap). Three
/// classes only — wake / NREM / REM — which is what the open method supports;
/// a light/deep split is not reliable from wrist data and is not produced here.
///
/// This is an estimate: on held-out PSG the underlying method scores modestly
/// (OpenStrap reports kappa ~0.13 retrospective). Compare it against a device
/// with validated staging (Polar H10) before relying on it. See
/// docs/ownoop-whoop5-reverse-engineering.md.
library;

import '../models/garmin_data.dart' show SleepData, SleepPhase;
import '../src/openstrap/sleep/accounting.dart' show SleepStage;
import '../src/openstrap/sleep/cardio_stager.dart' show cardioStager;
import '../src/openstrap/sleep/van_hees.dart' show vanHeesSleepWindow;
import '../src/openstrap/types.dart' show AccelSample;
import 'ownoop_night_hrv.dart' show ownoopNightGap;
import 'ownoop_protocol.dart' show OwnoopSensorRecord;

/// The result of staging one night: the phases and the staged span.
typedef OwnoopSleep = ({DateTime start, DateTime end, SleepData data});

/// Stages every night the strap saw in [records] (any order), returning one
/// [SleepData] per night that is over by [now]. A night without enough data to
/// stage is skipped. [sleepStates] (false by default) also lets the strap's own
/// sleep-state byte end a night, but it is never the stager.
List<OwnoopSleep> ownoopSleep(
  Iterable<OwnoopSensorRecord> records, {
  required DateTime now,
  Duration settled = const Duration(minutes: 30),
}) {
  final sorted = records.toList()
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  if (sorted.length < 2) return const [];

  // Split into candidate nights: runs of records with no gap longer than
  // [ownoopNightGap]. van Hees then finds the actual in-bed window inside each.
  final spans = <List<OwnoopSensorRecord>>[];
  var run = <OwnoopSensorRecord>[];
  for (final r in sorted) {
    if (run.isNotEmpty &&
        r.timestamp.difference(run.last.timestamp) > ownoopNightGap) {
      spans.add(run);
      run = [];
    }
    run.add(r);
  }
  spans.add(run);

  final out = <OwnoopSleep>[];
  for (final span in spans) {
    final last = sorted.last.timestamp;
    final end = span.last.timestamp;
    // A night counts once its tail is settled, or the strap kept recording past
    // it (so we know it ended).
    if (now.difference(end) < settled && !last.isAfter(end)) continue;
    final staged = _stageSpan(span);
    if (staged != null) out.add(staged);
  }
  return out;
}

/// One candidate night → [OwnoopSleep], or null when it cannot be staged.
OwnoopSleep? _stageSpan(List<OwnoopSensorRecord> span) {
  final first = span.first.timestamp;
  // A dense per-second grid from the first to the last record; a missing second
  // is off-skin HR (0) and an invalid accel sample, which the stager treats as
  // unobserved rather than a reading.
  final seconds = span.last.timestamp.difference(first).inSeconds + 1;
  if (seconds < 20 * 60) return null; // too short to be a night
  final hr = List<double>.filled(seconds, 0);
  final accel = List<AccelSample>.generate(
    seconds,
    (i) => AccelSample(i * 1000.0, 0, 0, 0, valid: false),
  );
  final rrMs = <double>[];
  final rrTsMs = <double>[];
  for (final r in span) {
    final i = r.timestamp.difference(first).inSeconds;
    if (i < 0 || i >= seconds) continue;
    if (r.heartRate case final int bpm when bpm > 0) hr[i] = bpm.toDouble();
    final g = r.gravity;
    if (g != null && g.length == 3) {
      accel[i] = AccelSample(i * 1000.0, g[0], g[1], g[2]);
    }
    // RR intervals are in ms; anchor each at its record's second.
    for (final interval in r.rrMs) {
      rrMs.add(interval.toDouble());
      rrTsMs.add(i * 1000.0);
    }
  }

  // van Hees finds the in-bed window from the accel; without one, do not stage.
  final window = vanHeesSleepWindow(accel).value;
  if (window == null) return null;
  final onset = window.onsetIdx.clamp(0, seconds);
  final offset = window.offsetIdx.clamp(onset, seconds);
  if (offset - onset < 20 * 60) return null;

  final windowAccel = accel.sublist(onset, offset);
  final windowHr = hr.sublist(onset, offset);
  final rr = <double>[];
  final rrTs = <double>[];
  for (var k = 0; k < rrMs.length; k++) {
    final t = rrTsMs[k];
    if (t >= onset * 1000.0 && t < offset * 1000.0) {
      rr.add(rrMs[k]);
      rrTs.add(t - onset * 1000.0);
    }
  }

  final result = cardioStager(windowHr, windowAccel, rrMs: rr, rrTsMs: rrTs);
  final stages = result.base.stages;
  if (stages.isEmpty) return null;
  final epochSec = result.base.epochSec;

  // Expand per-epoch labels to per-second, then to contiguous phases.
  final windowStart = first.add(Duration(seconds: onset));
  final phases = <SleepPhase>[];
  final deep = Duration.zero; // no light/deep split in 3-class
  var light = 0, remS = 0, awakeS = 0;
  String? current;
  DateTime? phaseStart;
  void flush(DateTime at) {
    final c = current, start = phaseStart;
    if (c != null && start != null) phases.add(SleepPhase(start, at, c));
  }

  final total = (offset - onset);
  for (var s = 0; s < total; s++) {
    final epoch = s ~/ epochSec;
    final stage = epoch < stages.length ? stages[epoch] : SleepStage.wake;
    final label = switch (stage) {
      SleepStage.wake => 'awake',
      SleepStage.nrem => 'light',
      SleepStage.rem => 'rem',
    };
    switch (label) {
      case 'light':
        light++;
      case 'rem':
        remS++;
      default:
        awakeS++;
    }
    if (label != current) {
      flush(windowStart.add(Duration(seconds: s)));
      current = label;
      phaseStart = windowStart.add(Duration(seconds: s));
    }
  }
  flush(windowStart.add(Duration(seconds: total)));

  final totalSleep = Duration(seconds: light + remS);
  if (totalSleep.inMinutes < 20) return null;
  final day = DateTime(
    windowStart.toLocal().year,
    windowStart.toLocal().month,
    windowStart.toLocal().day,
  );
  final data = SleepData(
    date: day,
    totalSleep: totalSleep,
    deepSleep: deep,
    remSleep: Duration(seconds: remS),
    lightSleep: Duration(seconds: light),
    awakeSleep: Duration(seconds: awakeS),
    sleepStart: windowStart,
    sleepEnd: windowStart.add(Duration(seconds: total)),
    phases: phases,
  );
  return (
    start: windowStart,
    end: windowStart.add(Duration(seconds: total)),
    data: data,
  );
}

/// Agreement of two per-second hypnograms on their overlapping span, as a
/// fraction 0..1 (simple accuracy). For comparing the Ownoop estimate with a
/// reference device (Polar H10) over the same night. Phases are compared as the
/// 3-class family: deep and light both count as NREM.
double sleepAgreement(List<SleepPhase> a, List<SleepPhase> b) {
  String klass(String p) => p == 'deep' ? 'light' : p;
  String? at(List<SleepPhase> ps, DateTime t) {
    for (final p in ps) {
      if (!t.isBefore(p.start) && t.isBefore(p.end)) return klass(p.phase);
    }
    return null;
  }

  if (a.isEmpty || b.isEmpty) return 0;
  final from = a.first.start.isAfter(b.first.start)
      ? a.first.start
      : b.first.start;
  final to = a.last.end.isBefore(b.last.end) ? a.last.end : b.last.end;
  final span = to.difference(from).inSeconds;
  if (span <= 0) return 0;
  var matched = 0, counted = 0;
  for (var s = 0; s < span; s += 30) {
    final t = from.add(Duration(seconds: s));
    final x = at(a, t), y = at(b, t);
    if (x == null || y == null) continue;
    counted++;
    if (x == y) matched++;
  }
  return counted == 0 ? 0 : matched / counted;
}

/// Share of [span] the strap's own sleep-state byte marks asleep (state != 0),
/// a weak cross-check on the stager's window, never a stage source.
double firmwareAsleepFraction(Iterable<OwnoopSensorRecord> span) {
  var asleep = 0, total = 0;
  for (final r in span) {
    if (r.sleepState == null) continue;
    total++;
    if (r.sleepState != 0) asleep++;
  }
  return total == 0 ? 0 : asleep / total;
}
