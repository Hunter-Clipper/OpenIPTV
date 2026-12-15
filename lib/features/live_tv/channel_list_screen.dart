// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/shared/utils/format.dart';
import 'package:open_iptv/features/live_tv/change_guide_screen.dart';
import 'package:open_iptv/core/services/guide_assignment_service.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_iptv/core/services/channel_order.dart';
import 'package:go_router/go_router.dart';
import 'package:open_iptv/core/services/image_quality.dart';
import 'package:open_iptv/shared/utils/motion.dart';
import 'package:open_iptv/features/player/cast_ui.dart';
import 'package:open_iptv/features/live_tv/catchup_launcher.dart';
import 'package:open_iptv/core/services/image_cache_manager.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/models/programme.dart';
import 'package:open_iptv/core/providers/channel_providers.dart';
import 'package:open_iptv/core/services/epg_service.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/services/parental_service.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/features/live_tv/category_tools.dart';
import 'package:open_iptv/features/live_tv/live_categories.dart';
import 'package:open_iptv/features/live_tv/tv_guide_screen.dart';
import 'package:open_iptv/core/services/auto_refresh_service.dart';
import 'package:open_iptv/features/reminders/programme_reminders.dart';
import 'package:open_iptv/features/reminders/reminders_providers.dart';
import 'package:open_iptv/shared/utils/genre_icons.dart';
import 'package:open_iptv/shared/widgets/app_logo.dart';
import 'package:open_iptv/shared/widgets/browse_app_bar_actions.dart';
import 'package:open_iptv/shared/widgets/category_tile.dart';
import 'package:open_iptv/shared/widgets/empty_state_view.dart';
import 'package:open_iptv/shared/widgets/error_state_view.dart';
import 'package:open_iptv/shared/widgets/media_rail.dart';
import 'package:open_iptv/shared/widgets/parental_pin_dialog.dart';
import 'package:open_iptv/shared/widgets/shadowed_logo.dart';
import 'package:open_iptv/shared/widgets/skeleton.dart';
import 'package:open_iptv/shared/widgets/star_button.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:open_iptv/shared/utils/pull_refresh.dart';
import 'package:open_iptv/ui/platform_helper.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

final recentChannelsProvider = StreamProvider<List<Channel>>((ref) {
  final profileId = ref.watch(activeProfileIdProvider);
  final db = ref.watch(appDatabaseProvider);
  // Locked channels never show in history; hold everything back until the
  // lock settings are known.
  final prefs = ref.watch(appPreferencesProvider).value;
  if (profileId == null || prefs == null) return const Stream.empty();
  return db
      .watchRecentChannels(profileId,
          sourceId: ref.watch(activeSourceIdProvider))
      .map((channels) => [
            for (final c in channels)
              if (!isLockedContent(c.categories, prefs)) c
          ]);
});

// Caches EPG programme per channel so scrolling doesn't re-fire DB queries.
final _nowProgrammeProvider =
    FutureProvider.autoDispose.family<Programme?, String>((ref, channelId) {
  ref.watch(guideRevisionProvider); // guide data changed: load again
  return ref.read(epgServiceProvider).getCurrentProgramme(channelId);
});

// What's on now and next, per channel, for the category list rows.
final _nowNextProvider = FutureProvider.autoDispose
    .family<(Programme?, Programme?), String>((ref, channelId) async {
  ref.watch(guideRevisionProvider);
  final epg = ref.read(epgServiceProvider);
  final now = await epg.getCurrentProgramme(channelId);
  final next = await epg.getNextProgramme(channelId);
  return (now, next);
});

