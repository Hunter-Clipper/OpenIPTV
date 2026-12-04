// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

// The "Organise from your phone" web server.
//
// A phone opens a page served by this TV over the home network and can sort,
// hide, show and rename playlists, categories and channels. Nothing goes
// through the internet and no outside service is involved.
//
// Lifetime rules (owner, 2026-12-01):
//  * The server is up exactly while the QR code is on screen. The UI owns one
//    instance and calls [stop] the moment the code goes away.
//  * There is no timer: the session lasts as long as the code is shown.
//  * If the code is gone but the server somehow still runs, [ownerAlive] (asked
//    every two seconds) turns false and the server shuts itself down. A page
//    that was open notices on its next ping and says the session has ended.
//  * One phone edits at a time: the newest page to say hello takes over; an
//    older page is told another phone took over.
//
// The page itself lives in organizer_page.dart. Everything it changes goes
// through [OrganizerBackend], so this class knows nothing about the app.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:open_iptv/core/services/organizer_page.dart';
import 'package:open_iptv/core/services/phone_entry_server.dart';

/// What the page reads and saves. Implemented by the app.
abstract class OrganizerBackend {
  /// Playlists, categories and a `revision` that changes whenever the saved
  /// arrangement does.
  Future<Map<String, Object?>> overview();

  /// One batch of every channel, in the provider's order. The page loads them
  /// all once and does its filtering and sorting itself, so changing category
  /// never asks the TV again.
  Future<Map<String, Object?>> channels({
    required int offset,
    required int limit,
  });

  /// Applies a draft. Returns `conflict: true` (and changes nothing) when the
  /// arrangement has changed since [baseRevision].
  Future<OrganizerSaveResult> save(
      Map<String, Object?> draft, String baseRevision);
}

class OrganizerSaveResult {
  const OrganizerSaveResult({this.conflict = false, this.revision = ''});
  final bool conflict;
  final String revision;
}

enum OrganizerEndReason {
  /// [OrganizerServer.stop] was called (the code left the screen).
  stopped,

  /// The owner said it is no longer showing the code.
  ownerGone,

  /// Too many requests with a wrong code.
  tooManyAttempts,
}

class OrganizerServer {
  OrganizerServer._(
    this._server,
    this._address,
    this._token,
    this._backend,
    this._ownerAlive,
    this._maxBad,
    this._accent,
    this._onAccent,
  );

  static const _maxBody = 2 * 1024 * 1024;

  final HttpServer _server;
  final InternetAddress _address;
  final String _token;
  final OrganizerBackend _backend;
  final bool Function() _ownerAlive;
  final int _maxBad;
  final String _accent;
  final String _onAccent;
  final _done = Completer<OrganizerEndReason>();
  Timer? _watch;
  int _bad = 0;
  bool _closed = false;
  String _session = '';

  /// Starts listening on [address] only (a private LAN address), on a random
  /// port. [ownerAlive] is asked every [watchEvery]; false ends the session.
  static Future<OrganizerServer> start({
    required InternetAddress address,
    required OrganizerBackend backend,
    required bool Function() ownerAlive,
    Duration watchEvery = const Duration(seconds: 2),
    int maxBadRequests = 20,
    bool allowLoopback = false,
    String accent = '#8B5CF6',
    String onAccent = '#FFFFFF',
  }) async {
    if (!PhoneEntryServer.isLocalAddress(address,
        allowLoopback: allowLoopback)) {
      throw ArgumentError('Not a local network address');
    }
    final server = await HttpServer.bind(address, 0);
    final self = OrganizerServer._(
      server,
      address,
      _newToken(),
      backend,
      ownerAlive,
      maxBadRequests,
      _hexOr(accent, '#8B5CF6'),
      _hexOr(onAccent, '#FFFFFF'),
    );
    server.listen(self._handle, onError: (_) {}, cancelOnError: false);
    self._watch = Timer.periodic(watchEvery, (_) {
      if (!self._ownerAlive()) unawaited(self._end(OrganizerEndReason.ownerGone));
    });
    return self;
  }

  /// The address the QR code carries.
  Uri get url => Uri(
        scheme: 'http',
        host: _address.address,
        port: _server.port,
        path: '/',
        queryParameters: {'t': _token},
      );

  bool get isRunning => !_closed;

  /// Completes once, when the server ends, whatever the reason.
  Future<OrganizerEndReason> get outcome => _done.future;

  /// Closes the listener right now. Safe to call any number of times.
  Future<void> stop() => _end(OrganizerEndReason.stopped);

  Future<void> _end(OrganizerEndReason reason) {
    if (_closed) return Future.value();
    _closed = true;
    _watch?.cancel();
    if (!_done.isCompleted) _done.complete(reason);
    return _server.close(force: true);
  }

