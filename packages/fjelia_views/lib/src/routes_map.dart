// Every route on one map: where the athlete trained, by sport and time.
import 'package:fjelia_core/services/activity_decoder.dart'
    show decodeStoredRoute;
import 'package:fjelia_core/utils/geo.dart' show greatCircleMeters;
import 'package:drift/drift.dart';
import 'package:fjelia_data/database.dart';

import 'activities.dart';

/// One activity's route, thinned for a map of many.
class RouteOnMap {
  const RouteOnMap(this.item, this.points);
  final ActivityItem item;
  final List<(double, double)> points;
}

/// The routes of the activities the filters keep, newest first.
class RoutesMapView {
  const RoutesMapView(this.routes);
  final List<RouteOnMap> routes;

  bool get isEmpty => routes.isEmpty;
}

/// Points of [route] at least [spacing] metres apart (the first and last
/// always): a long ride stays a few hundred points on a map of hundreds.
List<(double, double)> thinRoute(
  List<(double, double)> route, {
  double spacing = 25,
}) {
  if (route.length < 3) return route;
  final out = [route.first];
  for (var i = 1; i < route.length - 1; i++) {
    final (lat, lng) = route[i];
    final (lastLat, lastLng) = out.last;
    if (greatCircleMeters(lastLat, lastLng, lat, lng) >= spacing) {
      out.add(route[i]);
    }
  }
  out.add(route.last);
  return out;
}

/// The routes of the activities [filter] and [also] keep, as the activity
/// list filters them; activities without a route are left out.
Future<RoutesMapView> loadRoutesMap(
  AppDatabase db, {
  SportFilter filter = SportFilter.all,
  ActivityListFilter also = const ActivityListFilter(),
  DateTime? today,
  double spacing = 25,
}) async {
  final now = today ?? DateTime.now();
  final kept = [
    for (final a in await readActivityItems(db))
      if (filter.matches(a.kind) && also.matches(a, now)) a,
  ];
  final a = db.activityRecords;
  final routes = <RouteOnMap>[];
  for (var i = 0; i < kept.length; i += 50) {
    final part = kept.sublist(i, i + 50 > kept.length ? kept.length : i + 50);
    final byId = {for (final x in part) x.id: x};
    for (final r
        in await (db.selectOnly(a)
              ..addColumns([a.activityId, a.gpxJson])
              ..where(a.activityId.isIn(byId.keys) & a.gpxJson.isNotNull()))
            .get()) {
      final id = r.read(a.activityId)!;
      final route = decodeStoredRoute(
        r.readWithConverter<String?, String>(a.gpxJson),
        what: 'route of $id',
      );
      if (route.length < 2) continue;
      routes.add(
        RouteOnMap(
          byId[id]!,
          thinRoute([for (final p in route) (p.lat, p.lng)], spacing: spacing),
        ),
      );
    }
  }
  routes.sort((x, y) => y.item.start.compareTo(x.item.start));
  return RoutesMapView(routes);
}
