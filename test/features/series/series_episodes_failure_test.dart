// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:open_iptv/core/models/series.dart';
import 'package:open_iptv/core/models/source.dart';
import 'package:open_iptv/core/parsers/xtream_client.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/core/services/source_manager.dart';
import 'package:open_iptv/core/storage/database.dart';
import 'package:open_iptv/features/series/series_detail_screen.dart';
import 'package:open_iptv/l10n/app_languages.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockSourceManager extends Mock implements SourceManager {}

/// Regression test for an anonymous crash report: when the provider answered
/// the episodes request with an HTTP error, the exception escaped a callback
/// nobody awaits and closed the app.
void main() {
  testWidgets('a failing episodes request shows a message and does not crash',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertSource(Source(
        id: 's1', nickname: 's1', type: SourceType.xtream, m3uUrl: 'x'));
    await db.upsertSeries(const [
      Series(id: 's1_ser_1', sourceId: 's1', title: 'Test Show'),
    ]);

    final manager = _MockSourceManager();
    when(() => manager.fetchEpisodesForSeries(any(), any()))
        .thenThrow(const XtreamException('http_500'));
    when(() => manager.fetchSeriesDetails(any(), any()))
        .thenAnswer((_) async => null);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sourceManagerProvider.overrideWithValue(manager),
      ],
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SeriesDetailScreen(seriesId: 's1_ser_1'),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    verify(() => manager.fetchEpisodesForSeries('s1_ser_1', 's1')).called(1);
    // The error was caught: nothing thrown into the test, and a message shown.
    expect(tester.takeException(), isNull);
    expect(find.byType(SnackBar), findsOneWidget);
  });
}
