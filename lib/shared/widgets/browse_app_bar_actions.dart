// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';

/// The AppBar actions shared by every browse screen (Live TV, Movies, Series
/// and their category/genre screens). They each watch the preference they
/// toggle, so a screen only has to drop them into `actions:`.

/// Toggles the global A–Z / provider-order content sort.
class SortToggleAction extends ConsumerWidget {
  const SortToggleAction({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sort = ref.watch(contentSortProvider);
    // "My order" joins the cycle only once the user has arranged something.
    final hasMyOrder =
        ref.watch(channelCustomProvider.select((c) => c.order.isNotEmpty));
    final next = switch (sort) {
      'provider' => 'az',
      'az' => hasMyOrder ? 'custom' : 'provider',
      _ => 'provider',
    };
    final l10n = AppLocalizations.of(context);
    return TvActivatable(
        round: true,
      onTap: () async {
        final prefs = await ref.read(appPreferencesProvider.future);
        await setContentSort(ref, next, prefs);
      },
      builder: (onTap) => IconButton(
        icon: Icon(switch (sort) {
          'az' => Icons.sort_by_alpha,
          'custom' => Icons.swap_vert_rounded,
          _ => Icons.sort,
        }),
        tooltip: switch (sort) {
          'az' => l10n.browseActionsSortedAz,
          'custom' => 'My order',
          _ => l10n.browseActionsProviderOrder,
        },
        onPressed: onTap,
      ),
    );
  }
}

/// Toggles one section's grid/list view mode. [provider] and [setMode] are
/// the matching pair from theme_providers.dart — e.g. [viewModeLiveProvider]
/// with [setViewModeLive].
class ViewModeToggleAction extends ConsumerWidget {
  const ViewModeToggleAction({
    super.key,
    required this.provider,
    required this.setMode,
  });

  final StateProvider<String> provider;
  final Future<void> Function(WidgetRef ref, String mode, AppPreferences prefs)
      setMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewMode = ref.watch(provider);
    return TvActivatable(
        round: true,
      onTap: () async {
        final prefs = await ref.read(appPreferencesProvider.future);
        await setMode(ref, viewMode == 'grid' ? 'list' : 'grid', prefs);
      },
      builder: (onTap) => IconButton(
        icon: Icon(viewMode == 'grid' ? Icons.view_list : Icons.grid_view),
        tooltip: viewMode == 'grid'
            ? AppLocalizations.of(context).browseActionsSwitchToList
            : AppLocalizations.of(context).browseActionsSwitchToGrid,
        onPressed: onTap,
      ),
    );
  }
}

/// Toggles a Movies/Series home between genre poster rails and the compact
/// genre list. [provider] and [setLayout] are the matching pair from
/// theme_providers.dart — e.g. [homeLayoutMoviesProvider] with
/// [setHomeLayoutMovies].
class HomeLayoutToggleAction extends ConsumerWidget {
  const HomeLayoutToggleAction({
    super.key,
    required this.provider,
    required this.setLayout,
  });

  final StateProvider<String> provider;
  final Future<void> Function(
      WidgetRef ref, String layout, AppPreferences prefs) setLayout;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final posters = ref.watch(provider) != 'compact';
    return TvActivatable(
        round: true,
      onTap: () async {
        final prefs = await ref.read(appPreferencesProvider.future);
        await setLayout(ref, posters ? 'compact' : 'posters', prefs);
      },
      builder: (onTap) => IconButton(
        icon: Icon(posters ? Icons.view_list : Icons.view_carousel_outlined),
        tooltip: posters
            ? AppLocalizations.of(context).browseActionsSwitchToCompact
            : AppLocalizations.of(context).browseActionsSwitchToPosters,
        onPressed: onTap,
      ),
    );
  }
}
