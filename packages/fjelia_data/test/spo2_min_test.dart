import 'package:drift/native.dart';
import 'package:fjelia_data/database.dart';
import 'package:test/test.dart';

void main() {
  test(
    'a device night keeps its lowest blood oxygen beside its mean',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final day = DateTime(2026, 12, 11);
      await db.saveDeviceNight(day, 'whoop', {'spo2': 95.5, 'spo2_min': 91});
      // A later save of other values leaves it.
      await db.saveDeviceNight(day, 'whoop', {'hrv_last_night': 52});
      final [n] = await db.select(db.hrvNightSources).get();
      expect((n.spo2, n.spo2Min, n.rmssd), (95.5, 91, 52));
    },
  );
}
