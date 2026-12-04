// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/core/services/organizer_page.dart';
import 'package:open_iptv/core/services/organizer_server.dart';

class _Backend implements OrganizerBackend {
  Map<String, Object?>? saved;
  String? savedBase;
  bool conflict = false;
  int? lastLimit;
  int? lastOffset;

  @override
  Future<Map<String, Object?>> overview() async =>
      {'revision': 'r1', 'categories': <Object?>[]};

  @override
  Future<Map<String, Object?>> channels({
    required int offset,
    required int limit,
  }) async {
    lastLimit = limit;
    lastOffset = offset;
    return {'channels': <Object?>[], 'total': 0};
  }

  @override
  Future<OrganizerSaveResult> save(
      Map<String, Object?> draft, String baseRevision) async {
    savedBase = baseRevision;
    if (conflict) return const OrganizerSaveResult(conflict: true);
    saved = draft;
    return const OrganizerSaveResult(revision: 'r2');
  }
}

Future<OrganizerServer> _start(_Backend b,
        {bool Function()? alive, int maxBad = 20}) =>
    OrganizerServer.start(
      address: InternetAddress.loopbackIPv4,
      backend: b,
      ownerAlive: alive ?? () => true,
      watchEvery: const Duration(milliseconds: 50),
      maxBadRequests: maxBad,
      allowLoopback: true,
    );

String _token(OrganizerServer s) => s.url.queryParameters['t']!;

Future<(int, Map<String, dynamic>)> _api(
  OrganizerServer s,
  String method,
  String path, {
  String? token,
  String? session,
  Object? body,
}) async {
  final c = HttpClient();
  try {
    final uri = Uri.parse('http://${s.url.host}:${s.url.port}$path');
    final req = await c.openUrl(method, uri);
    req.headers.set('x-t', token ?? _token(s));
    if (session != null) req.headers.set('x-s', session);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    return (
      res.statusCode,
      text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>
    );
  } finally {
    c.close(force: true);
  }
}

Future<String> _hello(OrganizerServer s) async =>
    (await _api(s, 'POST', '/api/hello')).$2['session'] as String;

void main() {
  test('the page needs the code', () async {
    final s = await _start(_Backend());
    addTearDown(s.stop);
    final c = HttpClient();
    final ok = await (await c.getUrl(s.url)).close();
    expect(ok.statusCode, 200);
    await ok.drain<void>();
    final bad = await (await c
            .getUrl(s.url.replace(queryParameters: {'t': 'nope'})))
        .close();
    expect(bad.statusCode, 403);
    await bad.drain<void>();
    c.close(force: true);
  });

  test('the API refuses a wrong code and a stale session', () async {
    final s = await _start(_Backend());
    addTearDown(s.stop);
    expect((await _api(s, 'POST', '/api/hello', token: 'wrong')).$1, 403);
    final first = await _hello(s);
    expect((await _api(s, 'GET', '/api/ping', session: first)).$1, 200);
    expect((await _api(s, 'GET', '/api/ping', session: 'old')).$1, 409);
    // A newer page takes over; the older one is told so.
    final second = await _hello(s);
    expect((await _api(s, 'GET', '/api/ping', session: second)).$1, 200);
    final stale = await _api(s, 'GET', '/api/ping', session: first);
    expect(stale.$1, 409);
    expect(stale.$2['error'], 'taken_over');
  });

  test('there is no timer: it keeps running while the owner is there',
      () async {
    final s = await _start(_Backend());
    addTearDown(s.stop);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(s.isRunning, isTrue);
    final session = await _hello(s);
    expect((await _api(s, 'GET', '/api/ping', session: session)).$1, 200);
  });

  test('it shuts itself down when the owner is no longer showing the code',
      () async {
    var alive = true;
    final s = await _start(_Backend(), alive: () => alive);
    final port = s.url.port;
    alive = false;
    expect(await s.outcome.timeout(const Duration(seconds: 2)),
        OrganizerEndReason.ownerGone);
    expect(s.isRunning, isFalse);
    // The port is closed: a page that pings now gets no answer.
    await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port,
            timeout: const Duration(seconds: 1)),
        throwsA(isA<SocketException>()));
  });

  test('stop closes it straight away and can be called twice', () async {
    final s = await _start(_Backend());
    await s.stop();
    await s.stop();
    expect(await s.outcome, OrganizerEndReason.stopped);
  });

  test('too many wrong tries end it', () async {
    final s = await _start(_Backend(), maxBad: 3);
    for (var i = 0; i < 3; i++) {
      await _api(s, 'POST', '/api/hello', token: 'wrong');
    }
    expect(await s.outcome.timeout(const Duration(seconds: 2)),
        OrganizerEndReason.tooManyAttempts);
  });

  test('a request for another host name is refused', () async {
    final s = await _start(_Backend());
    addTearDown(s.stop);
    final c = HttpClient();
    final req = await c.getUrl(s.url);
    req.headers.host = 'evil.example';
    final res = await req.close();
    expect(res.statusCode, 403);
    await res.drain<void>();
    c.close(force: true);
  });

  test('save passes the draft on, and a changed arrangement is a conflict',
      () async {
    final b = _Backend();
    final s = await _start(b);
    addTearDown(s.stop);
    final session = await _hello(s);
    final ok = await _api(s, 'POST', '/api/save',
        session: session,
        body: {
          'base': 'r1',
          'draft': {'x': 1}
        });
    expect(ok.$1, 200);
    expect(ok.$2['revision'], 'r2');
    expect(b.saved, {'x': 1});
    expect(b.savedBase, 'r1');

    b.conflict = true;
    final clash = await _api(s, 'POST', '/api/save',
        session: session,
        body: {'base': 'old', 'draft': {}});
    expect(clash.$1, 409);
    expect(clash.$2['error'], 'changed');

    final junk = await _api(s, 'POST', '/api/save',
        session: session, body: {'nope': true});
    expect(junk.$1, 400);
  });

  test('channel batches are capped and paged', () async {
    final b = _Backend();
    final s = await _start(b);
    addTearDown(s.stop);
    final session = await _hello(s);
    await _api(s, 'GET', '/api/channels?offset=1000&limit=99999',
        session: session);
    expect(b.lastLimit, 2000);
    expect(b.lastOffset, 1000);
  });

  test('a non-LAN address is refused', () async {
    await expectLater(
        OrganizerServer.start(
            address: InternetAddress('8.8.8.8'),
            backend: _Backend(),
            ownerAlive: () => true),
        throwsArgumentError);
  });

  test('the page never reaches outside the home network', () {
    final html = organizerPage(accent: '#112233', onAccent: '#ffffff');
    final urls = RegExp(r'https?://[^\s"\x27<>)]+').allMatches(html);
    for (final m in urls) {
      expect(m.group(0)!, startsWith('https://github.com/Hunter-Clipper/OpenIPTV'));
    }
    expect(html, isNot(contains('src="http')));
    expect(html, isNot(contains('<link')));
  });
}
