// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/core/models/source.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/services/source_manager.dart';
import 'package:open_iptv/shared/utils/friendly_error.dart';
import 'package:open_iptv/shared/utils/redact.dart';

/// Pull-to-refresh on Live TV, Movies and Series: runs [refresh] for the
/// playlist being browsed, or every playlist under "All playlists". A
/// playlist that fails doesn't stop the others, and the failures are shown
/// in a snackbar instead of being thrown into the refresh indicator.
Future<void> refreshBrowsedPlaylists(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function(SourceManager manager, Source source) refresh,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = AppLocalizations.of(context);
  // Read before the first await: `ref` throws once the screen is gone.
  final activeId = ref.read(activeSourceIdProvider);
  final manager = ref.read(sourceManagerProvider);
  final sourcesFuture = ref.read(allSourcesProvider.future);
  final sources = await sourcesFuture;
  final failed = <(Source, Object)>[];
  for (final s in sources) {
    if (activeId != null && s.id != activeId) continue;
    try {
      await refresh(manager, s);
    } catch (e) {
      debugPrint('[Source] ${s.nickname}: refresh failed: ${redactUrl('$e')}');
      failed.add((s, e));
    }
  }
  if (failed.isEmpty) return;
  final message = failed.length == 1
      ? l10n.pullRefreshOne(failed.single.$1.nickname,
          friendlySourceErrorMessage(failed.single.$2, l10n))
      : l10n.pullRefreshMany(failed.map((f) => f.$1.nickname).join(', '));
  messenger?.showSnackBar(SnackBar(content: Text(message)));
}
