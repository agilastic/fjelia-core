/// What each Fjelia screen shows and when, shared by the mobile and desktop
/// apps: read from the database (`fjelia_data`) and worked out with
/// `fjelia_core`. The apps decide only how and where to render it, and
/// put it into words.
library;

export 'package:fjelia_core/models/ecg.dart' show EcgChunk, ecgDisplayPoints;
export 'package:fjelia_core/models/workout_draft.dart';
export 'package:fjelia_core/services/course/course.dart';
export 'package:fjelia_core/services/course/course_prediction.dart';
export 'package:fjelia_core/services/course/course_profile.dart';
export 'package:fjelia_core/services/course/grade_pace.dart';
export 'package:fjelia_core/services/course/race_plan.dart';
export 'package:fjelia_core/services/course/race_readiness.dart';
export 'package:fjelia_core/services/course/race_result.dart';
export 'package:fjelia_core/services/course/sun.dart';
export 'package:fjelia_core/services/ecg_analysis.dart'
    show EcgAnalysis, EcgHeartRate, EcgBlock;
export 'package:fjelia_core/services/lactate_test.dart';
export 'package:fjelia_core/services/load_balance.dart';
export 'package:fjelia_core/services/strength/strength_plan_edits.dart';

export 'src/activities.dart';
export 'src/activity_export.dart';
export 'src/activity_insights.dart';
export 'src/activity_route.dart';
export 'src/activity_weather.dart';
export 'src/routes_map.dart';
export 'src/analysis.dart';
export 'src/athlete_report.dart';
export 'src/athlete_snapshot.dart';
export 'src/calendar.dart';
export 'src/day_scores.dart';
export 'src/command_center.dart';
export 'src/coach_review.dart';
export 'src/workout_execution.dart';
export 'src/endurance.dart';
export 'src/explorer.dart';
export 'src/diary.dart';
export 'src/ecg.dart';
export 'src/fuel.dart';
export 'src/gear.dart';
export 'src/blood_pressure_days.dart';
export 'src/bp_errors.dart';

export 'package:fjelia_core/services/bp_correction.dart';

export 'src/health.dart';
export 'src/today_weather.dart';
export 'src/insights.dart';
export 'src/lab_tests.dart';
export 'src/messages.dart';
export 'src/plan_edits.dart';
export 'src/sport_zones.dart';
export 'src/totals.dart';
export 'src/training_calendar.dart';
export 'src/wellness.dart';
export 'src/year_progress.dart';
export 'src/athlete_thresholds.dart';
export 'src/workout_replacement.dart';
export 'src/plan_templates.dart';
export 'src/crew_card.dart';
export 'src/course_weather.dart';
export 'src/race_course.dart';
export 'src/roster.dart';
export 'src/team.dart';
export 'src/season.dart';
export 'src/sport_stats.dart';
export 'src/strength_plans.dart';
export 'src/today.dart';
export 'src/training_load.dart';
export 'src/trained_fitness.dart';
export 'src/workout_zones.dart';
