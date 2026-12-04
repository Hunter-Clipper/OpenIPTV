// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

// "Enter it from your phone" (TV): shows a QR code that opens a page served by
// this TV over the home network, so a playlist can be typed on a phone.
//
// The rule this file exists to keep: the server is up exactly while the QR
// code is on screen. Both live in one place ([_PhoneEntryDialogState._code]
// and [_server] are set together and cleared together by [_switchOff]), and
// every way the code can disappear goes through it: the window closing, a
// successful send, the 5-minute lifetime, too many bad tries and the app
// leaving the screen.

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/core/services/network_info.dart';
import 'package:open_iptv/core/services/phone_entry_server.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/shared/theme/app_theme.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:qr/qr.dart';

/// Shows the code until the phone sends the details (returned), the person
/// cancels or the code is switched off (null).
///
/// [accent] is the colour the phone's page is tinted with, so it matches the
/// TV.
Future<PhoneEntryRequest?> showPhoneEntryDialog(BuildContext context,
        {required Color accent}) =>
    showDialog<PhoneEntryRequest>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PhoneEntryDialog(accent: accent),
    );

enum _Why { expired, tooMany, left, noNetwork, failed }

class _PhoneEntryDialog extends StatefulWidget {
  const _PhoneEntryDialog({required this.accent});

  final Color accent;

  @override
  State<_PhoneEntryDialog> createState() => _PhoneEntryDialogState();
}

class _PhoneEntryDialogState extends State<_PhoneEntryDialog>
    with WidgetsBindingObserver {
  PhoneEntryServer? _server;
  Uri? _code; // Non-null only while _server is running.
  _Why? _why;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_switchOn());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _generation++; // A start still in flight must not leave a server behind.
    final s = _server;
    _server = null;
    _code = null;
    unawaited(s?.stop());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Anything but a visible, active app: the code is not being looked at.
    if (state != AppLifecycleState.resumed && _server != null) {
      _switchOff(_Why.left);
    }
  }

  PhoneEntryStrings _strings(AppLocalizations l) => PhoneEntryStrings(
        title: l.phonePageTitle,
        intro: l.phonePageIntro,
        typeLabel: l.phonePageTypeLabel,
        typeXtream: l.phonePageTypeXtream,
        typeM3u: l.phonePageTypeM3u,
        nickname: l.phonePageName,
        host: l.phonePageHost,
        username: l.phonePageUsername,
        password: l.phonePagePassword,
        m3uUrl: l.phonePageM3u,
        epgUrl: l.phonePageEpg,
        send: l.phonePageSend,
        doneTitle: l.phonePageDoneTitle,
        doneBody: l.phonePageDoneBody,
        problem: l.phonePageProblem,
        homeWifi: l.phonePageHomeWifi,
      );

  Future<void> _switchOn() async {
    final gen = ++_generation;
    final strings = _strings(AppLocalizations.of(context));
    setState(() => _why = null);
    final info = await readNetworkInfo();
    if (!mounted || gen != _generation) return;
    // The real home network's address, never the VPN tunnel's.
    final ip = (info.transport == 'wifi' || info.transport == 'ethernet')
        ? info.orderedAddresses
            .map(InternetAddress.tryParse)
            .whereType<InternetAddress>()
            .where(PhoneEntryServer.isLocalAddress)
            .firstOrNull
        : null;
    if (ip == null) {
      setState(() => _why = _Why.noNetwork);
      return;
    }
    PhoneEntryServer server;
    try {
      server = await PhoneEntryServer.start(
        address: ip,
        strings: strings,
        accent: _hex(widget.accent),
        onAccent: _hex(AppTheme.onAccent(widget.accent)),
      );
    } catch (_) {
      if (mounted && gen == _generation) setState(() => _why = _Why.failed);
      return;
    }
    if (!mounted || gen != _generation) {
      await server.stop();
      return;
    }
    setState(() {
      _server = server;
      _code = server.url;
    });
    unawaited(server.outcome.then((o) => _onEnded(server, o)));
  }

  static String _hex(Color c) => '#${AppTheme.hexFromAccent(c)}';

  void _onEnded(PhoneEntryServer server, PhoneEntryOutcome o) {
    if (!mounted || !identical(_server, server)) return;
    if (o.reason == PhoneEntryEndReason.received) {
      _server = null;
      _code = null;
      Navigator.of(context).pop(o.request);
      return;
    }
    _switchOff(o.reason == PhoneEntryEndReason.tooManyAttempts
        ? _Why.tooMany
        : _Why.expired);
  }

  /// The one way the code leaves the screen: it and the server go together.
  void _switchOff(_Why why) {
    final s = _server;
    _server = null;
    _generation++;
    unawaited(s?.stop());
    if (mounted) {
      setState(() {
        _code = null;
        _why = why;
      });
    } else {
      _code = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final code = _code;
    final why = _why;
    final message = switch (why) {
      _Why.expired => l.phoneEntryExpired,
      _Why.tooMany => l.phoneEntryTooMany,
      _Why.left => l.phoneEntryLeft,
      _Why.noNetwork => l.phoneEntryNoNetwork,
      _Why.failed => l.phoneEntryFailed,
      null => null,
    };
    return AlertDialog(
      title: Text(l.phoneEntryTitle),
      scrollable: true,
      content: SizedBox(
        width: 640,
        child: code != null
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  QrCodeView(data: code.toString(), size: 220),
                  const SizedBox(width: 24),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('1. ${l.phoneEntryStep1}'),
                        const SizedBox(height: 8),
                        Text('2. ${l.phoneEntryStep2}'),
                        const SizedBox(height: 8),
                        Text('3. ${l.phoneEntryStep3}'),
                        const SizedBox(height: 16),
                        Text(
                          l.phoneEntryPrivacy,
                          style: const TextStyle(
                              color: AppTheme.mutedTextColor, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : Text(message ?? ''),
      ),
      actions: [
        TvActivatable(
          autofocus: true,
          onTap: () => Navigator.of(context).pop(),
          builder: (onTap) =>
              TextButton(onPressed: onTap, child: Text(l.commonCancel)),
        ),
        if (code == null && why != null)
          TvActivatable(
            onTap: _switchOn,
            builder: (onTap) => FilledButton(
                onPressed: onTap, child: Text(l.phoneEntryNewCode)),
          ),
      ],
    );
  }
}

/// A QR code drawn black on white with the quiet zone the spec asks for.
class QrCodeView extends StatelessWidget {
  const QrCodeView({super.key, required this.data, required this.size});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    final image = QrImage(QrCode(
      payload: QrPayload.fromString(data),
      errorCorrectLevel: QrErrorCorrectLevel.medium,
    ));
    return Semantics(
      label: AppLocalizations.of(context).phoneEntryStep2,
      child: ExcludeSemantics(
        child: CustomPaint(size: Size.square(size), painter: _QrPainter(image)),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);

  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    const quiet = 4; // modules of white border
    final modules = image.moduleCount;
    final cell = size.width / (modules + quiet * 2);
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
    final dark = Paint()..color = const Color(0xFF000000);
    for (var y = 0; y < modules; y++) {
      for (var x = 0; x < modules; x++) {
        if (image.isDark(y, x)) {
          canvas.drawRect(
            Rect.fromLTWH(
                (x + quiet) * cell, (y + quiet) * cell, cell + 0.5, cell + 0.5),
            dark,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.image != image;
}
