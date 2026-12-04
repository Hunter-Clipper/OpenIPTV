// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/core/services/device_info_channel.dart';

enum AppLayout { phone, tablet, tv }

class PlatformHelper {
  PlatformHelper._();

  static AppLayout getLayout(BuildContext context) {
    if (_isTV()) return AppLayout.tv;
    final width = MediaQuery.of(context).size.width;
    return width >= 600 ? AppLayout.tablet : AppLayout.phone;
  }

  static bool isTV(BuildContext context) => getLayout(context) == AppLayout.tv;

  static bool isTablet(BuildContext context) =>
      getLayout(context) == AppLayout.tablet;

  static bool isPhone(BuildContext context) =>
      getLayout(context) == AppLayout.phone;

  /// Returns the number of poster grid columns for the current layout.
  static int posterColumns(BuildContext context) {
    switch (getLayout(context)) {
      case AppLayout.phone:
        return 2;
      case AppLayout.tablet:
        return 4;
      case AppLayout.tv:
        return 5;
    }
  }

  static bool? _cachedIsTv;

  /// Queries native Android once (via a UiModeManager MethodChannel) and
  /// caches the result. Call before runApp() so isTV() is correct from the
  /// very first frame; defaults to false (phone/tablet layout) if queried
  /// before this completes.
  static Future<void> initTvDetection() async {
    _cachedIsTv = await isTelevisionDevice();
    // A TV is driven by the remote only. Flutter otherwise decides whether
    // to draw ink focus highlights (popup menu items, list tiles) from the
    // last input's source, and key events some remotes / IR bridges report
    // as the virtual keyboard never switch it out of touch mode.
    if (_cachedIsTv!) {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
    }
  }

  /// Context-free equivalent of isTV(context), for call sites that run
  /// before a BuildContext exists (e.g. main(), before runApp()).
  static bool get isTVDevice => _isTV();

  static bool _isTV() => _cachedIsTv ?? false;
}
