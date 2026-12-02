import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/shared/theme/guide_style.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:open_iptv/core/models/programme.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/services/epg_service.dart';
import 'package:open_iptv/core/services/native_video_player.dart';
import 'package:open_iptv/core/services/playback_service.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/features/live_tv/epg_panel.dart';
import 'package:open_iptv/features/player/player_settings_sheet.dart';
import 'package:open_iptv/features/player/player_ui.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/shared/utils/display_name.dart';
import 'package:open_iptv/shared/utils/format.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';

/// Overlay controls for the full-screen player.
/// Supports both Live TV and VOD (movie / episode) modes.
class PlayerControls extends ConsumerStatefulWidget {
  const PlayerControls({
    super.key,
    required this.title,
    required this.isLive,
    this.contentType,
    this.contentId,
    this.isLiveDvr = false,
    this.onLivePlayPause,
    this.onLiveRewind,
    this.onLiveForward,
    this.onGoLive,
    this.isBehindLive = false,
    this.playPauseFocusNode,
    this.backFocusNode,
    this.onChannels,
    this.onAddChannel,
    this.onCast,
    this.handBackTo,
    this.buffering = false,
  });

  final String title;
  final bool isLive;

  /// Passed on to catch-up launched from the programme list, so Go live then
  /// Back still returns the stream to the TV guide's preview.
  final Object? handBackTo;
  final String? contentType;
  final String? contentId;
  // Focus lands here whenever PlayerScreen reveals the controls (initial
  // show, tap-to-show, or pressing select/OK while hidden) so the D-pad can
  // immediately navigate from a sensible starting point.
  final FocusNode? playPauseFocusNode;
  // Lets PlayerScreen's edge-aware "Up" fallback request focus here directly
  // when Flutter's own directional traversal finds nothing above whatever's
  // currently focused (e.g. the centered play/pause button has no candidate
  // overlapping it horizontally, even though this screen-edge Back button is
  // clearly the intended target).
  final FocusNode? backFocusNode;
  // True while a catch-up-enabled live channel has been switched into full
  // DVR scrubbing (real seek bar via _VodControls) by the user pausing or
  // rewinding — as opposed to a programme picked from the EPG guide.
  final bool isLiveDvr;
  final VoidCallback? onLivePlayPause;
  final VoidCallback? onLiveRewind;
  final VoidCallback? onLiveForward;
  // Jumps back to the true live edge — from local-buffer rewind on a
  // non-catch-up channel, or out of DVR mode on a catch-up one.
  final VoidCallback? onGoLive;
  final bool isBehindLive;
  // Live TV: opens the channel switcher.
  final VoidCallback? onChannels;
  // Multi-view (#52): watch another channel alongside this one.
  final VoidCallback? onAddChannel;
  // Opens the cast device picker; null hides the Cast button.
  final VoidCallback? onCast;
  // Stream is loading: the play button shows a spinner.
  final bool buffering;

  @override
  ConsumerState<PlayerControls> createState() => _PlayerControlsState();
}

class _PlayerControlsState extends ConsumerState<PlayerControls> {
  StreamSubscription<NativeVideoPlayerState>? _stateSub;
  StreamSubscription<List<NativeVideoTrack>>? _tracksSub;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  int _videoHeight = 0;
  int _videoWidth = 0;
  double _frameRate = 0;
  int _audioChannels = 0;
  String? _audioMime;
  List<NativeVideoTrack> _tracks = const [];
  bool _isSeeking = false;
  double _seekValue = 0;

  bool get _hasSubtitles => _tracks.any((t) => t.type == 'text');

  bool get _ccActive => _tracks.any((t) => t.type == 'text' && t.selected);

  String? get _qualityLabel {
    final h = _videoHeight;
    if (h == 0) return null;
    final String tier;
    if (h >= 2160) {
      tier = '4K';
    } else if (h >= 1080) {
      tier = 'FHD';
    } else if (h >= 720) {
      tier = 'HD';
    } else {
      tier = 'SD';
    }
    if (!ref.watch(streamDetailsProvider)) return tier;
    return streamDetailsLabel(
      tier: tier,
      width: _videoWidth,
      height: h,
      frameRate: _frameRate,
      audioChannels: _audioChannels,
      audioMime: _audioMime,
    );
  }

  @override
  void initState() {
    super.initState();
    final service = ref.read(playbackServiceProvider);
    final initial = service.lastState;
    _position = initial.position;
    _duration = initial.duration;
    _videoHeight = initial.videoHeight;
    _videoWidth = initial.videoWidth;
    _frameRate = initial.frameRate;
    _audioChannels = initial.audioChannels;
    _audioMime = initial.audioMime;
    _stateSub = service.stateStream.listen((s) {
      if (!mounted) return;
      setState(() {
        if (!_isSeeking) _position = s.position;
        _duration = s.duration;
        _videoHeight = s.videoHeight;
        _videoWidth = s.videoWidth;
        if (s.videoHeight == 0) {
          // A new stream is opening: forget the last one's details.
          _frameRate = 0;
          _audioChannels = 0;
          _audioMime = null;
        } else {
          // Details are reported at different moments (the frame rate after
          // a few frames, the sound once it starts) and can blink out for an
          // instant; keep what was learned so the chip shows all of it.
          if (s.frameRate >= 1) _frameRate = s.frameRate;
          if (s.audioChannels > 0) _audioChannels = s.audioChannels;
          if (s.audioMime != null) _audioMime = s.audioMime;
        }
      });
    });
    _tracksSub = service.tracksStream.listen((t) {
      if (mounted) setState(() => _tracks = t);
    });
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _tracksSub?.cancel();
    super.dispose();
  }

