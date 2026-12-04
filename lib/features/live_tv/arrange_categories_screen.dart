// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/core/providers/channel_providers.dart';
import 'package:open_iptv/core/services/channel_order.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/features/live_tv/category_tools.dart';
import 'package:open_iptv/features/live_tv/live_categories.dart';
import 'package:open_iptv/shared/widgets/empty_state_view.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:open_iptv/ui/platform_helper.dart';

/// Settings → Live TV → Arrange Categories: put Live TV's categories in your
/// own order. On a phone, drag the handle. On a TV, press OK on a category to
/// pick it up, move it with Up and Down, press OK to put it down. Every move
/// is saved at once.
class ArrangeCategoriesScreen extends ConsumerStatefulWidget {
  const ArrangeCategoriesScreen({super.key});

  @override
  ConsumerState<ArrangeCategoriesScreen> createState() =>
      _ArrangeCategoriesScreenState();
}

class _ArrangeCategoriesScreenState
    extends ConsumerState<ArrangeCategoriesScreen> {
  List<String> _items = const [];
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

  Future<void> _save(List<String> next, {String? refocus}) async {
    setState(() => _items = next);
    final profileId = ref.read(activeProfileProvider).value?.id;
    if (profileId != null) {
      await ref.read(profileServiceProvider).arrangeCategories(profileId, next);
      ref.invalidate(activeProfileProvider);
    }
    if (refocus != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nodes[refocus]?.requestFocus();
      });
    }
  }

  void _move(int from, int to) {
    if (from == to) return;
    _save(moveItem(_items, from, to), refocus: _items[from]);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final held = _held;
    if (held == null || e is! KeyDownEvent) return KeyEventResult.ignored;
    final i = _items.indexOf(held);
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
      _items = liveCategories(all,
          hidden: (profile?.hiddenCategories ?? const []).toSet(),
          isKid: profile?.isKidsProfile ?? false,
          order: profile?.categoryOrder ?? const []);
      _loaded = true;
    }
    final tv = PlatformHelper.isTV(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Arrange Categories')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? const EmptyStateView(
                  icon: Icons.folder_off_outlined,
                  title: 'No categories',
                  message: 'There is nothing to arrange yet.')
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
                                  ? 'Press OK on a category to pick it up, '
                                      'move it with Up and Down, then press '
                                      'OK to put it down.'
                                  : 'Hold a category by its handle and drag '
                                      'it where you want it.',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                      Expanded(
                        child: tv
                            ? _tvList(theme, profile)
                            : _phoneList(theme, profile),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _phoneList(ThemeData theme, profile) => ReorderableListView.builder(
        itemCount: _items.length,
        onReorderItem: _move,
        itemBuilder: (context, i) {
          final c = _items[i];
          return ListTile(
            key: ValueKey(c),
            leading: Text('${i + 1}', style: theme.textTheme.bodySmall),
            title: Text(categoryLabel(context, profile, c),
                maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: ReorderableDragStartListener(
                index: i, child: const Icon(Icons.drag_handle_rounded)),
          );
        },
      );

  Widget _tvList(ThemeData theme, profile) => TvFollowFocus(
        focusFirst: true,
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 32),
          itemCount: _items.length,
          findChildIndexCallback: (key) {
            final i = _items.indexOf((key as ValueKey<String>).value);
            return i < 0 ? null : i;
          },
          itemBuilder: (context, i) {
            final c = _items[i];
            final held = _held == c;
            return TvFocusable(
              key: ValueKey(c),
              focusNode: _node(c),
              wrapsGesture: false,
              autofocus: i == 0,
              onTap: () => setState(() => _held = held ? null : c),
              child: ListTile(
                tileColor: held ? theme.colorScheme.primaryContainer : null,
                leading: Text('${i + 1}', style: theme.textTheme.bodySmall),
                title: Text(categoryLabel(context, profile, c),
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
