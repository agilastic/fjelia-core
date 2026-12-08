import 'dart:math' as math;

/// Great-circle distance in metres between two points in degrees
/// (haversine, mean earth radius). The one place Fjelia computes it.
double greatCircleMeters(double lat1, double lng1, double lat2, double lng2) {
  const radius = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1), dLng = rad(lng2 - lng1);
  final a =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(lat1)) *
          math.cos(rad(lat2)) *
          math.pow(math.sin(dLng / 2), 2);
  return 2 * radius * math.asin(math.sqrt(a.clamp(0, 1)));
}

/// The climb along [elevations] in metres, in order; null without any.
/// GPS altitude jitters by a few metres, so a climb counts only once it has
/// risen [threshold] metres above the last turning point.
double? ascentMeters(Iterable<double?> elevations, {double threshold = 3}) {
  double? last;
  var ascent = 0.0;
  for (final ele in elevations) {
    if (ele == null || !ele.isFinite) continue;
    if (last == null || last - ele >= threshold) {
      last = ele;
    } else if (ele - last >= threshold) {
      ascent += ele - last;
      last = ele;
    }
  }
  return last == null ? null : ascent;
}