  Future<void> _seek(Duration target) async {
    await ref.read(playbackServiceProvider).seek(target);
  }

  Future<void> _seekRelative(Duration delta) async {
    await ref.read(playbackServiceProvider).seekRelative(delta);
  }

  void _showSettings(BuildContext context,
      {PlayerSettingsFocus focus = PlayerSettingsFocus.all}) {
    showPlayerSheet<void>(
      context,
      (_) => PlayerSettingsSheet(isLive: widget.isLive, focus: focus),
    );
  }

  void _showEpgPanel(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => EpgPanel(
        channelId: widget.contentId ?? '',
        channelName: widget.title,
        handBackTo: widget.handBackTo,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _Buffering(
      buffering: widget.buffering,
      child: _build(context),
    );
  }

  Widget _build(BuildContext context) {
    return widget.isLive
        ? _LiveControls(
            title: widget.title,
            contentId: widget.contentId,
            qualityLabel: _qualityLabel,
            hasCc: _hasSubtitles,
            ccActive: _ccActive,
            onBack: () => context.pop(),
            onEpg: () => _showEpgPanel(context),
            onCc: () =>
                _showSettings(context, focus: PlayerSettingsFocus.subtitles),
            onSettings: () => _showSettings(context),
            onPlayPause: widget.onLivePlayPause,
            onRewind: widget.onLiveRewind,
            onForward: widget.onLiveForward,
            onGoLive: widget.onGoLive,
            isBehindLive: widget.isBehindLive,
            playPauseFocusNode: widget.playPauseFocusNode,
            backFocusNode: widget.backFocusNode,
            onChannels: widget.onChannels,
            onAddChannel: widget.onAddChannel,
            onCast: widget.onCast,
          )
        : _VodControls(
            title: widget.title,
            qualityLabel: _qualityLabel,
            hasCc: _hasSubtitles,
            ccActive: _ccActive,
            position: _position,
            duration: _duration,
            isSeeking: _isSeeking,
            seekValue: _seekValue,
            onBack: () => context.pop(),
            onCc: () =>
                _showSettings(context, focus: PlayerSettingsFocus.subtitles),
            onSettings: () => _showSettings(context),
            onSeekStart: () => setState(() => _isSeeking = true),
            onSeekUpdate: (v) => setState(() => _seekValue = v),
            onSeekEnd: (v) {
              setState(() {
                _isSeeking = false;
                _seekValue = v;
              });
              final target = Duration(
                  milliseconds: (v * _duration.inMilliseconds).round());
              _seek(target);
            },
            onSkipBack: () => _seekRelative(
                Duration(seconds: -ref.read(skipSecondsProvider))),
            onSkipForward: () =>
                _seekRelative(Duration(seconds: ref.read(skipSecondsProvider))),
            onEpg: widget.contentType == 'catchup'
                ? () => _showEpgPanel(context)
                : null,
            contentId:
                widget.contentType == 'catchup' ? widget.contentId : null,
            onGoLive: widget.isLiveDvr ? widget.onGoLive : null,
            playPauseFocusNode: widget.playPauseFocusNode,
            backFocusNode: widget.backFocusNode,
            onCast: widget.onCast,
          );
  }
}

// ---------------------------------------------------------------------------
// Layout
// ---------------------------------------------------------------------------
//
// Both modes share one layout:
//   - top: round Back button, video quality chip;
//   - transport (rewind / play-pause / forward) centred on the screen, the
//     play button a solid accent disc;
//   - bottom: title block, a Material 3 seek bar, then the LIVE chip / times
//     on the left and round action buttons on the right.
//
// TV keeps the picture clear instead: no centred transport and no Back
// button (the remote has one) — a bottom scrim holds the title, a slim
// progress bar and one row of uniform round buttons, transport first.

class _ControlsLayout extends StatelessWidget {
  const _ControlsLayout({
    required this.onBack,
    required this.backFocusNode,
    required this.qualityLabel,
    required this.transport,
    required this.bottom,
    this.background,
  });

  final VoidCallback onBack;
  final FocusNode? backFocusNode;
  final String? qualityLabel;
  final Widget? transport;
  final Widget bottom;
  // Painted beneath the controls, above the scrim (e.g. VOD double-tap
  // seek zones).
  final Widget? background;

