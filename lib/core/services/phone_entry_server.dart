// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

// A tiny one-shot web server so a playlist can be typed on a phone instead of
// with a TV remote. The TV shows a QR code; the phone's browser opens the page
// straight from the TV over the local network. Nothing goes through the
// internet and no outside service is involved.
//
// Lifetime rule (owner): the server is up exactly while the QR code is on
// screen. The UI owns one instance, starts it when the code appears and calls
// [stop] the moment the code goes away. The server also ends itself after a
// short lifetime, after too many bad requests, and after a successful send, so
// it can never be left running in the background.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// What the phone sent. Only filled-in, validated values.
class PhoneEntryRequest {
  const PhoneEntryRequest({
    required this.isXtream,
    this.nickname = '',
    this.host = '',
    this.username = '',
    this.password = '',
    this.m3uUrl = '',
    this.epgUrl = '',
  });

  final bool isXtream;
  final String nickname;
  final String host;
  final String username;
  final String password;
  final String m3uUrl;
  final String epgUrl;
}

enum PhoneEntryEndReason {
  /// The phone sent the details.
  received,

  /// The code's lifetime ran out.
  expired,

  /// Too many requests with a wrong code.
  tooManyAttempts,

  /// [PhoneEntryServer.stop] was called (the code left the screen).
  stopped,
}

class PhoneEntryOutcome {
  const PhoneEntryOutcome(this.reason, [this.request]);
  final PhoneEntryEndReason reason;
  final PhoneEntryRequest? request;
}

/// Words on the phone page, supplied by the app so they follow its language.
class PhoneEntryStrings {
  const PhoneEntryStrings({
    this.title = 'Add a playlist',
    this.intro = 'Fill this in on your phone. It goes straight to your TV '
        'over your home Wi-Fi and nowhere else.',
    this.typeLabel = 'Playlist type',
    this.typeXtream = 'Username and password',
    this.typeM3u = 'Playlist link (M3U)',
    this.nickname = 'Name (optional)',
    this.host = 'Server address',
    this.username = 'Username',
    this.password = 'Password',
    this.m3uUrl = 'Playlist link',
    this.epgUrl = 'TV guide link (optional)',
    this.send = 'Send to TV',
    this.doneTitle = 'Sent',
    this.doneBody =
        'Your TV is adding the playlist now. You can close this page.',
    this.problem = 'Something was missing or too long. Go back and check the '
        'fields.',
    this.homeWifi = 'Only use this on your home Wi-Fi. This page is not '
        'encrypted.',
  });

  final String title;
  final String intro;
  final String typeLabel;
  final String typeXtream;
  final String typeM3u;
  final String nickname;
  final String host;
  final String username;
  final String password;
  final String m3uUrl;
  final String epgUrl;
  final String send;
  final String doneTitle;
  final String doneBody;
  final String problem;
  final String homeWifi;
}

class PhoneEntryServer {
  PhoneEntryServer._(
    this._server,
    this._address,
    this._token,
    this._strings,
    this._maxBadRequests,
    this._accent,
    this._onAccent,
  );

  static const _maxBody = 8 * 1024;
  static const _maxField = 2048;

  final HttpServer _server;
  final InternetAddress _address;
  final String _token;
  final PhoneEntryStrings _strings;
  final int _maxBadRequests;
  final String _accent;
  final String _onAccent;
  final _done = Completer<PhoneEntryOutcome>();
  Timer? _lifetime;
  int _bad = 0;
  bool _closed = false;

  /// Starts listening on [address] only (a private LAN address, never
  /// 0.0.0.0, never the VPN tunnel), on a random port.
  ///
  /// [allowLoopback] is for tests.
  static Future<PhoneEntryServer> start({
    required InternetAddress address,
    PhoneEntryStrings strings = const PhoneEntryStrings(),
    Duration lifetime = const Duration(minutes: 5),
    int maxBadRequests = 5,
    bool allowLoopback = false,
    String accent = '#8B5CF6',
    String onAccent = '#FFFFFF',
  }) async {
    if (!isLocalAddress(address, allowLoopback: allowLoopback)) {
      throw ArgumentError('Not a local network address');
    }
    final server = await HttpServer.bind(address, 0);
    final self = PhoneEntryServer._(
      server,
      address,
      _newToken(),
      strings,
      maxBadRequests,
      _hexOr(accent, '#8B5CF6'),
      _hexOr(onAccent, '#FFFFFF'),
    );
    server.listen(self._handle, onError: (_) {}, cancelOnError: false);
    self._lifetime =
        Timer(lifetime, () => self._end(PhoneEntryEndReason.expired));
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
  Future<PhoneEntryOutcome> get outcome => _done.future;

  /// Closes the listener right now. Safe to call any number of times.
  Future<void> stop() => _end(PhoneEntryEndReason.stopped);

  Future<void> _end(PhoneEntryEndReason reason, [PhoneEntryRequest? request]) {
    if (_closed) return Future.value();
    _closed = true;
    _lifetime?.cancel();
    if (!_done.isCompleted) _done.complete(PhoneEntryOutcome(reason, request));
    return _server.close(force: true);
  }

  /// True for 10/8, 172.16/12, 192.168/16 and 169.254/16 (and loopback when
  /// [allowLoopback]).
  static bool isLocalAddress(InternetAddress a, {bool allowLoopback = false}) {
    if (a.type != InternetAddressType.IPv4) return false;
    final b = a.rawAddress;
    if (allowLoopback && b[0] == 127) return true;
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 169 && b[1] == 254);
  }

