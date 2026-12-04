// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

// "Organise from your phone" (TV): a QR code that opens a page served by this
// TV over the home network, where playlists, categories and channels can be
// sorted, hidden, shown and renamed with a phone.
//
// The rule this file exists to keep: the server is up exactly while the code
// is on screen, with no timer. Both are set and cleared together by
// [_switchOff]. Every way the code can disappear goes through it: the window
// closing, the app leaving the screen and the server ending itself. If the
// window is gone but the server is somehow still up, the server's own check of
// [_showing] stops it within two seconds.

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:open_iptv/core/services/network_info.dart';
import 'package:open_iptv/core/services/organizer_backend.dart';
import 'package:open_iptv/core/services/organizer_server.dart';
import 'package:open_iptv/core/services/parental_service.dart';
import 'package:open_iptv/core/services/phone_entry_server.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/core/services/source_manager.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/features/onboarding/phone_entry_dialog.dart'
    show QrCodeView;
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/shared/theme/app_theme.dart';
import 'package:open_iptv/shared/utils/display_name.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';

/// Shows the code until the person closes the window.
Future<void> showOrganizerDialog(BuildContext context, {required Color accent}) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _OrganizerDialog(accent: accent),
    );

enum _Why { left, noNetwork, failed, tooMany }

class _OrganizerDialog extends ConsumerStatefulWidget {
  const _OrganizerDialog({required this.accent});

  final Color accent;

  @override
  ConsumerState<_OrganizerDialog> createState() => _OrganizerDialogState();
}

