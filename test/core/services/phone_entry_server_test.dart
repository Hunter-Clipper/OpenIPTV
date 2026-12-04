// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/core/services/phone_entry_server.dart';

final _lo = InternetAddress.loopbackIPv4;

Future<PhoneEntryServer> _start({
  Duration lifetime = const Duration(minutes: 5),
  int maxBad = 5,
}) =>
    PhoneEntryServer.start(
      address: _lo,
      lifetime: lifetime,
      maxBadRequests: maxBad,
      allowLoopback: true,
    );

Future<(int, String)> _get(Uri url) async {
  final c = HttpClient();
  try {
    final r = await (await c.getUrl(url)).close();
    return (r.statusCode, await utf8.decodeStream(r));
  } finally {
    c.close(force: true);
  }
}

Future<(int, String)> _post(PhoneEntryServer s, Map<String, String> body,
    {bool withToken = true}) async {
  final c = HttpClient();
  try {
    final u = s.url.replace(path: '/send', queryParameters: {});
    final req = await c.postUrl(Uri(
        scheme: 'http', host: u.host, port: u.port, path: '/send'));
    req.headers.contentType =
        ContentType('application', 'x-www-form-urlencoded');
    final t = s.url.queryParameters['t']!;
    final fields = {if (withToken) 't': t, ...body};
    req.write(fields.entries
        .map((e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&'));
    final r = await req.close();
    return (r.statusCode, await utf8.decodeStream(r));
  } finally {
    c.close(force: true);
  }
}

Future<bool> _isDown(Uri url) async {
  try {
    final s = await Socket.connect(url.host, url.port,
        timeout: const Duration(seconds: 1));
    s.destroy();
    return false;
  } on SocketException {
    return true;
  }
}

void main() {
  test('only private network addresses are accepted', () async {
    expect(PhoneEntryServer.isLocalAddress(InternetAddress('192.168.1.5')), true);
    expect(PhoneEntryServer.isLocalAddress(InternetAddress('10.0.0.2')), true);
    expect(PhoneEntryServer.isLocalAddress(InternetAddress('172.20.1.1')), true);
    expect(PhoneEntryServer.isLocalAddress(InternetAddress('172.32.1.1')), false);
    expect(PhoneEntryServer.isLocalAddress(InternetAddress('8.8.8.8')), false);
    expect(PhoneEntryServer.isLocalAddress(InternetAddress('0.0.0.0')), false);
    expect(PhoneEntryServer.isLocalAddress(InternetAddress('127.0.0.1')), false);
    await expectLater(
      PhoneEntryServer.start(address: InternetAddress('8.8.8.8')),
      throwsArgumentError,
    );
  });

  test('serves the page for the right code, refuses a wrong one', () async {
    final s = await _start();
    addTearDown(s.stop);
    final ok = await _get(s.url);
    expect(ok.$1, 200);
    expect(ok.$2, contains('name="host"'));
    final bad = await _get(s.url.replace(queryParameters: {'t': 'nope'}));
    expect(bad.$1, 403);
    expect((await _get(s.url.replace(path: '/other'))).$1, 404);
  });

  test('the page makes no outside requests', () async {
    final s = await _start();
    addTearDown(s.stop);
    final page = (await _get(s.url)).$2;
    // The only address in the page is the form's own relative action.
    expect(RegExp(r'https?://').hasMatch(page), isFalse);
    expect(page, isNot(contains('<link')));
    expect(page, isNot(contains('src=')));
    expect(page, contains('action="/send"'));
  });

  test('the page takes the TV accent colour, and only a plain hex', () async {
    final s = await PhoneEntryServer.start(
      address: _lo,
      allowLoopback: true,
      accent: '#112233',
      onAccent: '#FFFFFF',
    );
    addTearDown(s.stop);
    expect((await _get(s.url)).$2, contains('--a:#112233'));
    final t = await PhoneEntryServer.start(
      address: _lo,
      allowLoopback: true,
      accent: '};</style><script>x',
    );
    addTearDown(t.stop);
    final page = (await _get(t.url)).$2;
    expect(page, contains('--a:#8B5CF6'));
    expect(page, isNot(contains('<script>x')));
  });

  test('a good submission is returned once and the server goes down', () async {
    final s = await _start();
    final url = s.url;
    final res = await _post(s, {
      'type': 'xtream',
      'nickname': ' Home ',
      'host': 'http://example.test:8080',
      'username': 'bob',
      'password': ' p ass+word&=',
      'epg': '',
    });
    expect(res.$1, 200);
    final out = await s.outcome;
    expect(out.reason, PhoneEntryEndReason.received);
    final r = out.request!;
    expect(r.isXtream, true);
    expect(r.nickname, 'Home');
    expect(r.host, 'http://example.test:8080');
    expect(r.username, 'bob');
    expect(r.password, ' p ass+word&=');
    expect(s.isRunning, false);
    expect(await _isDown(url), true);
  });

  test('an M3U submission', () async {
    final s = await _start();
    await _post(s, {'type': 'm3u', 'm3u': 'http://x.test/list.m3u', 'epg': 'http://x.test/g.xml'});
    final r = (await s.outcome).request!;
    expect(r.isXtream, false);
    expect(r.m3uUrl, 'http://x.test/list.m3u');
    expect(r.epgUrl, 'http://x.test/g.xml');
  });

  test('missing or oversized fields are refused and the server stays up',
      () async {
    final s = await _start();
    addTearDown(s.stop);
    expect((await _post(s, {'type': 'xtream', 'host': 'h', 'username': 'u'})).$1,
        400);
    expect((await _post(s, {'type': 'm3u', 'm3u': ''})).$1, 400);
    expect((await _post(s, {'type': 'what'})).$1, 400);
    expect(
        (await _post(s, {'type': 'm3u', 'm3u': 'x' * 3000})).$1, 400);
    expect(s.isRunning, true);
  });

  test('a submission without the code is refused', () async {
    final s = await _start();
    addTearDown(s.stop);
    final res = await _post(s, {'type': 'm3u', 'm3u': 'http://x'},
        withToken: false);
    expect(res.$1, 403);
    expect(s.isRunning, true);
  });

  test('a request for another host name is refused', () async {
    final s = await _start();
    addTearDown(s.stop);
    final sock = await Socket.connect(s.url.host, s.url.port);
    sock.write('GET /?t=${s.url.queryParameters['t']} HTTP/1.1\r\n'
        'Host: evil.example\r\nConnection: close\r\n\r\n');
    final reply = await utf8.decodeStream(sock);
    expect(reply, startsWith('HTTP/1.1 403'));
  });

  test('stop() closes the port at once and is repeatable', () async {
    final s = await _start();
    final url = s.url;
    await s.stop();
    await s.stop();
    expect((await s.outcome).reason, PhoneEntryEndReason.stopped);
    expect(await _isDown(url), true);
  });

  test('the code runs out', () async {
    final s = await _start(lifetime: const Duration(milliseconds: 150));
    final url = s.url;
    expect((await s.outcome).reason, PhoneEntryEndReason.expired);
    expect(await _isDown(url), true);
  });

  test('repeated wrong codes shut it down', () async {
    final s = await _start(maxBad: 3);
    final url = s.url;
    for (var i = 0; i < 3; i++) {
      await _get(url.replace(queryParameters: {'t': 'x$i'}));
    }
    expect((await s.outcome).reason, PhoneEntryEndReason.tooManyAttempts);
    expect(await _isDown(url), true);
  });
}
