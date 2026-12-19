import 'dart:convert';

import 'package:fjelia_core/utils/days.dart';

import 'activities.dart';
import 'command_center.dart';

enum ReviewStatus { pending, later, reviewed }

/// Each occurrence belongs to one athlete. Reading a message and finishing
/// a review are independent. A later message gets a new identity.
class CoachReviewItem {
  const CoachReviewItem(this.row, this.key, {this.activity, this.attention});
  final CommandRow row;
  final String key;
  final ActivityItem? activity;
  final Attention? attention;

  ReviewStatus status(Map<String, int> marks, DateTime now) {
    final until = marks[key];
    if (until == -1) return ReviewStatus.reviewed;
    if (until != null && until > now.millisecondsSinceEpoch) {
      return ReviewStatus.later;
    }
    return ReviewStatus.pending;
  }
}

/// Seven days of recorded activities and the coach's current flags.
/// Keep activity acknowledgements stable as days roll over. Daily flags
/// return on the next day, unless the coach has postponed them until then.
List<CoachReviewItem> coachReviews(Iterable<CommandRow> rows, DateTime now) {
  final flags = <CoachReviewItem>[], activities = <CoachReviewItem>[];
  for (final row in rows) {
    final stale =
        row.noData ||
        row.attention.any((a) => a.kind == AttentionKind.notSynced);
    for (final a in row.attention) {
      if (stale &&
          (a.kind == AttentionKind.quiet ||
              a.kind == AttentionKind.missedSessions)) {
        continue;
      }
      final at = a.kind == AttentionKind.waiting ? row.messageAt : dayOf(now);
      final key = jsonEncode([
        row.person,
        a.kind.name,
        at?.millisecondsSinceEpoch,
        a.count,
        a.sessions.length,
      ]);
      flags.add(CoachReviewItem(row, key, attention: a));
    }
    for (final a in row.recent) {
      activities.add(
        CoachReviewItem(
          row,
          jsonEncode([
            row.person,
            'activity',
            a.id,
            a.start.millisecondsSinceEpoch,
          ]),
          activity: a,
        ),
      );
    }
  }
  activities.sort((a, b) => b.activity!.start.compareTo(a.activity!.start));
  return [...flags, ...activities];
}
