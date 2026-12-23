part of 'database.dart';

extension SummaryMetricPersistence on AppDatabase {
  Future<Map<String, SummaryMetricOrigin>> getMetricOrigins(
    String table,
    DateTime date,
  ) async {
    final rows =
        await (select(summaryMetricOrigins)..where(
              (t) =>
                  t.summaryTable.equals(table) &
                  t.date.equals(AppDatabase._dayStart(date)),
            ))
            .get();
    return {for (final row in rows) row.metric: row};
  }

  /// The source of each night's HRV in [rows] (from the metrics' origins;
  /// the row's own source when none is recorded).
  Future<Map<DateTime, String>> hrvSourcesOfNights(List<HrvRecord> rows) =>
      _sourcesOf(rows, 'hrv_last_night');

  /// The source of each row's [metric] (an [HrvRecords] column).
  Future<Map<DateTime, String>> _sourcesOf(
    List<HrvRecord> rows,
    String metric,
  ) async {
    if (rows.isEmpty) return const {};
    final days = {for (final r in rows) AppDatabase._dayStart(r.date)};
    final origins =
        await (select(summaryMetricOrigins)..where(
              (t) =>
                  t.summaryTable.equals('hrv_records') &
                  t.metric.equals(metric) &
                  t.date.isIn(days),
            ))
            .get();
    final byDay = {for (final o in origins) o.date: o.source};
    return {
      for (final r in rows)
        AppDatabase._dayStart(r.date):
            byDay[AppDatabase._dayStart(r.date)] ?? r.source ?? 'unknown',
    };
  }

  /// [rows] with the night HRV kept only where it came from the same source
  /// as the newest night that has one; the others' HRV is left out. Devices
  /// measure HRV differently (a watch's optical value, an ECG, a bracelet's
  /// samples), so a night is only compared with nights of its own source.
  Future<List<HrvRecord>> withSameHrvSource(List<HrvRecord> rows) =>
      _withSameSource(
        rows,
        'hrv_last_night',
        (r) => r.hrvLastNight,
        (r) => r.copyWith(hrvLastNight: const Value(null)),
      );

  /// [rows] with the stress kept only where it came from the same source as
  /// the newest day that has one: Garmin's (Firstbeat) and the strap's own
  /// stress share a 0–100 scale but not its meaning.
  Future<List<HrvRecord>> withSameStressSource(List<HrvRecord> rows) =>
      _withSameSource(
        rows,
        'stress_level',
        (r) => r.stressLevel,
        (r) => r.copyWith(stressLevel: const Value(null)),
      );

  /// [rows] with each night marker (HRV, resting heart rate, breathing
  /// rate, skin temperature, SpO2, stress) kept only where it came from the
  /// same source as its newest value: a marker's normal range is one
  /// device's, and after a change of device it builds up anew.
  Future<List<HrvRecord>> withSameNightSources(List<HrvRecord> rows) async {
    var out = await withSameHrvSource(rows);
    out = await withSameStressSource(out);
    out = await _withSameSource(
      out,
      'resting_heart_rate',
      (r) => r.restingHeartRate,
      (r) => r.copyWith(restingHeartRate: const Value(null)),
    );
    out = await _withSameSource(
      out,
      'respiration_rate',
      (r) => r.respirationRate,
      (r) => r.copyWith(respirationRate: const Value(null)),
    );
    out = await _withSameSource(
      out,
      'skin_temp_delta',
      (r) => r.skinTempDelta,
      (r) => r.copyWith(skinTempDelta: const Value(null)),
    );
    return _withSameSource(
      out,
      'spo2',
      (r) => r.spo2,
      (r) => r.copyWith(spo2: const Value(null)),
    );
  }

  Future<List<HrvRecord>> _withSameSource(
    List<HrvRecord> rows,
    String metric,
    Object? Function(HrvRecord) value,
    HrvRecord Function(HrvRecord) without,
  ) async {
    final sources = await _sourcesOf(rows, metric);
    HrvRecord? newest;
    for (final r in rows) {
      if (value(r) == null) continue;
      if (newest == null || r.date.isAfter(newest.date)) newest = r;
    }
    if (newest == null) return rows;
    final source = sources[AppDatabase._dayStart(newest.date)];
    return [
      for (final r in rows)
        value(r) == null || sources[AppDatabase._dayStart(r.date)] == source
            ? r
            : without(r),
    ];
  }

  /// Keeps [source]'s own night HRV for [date], whether or not it wins the
  /// merged row.
  Future<void> saveHrvNight(
    DateTime date,
    String source,
    double rmssd, {
    double? coverage,
  }) => into(hrvNightSources).insertOnConflictUpdate(
    HrvNightSourcesCompanion.insert(
      date: AppDatabase._dayStart(date),
      source: source,
      rmssd: Value(rmssd),
      coverage: Value(coverage),
      updatedAt: DateTime.now(),
    ),
  );

