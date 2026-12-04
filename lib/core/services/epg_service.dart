// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:open_iptv/core/models/programme.dart';
import 'package:open_iptv/core/models/source.dart';
import 'package:open_iptv/core/parsers/xmltv_parser.dart';
import 'package:open_iptv/shared/utils/redact.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/shared/utils/friendly_error.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:open_iptv/core/storage/database.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'epg_service.g.dart';

/// Wraps a stream with a stall timeout — resets the timer on each event.
/// If no event arrives within [stall], the stream errors with a
/// [TimeoutException]. A slow but progressing feed keeps going.
Stream<T> _stallTimeout<T>(Stream<T> stream, Duration stall) {
  late StreamController<T> controller;
  Timer? timer;
  StreamSubscription? subscription;

  controller = StreamController<T>(
    onListen: () {
      timer?.cancel();
      timer = Timer(stall, () {
        controller.addError(TimeoutException(
            'Stream stalled — no data for ${stall.inSeconds}s', stall));
        controller.close();
      });
      subscription = stream.listen(
        (data) {
          timer?.cancel();
          timer = Timer(stall, () {
            controller.addError(TimeoutException(
                'Stream stalled — no data for ${stall.inSeconds}s', stall));
            controller.close();
          });
          controller.add(data);
        },
        onError: (e) {
          timer?.cancel();
          controller.addError(e);
        },
        onDone: () {
          timer?.cancel();
          controller.close();
        },
      );
    },
    onCancel: () {
      subscription?.cancel();
      timer?.cancel();
    },
  );

  return controller.stream;
}

// Top-level so Isolate.run can reference it.
// Fetches + stream-parses the XMLTV feed entirely off the main thread,
// returning all programmes at once for batch DB writes on the caller.
Future<({List<Programme> programmes, List<({String id, String name})> channels})>
    _fetchAndParseAll(
  String epgUrl,
  Duration pastWindow,
  int daysAhead,
  bool keepDescriptions,
) async {
  final client = http.Client();
  final programmes = <Programme>[];
  final channels = <({String id, String name})>[];
  try {
    final request = http.Request('GET', Uri.parse(epgUrl));
    final streamed =
        await client.send(request).timeout(const Duration(seconds: 90));
    // A failed download isn't an empty guide — say so (the caller logs it
    // and keeps the programmes already saved).
    if (streamed.statusCode != 200) {
      throw http.ClientException('http_${streamed.statusCode}');
    }
    final bodyStream =
        maybeGunzip(streamed.stream).transform(const Utf8Decoder());
    // Stall timeout: reset the timer on each programme received. If no
    // data arrives within the stall window, the stream errors out — a slow
    // but progressing feed keeps going.
    await for (final prog in _stallTimeout(
      XmltvParser.parse(bodyStream,
          pastWindow: pastWindow,
          windowDays: daysAhead,
          keepDescriptions: keepDescriptions,
          onChannel: (id, name) => channels.add((id: id, name: name))),
      const Duration(seconds: 60),
    )) {
      programmes.add(prog);
    }
  } finally {
    client.close();
  }
  return (programmes: programmes, channels: channels);
}

/// Guides are often served as `.xml.gz` without a `Content-Encoding` header
/// (DrewLive sends `application/gzip`), so the HTTP client hands over the
/// compressed bytes. Sniff the gzip magic number and unpack when present.
Stream<List<int>> maybeGunzip(Stream<List<int>> bytes) async* {
  final chunks = StreamIterator(bytes);
  final head = <int>[];
  final firstChunks = <List<int>>[];
  while (head.length < 2 && await chunks.moveNext()) {
    firstChunks.add(chunks.current);
    head.addAll(chunks.current.take(2 - head.length));
  }
  Stream<List<int>> rest() async* {
    yield* Stream.fromIterable(firstChunks);
    while (await chunks.moveNext()) {
      yield chunks.current;
    }
  }

  if (head.length == 2 && head[0] == 0x1f && head[1] == 0x8b) {
    yield* rest().transform(gzip.decoder);
  } else {
    yield* rest();
  }
}

@Riverpod(keepAlive: true)
EpgService epgService(Ref ref) {
  return EpgService(db: ref.watch(appDatabaseProvider));
}

class EpgService {
  const EpgService({required this.db});

  final AppDatabase db;

  Future<Programme?> getCurrentProgramme(String channelId) =>
      db.getCurrentProgramme(channelId);

  Future<Programme?> getNextProgramme(String channelId) =>
      db.getNextProgramme(channelId);

  Future<List<Programme>> getProgrammesForChannel(
    String channelId,
    DateTime date,
  ) =>
      db.getProgrammesForChannelOnDate(channelId, date);

  Future<List<Programme>> getProgrammesForChannelInRange(
    String channelId,
    DateTime rangeStart,
    DateTime rangeEnd,
  ) =>
      db.getProgrammesForChannelInRange(channelId, rangeStart, rangeEnd);

  Future<List<Programme>> searchProgrammes(String query) =>
      db.searchProgrammes(query);

  Future<List<Programme>> searchCurrentProgrammes(String query) =>
      db.searchCurrentProgrammes(query);

  Future<List<Programme>> searchProgrammesBetween(
          String query, DateTime from, DateTime to,
          {int limit = 150, bool newestFirst = false}) =>
      db.searchProgrammesBetween(query, from, to,
          limit: limit, newestFirst: newestFirst);