class _OrganizerDialogState extends ConsumerState<_OrganizerDialog>
    with WidgetsBindingObserver {
  OrganizerServer? _server;
  Uri? _code; // Non-null only while _server is running.
  _Why? _why;
  int _generation = 0;

  /// What the server asks every two seconds: is the code still being shown?
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_switchOn());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _showing = false;
    _generation++; // A start still in flight must not leave a server behind.
    final s = _server;
    _server = null;
    _code = null;
    unawaited(s?.stop());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Anything but a visible, active app: the code is not being looked at.
    if (state != AppLifecycleState.resumed && _server != null) {
      _switchOff(_Why.left);
    }
  }

  static String _hex(Color c) => '#${AppTheme.hexFromAccent(c)}';

  Future<void> _switchOn() async {
    final gen = ++_generation;
    final l10n = AppLocalizations.of(context);
    final clean = ref.read(cleanNamesProvider);
    tidy = (s) => clean ? cleanDisplayName(s, l10n: l10n) : s;
    setState(() => _why = null);
    final info = await readNetworkInfo();
    if (!mounted || gen != _generation) return;
    // The real home network's address, never the VPN tunnel's.
    final ip = (info.transport == 'wifi' || info.transport == 'ethernet')
        ? info.orderedAddresses
            .map(InternetAddress.tryParse)
            .whereType<InternetAddress>()
            .where(PhoneEntryServer.isLocalAddress)
            .firstOrNull
        : null;
    if (ip == null) {
      setState(() => _why = _Why.noNetwork);
      return;
    }
    OrganizerServer server;
    try {
      _showing = true;
      server = await OrganizerServer.start(
        address: ip,
        backend: AppOrganizerBackend(
          load: _load,
          apply: _apply,
          afterSave: _afterSave,
        ),
        ownerAlive: () => _showing,
        accent: _hex(widget.accent),
        onAccent: _hex(AppTheme.onAccent(widget.accent)),
      );
    } catch (_) {
      _showing = false;
      if (mounted && gen == _generation) setState(() => _why = _Why.failed);
      return;
    }
    if (!mounted || gen != _generation) {
      await server.stop();
      return;
    }
    setState(() {
      _server = server;
      _code = server.url;
    });
    unawaited(server.outcome.then((r) => _onEnded(server, r)));
  }

  void _onEnded(OrganizerServer server, OrganizerEndReason reason) {
    if (!mounted || !identical(_server, server)) return;
    _switchOff(reason == OrganizerEndReason.tooManyAttempts
        ? _Why.tooMany
        : _Why.left);
  }

  /// The one way the code leaves the screen: it and the server go together.
  void _switchOff(_Why why) {
    _showing = false;
    final s = _server;
    _server = null;
    _generation++;
    unawaited(s?.stop());
    if (mounted) {
      setState(() {
        _code = null;
        _why = why;
      });
    } else {
      _code = null;
    }
  }

  // --- the app side of the page -------------------------------------------

  /// Names as the TV shows them (cleaned up unless the user turned that off).
  late String Function(String) tidy = (s) => s;

  Future<OrganizerData> _load() async {
    final prefs = await ref.read(appPreferencesProvider.future);
    final profileId = ref.read(activeProfileIdProvider);
    final db = ref.read(appDatabaseProvider);
    final profile = profileId == null ? null : await db.getProfileById(profileId);
    if (profile == null) throw StateError('No profile');
    final unlocked = ref.read(parentalSessionUnlockedProvider);
    // A kids profile never sees adult categories, and locked categories stay
    // out of the page unless the PIN already opened them.
    bool allowed(Channel c) =>
        !(profile.isKidsProfile && c.categories.any(isAdultCategory)) &&
        !c.categories.any((cat) => isCategoryLocked(cat, prefs, unlocked));
    final channels =
        (await db.getAllChannels(profileId: profileId)).where(allowed).toList();
    return OrganizerData(
      profile: profile,
      custom: parseChannelCustom(prefs.channelCustomJson)[profileId] ??
          ChannelCustom.empty,
      playlistOrder: prefs.playlistOrder,
      sources: await db.getAllSources(),
      channels: channels,
      sort: ref.read(contentSortProvider),
      tidy: tidy,
    );
  }

  Future<void> _apply(OrganizerChanges c) async {
    final prefs = await ref.read(appPreferencesProvider.future);
    final profileId = ref.read(activeProfileIdProvider);
    final db = ref.read(appDatabaseProvider);
    if (c.playlistOrder != null) {
      await prefs.setPlaylistOrder(c.playlistOrder!);
    }
    final profile = profileId == null ? null : await db.getProfileById(profileId);
    if (profile != null &&
        (c.categoryOrder != null ||
            c.hiddenCategories != null ||
            c.categoryNames != null)) {
      await ref.read(profileServiceProvider).updateProfile(profile.copyWith(
            categoryOrder: c.categoryOrder,
            hiddenCategories: c.hiddenCategories,
            categoryNames: c.categoryNames,
          ));
    }
    if (c.custom != null && profileId != null) {
      final all = parseChannelCustom(prefs.channelCustomJson);
      all[profileId] = c.custom!;
      await prefs.setChannelCustomJson(encodeChannelCustom(all));
    }
    if (c.sort != null) await setContentSort(ref, c.sort!, prefs);
  }

  void _afterSave() {
    // Screens read these; refresh them so the TV shows the new arrangement.
    ref.invalidate(activeProfileProvider);
    ref.invalidate(channelCustomProvider);
    ref.invalidate(allSourcesProvider);
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    final message = switch (_why) {
      _Why.left => 'The code is switched off. Make a new one to carry on.',
      _Why.tooMany => 'Too many tries with a wrong code, so it was switched '
          'off. Make a new one.',
      _Why.noNetwork => 'Connect the TV to your home Wi-Fi or network to '
          'organise from your phone.',
      _Why.failed => 'Could not start. Try again.',
      null => null,
    };
    return AlertDialog(
      title: const Text('Organise from your phone'),
      scrollable: true,
      content: SizedBox(
        width: 700,
        child: code != null
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  QrCodeView(data: code.toString(), size: 220),
                  const SizedBox(width: 24),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('1. Scan the code with your phone\'s camera.'),
                        const SizedBox(height: 8),
                        const Text('2. Sort, hide, show and rename your '
                            'playlists, categories and channels.'),
                        const SizedBox(height: 8),
                        const Text('3. Press Save on your phone. Your TV '
                            'updates at once.'),
                        const SizedBox(height: 16),
                        const Text(
                          'Private to your home. Nothing is ever sent outside '
                          'your home network: the page comes from this TV and '
                          'only talks to it over your Wi-Fi, and no outside '
                          'service is used. The code is open for anyone to '
                          'check at github.com/Hunter-Clipper/OpenIPTV.',
                          style: TextStyle(
                              color: AppTheme.mutedTextColor, fontSize: 13),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'The code works while this window is open. Closing '
                          'it switches it off.',
                          style: TextStyle(
                              color: AppTheme.mutedTextColor, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : Text(message ?? ''),
      ),
      actions: [
        TvActivatable(
          autofocus: true,
          onTap: () => Navigator.of(context).pop(),
          builder: (onTap) =>
              TextButton(onPressed: onTap, child: Text(code == null ? 'Close' : 'Done')),
        ),
        if (code == null && _why != null)
          TvActivatable(
            onTap: _switchOn,
            builder: (onTap) =>
                FilledButton(onPressed: onTap, child: const Text('New code')),
          ),
      ],
    );
  }
}