  /// What one device reports for a night, by metric column
  /// (`hrv_last_night`, `resting_heart_rate`, `spo2`, `respiration_rate`,
  /// `stress_level`, `skin_temp_delta`, `skin_temp_c`, `spo2_min`). Only the metrics given are written;
  /// the rest of the device's row stays, and no other device's row is touched.
  Future<void> saveDeviceNight(
    DateTime date,
    String source,
    Map<String, double> values, {
    double? coverage,
  }) {
    double? v(String c) => values[c];
    return into(hrvNightSources).insertOnConflictUpdate(
      HrvNightSourcesCompanion.insert(
        date: AppDatabase._dayStart(date),
        source: source,
        rmssd: Value.absentIfNull(v('hrv_last_night')),
        restingHr: Value.absentIfNull(v('resting_heart_rate')),
        spo2: Value.absentIfNull(v('spo2')),
        respirationRate: Value.absentIfNull(v('respiration_rate')),
        stressLevel: Value.absentIfNull(v('stress_level')),
        skinTempDelta: Value.absentIfNull(v('skin_temp_delta')),
        skinTempC: Value.absentIfNull(v('skin_temp_c')),
        spo2Min: Value.absentIfNull(v('spo2_min')),
        coverage: Value.absentIfNull(coverage),
        kind: Value(providerDerives(source) ? 'derived' : 'measured'),
        updatedAt: DateTime.now(),
      ),
    );
  }

  /// A device's own resting heart rate for the night (bpm), beside its HRV.
  /// Leaves any HRV already stored for the same night and source untouched.
  Future<void> saveRestingHrNight(DateTime date, String source, double bpm) =>
      into(hrvNightSources).insertOnConflictUpdate(
        HrvNightSourcesCompanion.insert(
          date: AppDatabase._dayStart(date),
          source: source,
          restingHr: Value(bpm),
          updatedAt: DateTime.now(),
        ),
      );

