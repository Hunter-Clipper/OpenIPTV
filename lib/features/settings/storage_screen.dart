// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/core/services/storage_cache.dart';
import 'package:open_iptv/shared/utils/snack_bar_utils.dart';
import 'package:open_iptv/shared/widgets/settings_group.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';

/// Settings → Storage: what the app keeps on this device, and a way to
/// free the parts that can be fetched again.
class StorageScreen extends ConsumerStatefulWidget {
  const StorageScreen({super.key});

  @override
  ConsumerState<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends ConsumerState<StorageScreen> {
  StorageUsage? _usage;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    final u = await measureStorage();
    if (mounted) setState(() => _usage = u);
  }

  Future<void> _run(Future<void> Function() job, String done) async {
    if (_busy) return;
    _busy = true;
    await job();
    await _measure();
    if (!mounted) return;
    _busy = false;
    showSnackBarMessage(context, done);
  }

  @override
  Widget build(BuildContext context) {
    final u = _usage;
    return Scaffold(
      appBar: AppBar(title: const Text('Storage')),
      body: u == null
          ? const Center(child: CircularProgressIndicator())
          : TvFollowFocus(
              focusFirst: true,
              child: ListView(
                padding: EdgeInsets.only(
                    bottom: 32 + MediaQuery.paddingOf(context).bottom),
                children: [
                  SettingsGroup(
                    title: 'Used by OpenIPTV',
                    description: 'Pictures are kept under '
                        '${imageCacheLimitBytes >> 20} MB; the oldest go '
                        'first. Everything below except your playlists and '
                        'settings can be fetched again.',
                    children: [
                      _row(Icons.image_outlined, 'Pictures',
                          formatBytes(u.pictures)),
                      _row(Icons.folder_open_outlined, 'Temporary files',
                          formatBytes(u.temporary)),
                      _row(Icons.storage_rounded,
                          'Playlists, guide and history',
                          formatBytes(u.database)),
                    ],
                  ),
                  SettingsGroup(
                    title: 'Free up space',
                    children: [
                      _action(Icons.delete_sweep_outlined,
                          'Clear pictures', 'Posters and logos load again '
                          'as you browse.', true, () => _run(
                              clearImageCache, 'Pictures cleared.')),
                      _action(Icons.cleaning_services_outlined,
                          'Clear temporary files',
                          'Downloaded updates and leftovers.',
                          true, () => _run(clearTemporaryFiles,
                              'Temporary files cleared.')),
                    ],
                  ),
                ],
              ),
            ),
    );
  }

  Widget _row(IconData icon, String title, String size) => ListTile(
        leading: IconBadge(icon: icon),
        title: Text(title),
        trailing: Text(size),
      );

  Widget _action(IconData icon, String title, String subtitle, bool enabled,
          VoidCallback run) =>
      TvActivatable(
        onTap: run,
        builder: (tap) => ListTile(
          leading: IconBadge(icon: icon),
          title: Text(title),
          subtitle: Text(subtitle),
          onTap: tap,
        ),
      );
}
