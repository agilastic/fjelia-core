import 'package:fjelia_core/models/workout_profile.dart';

/// A planned workout's share of time per zone, 'Z2 60% · Z4 40%', from its
/// steps unrolled as everywhere in the apps ([workoutProfile]): repeats
/// expanded, distance steps at the sport's pace; zones without time left
/// out. Empty without steps.
String workoutZoneSummary(String stepsJson, String sport, int zone) {
  final shares = zoneFractionsOf(
    workoutProfile(stepsJson, primaryZone: zone, sport: sport),
  );
  if (shares == null) return '';
  return [
    for (final (i, f) in shares.indexed)
      if ((f * 100).round() > 0) 'Z${i + 1} ${(f * 100).round()}%',
  ].join(' · ');
}
