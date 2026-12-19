import 'package:drift/drift.dart';
import 'package:fjelia_core/services/activity_metrics.dart';
import 'package:fjelia_data/database.dart';

/// Best continuous windows of speed (m/s) or power (W), overall and
/// within each hour. A missing speed invalidates its window.
typedef EffortWindows = Map<int, ({double best, List<double> hours})>;

/// One generation per open athlete database. Drift reports table changes,
/// including sync batches, without identifying which samples were changed.
/// Swap generations so an isolate finishing late cannot refill the new one.
class ActivityCache {
  final windows = <String, EffortWindows>{};
  final curves = <String, Map<int, double>>{};
  final efforts = <String, Map<double, double>>{};
  final aerobic = <String, AerobicEfficiency?>{};

  static final _byDatabase = Expando<ActivityCache>();

  static ActivityCache of(AppDatabase db) {
    final current = _byDatabase[db];
    if (current != null) return current;
    db.tableUpdates(TableUpdateQuery.onTable(db.activityRecords)).listen((_) {
      _byDatabase[db] = ActivityCache();
    });
    return _byDatabase[db] = ActivityCache();
  }
}