  /// Every device's night HRV of the last [days] days, oldest first; only the
  /// nights that have an HRV.
  Future<List<HrvNightSource>> getHrvNightsBySource(int days) {
    final now = DateTime.now();
    final since = DateTime(now.year, now.month, now.day - days);
    return (select(hrvNightSources)
          ..where(
            (t) => t.date.isBiggerOrEqualValue(since) & t.rmssd.isNotNull(),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.date)]))
        .get();
  }

  /// Every device's night resting heart rate of the last [days] days, oldest
  /// first; only the nights that have one.
  Future<List<HrvNightSource>> getRestingHrNightsBySource(int days) {
    final now = DateTime.now();
    final since = DateTime(now.year, now.month, now.day - days);
    return (select(hrvNightSources)
          ..where(
            (t) => t.date.isBiggerOrEqualValue(since) & t.restingHr.isNotNull(),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.date)]))
        .get();
  }

  Future<void> _mergeSummary<T>(
    TableInfo<Table, T> table,
    DateTime date,
    Map<String, Expression> candidates,
    SourceGroup group, {
    Map<String, String> metricSources = const {},
  }) async {
    final order = await _metricPriorityReader(group);
    final day = AppDatabase._dayStart(date);
    final end = DateTime(day.year, day.month, day.day + 1);
    await transaction(() async {
      final existing = await customSelect(
        'SELECT * FROM "${table.actualTableName}" WHERE date >= ? AND date < ? LIMIT 1',
        variables: [
          Variable.withInt(day.millisecondsSinceEpoch ~/ 1000),
          Variable.withInt(end.millisecondsSinceEpoch ~/ 1000),
        ],
      ).getSingleOrNull();
      final origins = await getMetricOrigins(table.actualTableName, day);
      final sourceExpression = candidates['source'];
      final rowSource = sourceExpression is Variable
          ? sourceExpression.value as String?
          : null;
      final patch = <String, Expression>{};
      final writes = <SummaryMetricOriginsCompanion>[];
      String sourceOf(String key) =>
          metricSources[key] ??
          rowSource ??
          (key == 'computed_energie' ? 'computed' : 'unknown');
      bool accepts(String key) {
        final source = sourceOf(key);
        final previous = origins[key]?.source ?? 'unknown';
        // An empty night (0 s asleep, score 0) is no measurement: another
        // source's real night may replace it.
        final stored = existing?.data[key];
        final hasValue =
            stored != null &&
            !(table.actualTableName == 'sleep_records' && stored == 0);
        return !hasValue ||
            source == 'computed' ||
            source == 'manual' ||
            (source != 'unknown' && previous == 'unknown') ||
            shouldOverwrite(previous, source, order);
      }

      // A night's stages are one measurement: totals, window, timeline and
      // curves all come from the same source. Otherwise one watch's totals
      // end up under another's timeline.
      final night = table.actualTableName == 'sleep_records'
          ? _nightColumns
          : const <String>{};
      final total = candidates['total_sleep_seconds'];
      final nightAccepted =
          night.isNotEmpty &&
          total is Variable &&
          total.value != null &&
          accepts('total_sleep_seconds');
      for (final key in night) {
        if (!nightAccepted) break;
        final expression = candidates[key];
        if (expression is Variable && expression.value != null) continue;
        // The new night has none: the old source's must go with it.
        if (existing?.data[key] == null) continue;
        patch[key] = const Variable<Object>(null);
        writes.add(
          SummaryMetricOriginsCompanion.insert(
            summaryTable: table.actualTableName,
            date: day,
            metric: key,
            source: sourceOf('total_sleep_seconds'),
            quality: 'observed',
            updatedAt: DateTime.now(),
          ),
        );
      }
      for (final entry in candidates.entries) {
        if (['id', 'date', 'source'].contains(entry.key)) continue;
        final expression = entry.value;
        if (expression is! Variable || expression.value == null) continue;
        final source = sourceOf(entry.key);
        final accept = night.contains(entry.key) && total is Variable
            ? nightAccepted
            : accepts(entry.key);
        if (!accept) continue;
        patch[entry.key] = expression;
        writes.add(
          SummaryMetricOriginsCompanion.insert(
            summaryTable: table.actualTableName,
            date: day,
            metric: entry.key,
            source: source,
            quality: source == 'unknown'
                ? 'unknown'
                : source == 'computed'
                ? 'derived'
                : 'observed',
            updatedAt: DateTime.now(),
          ),
        );
      }
      if (patch.isEmpty) {
        if (existing == null) {
          await into(
            table,
          ).insert(RawValuesInsertable<T>({'date': Variable<DateTime>(day)}));
        }
        return;
      }
      final sources = {
        for (final e in origins.entries)
          if (!patch.containsKey(e.key)) e.value.source,
        for (final w in writes) w.source.value,
      };
      patch['source'] = Variable<String>(
        sources.length == 1 ? sources.single : 'mixed',
      );
      if (existing == null) {
        patch['date'] = Variable<DateTime>(day);
        await into(table).insert(RawValuesInsertable<T>(patch));
      } else {
        final idColumn = table.columnsByName['id'] as GeneratedColumn<int>;
        await (update(table)
              ..where((_) => idColumn.equals(existing.read<int>('id'))))
            .write(RawValuesInsertable<T>(patch));
      }
      await batch(
        (b) => b.insertAllOnConflictUpdate(summaryMetricOrigins, writes),
      );
    });
  }

  /// Re-pick the winning device for each night's HRV and resting heart rate
  /// from the per-source nights, using the current priority order. Call after
  /// the sleep data-source priority changes so [HrvRecords] (and its origins)
  /// reflect the new order without a full device re-sync. Returns how many
  /// nights were touched.
  Future<int> reapplyHrvNightPriority() async {
    final rows = await (select(
      hrvNightSources,
    )..orderBy([(t) => OrderingTerm.asc(t.date)])).get();
    await _forgetOrphanedNightWinners(rows);
    final days = {for (final r in rows) r.date};
    for (final day in days) {
      await deriveHrvNight(day);
    }
    final sleepDays = {
      for (final r in await select(deviceSleepNights).get()) r.date,
    };
    for (final day in sleepDays) {
      await deriveSleepNight(day);
    }
    return {...days, ...sleepDays}.length;
  }

  /// The [WellnessRecords] columns kept per device ([DeviceDayValues]).
  static const deviceDayMetrics = [
    'steps',
    'active_calories',
    'total_calories',
    'floors_ascended',
    'intensity_minutes',
    'average_stress',
    'avg_spo2',
    'vo2max',
    'vo2max_cycling',
    'fitness_age',
  ];
  static const _intDayMetrics = {
    'steps',
    'active_calories',
    'total_calories',
    'floors_ascended',
  };

  /// Keeps [source]'s own values of [date] (by [deviceDayMetrics] column),
  /// whether or not they win the day. Only the metrics given are written; no
  /// other device's are touched. Call [deriveWellnessDay] after.
  Future<void> saveDeviceDay(
    DateTime date,
    String source,
    Map<String, double> values,
  ) async {
    final day = AppDatabase._dayStart(date);
    final kind = providerDerives(source) ? 'derived' : 'measured';
    await batch(
      (b) => b.insertAllOnConflictUpdate(deviceDayValues, [
        for (final e in values.entries)
          DeviceDayValuesCompanion.insert(
            date: day,
            source: source,
            metric: e.key,
            value: e.value,
            kind: Value(kind),
            updatedAt: DateTime.now(),
          ),
      ]),
    );
  }

  /// Set each of [date]'s day values from the highest-ranked device that has
  /// it that day ([DeviceDayValues], body priority). A value entered by hand
  /// stays, and so does one from a higher-ranked source that keeps no device
  /// values (stored before they were kept).
  Future<void> deriveWellnessDay(DateTime date) async {
    final day = AppDatabase._dayStart(date);
    final rows = await (select(
      deviceDayValues,
    )..where((t) => t.date.equals(day))).get();
    if (rows.isEmpty) return;
    final order = [
      for (final s in await _metricPriorityReader(SourceGroup.body))
        canonicalProviderKey(s),
    ];
    int rank(String source) {
      final i = order.indexOf(canonicalProviderKey(source));
      return i < 0 ? order.length : i;
    }

    final from = day.millisecondsSinceEpoch ~/ 1000;
    await transaction(() async {
      final origins = await getMetricOrigins('wellness_records', day);
      final exists = await customSelect(
        'SELECT 1 FROM wellness_records WHERE date >= ? AND date < ? LIMIT 1',
        variables: [Variable.withInt(from), Variable.withInt(from + 86400)],
      ).getSingleOrNull();
      if (exists == null) {
        await into(
          wellnessRecords,
        ).insert(WellnessRecordsCompanion.insert(date: day));
      }
      final keeping = {for (final r in rows) r.source};
      final stitched = await _stitchedSteps(rows, from, order);
      for (final metric in deviceDayMetrics) {
        var candidates = rows.where((r) => r.metric == metric).toList()
          ..sort((a, b) => rank(a.source).compareTo(rank(b.source)));
        // Steps: each part of the day from the device worn in it.
        if (metric == 'steps' && stitched != null) {
          final main = rows
              .where(
                (r) =>
                    canonicalProviderKey(r.source) == stitched.mainSource &&
                    (r.metric == 'steps' || stepsSlotOf(r.metric) != null),
              )
              .toList();
          main.sort(
            (a, b) => (a.metric == 'steps' ? 0 : 1).compareTo(
              b.metric == 'steps' ? 0 : 1,
            ),
          );
          if (main.isNotEmpty) {
            candidates = [
              main.first.copyWith(
                metric: 'steps',
                value: stitched.total.toDouble(),
              ),
            ];
          }
        }
        if (candidates.isEmpty) continue;
        final winner = _dayWinner(metric, candidates);
        final previous = origins[metric]?.source;
        if (previous == 'manual') continue;
        // Steps stored before devices kept their own: the most still win.
        final storedSteps =
            metric == 'steps' && previous != null && !keeping.contains(previous)
            ? (await customSelect(
                'SELECT steps FROM wellness_records '
                'WHERE date >= ? AND date < ? LIMIT 1',
                variables: [
                  Variable.withInt(from),
                  Variable.withInt(from + 86400),
                ],
              ).getSingleOrNull())?.read<int?>('steps')
            : null;
        final moreSteps = storedSteps != null && winner.value > storedSteps;
        if (!moreSteps &&
            previous != null &&
            previous != 'unknown' &&
            !keeping.contains(previous) &&
            (rank(previous) < rank(winner.source) ||
                // Measured, stored before devices kept their own: an
                // estimate does not replace it either.
                (winner.kind == 'derived' &&
                    origins[metric]?.quality == 'observed'))) {
          continue;
        }
        final value = _intDayMetrics.contains(metric)
            ? winner.value.round()
            : winner.value;
        await customStatement(
          'UPDATE wellness_records SET "$metric" = ? WHERE date >= ? AND date < ?',
          [value, from, from + 86400],
        );
        await into(summaryMetricOrigins).insertOnConflictUpdate(
          SummaryMetricOriginsCompanion.insert(
            summaryTable: 'wellness_records',
            date: day,
            metric: metric,
            source: winner.source,
            quality: winner.kind == 'derived' ? 'derived' : 'observed',
            updatedAt: DateTime.now(),
          ),
        );
      }
      final sources = {
        for (final o in (await getMetricOrigins(
          'wellness_records',
          day,
        )).values)
          o.source,
      };
      if (sources.isNotEmpty) {
        await customStatement(
          'UPDATE wellness_records SET source = ? WHERE date >= ? AND date < ?',
          [sources.length == 1 ? sources.single : 'mixed', from, from + 86400],
        );
      }
    });
  }

  /// The day's steps from the devices worn in it ([stitchDaySteps]): each
  /// device's day total and, where it gives them, its steps per slot
  /// (`steps@<slot>`), with its worn slots from its heart rate that day.
  /// Null without steps.
  Future<StitchedSteps?> _stitchedSteps(
    List<DeviceDayValue> rows,
    int dayStartSeconds,
    List<String> priority,
  ) async {
    final totals = <String, double>{};
    final slots = <String, Map<int, double>>{};
    for (final r in rows) {
      final source = canonicalProviderKey(r.source);
      if (r.metric == 'steps') {
        totals[source] = r.value;
      } else if (stepsSlotOf(r.metric) case final slot?) {
        (slots[source] ??= {})[slot] = r.value;
      }
    }
    if (totals.isEmpty && slots.isEmpty) return null;
    final worn = <String, Set<int>>{};
    for (final r in await customSelect(
      'SELECT DISTINCT source, (measured_at - ?) / ? AS slot '
      'FROM heart_rate_samples WHERE measured_at >= ? AND measured_at < ?',
      variables: [
        Variable.withInt(dayStartSeconds),
        Variable.withInt(wearSlot.inSeconds),
        Variable.withInt(dayStartSeconds),
        Variable.withInt(dayStartSeconds + 86400),
      ],
    ).get()) {
      final slot = r.read<int>('slot').clamp(0, wearSlotsPerDay - 1);
      (worn[canonicalProviderKey(r.read<String>('source'))] ??= {}).add(slot);
    }
    return stitchDaySteps(
      slotSteps: slots,
      totals: totals,
      worn: worn,
      priority: priority,
    );
  }

  /// The day's value of [metric] from [byPriority] (highest first). A value a
  /// device measured comes before one Fjelia worked out, whatever their
  /// priority: an estimate never replaces another device's count. Steps are
  /// the exception: the device with the most steps wins, worked out or not.
  /// A device worn for part of the day only counts that part (23 Dec 2026: a
  /// watch worn for a run, 6,509 steps, against the strap's 13,166 for the
  /// whole day, its own step counter added up); on a tie the priority decides.
  static DeviceDayValue _dayWinner(
    String metric,
    List<DeviceDayValue> byPriority,
  ) {
    if (metric == 'steps') {
      return byPriority.reduce((a, b) => b.value > a.value ? b : a);
    }
    return byPriority.firstWhere(
      (r) => r.kind != 'derived',
      orElse: () => byPriority.first,
    );
  }

  /// Re-picks every day's values from the devices' own ([deriveWellnessDay]);
  /// after the body priority changed. Returns how many days were touched.
  Future<int> reapplyDayPriority() async {
    final days = {for (final r in await select(deviceDayValues).get()) r.date};
    for (final day in days) {
      await deriveWellnessDay(day);
    }
    return days.length;
  }

  /// The night columns of [HrvRecords], each from the same device.
  static const hrvNightColumns = [
    'hrv_last_night',
    'resting_heart_rate',
    'spo2',
    'respiration_rate',
    'stress_level',
    'skin_temp_delta',
  ];

  /// Set each of [date]'s night values from the highest-ranked device that
  /// has that value for the day: SpO2 from the first device with an SpO2,
  /// HRV from the first with an HRV, and so on. A value no device has that
  /// day stays as it is (empty, or from a source without device nights), and
  /// a value entered by hand stays.
  Future<void> deriveHrvNight(DateTime date) async {
    final day = AppDatabase._dayStart(date);
    final rows = await (select(
      hrvNightSources,
    )..where((t) => t.date.equals(day))).get();
    if (rows.isEmpty) return;
    final order = [
      for (final s in await _metricPriorityReader(SourceGroup.sleep))
        canonicalProviderKey(s),
    ];
    int rank(HrvNightSource r) {
      final i = order.indexOf(canonicalProviderKey(r.source));
      return i < 0 ? order.length : i;
    }

    rows.sort((a, b) => rank(a).compareTo(rank(b)));
    Object? valueOf(HrvNightSource r, String column) => switch (column) {
      'hrv_last_night' => r.rmssd,
      'resting_heart_rate' => r.restingHr?.round(),
      'spo2' => r.spo2,
      'respiration_rate' => r.respirationRate,
      'stress_level' => r.stressLevel,
      _ => r.skinTempDelta,
    };
    final from = day.millisecondsSinceEpoch ~/ 1000;
    await transaction(() async {
      final origins = await getMetricOrigins('hrv_records', day);
      final exists = await customSelect(
        'SELECT 1 FROM hrv_records WHERE date >= ? AND date < ? LIMIT 1',
        variables: [Variable.withInt(from), Variable.withInt(from + 86400)],
      ).getSingleOrNull();
      if (exists == null) {
        await into(hrvRecords).insert(HrvRecordsCompanion.insert(date: day));
      }
      for (final column in hrvNightColumns) {
        if (origins[column]?.source == 'manual') continue;
        final winner = rows
            .where((r) => valueOf(r, column) != null)
            .firstOrNull;
        if (winner == null) continue;
        await customStatement(
          'UPDATE hrv_records SET "$column" = ? WHERE date >= ? AND date < ?',
          [valueOf(winner, column), from, from + 86400],
        );
        await into(summaryMetricOrigins).insertOnConflictUpdate(
          SummaryMetricOriginsCompanion.insert(
            summaryTable: 'hrv_records',
            date: day,
            metric: column,
            source: winner.source,
            quality: winner.kind == 'derived' ? 'derived' : 'observed',
            updatedAt: DateTime.now(),
          ),
        );
      }
      final sources = {
        for (final o in (await getMetricOrigins('hrv_records', day)).values)
          o.source,
      };
      if (sources.isNotEmpty) {
        await customStatement(
          'UPDATE hrv_records SET source = ? WHERE date >= ? AND date < ?',
          [sources.length == 1 ? sources.single : 'mixed', from, from + 86400],
        );
      }
    });
  }

  /// [source]'s own sleep night from [entry], kept whole: its stages,
  /// window, timeline and curves replace the device's earlier ones for the
  /// day. No other device's night is touched.
  Future<void> saveDeviceSleep(SleepRecordsCompanion entry, String source) {
    Value<T?> whole<T>(Value<T?> v) => Value(v.present ? v.value : null);
    Value<T> kept<T>(Value<T> v) => v.present ? v : const Value.absent();
    int seconds(Value<int> v) => v.present ? v.value : 0;
    return into(deviceSleepNights).insertOnConflictUpdate(
      DeviceSleepNightsCompanion.insert(
        date: AppDatabase._dayStart(entry.date.value),
        source: source,
        totalSleepSeconds: entry.totalSleepSeconds.value,
        deepSleepSeconds: seconds(entry.deepSleepSeconds),
        remSleepSeconds: seconds(entry.remSleepSeconds),
        lightSleepSeconds: seconds(entry.lightSleepSeconds),
        awakeSleepSeconds: seconds(entry.awakeSleepSeconds),
        sleepStart: whole(entry.sleepStart),
        sleepEnd: whole(entry.sleepEnd),
        phasesJson: whole(entry.phasesJson),
        nightCurvesJson: whole(entry.nightCurvesJson),
        sleepScore: kept(entry.sleepScore),
        avgOvernightHrv: kept(entry.avgOvernightHrv),
        sleepNeedSeconds: kept(entry.sleepNeedSeconds),
        kind: Value(providerDerives(source) ? 'derived' : 'measured'),
        updatedAt: DateTime.now(),
      ),
    );
  }

  /// Set [date]'s sleep from the devices' own nights: the stages, window,
  /// timeline and curves whole from the highest-ranked device with a night;
  /// the score, overnight HRV and sleep need each from the highest-ranked
  /// device that has one. A day without any device night is left as it is.
  Future<void> deriveSleepNight(DateTime date) async {
    final day = AppDatabase._dayStart(date);
    final rows = await (select(
      deviceSleepNights,
    )..where((t) => t.date.equals(day))).get();
    final nights = [
      for (final r in rows)
        if (r.totalSleepSeconds > 0) r,
    ];
    if (nights.isEmpty) return;
    final order = [
      for (final s in await _metricPriorityReader(SourceGroup.sleep))
        canonicalProviderKey(s),
    ];
    int rank(DeviceSleepNight r) {
      final i = order.indexOf(canonicalProviderKey(r.source));
      return i < 0 ? order.length : i;
    }

    nights.sort((a, b) => rank(a).compareTo(rank(b)));
    final w = nights.first;
    T? first<T>(T? Function(DeviceSleepNight) of) =>
        nights.map(of).where((v) => v != null).firstOrNull;
    DeviceSleepNight? firstWith(Object? Function(DeviceSleepNight) of) =>
        nights.where((r) => of(r) != null).firstOrNull;
    final picks = <String, DeviceSleepNight?>{
      for (final c in _nightColumns) c: w,
      'sleep_score': firstWith((r) => r.sleepScore),
      'avg_overnight_hrv': firstWith((r) => r.avgOvernightHrv),
      'sleep_need_seconds': firstWith((r) => r.sleepNeedSeconds),
    };
    final from = day.millisecondsSinceEpoch ~/ 1000;
    await transaction(() async {
      final origins = await getMetricOrigins('sleep_records', day);
      final row = SleepRecordsCompanion(
        totalSleepSeconds: Value(w.totalSleepSeconds),
        deepSleepSeconds: Value(w.deepSleepSeconds),
        remSleepSeconds: Value(w.remSleepSeconds),
        lightSleepSeconds: Value(w.lightSleepSeconds),
        awakeSleepSeconds: Value(w.awakeSleepSeconds),
        sleepStart: Value(w.sleepStart),
        sleepEnd: Value(w.sleepEnd),
        phasesJson: Value(w.phasesJson),
        nightCurvesJson: Value(w.nightCurvesJson),
        sleepScore: origins['sleep_score']?.source == 'manual'
            ? const Value.absent()
            : Value.absentIfNull(first((r) => r.sleepScore)),
        avgOvernightHrv: Value.absentIfNull(first((r) => r.avgOvernightHrv)),
        sleepNeedSeconds: Value.absentIfNull(first((r) => r.sleepNeedSeconds)),
      );
      final updated =
          await (update(sleepRecords)..where(
                (t) =>
                    t.date.isBiggerOrEqualValue(day) &
                    t.date.isSmallerThanValue(
                      DateTime(day.year, day.month, day.day + 1),
                    ),
              ))
              .write(row);
      if (updated == 0) {
        await into(sleepRecords).insert(row.copyWith(date: Value(day)));
      }
      for (final e in picks.entries) {
        final r = e.value;
        if (r == null) continue;
        if (e.key == 'sleep_score' &&
            origins['sleep_score']?.source == 'manual') {
          continue;
        }
        await into(summaryMetricOrigins).insertOnConflictUpdate(
          SummaryMetricOriginsCompanion.insert(
            summaryTable: 'sleep_records',
            date: day,
            metric: e.key,
            source: r.source,
            quality: r.kind == 'derived' ? 'derived' : 'observed',
            updatedAt: DateTime.now(),
          ),
        );
      }
      final sources = {
        for (final o in (await getMetricOrigins('sleep_records', day)).values)
          o.source,
      };
      await customStatement(
        'UPDATE sleep_records SET source = ? WHERE date >= ? AND date < ?',
        [sources.length == 1 ? sources.single : 'mixed', from, from + 86400],
      );
    });
  }

  /// A night's HRV or resting heart rate that wins the summary though its
  /// device has no night for it any more (it was removed, e.g. a stretch of
  /// stillness found not to be a night): the value goes, and the next-ranked
  /// device's night can take its place. Values whose source keeps no night
  /// rows (manual, computed, mixed, unknown) are not touched.
  Future<void> _forgetOrphanedNightWinners(List<HrvNightSource> rows) async {
    final backed = <(DateTime, String, String)>{
      for (final r in rows) ...[
        if (r.rmssd != null) (r.date, r.source, 'hrv_last_night'),
        if (r.restingHr != null) (r.date, r.source, 'resting_heart_rate'),
        if (r.spo2 != null) (r.date, r.source, 'spo2'),
        if (r.respirationRate != null) (r.date, r.source, 'respiration_rate'),
        if (r.stressLevel != null) (r.date, r.source, 'stress_level'),
        if (r.skinTempDelta != null) (r.date, r.source, 'skin_temp_delta'),
      ],
    };
    final origins =
        await (select(summaryMetricOrigins)..where(
              (t) =>
                  t.summaryTable.equals('hrv_records') &
                  t.metric.isIn(hrvNightColumns),
            ))
            .get();
    for (final o in origins) {
      if (const {'mixed', 'unknown', 'manual', 'computed'}.contains(o.source)) {
        continue;
      }
      if (backed.contains((o.date, o.source, o.metric))) continue;
      final from = o.date.millisecondsSinceEpoch ~/ 1000;
      await transaction(() async {
        await customStatement(
          'UPDATE hrv_records SET "${o.metric}" = NULL '
          'WHERE date >= ? AND date < ?',
          [from, from + 86400],
        );
        await (delete(summaryMetricOrigins)..where(
              (t) =>
                  t.summaryTable.equals('hrv_records') &
                  t.date.equals(o.date) &
                  t.metric.equals(o.metric),
            ))
            .go();
      });
    }
  }

  /// How far [derivation] from [source]'s raw archive has got; null before
  /// the first run.
  Future<DerivationMark?> derivationMark(String source, String derivation) =>
      (select(derivationMarks)..where(
            (t) => t.source.equals(source) & t.derivation.equals(derivation),
          ))
          .getSingleOrNull();

  /// Replaces [source]'s pulse windows from [from] on with [windows].
  Future<void> savePulseWindows(
    String source,
    DateTime from,
    List<PulseWindowsCompanion> windows,
  ) => transaction(() async {
    await (delete(pulseWindows)..where(
          (t) => t.source.equals(source) & t.start.isBiggerOrEqualValue(from),
        ))
        .go();
    await batch((b) => b.insertAllOnConflictUpdate(pulseWindows, windows));
  });

  /// [source]'s pulse windows from [since] on, oldest first.
  Future<List<PulseWindow>> pulseWindowsOf(String source, DateTime since) =>
      (select(pulseWindows)
            ..where(
              (t) =>
                  t.source.equals(source) & t.start.isBiggerOrEqualValue(since),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.start)]))
          .get();

  /// Removes [source]'s pulse windows before [before].
  Future<int> forgetPulseWindows(String source, DateTime before) =>
      (delete(pulseWindows)..where(
            (t) => t.source.equals(source) & t.start.isSmallerThanValue(before),
          ))
          .go();

  /// Records how far [derivation] from [source]'s raw archive has got.
  Future<void> saveDerivationMark(
    String source,
    String derivation, {
    required int algoVersion,
    DateTime? finalThrough,
    DateTime? inputThrough,
    String? inputKey,
  }) => into(derivationMarks).insertOnConflictUpdate(
    DerivationMarksCompanion.insert(
      source: source,
      derivation: derivation,
      algoVersion: algoVersion,
      finalThrough: Value(finalThrough),
      inputThrough: Value(inputThrough),
      inputKey: Value(inputKey),
      updatedAt: DateTime.now(),
    ),
  );

  /// Forgets every mark of [source] (or all), so the next run starts over.
  Future<void> clearDerivationMarks([String? source]) =>
      (delete(derivationMarks)..where(
            (t) =>
                source == null ? const Constant(true) : t.source.equals(source),
          ))
          .go();

  /// The indexed files of [source]'s raw archive.
  Future<List<RawArchiveFile>> archiveFilesOf(String source) =>
      (select(archiveFiles)..where((t) => t.source.equals(source))).get();

  /// Indexes [added] files of [source]'s archive and drops [gone] ones.
  Future<void> updateArchiveFiles(
    String source, {
    List<({String name, DateTime? firstAt, DateTime? lastAt})> added = const [],
    Iterable<String> gone = const [],
  }) => transaction(() async {
    final now = DateTime.now();
    await batch((b) {
      b.insertAllOnConflictUpdate(archiveFiles, [
        for (final f in added)
          ArchiveFilesCompanion.insert(
            source: source,
            name: f.name,
            firstAt: Value(f.firstAt),
            lastAt: Value(f.lastAt),
            indexedAt: now,
          ),
      ]);
    });
    final names = gone.toList();
    for (var i = 0; i < names.length; i += 500) {
      await (delete(archiveFiles)..where(
            (t) =>
                t.source.equals(source) &
                t.name.isIn(names.sublist(i, (i + 500).clamp(0, names.length))),
          ))
          .go();
    }
  });

  /// Every provider with data stored here, by canonical key: whatever
  /// wrote a summary value, a device night or sleep, an activity or a blood
  /// pressure reading, and the scale when it has weighed. Values entered by
  /// hand, computed or of unknown origin are not providers.
  Future<Set<String>> providersWithData() async {
    final rows = await customSelect('''
      SELECT source FROM summary_metric_origins
      UNION SELECT source FROM hrv_night_sources
      UNION SELECT source FROM device_sleep_nights
      UNION SELECT source FROM activity_records WHERE source IS NOT NULL
      UNION SELECT source FROM bp_measurements WHERE source IS NOT NULL
      UNION SELECT 'renpho' FROM renpho_records
    ''').get();
    return {
      for (final r in rows)
        if (r.read<String?>('source') case final s?)
          if (!const {'manual', 'computed', 'mixed', 'unknown'}.contains(s))
            canonicalProviderKey(s),
    };
  }

  /// Forget [source]'s night of [date] (its HRV and resting heart rate).
  Future<void> deleteHrvNightSource(DateTime date, String source) =>
      (delete(hrvNightSources)..where(
            (t) =>
                t.date.equals(AppDatabase._dayStart(date)) &
                t.source.equals(source),
          ))
          .go();

  /// Take [source]'s night out of [date]'s sleep summary, if it wrote it. A
  /// night nobody measured is a total of 0 seconds, which any source may
  /// replace. The row goes when nothing else on it has a source; otherwise
  /// what other sources wrote stays. Returns whether there was a night of
  /// [source] to remove.
  Future<bool> clearSleepNightFrom(DateTime date, String source) async {
    final day = AppDatabase._dayStart(date);
    // The device's own night goes; the next device's night, if any, shows.
    final own = await (delete(
      deviceSleepNights,
    )..where((t) => t.date.equals(day) & t.source.equals(source))).go();
    final origins = await getMetricOrigins('sleep_records', day);
    if (origins['total_sleep_seconds']?.source != source) return own > 0;
    final from = day.millisecondsSinceEpoch ~/ 1000;
    await transaction(() async {
      await customStatement(
        'UPDATE sleep_records SET total_sleep_seconds = 0, '
        'deep_sleep_seconds = 0, light_sleep_seconds = 0, '
        'rem_sleep_seconds = 0, awake_sleep_seconds = 0, sleep_start = NULL, '
        'sleep_end = NULL, phases_json = NULL, night_curves_json = NULL '
        'WHERE date >= ? AND date < ?',
        [from, from + 86400],
      );
      await (delete(summaryMetricOrigins)..where(
            (t) =>
                t.summaryTable.equals('sleep_records') &
                t.date.equals(day) &
                t.metric.isIn(_nightColumns),
          ))
          .go();
      final left =
          await (select(summaryMetricOrigins)..where(
                (t) =>
                    t.summaryTable.equals('sleep_records') & t.date.equals(day),
              ))
              .get();
      if (left.isEmpty) {
        await customStatement(
          'DELETE FROM sleep_records WHERE date >= ? AND date < ?',
          [from, from + 86400],
        );
      } else {
        final sources = {for (final o in left) o.source};
        await customStatement(
          'UPDATE sleep_records SET source = ? WHERE date >= ? AND date < ?',
          [sources.length == 1 ? sources.single : 'mixed', from, from + 86400],
        );
      }
    });
    await deriveSleepNight(day);
    return true;
  }

  /// The columns of one night's stage measurement, see [_mergeSummary].
  static const _nightColumns = {
    'total_sleep_seconds',
    'deep_sleep_seconds',
    'light_sleep_seconds',
    'rem_sleep_seconds',
    'awake_sleep_seconds',
    'sleep_start',
    'sleep_end',
    'phases_json',
    'night_curves_json',
  };

  Future<void> _backfillUnknownMetricOrigins() async {
    // A legacy row's last source cannot prove where each existing field came from.
    for (final TableInfo table in [hrvRecords, sleepRecords, wellnessRecords]) {
      final rows = await customSelect(
        'SELECT * FROM "${table.actualTableName}"',
      ).get();
      for (final row in rows) {
        for (final field in row.data.entries) {
          if (['id', 'date', 'source'].contains(field.key) ||
              field.value == null) {
            continue;
          }
          await into(summaryMetricOrigins).insert(
            SummaryMetricOriginsCompanion.insert(
              summaryTable: table.actualTableName,
              date: AppDatabase._dayStart(
                DateTime.fromMillisecondsSinceEpoch(
                  row.read<int>('date') * 1000,
                ),
              ),
              metric: field.key,
              source: 'unknown',
              quality: 'legacy_unknown',
              updatedAt: DateTime.now(),
            ),
            mode: InsertMode.insertOrIgnore,
          );
        }
      }
    }
  }
}
