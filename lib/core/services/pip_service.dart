// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter/services.dart';

const MethodChannel _pipChannel = MethodChannel('openiptv/pip');

/// Wires the platform channel `MainActivity` uses to report when the PiP
/// window's active state changes. Call once from `app.dart` after
/// preferences are loaded.
void initPipChannel({
  required void Function(bool isInPip) onPipModeChanged,
  required void Function() onUserLeft,
  required void Function() onPipDismissed,
}) {
  _pipChannel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'onPipModeChanged':
        onPipModeChanged(call.arguments as bool);
        return null;
      case 'pipDismissed':
        onPipDismissed();
        return null;
      case 'userLeft':
        onUserLeft();
        return null;
      default:
        return null;
    }
  });
}

/// Pushes whether Home-press should currently trigger Picture-in-Picture.
///
/// This must be pushed proactively rather than queried from native at
/// leave-hint time: `enterPictureInPictureMode()` has to be called
/// synchronously inside `onUserLeaveHint()`, before the activity is paused —
/// there's no time left for a round-trip back to Dart at that point, even a
/// fast one. So MainActivity keeps a cached flag, updated here whenever
/// PiP-eligibility (pref enabled AND actively playing) changes.
Future<void> updatePipAvailability(bool canEnterPip) async {
  try {
    await _pipChannel.invokeMethod('setPipAvailable', canEnterPip);
  } on MissingPluginException {
    // No app window (playback started from Android Auto with the app
    // closed) — nothing to put into Picture-in-Picture.
  }
}
