import 'package:drift/drift.dart' show OrderingTerm;
import 'package:fjelia_data/database.dart';

/// Where a diary entry was written.
enum DiaryKind {
  /// The athlete's note on an activity.
  activity,

  /// A note on a planned session.
  session,

  /// How a workout felt (effort 1–10 and a note).
  feeling,

  /// A note to the AI coach.
  coachNote,

  /// The note on a time away (illness, injury, vacation).
  absence,

  /// The note on an ECG recording.
  ecg,
}

/// A photo or video kept with a diary entry, by its files' names.
class DiaryMedia {
  const DiaryMedia({
    required this.fileName,
    this.thumbName,
    required this.video,
    this.durationMs,
  });
  final String fileName;
  final String? thumbName;
  final bool video;
  final int? durationMs;
}

class DiaryEntry {
  const DiaryEntry({
    required this.at,
    required this.kind,
    required this.text,
    this.title,
    this.effort,
    this.activityId,
    this.sessionId,
    this.media = const [],
  });

  /// The planned session the note is on, when there is one.
  final String? sessionId;

  /// The photos and videos of what the entry is about, in their order.
  final List<DiaryMedia> media;

  final DateTime at;
  final DiaryKind kind;
  final String text;

  /// What the note is about: the activity's or session's name.
  final String? title;

  /// Perceived effort, 1–10.
  final int? effort;

  /// The activity to open, when there is one.
  final String? activityId;
}

/// The athlete's own notes from everywhere in the app, newest first. With
/// [query], only those that contain it (in the note or what it is about);
/// with [kinds], only those kinds. With [withMedia] each activity's and
/// session's photos and videos come along, and those with photos but no
/// note are entries too.
Future<List<DiaryEntry>> loadDiary(
  AppDatabase db, {
  String query = '',
  Set<DiaryKind> kinds = const {...DiaryKind.values},
  bool withMedia = false,
}) async {
  final entries = <DiaryEntry>[];
  bool filled(String? s) => s != null && s.trim().isNotEmpty;

  if (kinds.contains(DiaryKind.activity)) {
    final a = db.activityRecords;
    for (final r
        in await (db.selectOnly(a)
              ..addColumns([a.activityId, a.name, a.startDate, a.athleteNote])
              ..where(a.athleteNote.isNotNull()))
            .get()) {
      final note = r.read(a.athleteNote);
      if (!filled(note)) continue;
      entries.add(
        DiaryEntry(
          at: r.read(a.startDate)!.toLocal(),
          kind: DiaryKind.activity,
          text: note!.trim(),
          title: r.read(a.name),
          activityId: r.read(a.activityId),
        ),
      );
    }
  }
  if (kinds.contains(DiaryKind.session)) {
    for (final s in await (db.select(
      db.trainingSessions,
    )..where((t) => t.athleteNotes.isNotNull())).get()) {
      if (!filled(s.athleteNotes)) continue;
      entries.add(
        DiaryEntry(
          at: s.sessionDate.toLocal(),
          kind: DiaryKind.session,
          text: s.athleteNotes!.trim(),
          title: s.title,
          sessionId: s.id,
        ),
      );
    }
  }
  if (kinds.contains(DiaryKind.feeling)) {
    final episodes = {
      for (final e in await db.select(db.hrvTrainingEpisodes).get())
        e.episodeId: e.primaryActivityId,
    };
    for (final f in await db.select(db.hrvEpisodeFeedback).get()) {
      if (!filled(f.note) && f.rpe == null) continue;
      entries.add(
        DiaryEntry(
          at: f.recordedAtUtc.toLocal(),
          kind: DiaryKind.feeling,
          text: f.note?.trim() ?? '',
          effort: f.rpe,
          activityId: episodes[f.episodeId],
        ),
      );
    }
  }
  if (kinds.contains(DiaryKind.coachNote)) {
    for (final m in await db.select(db.coachMemories).get()) {
      if (!filled(m.body)) continue;
      entries.add(
        DiaryEntry(
          at: m.updatedAt.toLocal(),
          kind: DiaryKind.coachNote,
          text: m.body.trim(),
          title: m.title,
        ),
      );
    }
  }
  if (kinds.contains(DiaryKind.absence)) {
    for (final a in await db.select(db.absences).get()) {
      if (!filled(a.note)) continue;
      entries.add(
        DiaryEntry(
          at: a.startDay.toLocal(),
          kind: DiaryKind.absence,
          text: a.note!.trim(),
          title: a.kind,
        ),
      );
    }
  }
  if (kinds.contains(DiaryKind.ecg)) {
    for (final e in await (db.select(
      db.ecgRecordings,
    )..where((t) => t.note.isNotNull())).get()) {
      if (!filled(e.note)) continue;
      entries.add(
        DiaryEntry(
          at: e.recordedAt.toLocal(),
          kind: DiaryKind.ecg,
          text: e.note!.trim(),
          activityId: e.activityId,
        ),
      );
    }
  }

  final all = withMedia ? await _withMedia(db, entries, kinds) : entries;
  final q = query.trim().toLowerCase();
  final kept = q.isEmpty
      ? all
      : [
          for (final e in all)
            if (e.text.toLowerCase().contains(q) ||
                (e.title?.toLowerCase().contains(q) ?? false))
              e,
        ];
  return kept..sort((a, b) => b.at.compareTo(a.at));
}

