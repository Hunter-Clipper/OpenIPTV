// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:convert';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/models/episode.dart';
import 'package:open_iptv/core/models/movie.dart';
import 'package:open_iptv/core/models/series.dart';
import 'package:open_iptv/core/models/source.dart';

class XtreamException implements Exception {
  const XtreamException(this.message);
  final String message;
  @override
  String toString() => 'XtreamException: $message';
}

class XtreamCategory {
  const XtreamCategory({required this.id, required this.name});
  final String id;
  final String name;
}

class XtreamClient {
  XtreamClient({
    required this.host,
    required this.username,
    required this.password,
    required this.sourceId,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  /// Builds a client from an Xtream [Source]'s stored credentials.
  factory XtreamClient.fromSource(Source source, {http.Client? httpClient}) =>
      XtreamClient(
        host: source.xtreamHost!,
        username: source.xtreamUsername!,
        password: source.xtreamPassword!,
        sourceId: source.id,
        httpClient: httpClient,
      );

  final String host;
  final String username;
  final String password;
  final String sourceId;
  final http.Client _http;

  // 90 s is generous for large providers (8 MB series lists on slow mobile connections).
  static const _timeout = Duration(seconds: 90);

  /// [host] with a guaranteed trailing slash.
  String get _base => host.endsWith('/') ? host : '$host/';

  // ---------------------------------------------------------------------------
  // Server info
  // ---------------------------------------------------------------------------

  /// Fetches user_info + server_info from the root player_api.php endpoint
  /// (no action param). Returns the raw map — caller picks the keys it needs.
  Future<Map<String, dynamic>> getServerInfo() async {
    final uri = Uri.parse(_base).replace(
      path: '/player_api.php',
      queryParameters: {'username': username, 'password': password},
    );
    final response = await _http.get(uri).timeout(_timeout);
    if (response.statusCode != 200) {
      throw XtreamException('http_${response.statusCode}');
    }
    try {
      final bodyStr = response.body;
      final body = await Isolate.run<Object?>(() => jsonDecode(bodyStr));
      return body as Map<String, dynamic>;
    } catch (_) {
      throw const XtreamException('invalid_response');
    }
  }

  // ---------------------------------------------------------------------------
  // Validation
  // ---------------------------------------------------------------------------

  Future<bool> validate() async {
    try {
      await _get({'action': 'get_live_categories'});
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Live TV
  // ---------------------------------------------------------------------------

  Future<List<XtreamCategory>> getLiveCategories() async {
    final data = await _get({'action': 'get_live_categories'});
    return _parseCategories(data);
  }

  /// Fetches live streams. Resolves category names from a parallel categories
  /// request so that [Channel.groupTitle] is always populated.
  Future<List<Channel>> getLiveStreams(
      {String? categoryId, String ext = 'ts'}) async {
    final params = <String, String>{'action': 'get_live_streams'};
    if (categoryId != null) params['category_id'] = categoryId;

    final results = await Future.wait([
      _get({'action': 'get_live_categories'}),
      _get(params),
    ]);
    final catMap = {for (final c in _parseCategories(results[0])) c.id: c.name};
    return _parseChannels(results[1], catMap, ext: ext);
  }

  // ---------------------------------------------------------------------------
  // VOD
  // ---------------------------------------------------------------------------

  Future<List<XtreamCategory>> getVodCategories() async {
    final data = await _get({'action': 'get_vod_categories'});
    return _parseCategories(data);
  }

  /// Fetches VOD streams. Resolves category names so [Movie.genre] reflects
  /// the provider's category (e.g., "NETFLIX MOVIES", "4K MOVIES").
  Future<List<Movie>> getVodStreams({String? categoryId}) async {
    final params = <String, String>{'action': 'get_vod_streams'};
    if (categoryId != null) params['category_id'] = categoryId;

    final results = await Future.wait([
      _get({'action': 'get_vod_categories'}),
      _get(params),
    ]);
    final catMap = {for (final c in _parseCategories(results[0])) c.id: c.name};
    return _parseMovies(results[1], catMap);
  }

  Future<Map<String, dynamic>> getVodInfo(String vodId) async {
    return _get({'action': 'get_vod_info', 'vod_id': vodId});
  }

  // ---------------------------------------------------------------------------
  // Series
  // ---------------------------------------------------------------------------

  Future<List<XtreamCategory>> getSeriesCategories() async {
    final data = await _get({'action': 'get_series_categories'});
    return _parseCategories(data);
  }

  /// Fetches series. Resolves category names so [Series.genre] is populated.
  Future<List<Series>> getAllSeries({String? categoryId}) async {
    final params = <String, String>{'action': 'get_series'};
    if (categoryId != null) params['category_id'] = categoryId;

    final results = await Future.wait([
      _get({'action': 'get_series_categories'}),
      _get(params),
    ]);
    final catMap = {for (final c in _parseCategories(results[0])) c.id: c.name};
    return _parseSeries(results[1], catMap);
  }

  Future<Map<String, dynamic>> getSeriesInfo(String seriesId) async {
    return _get({'action': 'get_series_info', 'series_id': seriesId});
  }

  Future<List<Episode>> getSeriesEpisodes(String seriesId) async {
    final info = await _get({'action': 'get_series_info', 'series_id': seriesId});
    return _parseEpisodes(info, seriesId);
  }

  // ---------------------------------------------------------------------------
  // EPG
  // ---------------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> getShortEpg(
    String streamId, {
    int limit = 5,
  }) async {
    final data = await _get({
      'action': 'get_short_epg',
      'stream_id': streamId,
      'limit': '$limit',
    });
    final epg = data['epg_listings'];
    if (epg == null) return [];
    if (epg is! List) return [];
    return epg
        .map((e) => e is Map ? Map<String, dynamic>.from(e) : null)
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  /// The provider's full XMLTV guide URL. Credentials are interpolated raw
  /// (not URL-encoded), matching what's been persisted as `epgUrl` all along.
  String get xmltvUrl =>
      '${_base}xmltv.php?username=$username&password=$password';

  // ---------------------------------------------------------------------------
  // Stream URL builder
  // ---------------------------------------------------------------------------

  /// The live file extension for a playlist's [format] ('auto' | 'ts' |
  /// 'hls'). 'auto' follows what the provider says it allows
  /// (`allowed_output_formats`): TS when offered or when nothing is known,
  /// HLS only when that is all the provider offers.
  static String liveExtFor(String format, Iterable<String> allowed) {
    switch (format) {
      case 'hls':
        return 'm3u8';
      case 'ts':
        return 'ts';
      default:
        final formats = allowed.map((f) => f.toLowerCase().trim()).toSet();
        return !formats.contains('ts') && formats.contains('m3u8')
            ? 'm3u8'
            : 'ts';
    }
  }

  String buildStreamUrl(String streamId, String type, {String ext = 'ts'}) {
    return '$_base$type/$username/$password/$streamId.$ext';
  }

  /// Builds a catch-up (timeshift) stream URL for a past programme on a
  /// channel with catch-up enabled. [start] should be the programme's own
  /// start time; [duration] its length — the Xtream panel serves exactly
  /// that programme's archived recording, not an arbitrary time range.
  ///
  /// Uses UTC for the timestamp, since the device's own timezone has no
  /// relation to the panel server's — but Xtream panels vary on what
  /// timezone they actually expect here (often the server's own local time),
  /// so this may need adjusting once tested against a real catch-up-enabled
  /// provider.
  String buildCatchupUrl(
    String streamId,
    DateTime start,
    Duration duration, {
    String ext = 'ts',
  }) {
    final utc = start.toUtc();
    final startStr = '${utc.year}-'
        '${utc.month.toString().padLeft(2, '0')}-'
        '${utc.day.toString().padLeft(2, '0')}:'
        '${utc.hour.toString().padLeft(2, '0')}-'
        '${utc.minute.toString().padLeft(2, '0')}';
    final minutes = duration.inMinutes.clamp(1, 1440);
    return '${_base}timeshift/$username/$password/$minutes/$startStr/$streamId.$ext';
  }

  // ---------------------------------------------------------------------------
  // HTTP
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _get(Map<String, String> action) async {
    final uri = Uri.parse(_base).replace(
      path: '/player_api.php',
      queryParameters: {
        'username': username,
        'password': password,
        ...action,
      },
    );

    final response = await _http.get(uri).timeout(_timeout);

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const XtreamException('auth_failed');
    }
    if (response.statusCode != 200) {
      throw XtreamException('http_${response.statusCode}');
    }

    try {
      // Parse JSON on a background isolate — avoids blocking the main thread
      // for large responses (e.g. 8 MB series list, 20 MB movie list).
      final bodyStr = response.body;
      final body = await Isolate.run<Object?>(() => jsonDecode(bodyStr));
      if (body is List) return {'_list': body};
      return body as Map<String, dynamic>;
    } catch (_) {
      throw const XtreamException('invalid_response');
    }
  }

  // ---------------------------------------------------------------------------
  // Parsers
  // ---------------------------------------------------------------------------

  List<XtreamCategory> _parseCategories(Map<String, dynamic> data) {
    final list = (data['_list'] ?? data) as List;
    return list.map((item) {
      final m = item as Map<String, dynamic>;
      return XtreamCategory(
        id: '${m['category_id'] ?? ''}',
        name: '${m['category_name'] ?? 'Unknown'}',
      );
    }).toList();
  }

  List<Channel> _parseChannels(
    Map<String, dynamic> data,
    Map<String, String> catMap, {
    String ext = 'ts',
  }) {
    final list = (data['_list'] ?? data) as List;
    return list.asMap().entries.map((entry) {
      final m = entry.value as Map<String, dynamic>;
      final streamId = '${m['stream_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      // Xtream panels are inconsistent about JSON types for these two fields
      // — sometimes numbers, sometimes numeric strings — so parse leniently.
      final tvArchive = '${m['tv_archive'] ?? '0'}';
      final hasCatchup = tvArchive == '1' || tvArchive.toLowerCase() == 'true';
      final catchupDays =
          int.tryParse('${m['tv_archive_duration'] ?? '0'}') ?? 0;
      return Channel(
        id: '${sourceId}_ch_$streamId',
        sourceId: sourceId,
        name: '${m['name'] ?? 'Unknown'}',
        logoUrl: _optionalString(m['stream_icon']),
        streamUrl: buildStreamUrl(streamId, 'live', ext: ext),
        groupTitle: catMap[catId],
        tvgId: _optionalString(m['epg_channel_id']),
        tvgName: null, // Xtream has no tvg_name field
        sortOrder: entry.key,
        hasCatchup: hasCatchup && catchupDays > 0,
        catchupDays: catchupDays,
        streamId: streamId,
      );
    }).toList();
  }

  List<Movie> _parseMovies(
    Map<String, dynamic> data,
    Map<String, String> catMap,
  ) {
    final list = (data['_list'] ?? data) as List;
    return list.map((item) {
      final m = item as Map<String, dynamic>;
      final streamId = '${m['stream_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      return Movie(
        id: '${sourceId}_mov_$streamId',
        sourceId: sourceId,
        title: '${m['name'] ?? 'Unknown'}',
        // Xtream panels vary the JSON types of metadata fields. In
        // particular, year and rating are often numbers rather than strings.
        posterUrl: _optionalString(m['stream_icon']),
        streamUrl: buildStreamUrl(streamId, 'movie',
            ext: _optionalString(m['container_extension']) ?? 'mp4'),
        genre: catMap[catId],
        year: _optionalString(m['year']),
        rating: _optionalString(m['rating']),
        description: _optionalString(m['plot']),
      );
    }).toList();
  }

  List<Series> _parseSeries(
    Map<String, dynamic> data,
    Map<String, String> catMap,
  ) {
    final list = (data['_list'] ?? data) as List;
    return list.map((item) {
      final m = item as Map<String, dynamic>;
      final seriesId = '${m['series_id'] ?? ''}';
      final catId = '${m['category_id'] ?? ''}';
      return Series(
        id: '${sourceId}_ser_$seriesId',
        sourceId: sourceId,
        title: '${m['name'] ?? 'Unknown'}',
        posterUrl: _optionalString(m['cover']),
        genre: catMap[catId],
        year: _optionalString(m['releaseDate'])?.split('-').first,
        description: _optionalString(m['plot']),
      );
    }).toList();
  }

  List<Episode> _parseEpisodes(
    Map<String, dynamic> info,
    String localSeriesId,
  ) {
    final episodes = info['episodes'] as Map<String, dynamic>?;
    if (episodes == null) return [];

    final result = <Episode>[];
    for (final seasonKey in episodes.keys) {
      final seasonNum = int.tryParse(seasonKey) ?? 1;
      final season = episodes[seasonKey];
      if (season is! List) continue;
      for (final ep in season) {
        if (ep is! Map) continue;
        final m = ep as Map<String, dynamic>;
        final episodeId = '${m['id'] ?? ''}';
        final ext = m['container_extension'];
        final infoMap = m['info'] is Map ? m['info'] as Map : null;
        result.add(Episode(
          id: '${sourceId}_ep_$episodeId',
          seriesId: '${sourceId}_ser_$localSeriesId',
          sourceId: sourceId,
          season: seasonNum,
          episode: int.tryParse('${m['episode_num'] ?? 1}') ?? 1,
          title: '${m['title'] ?? 'Episode $episodeId'}',
          streamUrl: buildStreamUrl(
            episodeId,
            'series',
            ext: ext is String ? ext : (ext is int ? '$ext' : 'mp4'),
          ),
          stillUrl: _optionalString(infoMap?['movie_image']),
        ));
      }
    }
    return result;
  }

  /// Converts provider metadata to text without assuming its JSON type.
  /// Xtream implementations commonly return numbers for string-like fields.
  /// A list or object (a provider sending the wrong shape) is ignored rather
  /// than shown as its raw JSON.
  String? _optionalString(Object? value) =>
      value is Map || value is List ? null : value?.toString();

  void dispose() => _http.close();
}
