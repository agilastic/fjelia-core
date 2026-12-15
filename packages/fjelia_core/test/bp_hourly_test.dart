import 'package:fjelia_core/services/bp_hourly.dart';
import 'package:test/test.dart';

BpRow _r(
  int id,
  DateTime at,
  int sys,
  int dia, {
  int hr = 60,
  String type = 'POD',
  String? source = 'aktiia',
  String kind = 'measured',
  String? tag = 'DAY',
  int count = 1,
  bool hourMean = false,
}) => (
  id: id,
  measuredAt: at,
  systolic: sys,
  diastolic: dia,
  heartRate: hr,
  type: type,
  source: source,
  kind: kind,
  dayNightTag: tag,
  isBedTime: null,
  isWakeUpTime: null,
  timezone: 'Europe/Berlin',
  count: count,
  hourMean: hourMean,
);

void main() {
  final h = DateTime.utc(2026, 12, 1, 9);
  DateTime at(int minute) => h.add(Duration(minutes: minute));

  test('one weighted mean per device and hour', () {
    final means = bpHourlyMeans([
      _r(1, at(0), 120, 80, hr: 60),
      _r(2, at(20), 130, 84, hr: 64),
      // Already a mean of three: weighs three.
      _r(3, at(40), 110, 70, hr: 56, count: 3),
      // Another device the same hour.
      _r(4, at(10), 140, 90, source: 'ownoop', type: 'OWNOOP', kind: 'derived'),
      _r(5, at(30), 150, 92, source: 'ownoop', type: 'OWNOOP', kind: 'derived'),
      // The next hour: alone, left as it is.
      _r(6, at(70), 125, 82),
    ]);
    expect(means, hasLength(2));
    final aktiia = means.firstWhere((m) => m.source == 'aktiia');
    expect(aktiia.replaces, [1, 2, 3]);
    expect(aktiia.count, 5);
    // (120 + 130 + 3·110) / 5 = 116; (80 + 84 + 3·70) / 5 = 74.8.
    expect(aktiia.systolic, 116);
    expect(aktiia.diastolic, 75);
    expect(aktiia.heartRate, 58);
    // (0 + 20 + 3·40) / 5 = 28 minutes.
    expect(aktiia.measuredAt.isAtSameMomentAs(at(28)), isTrue);
    expect(aktiia.type, 'POD');
    final ownoop = means.firstWhere((m) => m.source == 'ownoop');
    expect((ownoop.systolic, ownoop.count, ownoop.kind), (145, 2, 'derived'));
  });

  test('cuff and set-up readings stay; a merged hour is left alone', () {
    expect(
      bpHourlyMeans([
        _r(1, at(0), 120, 80, type: 'CUFF'),
        _r(2, at(5), 121, 81, type: 'hilo_cuff'),
        _r(3, at(9), 122, 82, type: 'INIT'),
        _r(4, at(15), 125, 82, count: 12),
      ]),
      isEmpty,
    );
  });

  test('the night tag and type of most weight', () {
    final m = bpHourlyMeans([
      _r(1, at(0), 120, 80, tag: 'NIGHT', type: 'REPORT'),
      _r(2, at(5), 120, 80, tag: 'DAY', count: 4),
    ]).single;
    expect((m.dayNightTag, m.type), ('DAY', 'POD'));
  });

  test('the same id for the same device and hour on every device', () {
    final m = bpHourlyMeans([
      _r(1, DateTime.utc(2026, 12, 1, 9, 5), 120, 80),
      _r(2, DateTime.utc(2026, 12, 1, 9, 50), 124, 80),
    ]).single;
    expect(m.syncId, 'bp-hour:aktiia:measured:2026-12-01T09');
    expect(
      m.syncId,
      bpHourSyncId('aktiia', 'measured', DateTime.utc(2026, 12, 1, 9, 59)),
    );
  });

  test('an hour whose mean came from another device keeps it; its other '
      'rows go', () {
    final m = bpHourlyMeans([
      _r(1, DateTime.utc(2026, 12, 1, 9, 5), 120, 80),
      _r(2, DateTime.utc(2026, 12, 1, 9, 50), 124, 80),
      _r(
        3,
        DateTime.utc(2026, 12, 1, 9, 28),
        122,
        80,
        count: 2,
        hourMean: true,
      ),
    ]).single;
    expect((m.keep, m.count), (3, 2));
    expect(m.replaces, [1, 2]);
  });
}