/// Re-fetches channels for the browsed playlist(s), then reloads
/// [allChannelsProvider].
/// Shared pull-to-refresh handler for the category list and category screens.
Future<void> _refreshAllChannels(BuildContext context, WidgetRef ref) async {
  final container = ProviderScope.containerOf(context, listen: false);
  try {
    await refreshBrowsedPlaylists(
        context, ref, (manager, s) => manager.refreshChannels(s));
  } finally {
    // The screen may have been left during a long refresh; using its ref
    // then throws (found by anonymous reports), so go through the app's
    // container instead, as Movies and Series do.
    container.invalidate(allChannelsProvider);
    await container.read(allChannelsProvider.future);
  }
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

class ChannelListScreen extends ConsumerStatefulWidget {
  const ChannelListScreen({super.key});

  @override
  ConsumerState<ChannelListScreen> createState() => _ChannelListScreenState();
}

class _ChannelListScreenState extends ConsumerState<ChannelListScreen> {
  void _showRemoveRecentSheet(Channel ch) {
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              autofocus: true,
              leading: Icon(Icons.remove_circle_outline,
                  color: Theme.of(sheetContext).colorScheme.error),
              title: Text(AppLocalizations.of(sheetContext).liveTvRemoveFromRecent),
              onTap: () async {
                Navigator.pop(sheetContext);
                final profileId =
                    ref.read(activeProfileProvider).value?.id;
                if (profileId == null) return;
                await ref
                    .read(appDatabaseProvider)
                    .clearChannelLastWatched(profileId, ch.id);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _tapCategory(String cat) async {
    if (!await ensureCategoryUnlocked(context, ref, cat)) return;
    if (mounted) {
      unawaited(context.push('/live/category/${Uri.encodeComponent(cat)}'));
    }
  }

  @override
  Widget build(BuildContext context) {
    // On TV, Live TV is the programme guide.
    if (PlatformHelper.isTV(context)) return const TvGuideScreen();
    final channelsAsync = ref.watch(allChannelsProvider);
    final profileAsync = ref.watch(activeProfileProvider);
    final profile = profileAsync.value;
    final profileId = profile?.id;
    final favIds = (profile?.favoriteChannelIds ?? []).toSet();
    final hiddenCats = (profile?.hiddenCategories ?? []).toSet();
    final isKid = profile?.isKidsProfile ?? false;

    final sort = ref.watch(contentSortProvider);
    final parentalPrefs = ref.watch(appPreferencesProvider).value;
    final sessionUnlocked = ref.watch(parentalSessionUnlockedProvider);
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: const AppLogo(),
        title: Text(AppLocalizations.of(context).liveTvTitle),
        actions: const [
          SortToggleAction(),
          CastAction(),
        ],
      ),
      body: channelsAsync.when(
        loading: () => const SkeletonList(leadingSize: 28),
        error: (e, _) => ErrorStateView(
            message: l10n.liveTvLoadError,
            onRetry: () => ref.invalidate(allChannelsProvider)),
        data: (all) {
          final cats = liveCategories(all,
              hidden: hiddenCats,
              isKid: isKid,
              az: sort == 'az',
              order: profile?.categoryOrder ?? const []);
          final showFavorites = ref.watch(showFavoritesCategoryProvider);
          final showRecent = ref.watch(showRecentCategoryProvider);
          final favorites = all
              .where((c) => showFavorites && favIds.contains(c.id))
              .where((c) => !isKid || !c.categories.any(isAdultCategory))
              .toList();
          final recent = showRecent
              ? ref.watch(recentChannelsProvider).value ?? []
              : const <Channel>[];
          final catCounts = <String, int>{};
          for (final c in all) {
            for (final cat in c.categories) {
              catCounts[cat] = (catCounts[cat] ?? 0) + 1;
            }
          }
          return RefreshIndicator(
            onRefresh: () => _refreshAllChannels(context, ref),
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                if (favorites.isNotEmpty)
                  _ChannelRail(
                    title: l10n.liveTvFavorites,
                    autofocusFirst: true,
                    channels: favorites.take(20).toList(),
                    onSeeAll: () => context.push(
                        '/live/category/${Uri.encodeComponent('Favorites')}'),
                    onLongPress: profileId == null
                        ? null
                        : (ch) => showChannelOptions(
                            context, ref, ch, profileId, true),
                  ),
                if (recent.isNotEmpty)
                  _ChannelRail(
                    title: l10n.liveTvRecentlyWatched,
                    autofocusFirst: favorites.isEmpty,
                    channels: recent,
                    onLongPress: (ch) => _showRemoveRecentSheet(ch),
                  ),
                if (favorites.isNotEmpty || recent.isNotEmpty)
                  RailHeader(title: l10n.liveTvCategories),
                if (!hiddenCats.contains('All'))
                  CategoryTile(
                    label: l10n.liveTvAllChannels,
                    autofocus: favorites.isEmpty && recent.isEmpty,
                    count: all.length,
                    icon: Icons.live_tv_outlined,
                    onTap: () => context.push(
                        '/live/category/${Uri.encodeComponent('All')}'),
                    onLongPress: profileId == null
                        ? null
                        : () => showCategoryOptions(context, ref, profileId, 'All',
                            label: l10n.liveTvAllChannels),
                  ),
                ...cats.map((cat) {
                  final count = catCounts[cat] ?? 0;
                  final locked = parentalPrefs != null &&
                      isCategoryLocked(cat, parentalPrefs, sessionUnlocked);
                  return CategoryTile(
                    label: categoryLabel(context, profile, cat),
                    autofocus: favorites.isEmpty &&
                        recent.isEmpty &&
                        cat == cats.first,
                    count: count,
                    icon: genreIcon(cat, fallback: Icons.folder_outlined),
                    isLocked: locked,
                    onTap: () => _tapCategory(cat),
                    onLongPress: profileId == null
                        ? null
                        : () => showCategoryOptions(
                            context, ref, profileId, cat,
                            visible: cats),
                  );
                }),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Live category screen (pushed as a route — back pops naturally)
// ---------------------------------------------------------------------------

class LiveCategoryScreen extends ConsumerStatefulWidget {
  const LiveCategoryScreen({super.key, required this.category});
  final String category;

  @override
  ConsumerState<LiveCategoryScreen> createState() =>
      _LiveCategoryScreenState();
}

class _LiveCategoryScreenState extends ConsumerState<LiveCategoryScreen> {

  static Future<void> _refreshStatic() async {}

  List<Channel> _channelsForCategory(
      List<Channel> all, Set<String> favIds, String sort) {
    List<Channel> result;
    if (widget.category == 'All') {
      result = List.of(all);
    } else if (widget.category == 'Favorites') {
      result = all.where((c) => favIds.contains(c.id)).toList();
    } else {
      result = all
          .where((c) => c.categories.contains(widget.category))
          .toList();
    }
    if (sort == 'custom') {
      result = applyChannelOrder(
          result, ref.read(channelCustomProvider).order);
    } else if (sort == 'az') {
      result.sort((a, b) => a.name.compareTo(b.name));
    } else {
      result.sort((a, b) {
        final aFav = favIds.contains(a.id);
        final bFav = favIds.contains(b.id);
        if (aFav && !bFav) return -1;
        if (!aFav && bFav) return 1;
        return a.sortOrder.compareTo(b.sortOrder);
      });
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final channelsAsync = ref.watch(allChannelsProvider);
    final profileAsync = ref.watch(activeProfileProvider);
    final profile = profileAsync.value;
    final profileId = profile?.id;
    final favIds = (profile?.favoriteChannelIds ?? []).toSet();
    final sort = ref.watch(contentSortProvider);
    final viewMode = ref.watch(viewModeLiveProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(categoryLabel(context, profile, widget.category)),
        actions: [
          ViewModeToggleAction(
            provider: viewModeLiveProvider,
            setMode: setViewModeLive,
          ),
          const SortToggleAction(),
          const CastAction(),
        ],
      ),
      body: channelsAsync.when(
        loading: () => const SkeletonList(leadingSize: 44),
        error: (e, _) => ErrorStateView(
            message: AppLocalizations.of(context).liveTvLoadError,
            onRetry: () => ref.invalidate(allChannelsProvider)),
        data: (all) {
          final channels = _channelsForCategory(all, favIds, sort);
          if (channels.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refreshStatic,
              child: EmptyStateView(
                icon: Icons.live_tv_outlined,
                message: AppLocalizations.of(context).liveTvNoChannels,
              ),
            );
          }
          if (viewMode == 'grid') {
            final cols = switch (PlatformHelper.getLayout(context)) {
              AppLayout.phone => 2,
              AppLayout.tablet => 3,
              AppLayout.tv => 4,
            };
            return RefreshIndicator(
              onRefresh: () => _refreshAllChannels(context, ref),
              child: LayoutBuilder(builder: (context, c) {
                const pad = 16.0, gap = 12.0;
                final w = (c.maxWidth - pad * 2 - gap * (cols - 1)) / cols;
                return GridView.builder(
                  key: ValueKey('${widget.category}_grid'),
                  padding: const EdgeInsets.fromLTRB(pad, 12, pad, 24),
                  itemCount: channels.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: gap,
                    mainAxisExtent: w * 9 / 16 + 50,
                  ),
                  itemBuilder: (context, i) {
                    final ch = channels[i];
                    final fav = favIds.contains(ch.id);
                    return _LiveChannelCard(
                      channel: ch,
                      width: w,
                      autofocus: i == 0,
                      onLongPress: profileId == null
                          ? null
                          : () => showChannelOptions(
                              context, ref, ch, profileId, fav),
                      favoriteButton: StarButton(
                        isFavorite: fav,
                        onTap: profileId == null
                            ? null
                            : () async {
                                await ref
                                    .read(profileServiceProvider)
                                    .toggleFavoriteChannel(profileId, ch.id);
                                ref.invalidate(activeProfileProvider);
                              },
                      ),
                    );
                  },
                );
              }),
            );
          }
          return RefreshIndicator(
            onRefresh: () => _refreshAllChannels(context, ref),
            child: ListView.builder(
              key: ValueKey('${widget.category}_list'),
              itemCount: channels.length,
              itemBuilder: (context, i) {
                final ch = channels[i];
                return _ChannelRow(
                  channel: ch,
                  profileId: profileId,
                  isFavorite: favIds.contains(ch.id),
                  autofocus: i == 0,
                );
              },
            ),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Channel tile actions (shared by grid card and list row)
// ---------------------------------------------------------------------------

void playLiveChannel(BuildContext context, WidgetRef ref, Channel channel) {
  // Taken before the Start Over dialog is awaited (see openChannelWithStartChoice).
  final router = GoRouter.of(context);
  unawaited(openChannelWithStartChoice(
    context: context,
    ref: ref,
    channel: channel,
    playLive: () => router.push('/player', extra: {
      'streamUrl': channel.streamUrl,
      'title': channel.name,
      'contentType': 'live',
      'contentId': channel.id,
    }),
  ));
}

/// Hold OK / long-press on a channel: favourite, and with [recent] also
/// "Remove from Recently Watched". With a [programme] that has not started
/// yet (from a guide cell), also "Remind me" / "Remove reminder".
void showChannelOptions(BuildContext context, WidgetRef ref, Channel channel,
    String profileId, bool isFavorite,
    {bool recent = false, Programme? programme}) {
  final reminders = ref.read(programmeRemindersProvider.notifier);
  final canRemind = programme != null && programme.start.isAfter(DateTime.now());
  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    builder: (sheetContext) => _ChannelOptionsSheet(
      reminderTitle: canRemind ? programme.title : null,
      hasReminder: canRemind && reminders.isSet(channel.id, programme.start),
      onToggleReminder: !canRemind
          ? null
          : () async {
              final adding = !reminders.isSet(channel.id, programme.start);
              await reminders.toggle(ProgrammeReminder(
                channelId: channel.id,
                channelName: context.channelName(channel),
                title: programme.title,
                start: programme.start,
                end: programme.end,
              ));
              if (adding) await requestNotificationPermission();
              if (context.mounted) {
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                    content: Text(adding
                        ? "We'll remind you before ${programme.title} starts"
                        : 'Reminder removed')));
              }
            },
      isFavorite: isFavorite,
      onToggle: () async {
        await ref
            .read(profileServiceProvider)
            .toggleFavoriteChannel(profileId, channel.id);
        ref.invalidate(activeProfileProvider);
      },
      onRemoveRecent: recent
          ? () => ref
              .read(appDatabaseProvider)
              .clearChannelLastWatched(profileId, channel.id)
          : null,
      isRenamed: ref.read(channelCustomProvider).names.containsKey(channel.id),
      onRename: () async {
        final custom = ref.read(channelCustomProvider);
        final name = await showRenameDialog(
          context,
          title: AppLocalizations.of(context).liveTvRenameChannel,
          hint: AppLocalizations.of(context).liveTvChannelNameHint,
          current: custom.names[channel.id] ?? context.channelName(channel),
        );
        if (name == null) return;
        await ref.read(channelCustomProvider.notifier).rename(channel.id, name);
      },
      onResetName: () =>
          ref.read(channelCustomProvider.notifier).rename(channel.id, null),
      onChangeGuide: () async {
        await Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
          builder: (_) => ChangeGuideScreen(
              channelId: channel.id, channelName: channel.name),
        ));
      },
      onHide: () async {
        await ref.read(channelCustomProvider.notifier).hide(channel.id);
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
              content: Text(AppLocalizations.of(context).liveTvChannelHidden)));
        }
      },
    ),
  );
}

// ---------------------------------------------------------------------------
// Channel grid card
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Channel row — logo tile, name, what's on now (time + progress) and next
// ---------------------------------------------------------------------------

class _ChannelRow extends ConsumerWidget {
  const _ChannelRow({
    required this.channel,
    required this.profileId,
    required this.isFavorite,
    this.autofocus = false,
  });

  final Channel channel;
  final String? profileId;
  final bool isFavorite;
  final bool autofocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final guide = ref.watch(_nowNextProvider(channel.id)).value;
    final now = guide?.$1;
    final next = guide?.$2;
    void onTap() => playLiveChannel(context, ref, channel);
    final onLongPress = profileId == null
        ? null
        : () => showChannelOptions(
            context, ref, channel, profileId!, isFavorite);

    return TvFocusable(
      wrapsGesture: false,
      autofocus: autofocus,
      ensureVisibleOnFocus: true,
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      onLongPress: onLongPress,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
          child: Row(
            children: [
              LogoTile(
                url: channel.logoUrl,
                width: PlatformHelper.isTV(context) ? 120 : 96,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            context.channelName(channel),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                        if (channel.hasCatchup) ...[
                          const SizedBox(width: 6),
                          Tooltip(
                            message: AppLocalizations.of(context).liveTvCatchupAvailable,
                            child: Icon(Icons.history_rounded,
                                size: 15, color: muted),
                          ),
                        ],
                      ],
                    ),
                    if (now != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        now.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium!.copyWith(
                            color: theme.colorScheme.primary, fontSize: 13.5),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Text(
                            '${_hm(context, now.start)} – ${_hm(context, now.end)}',
                            style: theme.textTheme.bodySmall!
                                .copyWith(color: muted, fontSize: 12),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: now
                                    .progressAt(DateTime.now())
                                    .clamp(0.0, 1.0),
                                minHeight: 3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (next != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        AppLocalizations.of(context).liveTvNextProgramme(
                            _hm(context, next.start), next.title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall!
                            .copyWith(color: muted, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
              // TV: a marker only — the row itself is the one focus stop;
              // hold OK on it for Add to / Remove from Favorites (#31).
              if (PlatformHelper.isTV(context))
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: isFavorite
                      ? Icon(Icons.star_rounded,
                          color: theme.colorScheme.primary)
                      : const SizedBox(width: 24),
                )
              else
              IconButton(
                icon: Icon(
                  isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
                  color: isFavorite ? theme.colorScheme.primary : muted,
                ),
                tooltip: isFavorite
                    ? AppLocalizations.of(context).liveTvRemoveFromFavorites
                    : AppLocalizations.of(context).liveTvAddToFavorites,
                onPressed: profileId == null
                    ? null
                    : () async {
                        await ref
                            .read(profileServiceProvider)
                            .toggleFavoriteChannel(profileId!, channel.id);
                        ref.invalidate(activeProfileProvider);
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A channel logo on a soft 16:10 tile — logos come in every shape and
/// colour, and a uniform tile keeps the list tidy.

class LogoTile extends StatelessWidget {
  const LogoTile({
    super.key,
    required this.url,
    required this.width,
    this.transparent = false,
    this.dropShadow,
  });

  final String? url;
  final double width;

  /// No tile behind the logo (the Retro Cable guide shows it bare).
  final bool transparent;

  /// A soft, feathered drop shadow of this colour under a bare logo, so
  /// light logos still stand out on a light background.
  final Color? dropShadow;

  // A bare logo needs less room around it than one on a tile.
  double get _pad => transparent ? 0.04 : 0.1;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = Icon(Icons.tv_rounded,
        size: width * 0.3, color: theme.colorScheme.onSurfaceVariant);
    return Container(
      width: width,
      height: width * 10 / 16,
      padding: EdgeInsets.all(width * _pad),
      decoration: transparent
          ? null
          : BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: logoTileColors,
              ),
            ),
      child: url == null || url!.isEmpty
          ? icon
          : dropShadow != null
              ? ShadowedLogo(
                  url: url!,
                  size: Size(width * (1 - 2 * _pad),
                      width * 10 / 16 - width * 2 * _pad),
                  shadow: dropShadow!,
                  decodeWidth: context.imageDecodeWidth((width * 2).toInt()),
                  fallback: icon,
                )
              : CachedNetworkImage(
                  imageUrl: url!,
                  cacheManager: ImageCacheManager(),
                  fit: BoxFit.contain,
                  memCacheWidth: context.imageDecodeWidth((width * 2).toInt()),
                  maxWidthDiskCache: (width * 2).toInt(),
                  maxHeightDiskCache: (width * 2).toInt(),
                  errorWidget: (_, __, ___) => icon,
                ),
    );
  }
}

String _hm(BuildContext context, DateTime t) =>
    formatSystemTime(context, t);

// ---------------------------------------------------------------------------
// Channel long-press options sheet
// ---------------------------------------------------------------------------

class _ChannelOptionsSheet extends StatelessWidget {
  const _ChannelOptionsSheet({
    required this.isFavorite,
    required this.onToggle,
    required this.onRename,
    required this.onResetName,
    required this.onHide,
    required this.onChangeGuide,
    required this.isRenamed,
    this.onRemoveRecent,
    this.reminderTitle,
    this.hasReminder = false,
    this.onToggleReminder,
  });

  // Set for a programme that has not started: its title, whether a
  // reminder exists, and the toggle.
  final String? reminderTitle;
  final bool hasReminder;
  final Future<void> Function()? onToggleReminder;
  final bool isFavorite;
  final Future<void> Function() onToggle;
  final Future<void> Function()? onRemoveRecent;
  final Future<void> Function() onRename;
  final Future<void> Function() onResetName;
  final Future<void> Function() onHide;
  final Future<void> Function() onChangeGuide;
  final bool isRenamed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onToggleReminder != null)
            ListTile(
              // TV: the remote's OK acts on it straight away.
              autofocus: true,
              leading: Icon(hasReminder
                  ? Icons.notifications_off_outlined
                  : Icons.notifications_active_outlined),
              title: Text(hasReminder ? 'Remove reminder' : 'Remind me'),
              subtitle: reminderTitle == null
                  ? null
                  : Text(reminderTitle!,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () {
                Navigator.of(context).pop();
                onToggleReminder!();
              },
            ),
          ListTile(
            // TV: the remote's OK acts on it straight away.
            autofocus: onToggleReminder == null,
            leading: Icon(isFavorite ? Icons.star_border : Icons.star),
            title: Text(isFavorite
                ? l10n.liveTvRemoveFromFavorites
                : l10n.liveTvAddToFavorites),
            onTap: () {
              Navigator.of(context).pop();
              onToggle();
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: Text(l10n.liveTvRenameChannel),
            onTap: () {
              Navigator.of(context).pop();
              onRename();
            },
          ),
          if (isRenamed)
            ListTile(
              leading: const Icon(Icons.restart_alt_rounded),
              title: Text(l10n.liveTvUseOriginalName),
              onTap: () {
                Navigator.of(context).pop();
                onResetName();
              },
            ),
          ListTile(
            leading: const Icon(Icons.event_note_outlined),
            title: Text(l10n.liveTvChangeGuide),
            onTap: () {
              Navigator.of(context).pop();
              onChangeGuide();
            },
          ),
          ListTile(
            leading: const Icon(Icons.visibility_off_outlined),
            title: Text(l10n.liveTvHideChannel),
            onTap: () {
              Navigator.of(context).pop();
              onHide();
            },
          ),
          if (onRemoveRecent != null)
            ListTile(
              leading: Icon(Icons.remove_circle_outline,
                  color: Theme.of(context).colorScheme.error),
              title: Text(l10n.liveTvRemoveFromRecent),
              onTap: () {
                Navigator.of(context).pop();
                onRemoveRecent!();
              },
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Channel rails (Favorites / Recently Watched) — landscape cards with the
// programme on now
// ---------------------------------------------------------------------------

class _ChannelRail extends StatefulWidget {
  const _ChannelRail({
    required this.title,
    required this.channels,
    this.onSeeAll,
    this.onLongPress,
    this.autofocusFirst = false,
  });

  final String title;
  final List<Channel> channels;
  final VoidCallback? onSeeAll;
  final void Function(Channel)? onLongPress;
  final bool autofocusFirst;

  @override
  State<_ChannelRail> createState() => _ChannelRailState();
}

class _ChannelRailState extends State<_ChannelRail> {
  // Landing spot for "D-pad focus just entered this row from elsewhere" (see
  // the wrapping Focus's onFocusChange below) — always the first card,
  // regardless of which card the directional search would have geometrically
  // picked otherwise.
  final FocusNode _firstItemFocusNode = FocusNode();

  @override
  void dispose() {
    _firstItemFocusNode.dispose();
    super.dispose();
  }

  // A FocusNode's `hasFocus` is true if it OR ANY DESCENDANT has focus, so
  // this fires exactly once when focus arrives in the row from outside (the
  // false->true edge) — not on every move between cards within the row.
  void _handleRowFocusChange(bool hasFocus) {
    if (hasFocus && widget.channels.isNotEmpty) {
      _firstItemFocusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = PlatformHelper.isTV(context) ? 220.0 : 176.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RailHeader(title: widget.title, onSeeAll: widget.onSeeAll),
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: _handleRowFocusChange,
          child: SizedBox(
            height: width * 9 / 16 + 56,
            child: TvRowFocus(
              child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              clipBehavior: Clip.none,
              itemCount: widget.channels.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final ch = widget.channels[i];
                return _LiveChannelCard(
                  channel: ch,
                  width: width,
                  focusNode: i == 0 ? _firstItemFocusNode : null,
                  autofocus: widget.autofocusFirst && i == 0,
                  onLongPress: widget.onLongPress == null
                      ? null
                      : () => widget.onLongPress!(ch),
                );
              },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LiveChannelCard extends ConsumerStatefulWidget {
  const _LiveChannelCard({
    required this.channel,
    required this.width,
    this.focusNode,
    this.onLongPress,
    this.autofocus = false,
    this.favoriteButton,
  });

  final Channel channel;
  final double width;
  final FocusNode? focusNode;
  final VoidCallback? onLongPress;
  final bool autofocus;
  // Overlaid top-right (the grid's favorite star).
  final Widget? favoriteButton;

  @override
  ConsumerState<_LiveChannelCard> createState() => _LiveChannelCardState();
}

class _LiveChannelCardState extends ConsumerState<_LiveChannelCard> {
  bool _focused = false;
  Timer? _progressTimer;

  @override
  void initState() {
    super.initState();
    _progressTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _progressTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ch = widget.channel;
    final prog = ref.watch(_nowProgrammeProvider(ch.id)).value;
    final lit = _focused && PlatformHelper.isTV(context);
    final radius = BorderRadius.circular(12);
    final logo = ch.logoUrl;
    return TvFocusable(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      ensureVisibleOnFocus: true,
      showFocusRing: false,
      onFocusChange: (f) => setState(() => _focused = f),
      onTap: () => playLiveChannel(context, ref, ch),
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: lit ? 1.05 : 1.0,
        duration: motionDuration(TvFocusStyle.duration),
        curve: TvFocusStyle.curve,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // The shared focus pill, behind the whole card (picture + title).
            Positioned(
              left: -8,
              right: -8,
              top: -7,
              bottom: -5,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: motionDuration(TvFocusStyle.duration),
                  curve: TvFocusStyle.curve,
                  decoration: BoxDecoration(
                    color: lit ? TvFocusStyle.cardFill(context) : Colors.transparent,
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
              ),
            ),
            SizedBox(
        width: widget.width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedContainer(
                duration: motionDuration(const Duration(milliseconds: 160)),
                width: widget.width,
                height: widget.width * 9 / 16,
                decoration: BoxDecoration(
                  borderRadius: radius,
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: logoTileColors,
                  ),
                  // A still shadow: animating the blur radius re-rasterised
                  // it every frame, which stuttered on TV hardware.
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.3),
                      blurRadius: 8,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: radius,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
                        child: logo != null && logo.isNotEmpty
                            ? CachedNetworkImage(
                                imageUrl: logo,
                                cacheManager: ImageCacheManager(),
                                fit: BoxFit.contain,
                                memCacheWidth: context.imageDecodeWidth(300),
                                errorWidget: (_, __, ___) => Icon(Icons.tv,
                                    size: 36,
                                    color: theme.colorScheme.onSurfaceVariant),
                              )
                            : Icon(Icons.tv,
                                size: 36,
                                color: theme.colorScheme.onSurfaceVariant),
                      ),
                      if (widget.favoriteButton != null)
                        Positioned(
                          top: 4,
                          right: 4,
                          child: widget.favoriteButton!,
                        ),
                      if (prog != null)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: LinearProgressIndicator(
                            value: prog
                                .progressAt(DateTime.now())
                                .clamp(0.0, 1.0),
                            minHeight: 3,
                            backgroundColor: Colors.black38,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              context.channelName(ch),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium!
                  .copyWith(fontWeight: FontWeight.w500, fontSize: 13),
            ),
            Text(
              prog?.title ?? AppLocalizations.of(context).liveTvLiveBadge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall!.copyWith(
                fontSize: 12,
                color: prog == null
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.colorScheme.primary,
              ),
            ),
          ],
        ),
      ),
          ],
        ),
      ),
    );
  }
}