  @override
  Widget build(BuildContext context) {
    final m = PlayerMetrics.of(context);
    if (m.tv) return _buildTv(context, m);
    return Stack(
      fit: StackFit.expand,
      children: [
        // A look with its own guide draws a solid banner at the bottom, so
        // only the top (back button, quality) and the centre controls need
        // help to read.
        _Scrim(
            Theme.of(context).extension<GuideStyle>() == null
                ? const [0.65, 0.0, 0.0, 0.55, 0.9]
                : const [0.65, 0.0, 0.0, 0.35, 0.0],
            const [0.0, 0.24, 0.45, 0.72, 1.0]),
        if (background != null) background!,
        if (transport != null) Center(child: transport),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            minimum: EdgeInsets.fromLTRB(m.edge, m.edge / 2, m.edge, 0),
            child: Row(
              children: [
                PlayerButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: AppLocalizations.of(context).commonBack,
                  onTap: onBack,
                  focusNode: backFocusNode,
                  size: m.actionSize,
                  style: PlayerButtonStyle.tonal,
                ),
                const Spacer(),
                if (qualityLabel != null &&
                    Theme.of(context).extension<GuideStyle>() == null)
                  _QualityChip(label: qualityLabel!),
              ],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            top: false,
            minimum: EdgeInsets.fromLTRB(m.edge, 0, m.edge, m.edge * 0.6),
            child: _BannerExtras(qualityLabel: qualityLabel, child: bottom),
          ),
        ),
      ],
    );
  }

  Widget _buildTv(BuildContext context, PlayerMetrics m) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // A look with its own guide draws a solid banner below, so only the
        // top corner (clock, quality) needs help to read.
        _Scrim(
            Theme.of(context).extension<GuideStyle>() == null
                ? const [0.45, 0.0, 0.0, 0.7, 0.95]
                : const [0.45, 0.0, 0.0, 0.0, 0.0],
            const [0.0, 0.18, 0.4, 0.68, 1.0]),
        // A remote has its own Back key; a browser or desktop window doesn't.
        if (kIsWeb)
          Positioned(
            top: m.tvEdge * 0.6,
            left: m.tvEdge,
            child: PlayerButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Back',
              onTap: onBack,
              focusNode: backFocusNode,
              size: m.actionSize,
              style: PlayerButtonStyle.tonal,
            ),
          ),
        if (Theme.of(context).extension<GuideStyle>() == null)
        Positioned(
          top: m.tvEdge * 0.6,
          right: m.tvEdge,
          child: Row(
            children: [
              if (qualityLabel != null) ...[
                _QualityChip(label: qualityLabel!),
                const SizedBox(width: 16),
              ],
              // The player screen draws the clock itself (it has to outlive
              // the controls); just leave its room so the chip sits beside it.
              ExcludeSemantics(
                child: Opacity(
                  opacity: 0,
                  child: Text(
                    PlayerClock.label(context),
                    style: PlayerClock.style(20),
                  ),
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: m.tvEdge,
          right: m.tvEdge,
          bottom: m.tvEdge * 0.6,
          child: _BannerExtras(qualityLabel: qualityLabel, child: bottom),
        ),
      ],
    );
  }
}

/// Title block + progress bar + meta/actions row.
class _BottomPanel extends StatelessWidget {
  const _BottomPanel({
    required this.title,
    required this.bar,
    required this.meta,
    required this.actions,
    this.subtitle,
    this.transport,
    this.badge,
    this.infoLine,
  });

  // Themed TV banner only: the LIVE badge sits on the controls line after
  // the transport, and [infoLine] is the meta without it. Everywhere else
  // [meta] (which already holds the badge) is used.
  final Widget? badge;
  final Widget? infoLine;

  final String title;
  final String? subtitle;
  // Null on TV when there's nothing to measure (live with no guide data) —
  // a permanently full bar says nothing.
  final Widget? bar;
  final Widget meta;
  final List<Widget> actions;
  // TV only: leads the button row (phones centre it on the screen).
  final Widget? transport;

