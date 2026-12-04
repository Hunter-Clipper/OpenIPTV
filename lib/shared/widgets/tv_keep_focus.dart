// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/ui/platform_helper.dart';

/// Keeps the remote working inside a dialog on TV. Something behind it (a
/// screen finishing its own start-up focus, like the Live TV guide) can take
/// focus away just after the dialog opens, leaving its buttons unreachable:
/// the arrows then move the screen underneath. Whenever focus ends up outside
/// the dialog, this puts it back on [preferred] (the dialog's main action),
/// else on its first focusable control.
class TvKeepFocus extends StatefulWidget {
  const TvKeepFocus({super.key, required this.child, this.preferred});

  final Widget child;

  /// The control that should get focus back, if it is on screen.
  final FocusNode? preferred;

  @override
  State<TvKeepFocus> createState() => _TvKeepFocusState();
}

class _TvKeepFocusState extends State<TvKeepFocus> {
  final _scope = FocusScopeNode(debugLabel: 'TvKeepFocus');

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_check);
    _scope.dispose();
    super.dispose();
  }

  void _check() {
    if (!mounted || !PlatformHelper.isTVDevice) return;
    final f = FocusManager.instance.primaryFocus;
    if (f != null && _scope.descendants.contains(f)) return;
    // Outside the dialog: back to its main action, after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cur = FocusManager.instance.primaryFocus;
      if (cur != null && _scope.descendants.contains(cur)) return;
      final p = widget.preferred;
      final target = (p != null && p.context != null && p.canRequestFocus)
          ? p
          : _scope.traversalDescendants.firstOrNull;
      target?.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) =>
      FocusScope(node: _scope, child: widget.child);
}