  /// Fetches and stores EPG data for a source.
  ///
  /// HTTP fetch and XMLTV parse run in a temporary background isolate via
  /// Isolate.run so the main thread stays free. The completed list of
  /// programmes is returned to the main isolate for batched DB writes (which
  /// themselves go through the Drift background isolate, keeping I/O off the
  /// main thread too).
  Future<void> refreshEpg(
    Source source, {
    void Function(String)? onProgress,
  }) async {
    final epgUrl = source.epgUrl;
    if (epgUrl == null || epgUrl.isEmpty) {
      debugPrint('[EPG] No EPG URL for "${source.nickname}" — skipping.');
      return;
    }

    debugPrint(
        '[EPG] Starting fetch for "${source.nickname}": ${redactUrl(epgUrl)}');
    final sw = Stopwatch()..start();

    try {
      final maxCatchupDays = await db.getMaxCatchupDaysForSource(source.id);
      final pastWindow = maxCatchupDays > 0
          ? Duration(days: maxCatchupDays)
          : const Duration(hours: 1);

      // Guide data options (Settings → Advanced → Guide Data). Read here,
      // not passed in: refreshes also run from the background worker.
      final prefs = AppPreferences(await SharedPreferences.getInstance());
      final daysAhead = prefs.guideDaysAhead;
      final keepDescriptions = prefs.guideDescriptions;

      onProgress?.call('Downloading TV guide…');
      final parsed = await Isolate.run(
        () =>
            _fetchAndParseAll(epgUrl, pastWindow, daysAhead, keepDescriptions),
        debugName: 'epg-parse',
      );
      final programmes = parsed.programmes;

      debugPrint(
          '[EPG] Parsed ${programmes.length} programmes in ${sw.elapsedMilliseconds}ms');

      // A provider that is busy or rate-limiting can answer "200 OK" with an
      // empty or error page. That is not a guide: keep what is stored (the
      // clean-up below would otherwise thin it out) and say so.
      if (programmes.isEmpty) {
        throw http.ClientException('empty_guide');
      }

      // Remember which of the guide's channels actually have programmes:
      // an entry with none is not "covered" (smart assignment may fill it).
      try {
        if (parsed.channels.isNotEmpty) {
          await db.replaceGuideChannels('src:${source.id}', parsed.channels);
        }
        // "Has programmes" means something airing now or later: an entry
        // holding only old programmes (a guide gone stale) is as good as
        // empty, and smart assignment may fill that channel instead.
        final now = DateTime.now();
        await db.markGuideProgrammes('src:${source.id}', {
          for (final p in programmes)
            if (p.end.isAfter(now)) p.channelId,
        });
      } catch (e) {
        debugPrint('[EPG] could not note guide channels: $e');
      }

      // Only delete old programmes after new data is successfully fetched
      // and parsed — a failed refresh keeps the existing guide intact.
      await db.deleteOldProgrammes();
      await db.deleteProgrammesStartingAfter(
          DateTime.now().add(Duration(days: daysAhead)));

      // Stored straight under the app's own channel ids, so a refresh
      // updates the rows already there. (It used to store every programme
      // under its XMLTV id and then rewrite them all — twice the writing,
      // 11 minutes on a TV stick — and kept programmes for channels the
      // playlist doesn't have.)
      final ids = await db.channelIdsByTvgId(source.id);
      // Channels the user gave a guide by hand (or "no guide") are served by
      // that choice, not by the playlist's own guide.
      final manual = await db.manualLinkedChannelIds();
      // Channels linked to this playlist's guide by name (smart assignment)
      // or by hand (Change Guide): filled from the same download.
      final linkTargets = <String, List<String>>{};
      for (final l in await db.getGuideLinks()) {
        if (l.guideRef == 'src:${source.id}' && l.xmltvId != null) {
          (linkTargets[l.xmltvId!] ??= []).add(l.channelId);
        }
      }
      final mapped = [
        for (final p in programmes)
          for (final id in {
            for (final t in ids[p.channelId] ?? const <String>[])
              if (!manual.contains(t)) t,
            ...?linkTargets[p.channelId],
          })
            Programme(
              channelId: id,
              start: p.start,
              end: p.end,
              title: p.title,
              description: keepDescriptions ? p.description : null,
              category: p.category,
              episodeNum: p.episodeNum,
            ),
      ];

      var totalWritten = 0;
      const epgWriteBatchSize = 5000;
      for (var i = 0; i < mapped.length; i += epgWriteBatchSize) {
        final batch =
            mapped.sublist(i, (i + epgWriteBatchSize).clamp(0, mapped.length));
        await db.upsertProgrammes(batch);
        totalWritten += batch.length;
        onProgress?.call('Loading TV guide… ($totalWritten programs)');
      }

      debugPrint('[EPG] Wrote $totalWritten programmes '
          '(${programmes.length - mapped.length} for channels not in any '
          'playlist skipped) in ${sw.elapsedMilliseconds}ms');
      await db.compact();
      await prefs.setGuideStatus(source.id,
          updatedMs: DateTime.now().millisecondsSinceEpoch,
          count: totalWritten);

      sw.stop();
      debugPrint(
          '[EPG] Done — $totalWritten total in ${sw.elapsedMilliseconds}ms');
    } catch (e, st) {
      sw.stop();
      debugPrint('[EPG] Error after ${sw.elapsedMilliseconds}ms: '
          '${redactUrl('$e')}\n$st');
      try {
        await AppPreferences(await SharedPreferences.getInstance())
            .setGuideStatus(source.id, error: friendlyEpgErrorMessage(e));
      } catch (_) {}
      // Callers report it ("TV guide isn't available"); swallowing it here
      // made every failed guide refresh look like a success.
      rethrow;
    }
  }
}