  @override
  Widget build(BuildContext context) {
    final m = PlayerMetrics.of(context);
    if (m.tv) return _buildTv(context, m);
    final look = Theme.of(context).extension<GuideStyle>();
    if (look != null) return _buildBanner(context, look, tv: false, m: m);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.displayName(title),
          style: TextStyle(
            color: Colors.white,
            fontSize: m.titleSize,
            fontWeight: FontWeight.w600,
            height: 1.2,
            shadows: const [Shadow(blurRadius: 8, color: Colors.black54)],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (subtitle != null) ...[
          SizedBox(height: 2 * m.scale),
          Text(
            context.displayName(subtitle!),
            style: TextStyle(
              color: Colors.white70,
              fontSize: m.bodySize + 1,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        SizedBox(height: 10 * m.scale),
        bar ?? const _ProgressBar(value: 1),
        SizedBox(height: 6 * m.scale),
        Row(
          children: [
            Expanded(child: meta),
            for (final a in actions) ...[
              SizedBox(width: 4 * m.scale),
              a,
            ],
          ],
        ),
      ],
    );
  }

  // Channel (or show) as a quiet overline, the title beneath it, a slim
  // bar, then [transport] [meta] ... [actions] on one line.
  Widget _buildTv(BuildContext context, PlayerMetrics m) {
    final look = Theme.of(context).extension<GuideStyle>();
    if (look != null) return _buildBanner(context, look, tv: true, m: m);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (subtitle != null) ...[
          Text(
            context.displayName(subtitle!).toUpperCase(),
            style: const TextStyle(
              color: Colors.white60,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.4,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
        ],
        Text(
          context.displayName(title),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 30,
            fontWeight: FontWeight.w600,
            height: 1.15,
            letterSpacing: -0.2,
            shadows: [Shadow(blurRadius: 12, color: Colors.black45)],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 14),
        if (bar != null) ...[
          bar!,
          const SizedBox(height: 12),
        ] else
          const SizedBox(height: 4),
        TvRowFocus(
          child: Row(
            children: [
              if (transport != null) ...[
                transport!,
                const SizedBox(width: 20),
              ],
              Expanded(child: meta),
              for (final a in actions) ...[
                const SizedBox(width: 8),
                a,
              ],
            ],
          ),
        ),
      ],
    );
  }
  Widget _maybeRowFocus(bool tv, Widget child) =>
      tv ? TvRowFocus(child: child) : child;

  // The look's own take on "what's on": a solid panel in the guide's colours
  // (like the top panel of its guide), the channel on a light name block,
  // the programme title in the guide's title colour, the guide's "now" line
  // for progress.
  Widget _buildBanner(BuildContext context, GuideStyle look,
      {required bool tv, required PlayerMetrics m}) {
    final pad = tv
        ? const EdgeInsets.fromLTRB(24, 16, 24, 12)
        : const EdgeInsets.fromLTRB(14, 10, 14, 6);
    final titleSize = tv ? 32.0 : 24.0;
    final chipSize = tv ? 16.0 : 13.0;
    final extras = _BannerExtras.maybeOf(context);
    final clockAlways = ProviderScope.containerOf(context)
        .read(playerClockAlwaysProvider);
    final page = Theme.of(context).scaffoldBackgroundColor;
    final radius = BorderRadius.circular(look.cellRadius > 0 ? look.cellRadius : 6);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: look.outlined ? null : look.headerGradient,
        color: look.outlined ? page : null,
        borderRadius: radius,
        border: Border.all(
          color: look.outlined ? look.airingOutline : look.nowColor,
          width: look.outlined ? 2 : 3,
        ),
      ),
      child: Padding(
        padding: pad,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (subtitle != null)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: look.channelColumn,
                        borderRadius: BorderRadius.circular(
                            look.cellRadius > 0 ? look.cellRadius : 4),
                        border: look.outlined
                            ? Border.all(color: look.outlineColor)
                            : null,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        child: Text(
                          look.retroFlair
                              ? context.displayName(subtitle!).toUpperCase()
                              : context.displayName(subtitle!),
                          style: TextStyle(
                            color: look.channelText,
                            fontSize: chipSize,
                            fontWeight: FontWeight.w800,
                            letterSpacing: look.retroFlair ? 1.2 : 0,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ),
                    ),
                  ),
                if (subtitle == null) const Spacer(),
                // Stream details and the clock live in the banner. The
                // "Always on" clock stays in the screen corner instead.
                if (extras?.qualityLabel != null) ...[
                  const SizedBox(width: 10),
                  _BannerChip(
                      label: extras!.qualityLabel!, look: look, size: chipSize),
                ],
                if (!clockAlways) ...[
                  const SizedBox(width: 12),
                  PlayerClock(
                      fontSize: tv ? 20 : 15, color: look.headerText),
                ],
              ],
            ),
            const SizedBox(height: 10),
            Text(
              context.displayName(title),
              style: TextStyle(
                color: look.titleColor,
                fontSize: titleSize,
                fontWeight: FontWeight.w800,
                height: 1.15,
                // A hard, blocky drop shadow like old on-screen text.
                shadows: look.retroFlair
                    ? const [Shadow(offset: Offset(2.5, 2.5), color: Color(0xCC050E34))]
                    : null,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (tv) ...[
              // TV: the info line gets the full width, controls beneath it,
              // the progress bar last.
              const SizedBox(height: 8),
              if (badge == null || infoLine != null)
                DefaultTextStyle.merge(
                  style: TextStyle(color: look.headerText),
                  child: badge == null ? meta : infoLine!,
                ),
              const SizedBox(height: 8),
              DefaultTextStyle.merge(
                style: TextStyle(color: look.headerText),
                child: TvRowFocus(
                  child: Row(
                    children: [
                      if (transport != null) transport!,
                      if (badge != null) ...[
                        const SizedBox(width: 16),
                        badge!,
                      ],
                      const Spacer(),
                      for (final a in actions) ...[
                        const SizedBox(width: 8),
                        a,
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              if (bar != null) bar!,
            ] else ...[
            const SizedBox(height: 12),
            if (bar != null) ...[
              bar!,
              const SizedBox(height: 10),
            ] else
              const SizedBox(height: 4),
            DefaultTextStyle.merge(
              style: TextStyle(color: look.headerText),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The programme line gets the full width so its times and
                  // "next" are not squeezed beside the buttons.
                  meta,
                  const SizedBox(height: 8),
                  _maybeRowFocus(
                    tv,
                    Row(
                      children: [
                        if (transport != null) ...[
                          transport!,
                          const SizedBox(width: 20),
                        ],
                        const Spacer(),
                        for (final a in actions) ...[
                          SizedBox(width: tv ? 8 : 4 * m.scale),
                          a,
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Rewind / play-pause / forward, centred as one group.
class _Transport extends ConsumerWidget {
  const _Transport({
    required this.onPlayPause,
    required this.onRewind,
    required this.onForward,
    this.playPauseFocusNode,
  });

  final VoidCallback onPlayPause;
  final VoidCallback onRewind;
  final VoidCallback onForward;
  final FocusNode? playPauseFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = PlayerMetrics.of(context);
    final service = ref.read(playbackServiceProvider);
    final skip = ref.watch(skipSecondsProvider);
    // TV: a compact cluster at the start of the bottom bar, every button the
    // same size; elsewhere a large centred group.
    final skipSize = m.tv ? m.tvButton : m.skipSize;
    final playSize = m.tv ? m.tvButton : m.playSize;
    final gap = m.tv ? 8.0 : m.transportGap;
    final skipStyle = m.tv ? PlayerButtonStyle.plain : PlayerButtonStyle.tonal;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PlayerButton(
          icon: switch (skip) {
            5 => Icons.replay_5_rounded,
            30 => Icons.replay_30_rounded,
            _ => Icons.replay_10_rounded,
          },
          tooltip: AppLocalizations.of(context).playerBackSeconds(skip),
          onTap: onRewind,
          size: skipSize,
          style: skipStyle,
        ),
        SizedBox(width: gap),
        StreamBuilder<NativeVideoPlayerState>(
          stream: service.stateStream,
          initialData: service.lastState,
          builder: (context, snap) {
            // The user's play/pause choice: a stalled stream shows Pause
            // with the loading ring, never a "paused" Play button.
            final playing = snap.data?.playWhenReady ?? false;
            final loading = _Buffering.of(context);
            return Stack(
              alignment: Alignment.center,
              children: [
                PlayerButton(
                  icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  tooltip: playing
                      ? AppLocalizations.of(context).playerPause
                      : AppLocalizations.of(context).playerPlay,
                  onTap: onPlayPause,
                  focusNode: playPauseFocusNode,
                  size: playSize,
                  style: PlayerButtonStyle.primary,
                ),
                // Loading: a spinning ring around the play button, where
                // the eye already is, instead of a spinner hidden behind it.
                if (loading)
                  IgnorePointer(
                    child: SizedBox(
                      width: playSize + (m.tv ? 8 : 14 * m.scale),
                      height: playSize + (m.tv ? 8 : 14 * m.scale),
                      child: CircularProgressIndicator(
                        strokeWidth: m.tv ? 2.5 : 3.5 * m.scale,
                        strokeCap: StrokeCap.round,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        SizedBox(width: gap),
        PlayerButton(
          icon: switch (skip) {
            5 => Icons.forward_5_rounded,
            30 => Icons.forward_30_rounded,
            _ => Icons.forward_10_rounded,
          },
          tooltip: AppLocalizations.of(context).playerForwardSeconds(skip),
          onTap: onForward,
          size: skipSize,
          style: skipStyle,
        ),
      ],
    );
  }
}

/// CC / favourite / guide / channels / settings, shared by both modes.
List<Widget> _actionButtons({
  required BuildContext context,
  required WidgetRef ref,
  required bool showCc,
  required bool hasCc,
  required bool ccActive,
  required VoidCallback onCc,
  required VoidCallback onSettings,
  required String? favoriteChannelId,
  required VoidCallback? onEpg,
  VoidCallback? onChannels,
  VoidCallback? onAddChannel,
  VoidCallback? onCast,
}) {
  final l10n = AppLocalizations.of(context);
  final m = PlayerMetrics.of(context);
  final size = m.tv ? m.tvButton : m.actionSize;
  final profile = ref.watch(activeProfileProvider).value;
  final isFav =
      profile?.favoriteChannelIds.contains(favoriteChannelId) ?? false;
  return [
    // Live CC stays visible even with no tracks yet — embedded CEA-608/708
    // captions can appear late — but dims until some are detected.
    if (showCc)
      PlayerButton(
        icon: ccActive
            ? Icons.closed_caption_rounded
            : Icons.closed_caption_off_outlined,
        tooltip: l10n.playerSubtitles,
        onTap: onCc,
        size: size,
        dimmed: !hasCc && !ccActive,
        selected: ccActive,
      ),
    if (favoriteChannelId != null && profile != null)
      PlayerButton(
        icon: isFav ? Icons.star_rounded : Icons.star_border_rounded,
        tooltip:
            isFav ? l10n.playerRemoveFavorite : l10n.playerAddFavorite,
        onTap: () async {
          await ref
              .read(profileServiceProvider)
              .toggleFavoriteChannel(profile.id, favoriteChannelId);
          // The profile provider caches favorites; refresh so the star
          // (and the channel lists behind the player) reflect the change.
          if (context.mounted) ref.invalidate(activeProfileProvider);
        },
        // No tinted disc for the on-state: on TV it read as keyboard focus.
        // The filled vs outline star alone says whether it's a favorite.
        size: size,
      ),
    if (onEpg != null)
      PlayerButton(
        icon: Icons.event_note_rounded,
        tooltip: l10n.playerTvGuide,
        onTap: onEpg,
        size: size,
      ),
    if (onCast != null)
      PlayerButton(
        icon: Icons.cast_rounded,
        tooltip: l10n.castCastTooltip,
        onTap: onCast,
        size: size,
      ),
    if (onChannels != null)
      PlayerButton(
        icon: Icons.format_list_bulleted_rounded,
        tooltip: l10n.playerChannels,
        onTap: onChannels,
        size: size,
      ),
    if (onAddChannel != null)
      PlayerButton(
        icon: Icons.add_to_queue_rounded,
        tooltip: l10n.multiViewAdd,
        onTap: onAddChannel,
        size: size,
      ),
    PlayerButton(
      icon: Icons.settings_rounded,
      tooltip: l10n.playerSettingsTooltip,
      onTap: onSettings,
      size: size,
    ),
  ];
}

// ---------------------------------------------------------------------------
// Live TV controls
// ---------------------------------------------------------------------------

class _LiveControls extends ConsumerWidget {
  const _LiveControls({
    required this.title,
    required this.contentId,
    required this.onBack,
    required this.onEpg,
    required this.onCc,
    required this.onSettings,
    required this.hasCc,
    required this.ccActive,
    this.qualityLabel,
    this.onPlayPause,
    this.onRewind,
    this.onForward,
    this.onGoLive,
    this.onChannels,
    this.onAddChannel,
    this.onCast,
    this.isBehindLive = false,
    this.playPauseFocusNode,
    this.backFocusNode,
  });

  final String title;
  final String? contentId;
  final String? qualityLabel;
  final bool hasCc;
  final bool ccActive;
  final VoidCallback onBack;
  final VoidCallback onEpg;
  final VoidCallback onCc;
  final VoidCallback onSettings;
  final VoidCallback? onPlayPause;
  final VoidCallback? onRewind;
  final VoidCallback? onForward;
  final VoidCallback? onGoLive;
  final VoidCallback? onChannels;
  // Multi-view (#52): watch another channel alongside this one.
  final VoidCallback? onAddChannel;
  // Opens the cast device picker; null hides the Cast button.
  final VoidCallback? onCast;
  final bool isBehindLive;
  final FocusNode? playPauseFocusNode;
  final FocusNode? backFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = _actionButtons(
      context: context,
      ref: ref,
      showCc: true,
      hasCc: hasCc,
      ccActive: ccActive,
      onCc: onCc,
      onSettings: onSettings,
      favoriteChannelId: contentId,
      onEpg: onEpg,
      onChannels: onChannels,
      onAddChannel: onAddChannel,
      onCast: onCast,
    );
    // LIVE badge is always focusable on TV so D-pad users can reach it
    // and jump back to live at any time.
    final liveBadge = PlayerHoverGuard(
      child: TvFocusable(
        onTap: onGoLive ?? () {},
        borderRadius: BorderRadius.circular(16),
        child: _LiveChip(isBehindLive: isBehindLive),
      ),
    );

    final transport = onPlayPause == null
        ? null
        : _Transport(
            onPlayPause: onPlayPause!,
            onRewind: onRewind!,
            onForward: onForward!,
            playPauseFocusNode: playPauseFocusNode,
          );
    final tv = PlayerMetrics.of(context).tv;
    return _ControlsLayout(
      onBack: onBack,
      backFocusNode: backFocusNode,
      qualityLabel: qualityLabel,
      transport: tv ? null : transport,
      bottom: contentId == null
          ? _BottomPanel(
              title: title,
              bar: tv ? null : const _ProgressBar(value: 1),
              meta: liveBadge,
              badge: liveBadge,
              actions: actions,
              transport: tv ? transport : null,
            )
          : _LiveProgrammePanel(
              channelId: contentId!,
              channelName: title,
              liveBadge: liveBadge,
              actions: actions,
              transport: tv ? transport : null,
            ),
    );
  }
}

class _LiveProgrammePanel extends ConsumerStatefulWidget {
  const _LiveProgrammePanel({
    required this.channelId,
    required this.channelName,
    required this.liveBadge,
    required this.actions,
    this.transport,
  });

  final String channelId;
  final String channelName;
  final Widget liveBadge;
  final List<Widget> actions;
  final Widget? transport;

  @override
  ConsumerState<_LiveProgrammePanel> createState() =>
      _LiveProgrammePanelState();
}

class _LiveProgrammePanelState extends ConsumerState<_LiveProgrammePanel> {
  Timer? _ticker;
  DateTime _now = DateTime.now();
  // Held in state rather than built in build() — the parent rebuilds on
  // every player state event, which would otherwise re-query the EPG
  // several times a second.
  late Future<(Programme?, Programme?)> _guide;

  @override
  void initState() {
    super.initState();
    _guide = _fetch();
    // Refresh the progress position (and the programme, in case it has
    // rolled over) every 30 seconds.
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      setState(() {
        _now = DateTime.now();
        _guide = _fetch();
      });
    });
  }

  @override
  void didUpdateWidget(covariant _LiveProgrammePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channelId != widget.channelId) _guide = _fetch();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<(Programme?, Programme?)> _fetch() async {
    final epg = ref.read(epgServiceProvider);
    final now = await epg.getCurrentProgramme(widget.channelId);
    final next = await epg.getNextProgramme(widget.channelId);
    return (now, next);
  }

  String _time(BuildContext context, DateTime t) =>
      formatSystemTime(context, t);

  @override
  Widget build(BuildContext context) {
    final m = PlayerMetrics.of(context);
    return FutureBuilder<(Programme?, Programme?)>(
      future: _guide,
      builder: (context, snapshot) {
        final prog = snapshot.data?.$1;
        final next = snapshot.data?.$2;
        final metaStyle = TextStyle(
          color: Colors.white70,
          fontSize: m.bodySize,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        Widget infoText(Programme prog, Programme? next) => Text(
              [
                '${_time(context, prog.start)} – ${_time(context, prog.end)}',
                AppLocalizations.of(context).playerTimeLeft(formatRuntimeL10n(
                    AppLocalizations.of(context), prog.end.difference(_now))),
                if (next != null)
                  AppLocalizations.of(context).playerNextProgramme(next.title),
              ].join('  ·  '),
              style: metaStyle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            );
        return _BottomPanel(
          // Programme title leads when known (what's on), channel below.
          title: prog?.title ?? widget.channelName,
          subtitle: prog == null ? null : widget.channelName,
          bar: prog == null && m.tv
              ? null
              : _ProgressBar(value: prog?.progressAt(_now) ?? 1),
          meta: Row(
            children: [
              widget.liveBadge,
              if (prog != null) ...[
                SizedBox(width: 12 * m.scale),
                Flexible(child: infoText(prog, next)),
              ],
            ],
          ),
          badge: widget.liveBadge,
          infoLine: prog == null ? null : infoText(prog, next),
          actions: widget.actions,
          transport: widget.transport,
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// VOD controls
// ---------------------------------------------------------------------------

class _VodControls extends ConsumerWidget {
  const _VodControls({
    required this.title,
    required this.position,
    required this.duration,
    required this.isSeeking,
    required this.seekValue,
    required this.onBack,
    required this.onCc,
    required this.onSettings,
    required this.hasCc,
    required this.ccActive,
    required this.onSeekStart,
    required this.onSeekUpdate,
    required this.onSeekEnd,
    required this.onSkipBack,
    required this.onSkipForward,
    this.qualityLabel,
    this.onEpg,
    this.contentId,
    this.onGoLive,
    this.playPauseFocusNode,
    this.backFocusNode,
    this.onCast,
  });

  final String title;
  final String? qualityLabel;
  final FocusNode? playPauseFocusNode;
  final FocusNode? backFocusNode;
  final VoidCallback? onCast;
  // Only set for catch-up playback — the channel id, reused so the
  // favourite toggle applies to the channel, same as live playback.
  final String? contentId;
  final bool hasCc;
  final bool ccActive;
  final Duration position;
  final Duration duration;
  final bool isSeeking;
  final double seekValue;
  final VoidCallback onBack;
  final VoidCallback onCc;
  final VoidCallback onSettings;
  final VoidCallback onSeekStart;
  final void Function(double) onSeekUpdate;
  final void Function(double) onSeekEnd;
  final VoidCallback onSkipBack;
  final VoidCallback onSkipForward;
  // Only set for catch-up playback — lets the user get back to the guide
  // (browse other times, or jump back to live) without exiting the player.
  final VoidCallback? onEpg;
  // Only set when a live channel was switched into DVR scrubbing (pause/
  // rewind from _LiveControls) — jumps back to the true live edge.
  final VoidCallback? onGoLive;

  double get _sliderValue {
    if (isSeeking) return seekValue;
    if (duration.inMilliseconds == 0) return 0;
    return (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = PlayerMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final service = ref.read(playbackServiceProvider);
    final shownPosition = isSeeking
        ? Duration(milliseconds: (seekValue * duration.inMilliseconds).round())
        : position;
    final timeStyle = TextStyle(
      color: Colors.white,
      fontSize: m.bodySize,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final transport = _Transport(
      onPlayPause: service.togglePlayPause,
      onRewind: onSkipBack,
      onForward: onSkipForward,
      playPauseFocusNode: playPauseFocusNode,
    );
    return _ControlsLayout(
      onBack: onBack,
      backFocusNode: backFocusNode,
      qualityLabel: qualityLabel,
      // Invisible double-tap seek zones for touch (left half back, right
      // half forward); D-pad users get the focusable transport buttons.
      background: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onDoubleTap: onSkipBack,
            ),
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onDoubleTap: onSkipForward,
            ),
          ),
        ],
      ),
      transport: m.tv ? null : transport,
      bottom: _BottomPanel(
        title: title,
        transport: m.tv ? transport : null,
        bar: PlayerHoverGuard(
         child: SizedBox(
          height: m.tv ? 20 : 28 * m.scale,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              year2023: false,
              padding: EdgeInsets.zero,
              trackHeight: m.tv ? 4 : 6 * m.scale,
              trackGap: m.tv ? 3 : 4 * m.scale,
              thumbSize: WidgetStatePropertyAll(m.tv
                  ? const Size(3, 16)
                  : Size(4 * m.scale, 24 * m.scale)),
              activeTrackColor: scheme.primary,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.28),
              thumbColor: scheme.primary,
              overlayColor: Colors.transparent,
            ),
            child: Slider(
              value: _sliderValue,
              onChangeStart: (_) => onSeekStart(),
              onChanged: onSeekUpdate,
              onChangeEnd: onSeekEnd,
            ),
          ),
         ),
        ),
        meta: Row(
          children: [
            if (onGoLive != null) ...[
              PlayerHoverGuard(
                child: TvFocusable(
                  onTap: onGoLive!,
                  borderRadius: BorderRadius.circular(16),
                  child: const _LiveChip(isBehindLive: true),
                ),
              ),
              SizedBox(width: 12 * m.scale),
            ],
            Text(formatClock(shownPosition), style: timeStyle),
            if (duration.inSeconds > 0)
              Text(
                '  /  ${formatClock(duration)}',
                style: timeStyle.copyWith(color: Colors.white60),
              ),
          ],
        ),
        actions: _actionButtons(
          context: context,
          ref: ref,
          // Movies/episodes: CC only when the video has subtitles (live
          // keeps it, since broadcast captions can turn up late).
          showCc: hasCc,
          hasCc: hasCc,
          ccActive: ccActive,
          onCc: onCc,
          onSettings: onSettings,
          favoriteChannelId: contentId,
          onEpg: onEpg,
          onCast: onCast,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared pieces
// ---------------------------------------------------------------------------

/// Non-interactive progress bar (live programme progress), in the Material 3
/// style of the seek bar: a rounded accent fill, a gap, then the track.
class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.value});

  final double value;

  @override
  Widget build(BuildContext context) {
    final m = PlayerMetrics.of(context);
    final look = Theme.of(context).extension<GuideStyle>();
    final thickness = look != null ? (m.tv ? 8.0 : 6.0) : (m.tv ? 4.0 : 6 * m.scale);
    return SizedBox(
      height: m.tv ? 20 : 28 * m.scale,
      child: Center(
        child: ProgressIndicatorTheme(
          data: ProgressIndicatorTheme.of(context).copyWith(year2023: false),
          child: LinearProgressIndicator(
          value: value.clamp(0.0, 1.0),
          minHeight: thickness,
          trackGap: m.tv ? 3 : 4 * m.scale,
          stopIndicatorColor: Colors.transparent,
          borderRadius: BorderRadius.circular(thickness / 2),
          backgroundColor: look != null
              ? look.headerText.withValues(alpha: 0.25)
              : Colors.white.withValues(alpha: 0.28),
          color: look?.nowColor ?? Theme.of(context).colorScheme.primary,
        ),
        ),
      ),
    );
  }
}

class _LiveChip extends StatelessWidget {
  const _LiveChip({required this.isBehindLive});

  // Behind the live edge: a tonal "Go live" chip instead of the red LIVE.
  final bool isBehindLive;

  @override
  Widget build(BuildContext context) {
    final m = PlayerMetrics.of(context);
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: 12 * m.scale, vertical: 5 * m.scale),
      decoration: BoxDecoration(
        color: isBehindLive
            ? Colors.white.withValues(alpha: 0.2)
            : const Color(0xFFE53935),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isBehindLive)
            Icon(Icons.skip_next_rounded,
                color: Colors.white, size: 16 * m.scale)
          else
            Container(
              width: 7 * m.scale,
              height: 7 * m.scale,
              decoration: const BoxDecoration(
                  color: Colors.white, shape: BoxShape.circle),
            ),
          SizedBox(width: 6 * m.scale),
          Text(
            isBehindLive
                ? AppLocalizations.of(context).playerGoLive
                : AppLocalizations.of(context).playerLiveBadge,
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 12.5 * m.scale,
              letterSpacing: isBehindLive ? 0.2 : 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

/// The text of the quality chip: `HD · 1280×720 · 60 FPS · 5.1`. Parts the
/// stream doesn't report are left out.
String streamDetailsLabel({
  required String tier,
  required int width,
  required int height,
  required double frameRate,
  required int audioChannels,
  String? audioMime,
}) {
  final parts = <String>[tier];
  if (width > 0 && height > 0) parts.add('$width×$height');
  if (frameRate >= 1) {
    final r = frameRate.roundToDouble();
    // Only a measurement that is a whole number give or take rounding noise
    // shows as one; 29.97 and 23.976 are real broadcast rates and stay.
    parts.add('${(frameRate - r).abs() < 0.01 ? r.toInt() : frameRate.toStringAsFixed(2)} FPS');
  }
  final codec = _audioCodecName(audioMime);
  final audio = switch (audioChannels) {
    <= 0 => null,
    1 => 'MONO',
    2 => 'STEREO',
    6 => '5.1',
    8 => '7.1',
    final n => '$n CH',
  };
  // Sound: codec and layout, e.g. "AC3 5.1"; either alone if only one is known.
  final sound = [if (codec != null) codec, if (audio != null) audio].join(' ');
  if (sound.isNotEmpty) parts.add(sound);
  return parts.join(' · ');
}

String? _audioCodecName(String? mime) {
  if (mime == null) return null;
  final m = mime.toLowerCase();
  if (m.contains('eac3-joc')) return 'ATMOS';
  if (m.contains('eac3')) return 'E-AC3';
  if (m.contains('ac3')) return 'AC3';
  if (m.contains('ac4')) return 'AC4';
  if (m.contains('true-hd') || m.contains('truehd')) return 'TRUEHD';
  if (m.contains('vnd.dts.hd')) return 'DTS-HD';
  if (m.contains('dts')) return 'DTS';
  if (m.contains('mp4a') || m.contains('aac')) return 'AAC';
  if (m.contains('mpeg')) return 'MP3';
  if (m.contains('opus')) return 'OPUS';
  return null;
}

/// What the controls layout hands the themed banner: the stream details.
class _BannerExtras extends InheritedWidget {
  const _BannerExtras({required this.qualityLabel, required super.child});

  final String? qualityLabel;

  static _BannerExtras? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BannerExtras>();

  @override
  bool updateShouldNotify(_BannerExtras old) => old.qualityLabel != qualityLabel;
}

/// The stream-details chip in the look's own colours.
class _BannerChip extends StatelessWidget {
  const _BannerChip(
      {required this.label, required this.look, required this.size});

  final String label;
  final GuideStyle look;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: AppLocalizations.of(context).playerStreamDetails(label),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(look.cellRadius > 0 ? 6 : 4),
          border: Border.all(color: look.headerText.withValues(alpha: 0.6)),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            color: look.headerText,
            fontWeight: FontWeight.w700,
            fontSize: size - 1.5,
            letterSpacing: 0.8,
          ),
        ),
      ),
    );
  }
}

class _QualityChip extends StatelessWidget {
  const _QualityChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final m = PlayerMetrics.of(context);
    return Semantics(
      label: AppLocalizations.of(context).playerStreamDetails(label),
      child: Container(
      padding: EdgeInsets.symmetric(
          horizontal: 10 * m.scale, vertical: 5 * m.scale),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          fontSize: 11.5 * m.scale,
          letterSpacing: 0.8,
        ),
      ),
      ),
    );
  }
}

/// Time of day in the corner, the way a TV's own player shows it. Drawn once,
/// by the player screen: with the controls on TV, or always when the
/// "Always on" clock option is set.
class PlayerClock extends StatefulWidget {
  const PlayerClock({super.key, this.fontSize = 20, this.color});

  final double fontSize;
  final Color? color;

  static String label(BuildContext context) =>
      formatSystemTime(context, DateTime.now());

  static TextStyle style(double fontSize) => TextStyle(
        color: Colors.white,
        fontSize: fontSize,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
        shadows: const [Shadow(blurRadius: 8, color: Colors.black54)],
      );

  @override
  State<PlayerClock> createState() => _ClockState();
}

class _ClockState extends State<PlayerClock> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Tick on the minute boundary, then every minute.
    final now = DateTime.now();
    _timer = Timer(Duration(seconds: 60 - now.second), () {
      if (!mounted) return;
      setState(() {});
      _timer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (mounted) setState(() {});
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      PlayerClock.label(context),
      style: PlayerClock.style(widget.fontSize)
          .copyWith(color: widget.color, shadows: widget.color == null ? null : const []),
    );
  }
}

/// Tells the transport the stream is loading, without threading a flag
/// through every controls widget.
class _Buffering extends InheritedWidget {
  const _Buffering({required this.buffering, required super.child});

  final bool buffering;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Buffering>()?.buffering ??
      false;

  @override
  bool updateShouldNotify(_Buffering old) => buffering != old.buffering;
}

/// The dark backdrop behind the player's controls, strengthened or thinned by
/// Settings → Appearance → Player Transparency.
class _Scrim extends ConsumerWidget {
  const _Scrim(this.alphas, this.stops);

  final List<double> alphas;
  final List<double> stops;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(overlayOpacityProvider);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            for (final a in alphas)
              Colors.black.withValues(alpha: scrimAlpha(mode, a)),
          ],
          stops: stops,
        ),
      ),
    );
  }
}
