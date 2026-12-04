// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/providers/channel_providers.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:open_iptv/core/services/channel_order.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/features/live_tv/category_tools.dart';
import 'package:open_iptv/features/live_tv/live_categories.dart';
import 'package:open_iptv/shared/utils/snack_bar_utils.dart';
import 'package:open_iptv/shared/widgets/empty_state_view.dart';
import 'package:open_iptv/shared/widgets/settings_group.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:open_iptv/ui/platform_helper.dart';

/// Settings → Live TV → Arrange Channels, step one: pick which list to put in
/// your own order.
class ArrangeChannelsScreen extends ConsumerWidget {
  const ArrangeChannelsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(allChannelsProvider).value ?? const <Channel>[];
    final profile = ref.watch(activeProfileProvider).value;
    final cats = liveCategories(all,
        hidden: (profile?.hiddenCategories ?? const []).toSet(),
        isKid: profile?.isKidsProfile ?? false,
        order: profile?.categoryOrder ?? const []);
    final favs = (profile?.favoriteChannelIds ?? const <String>[]).toSet();
    final hasFavs = all.any((c) => favs.contains(c.id));
    final hasOrder =
        ref.watch(channelCustomProvider.select((c) => c.order.isNotEmpty));
    return Scaffold(
      appBar: AppBar(title: const Text('Arrange Channels')),
      body: TvFollowFocus(
        focusFirst: true,
        child: ListView(
          padding: EdgeInsets.only(
              bottom: 32 + MediaQuery.paddingOf(context).bottom),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
              child: Text(
                'Choose a list, then put its channels in the order you want. '
                'Your order is used when Sort Order is set to My order.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            if (hasOrder)
              SettingsGroup(
                title: 'Your order',
                children: [
                  TvActivatable(
                    onTap: () => _reset(context, ref),
                    builder: (tap) => ListTile(
                      leading: const IconBadge(icon: Icons.restart_alt_rounded),
                      title: const Text('Reset to the provider\'s order'),
                      subtitle: const Text('Forget everything you arranged.'),
                      onTap: tap,
                    ),
                  ),
                ],
              ),
            SettingsGroup(
              title: 'Lists',
              children: [
                if (hasFavs)
                  _row(context, Icons.star_rounded, 'Favorites', 'Favorites'),
                for (final c in cats)
                  _row(context, Icons.folder_outlined,
                      categoryLabel(context, profile, c), c),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, IconData icon, String title, String cat) =>
      TvActivatable(
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ArrangeListScreen(category: cat, title: title))),
        builder: (tap) => ListTile(
          leading: IconBadge(icon: icon),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: tap,
        ),
      );

  Future<void> _reset(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Reset the order?'),
        content: const Text(
            'Channels go back to the order your provider sends them.'),
        actions: [
          TvActivatable(
            autofocus: true,
            onTap: () => Navigator.of(d).pop(false),
            builder: (t) =>
                TextButton(onPressed: t, child: const Text('Cancel')),
          ),
          TvActivatable(
            onTap: () => Navigator.of(d).pop(true),
            builder: (t) =>
                FilledButton(onPressed: t, child: const Text('Reset')),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await ref.read(channelCustomProvider.notifier).resetOrder();
    final prefs = await ref.read(appPreferencesProvider.future);
    if (ref.read(contentSortProvider) == 'custom') {
      await setContentSort(ref, 'provider', prefs);
    }
    if (context.mounted) {
      showSnackBarMessage(context, 'Back to the provider\'s order.');
    }
  }
}

/// Step two: the channels of one list. On a phone, drag the handle. On a TV,
/// press OK on a channel to pick it up, move it with Up and Down, press OK to
/// put it down. Every move is saved at once.
class ArrangeListScreen extends ConsumerStatefulWidget {
  const ArrangeListScreen(
      {super.key, required this.category, required this.title});

  final String category;
  final String title;

  @override
  ConsumerState<ArrangeListScreen> createState() => _ArrangeListScreenState();
}

class _ArrangeListScreenState extends ConsumerState<ArrangeListScreen> {
  List<Channel> _items = const [];
  bool _loaded = false;
  String? _held;
  final _nodes = <String, FocusNode>{};

  @override
  void dispose() {
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  FocusNode _node(String id) => _nodes.putIfAbsent(id, FocusNode.new);

  /// First time in: the list as it is shown now.
  void _load(List<Channel> all, Set<String> favs, List<String> order) {
    final inList = widget.category == 'Favorites'
        ? all.where((c) => favs.contains(c.id)).toList()
        : all.where((c) => c.categories.contains(widget.category)).toList();
    final sort = ref.read(contentSortProvider);
    if (sort == 'az' && order.isEmpty) {
      inList.sort((a, b) => a.name.compareTo(b.name));
    }
    _items = applyChannelOrder(inList, order);
    _loaded = true;
  }

  Future<void> _save(List<Channel> next, {String? refocus}) async {
    setState(() => _items = next);
    await ref
        .read(channelCustomProvider.notifier)
        .arrange([for (final c in next) c.id]);
    final prefs = await ref.read(appPreferencesProvider.future);
    if (ref.read(contentSortProvider) != 'custom') {
      await setContentSort(ref, 'custom', prefs);
      if (mounted) {
        showSnackBarMessage(context, 'Now using My order.');
      }
    }
    if (refocus != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nodes[refocus]?.requestFocus();
      });
    }
  }

  void _move(int from, int to) {
    if (from == to) return;
    final id = _items[from].id;
    _save(moveItem(_items, from, to), refocus: id);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final held = _held;
    if (held == null || e is! KeyDownEvent) return KeyEventResult.ignored;
    final i = _items.indexWhereId(held);
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowUp) {
      if (i > 0) _move(i, i - 1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      if (i >= 0 && i < _items.length - 1) _move(i, i + 1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.escape) {
      setState(() => _held = null);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(allChannelsProvider).value;
    final profile = ref.watch(activeProfileProvider).value;
    if (!_loaded && all != null) {
      _load(
          all,
          (profile?.favoriteChannelIds ?? const <String>[]).toSet(),
          ref.read(channelCustomProvider).order);
    }
    final tv = PlatformHelper.isTV(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const EmptyStateView(
                  icon: Icons.tv_off_outlined,
                  title: 'No channels here',
                  message: 'There is nothing to arrange in this list.')
              : Focus(
                  skipTraversal: true,
                  onKeyEvent: _onKey,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
                        child: Text(
                          _held != null
                              ? 'Move it with Up and Down, then press OK to '
                                  'put it down.'
                              : tv
                                  ? 'Press OK on a channel to pick it up, '
                                      'move it with Up and Down, then press '
                                      'OK to put it down.'
                                  : 'Hold a channel by its handle and drag '
                                      'it where you want it.',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                      Expanded(
                        child: tv ? _tvList(theme) : _phoneList(theme),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _phoneList(ThemeData theme) => ReorderableListView.builder(
        itemCount: _items.length,
        onReorderItem: (from, to) => _move(from, to),
        itemBuilder: (context, i) {
          final c = _items[i];
          return ListTile(
            key: ValueKey(c.id),
            leading: Text('${i + 1}', style: theme.textTheme.bodySmall),
            title: Text(context.channelName(c),
                maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: ReorderableDragStartListener(
                index: i, child: const Icon(Icons.drag_handle_rounded)),
          );
        },
      );

  Widget _tvList(ThemeData theme) => TvFollowFocus(
        focusFirst: true,
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 32),
          itemCount: _items.length,
          findChildIndexCallback: (key) {
            final id = (key as ValueKey<String>).value;
            final i = _items.indexWhereId(id);
            return i < 0 ? null : i;
          },
          itemBuilder: (context, i) {
            final c = _items[i];
            final held = _held == c.id;
            return TvFocusable(
              key: ValueKey(c.id),
              focusNode: _node(c.id),
              wrapsGesture: false,
              autofocus: i == 0,
              onTap: () => setState(() => _held = held ? null : c.id),
              child: ListTile(
                tileColor: held ? theme.colorScheme.primaryContainer : null,
                leading: Text('${i + 1}', style: theme.textTheme.bodySmall),
                title: Text(context.channelName(c),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: Icon(held
                    ? Icons.unfold_more_rounded
                    : Icons.drag_handle_rounded),
              ),
            );
          },
        ),
      );
}

extension on List<Channel> {
  int indexWhereId(String id) => indexWhere((c) => c.id == id);
}
