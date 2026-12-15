// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// The app's system Back dispatcher.
///
/// go_router's `popRoute` reads `currentConfiguration.matches.last`, which
/// throws a `StateError` while the router has no route yet. That is the case
/// at start-up, while the async redirect (it reads the database) is still
/// running, so a Back press on a slow phone at that moment closed the app
/// (anonymous report, 0.18.2). Until the first route is in place there is
/// nothing to go back from, so Back is ignored; after that it behaves as
/// usual.
class SafeBackButtonDispatcher extends RootBackButtonDispatcher {
  SafeBackButtonDispatcher(this._router);

  final GoRouter _router;

  @override
  Future<bool> didPopRoute() {
    if (_router.routerDelegate.currentConfiguration.matches.isEmpty) {
      return SynchronousFuture<bool>(true);
    }
    return super.didPopRoute();
  }
}