  /// Only a plain #RRGGBB reaches the page's style sheet.
  static String _hexOr(String v, String fallback) =>
      RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(v) ? v : fallback;

  static String _newToken() {
    final r = Random.secure();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  bool _tokenOk(String? given) {
    if (given == null || given.length != _token.length) return false;
    var diff = 0;
    for (var i = 0; i < _token.length; i++) {
      diff |= given.codeUnitAt(i) ^ _token.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      await _route(req);
    } catch (_) {
      // Never let a bad request take the app down; never log its content.
      try {
        await _reply(req, 400, 'Bad request');
      } catch (_) {}
    }
  }

  Future<void> _route(HttpRequest req) async {
    if (_closed) {
      await _reply(req, 410, 'This code is no longer active.');
      return;
    }
    // Only phones and computers on the home network may ask, and only using
    // the address we advertised (guards against a web page on the phone
    // reaching us by another name).
    final remote = req.connectionInfo?.remoteAddress;
    final expectedHost = '${_address.address}:${_server.port}';
    if (remote == null ||
        !(isLocalAddress(remote, allowLoopback: _address.isLoopback)) ||
        req.headers.value(HttpHeaders.hostHeader) != expectedHost) {
      await _reject(req);
      return;
    }

    if (req.method == 'GET' && req.uri.path == '/') {
      if (!_tokenOk(req.uri.queryParameters['t'])) {
        await _reject(req);
        return;
      }
      await _reply(req, 200, _page(), html: true);
      return;
    }
    if (req.method == 'POST' && req.uri.path == '/send') {
      await _receive(req);
      return;
    }
    await _reply(req, 404, 'Not found');
  }

  Future<void> _reject(HttpRequest req) async {
    _bad++;
    await _reply(req, 403, 'Not allowed');
    if (_bad >= _maxBadRequests) {
      await _end(PhoneEntryEndReason.tooManyAttempts);
    }
  }

  Future<void> _receive(HttpRequest req) async {
    final length = req.contentLength;
    final type = req.headers.contentType?.mimeType;
    // A chunked body has no length (-1); its size is capped while reading.
    if (type != 'application/x-www-form-urlencoded' || length > _maxBody) {
      await _reply(req, 400, _strings.problem);
      return;
    }
    final bytes = <int>[];
    await for (final chunk in req) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBody) {
        await _reply(req, 413, _strings.problem);
        return;
      }
    }
    final Map<String, String> f;
    try {
      f = Uri.splitQueryString(utf8.decode(bytes));
    } catch (_) {
      await _reply(req, 400, _strings.problem);
      return;
    }
    if (!_tokenOk(f['t'])) {
      await _reject(req);
      return;
    }
    String v(String k) => (f[k] ?? '').trim();
    final xtream = f['type'] == 'xtream';
    if (!xtream && f['type'] != 'm3u') {
      await _reply(req, 400, _strings.problem);
      return;
    }
    final parsed = PhoneEntryRequest(
      isXtream: xtream,
      nickname: v('nickname'),
      host: xtream ? v('host') : '',
      username: xtream ? v('username') : '',
      // Passwords keep their spaces; only the other fields are trimmed.
      password: xtream ? (f['password'] ?? '') : '',
      m3uUrl: xtream ? '' : v('m3u'),
      epgUrl: v('epg'),
    );
    final tooLong = [
      parsed.nickname,
      parsed.host,
      parsed.username,
      parsed.password,
      parsed.m3uUrl,
      parsed.epgUrl,
    ].any((s) => s.length > _maxField);
    final missing = xtream
        ? parsed.host.isEmpty ||
            parsed.username.isEmpty ||
            parsed.password.isEmpty
        : parsed.m3uUrl.isEmpty;
    if (tooLong || missing) {
      await _reply(req, 400, _strings.problem);
      return;
    }
    await _reply(req, 200, _donePage(), html: true);
    await _end(PhoneEntryEndReason.received, parsed);
  }

  Future<void> _reply(HttpRequest req, int status, String body,
      {bool html = false}) async {
    final res = req.response;
    res.statusCode = status;
    res.headers
      ..contentType = html ? ContentType.html : ContentType.text
      ..set('Cache-Control', 'no-store')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('X-Frame-Options', 'DENY')
      ..set(
        'Content-Security-Policy',
        "default-src 'none'; style-src 'unsafe-inline'; "
            "script-src 'unsafe-inline'; form-action 'self'; "
            "base-uri 'none'; frame-ancestors 'none'",
      );
    res.write(body);
    await res.close();
  }

  static String _e(String s) =>
      const HtmlEscape(HtmlEscapeMode.attribute).convert(s);

  static const _head = '<!doctype html><html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<meta name="referrer" content="no-referrer">';

  String get _css => '<style>'
      ':root{--a:$_accent;--on:$_onAccent}'
      'body{margin:0;padding:20px;background:#0a0a12;color:#fff;'
      'font:17px/1.4 system-ui,sans-serif}'
      'main{max-width:480px;margin:0 auto}h1{font-size:24px;margin:8px 0}'
      'p{color:#b9bccb}label{display:block;margin:16px 0 6px;font-weight:600}'
      'input,select{width:100%;box-sizing:border-box;padding:14px;font-size:17px;'
      'border-radius:10px;border:1px solid #3a3d52;background:#171a28;color:#fff}'
      'input:focus,select:focus{outline:2px solid var(--a);border-color:var(--a)}'
      'h1{border-left:6px solid var(--a);padding-left:12px}'
      'button{width:100%;margin-top:24px;padding:16px;font-size:18px;'
      'font-weight:700;border:0;border-radius:12px;background:var(--a);'
      'color:var(--on)}'
      '.note{margin-top:24px;font-size:14px}.hide{display:none}'
      '</style>';

  String _page() {
    final s = _strings;
    return '$_head<title>${_e(s.title)}</title>$_css</head><body><main>'
        '<h1>${_e(s.title)}</h1><p>${_e(s.intro)}</p>'
        '<form method="post" action="/send" autocomplete="off">'
        '<input type="hidden" name="t" value="${_e(_token)}">'
        '<label for="type">${_e(s.typeLabel)}</label>'
        '<select id="type" name="type">'
        '<option value="xtream">${_e(s.typeXtream)}</option>'
        '<option value="m3u">${_e(s.typeM3u)}</option></select>'
        '<label for="nickname">${_e(s.nickname)}</label>'
        '<input id="nickname" name="nickname" maxlength="$_maxField">'
        '<div id="xt">'
        '<label for="host">${_e(s.host)}</label>'
        '<input id="host" name="host" maxlength="$_maxField" inputmode="url" '
        'autocapitalize="none" autocorrect="off" spellcheck="false" required>'
        '<label for="username">${_e(s.username)}</label>'
        '<input id="username" name="username" maxlength="$_maxField" '
        'autocapitalize="none" autocorrect="off" spellcheck="false" required>'
        '<label for="password">${_e(s.password)}</label>'
        '<input id="password" name="password" type="password" '
        'maxlength="$_maxField" autocapitalize="none" required></div>'
        '<div id="mu" class="hide">'
        '<label for="m3u">${_e(s.m3uUrl)}</label>'
        '<input id="m3u" name="m3u" maxlength="$_maxField" inputmode="url" '
        'autocapitalize="none" autocorrect="off" spellcheck="false"></div>'
        '<label for="epg">${_e(s.epgUrl)}</label>'
        '<input id="epg" name="epg" maxlength="$_maxField" inputmode="url" '
        'autocapitalize="none" autocorrect="off" spellcheck="false">'
        '<button type="submit">${_e(s.send)}</button></form>'
        '<p class="note">${_e(s.homeWifi)}</p>'
        '<script>'
        'var t=document.getElementById("type"),x=document.getElementById("xt"),'
        'm=document.getElementById("mu");'
        'function sw(){var xt=t.value=="xtream";'
        'x.className=xt?"":"hide";m.className=xt?"hide":"";'
        'for(var i of x.querySelectorAll("input"))i.required=xt;'
        'document.getElementById("m3u").required=!xt;}'
        't.onchange=sw;sw();'
        '</script></main></body></html>';
  }

  String _donePage() => '$_head<title>${_e(_strings.doneTitle)}</title>$_css'
      '</head><body><main><h1>${_e(_strings.doneTitle)}</h1>'
      '<p>${_e(_strings.doneBody)}</p></main></body></html>';
}