  static String _hexOr(String v, String fallback) =>
      RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(v) ? v : fallback;

  static String _newToken() => _random(16);

  static String _random(int bytes) {
    final r = Random.secure();
    return base64Url
        .encode(List<int>.generate(bytes, (_) => r.nextInt(256)))
        .replaceAll('=', '');
  }

  bool _same(String? given, String want) {
    if (given == null || given.length != want.length) return false;
    var diff = 0;
    for (var i = 0; i < want.length; i++) {
      diff |= given.codeUnitAt(i) ^ want.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      await _route(req);
    } catch (_) {
      // Never let a bad request take the app down; never log its content.
      try {
        await _reply(req, 400, {'error': 'bad_request'});
      } catch (_) {}
    }
  }

  Future<void> _route(HttpRequest req) async {
    if (_closed) {
      await _reply(req, 410, {'error': 'ended'});
      return;
    }
    // Only phones and computers on the home network, using the address we
    // advertised (guards against a web page reaching us by another name).
    final remote = req.connectionInfo?.remoteAddress;
    final expectedHost = '${_address.address}:${_server.port}';
    if (remote == null ||
        !PhoneEntryServer.isLocalAddress(remote,
            allowLoopback: _address.isLoopback) ||
        req.headers.value(HttpHeaders.hostHeader) != expectedHost) {
      await _reject(req);
      return;
    }
    final path = req.uri.path;

    if (req.method == 'GET' && path == '/') {
      if (!_same(req.uri.queryParameters['t'], _token)) {
        await _reject(req);
        return;
      }
      await _reply(req, 200, organizerPage(accent: _accent, onAccent: _onAccent),
          html: true);
      return;
    }

    // Everything below is the page talking to us: it must carry the code.
    if (!path.startsWith('/api/')) {
      await _reply(req, 404, {'error': 'not_found'});
      return;
    }
    if (!_same(req.headers.value('x-t'), _token)) {
      await _reject(req);
      return;
    }

    if (req.method == 'POST' && path == '/api/hello') {
      _session = _random(9);
      await _reply(req, 200, {'session': _session});
      return;
    }
    // A page that is not the newest has been taken over.
    if (!_same(req.headers.value('x-s'), _session)) {
      await _reply(req, 409, {'error': 'taken_over'});
      return;
    }

    switch ((req.method, path)) {
      case ('GET', '/api/ping'):
        await _reply(req, 200, {'ok': true});
      case ('GET', '/api/overview'):
        await _reply(req, 200, await _backend.overview());
      case ('GET', '/api/channels'):
        final q = req.uri.queryParameters;
        await _reply(
            req,
            200,
            await _backend.channels(
              offset: (int.tryParse(q['offset'] ?? '') ?? 0).clamp(0, 1 << 30),
              limit: (int.tryParse(q['limit'] ?? '') ?? 500).clamp(1, 2000),
            ));
      case ('POST', '/api/save'):
        await _save(req);
      default:
        await _reply(req, 404, {'error': 'not_found'});
    }
  }

  Future<void> _save(HttpRequest req) async {
    if (req.contentLength > _maxBody) {
      await _reply(req, 413, {'error': 'too_big'});
      return;
    }
    final bytes = <int>[];
    await for (final chunk in req) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBody) {
        await _reply(req, 413, {'error': 'too_big'});
        return;
      }
    }
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      await _reply(req, 400, {'error': 'bad_json'});
      return;
    }
    if (body is! Map || body['draft'] is! Map || body['base'] is! String) {
      await _reply(req, 400, {'error': 'bad_json'});
      return;
    }
    final result = await _backend.save(
        Map<String, Object?>.from(body['draft'] as Map), body['base'] as String);
    if (result.conflict) {
      await _reply(req, 409, {'error': 'changed'});
      return;
    }
    await _reply(req, 200, {'ok': true, 'revision': result.revision});
  }

  Future<void> _reject(HttpRequest req) async {
    _bad++;
    await _reply(req, 403, {'error': 'not_allowed'});
    if (_bad >= _maxBad) await _end(OrganizerEndReason.tooManyAttempts);
  }

  Future<void> _reply(HttpRequest req, int status, Object body,
      {bool html = false}) async {
    final res = req.response;
    res.statusCode = status;
    res.headers
      ..contentType = html ? ContentType.html : ContentType.json
      ..set('Cache-Control', 'no-store')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('X-Frame-Options', 'DENY')
      ..set(
        'Content-Security-Policy',
        "default-src 'none'; connect-src 'self'; style-src 'unsafe-inline'; "
            "script-src 'unsafe-inline'; img-src data:; form-action 'none'; "
            "base-uri 'none'; frame-ancestors 'none'",
      );
    res.write(html ? body as String : jsonEncode(body));
    await res.close();
  }
}