/// [entries] with the photos and videos of their activity or session, and
/// an entry for each activity or session that has photos but no note.
Future<List<DiaryEntry>> _withMedia(
  AppDatabase db,
  List<DiaryEntry> entries,
  Set<DiaryKind> kinds,
) async {
  final byOwner = <(String, String), List<MediaItem>>{};
  for (final m in await (db.select(
    db.mediaItems,
  )..orderBy([(t) => OrderingTerm(expression: t.position)])).get()) {
    (byOwner[(m.ownerKind, m.ownerId)] ??= []).add(m);
  }
  List<DiaryMedia> of(String kind, String? id) => [
    if (id != null)
      for (final m in byOwner[(kind, id)] ?? const <MediaItem>[])
        DiaryMedia(
          fileName: m.fileName,
          thumbName: m.thumbName,
          video: m.kind == 'video',
          durationMs: m.durationMs,
        ),
  ];
  final noted = <(String, String)>{};
  final out = [
    for (final e in entries)
      switch (e.kind) {
        DiaryKind.activity when e.activityId != null => () {
          noted.add(('activity', e.activityId!));
          return e._with(of('activity', e.activityId));
        }(),
        DiaryKind.session when e.sessionId != null => () {
          noted.add(('session', e.sessionId!));
          return e._with(of('session', e.sessionId));
        }(),
        _ => e,
      },
  ];
  for (final (kind, id) in byOwner.keys) {
    if (noted.contains((kind, id))) continue;
    if (kind == 'activity' && kinds.contains(DiaryKind.activity)) {
      final a = await (db.select(
        db.activityRecords,
      )..where((t) => t.activityId.equals(id))).getSingleOrNull();
      if (a == null) continue;
      out.add(
        DiaryEntry(
          at: a.startDate.toLocal(),
          kind: DiaryKind.activity,
          text: '',
          title: a.name,
          activityId: id,
          media: of(kind, id),
        ),
      );
    } else if (kind == 'session' && kinds.contains(DiaryKind.session)) {
      final s = await (db.select(
        db.trainingSessions,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (s == null) continue;
      out.add(
        DiaryEntry(
          at: s.sessionDate.toLocal(),
          kind: DiaryKind.session,
          text: '',
          title: s.title,
          sessionId: id,
          media: of(kind, id),
        ),
      );
    }
  }
  return out;
}

extension on DiaryEntry {
  DiaryEntry _with(List<DiaryMedia> media) => DiaryEntry(
    at: at,
    kind: kind,
    text: text,
    title: title,
    effort: effort,
    activityId: activityId,
    sessionId: sessionId,
    media: media,
  );
}
