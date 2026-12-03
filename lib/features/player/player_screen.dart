import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:open_iptv/shared/widgets/static_noise.dart';
import 'package:open_iptv/shared/widgets/terminal_loading.dart';
import 'package:open_iptv/shared/theme/guide_style.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:open_iptv/core/services/image_quality.dart';
import 'package:open_iptv/shared/utils/motion.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/models/episode.dart';
import 'package:open_iptv/core/models/source.dart';
import 'package:open_iptv/core/parsers/xtream_client.dart';
import 'package:open_iptv/core/services/image_cache_manager.dart';
import 'package:open_iptv/core/services/parental_service.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/core/providers/channel_providers.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/services/epg_service.dart';
import 'package:open_iptv/core/services/native_video_player.dart';
import 'package:open_iptv/core/services/now_playing_service.dart';
import 'package:open_iptv/core/services/playback_service.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/features/player/channel_switcher.dart';
import 'package:open_iptv/features/player/multi_view.dart';
import 'package:open_iptv/core/services/cast_service.dart';
import 'package:open_iptv/features/player/cast_ui.dart';
import 'package:open_iptv/features/player/player_controls.dart';
import 'package:open_iptv/features/player/player_ui.dart';
import 'package:open_iptv/features/player/stream_watchdog.dart';
import 'package:open_iptv/shared/utils/display_name.dart';
import 'package:open_iptv/shared/utils/format.dart';
import 'package:open_iptv/shared/utils/browser_fullscreen.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:open_iptv/core/services/video_layer_mode.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/shared/widgets/video_surface.dart';
import 'package:open_iptv/ui/platform_helper.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.streamUrl,
    required this.title,
    this.contentId,
    this.contentType,
    this.resumePosition,
    this.confirmResume = true,
    this.seriesId,
    this.continuePlaying = false,
    this.handBackTo,
  });

  final String streamUrl;
  final String title;
  final String? contentId;
  final String? contentType;
  final Duration? resumePosition;
  // False when the caller's own button already was the choice ("Resume
  // from 0:18") — asking "Resume watching?" again would be redundant. True
  // for implicit resumes (tapping an in-progress episode), where the dialog
  // is the only way to start over.
  final bool confirmResume;
  // Only set for episodes — used to load the next episode on completion.
  final String? seriesId;

  /// [streamUrl] is already playing on the shared player (the TV guide's
  /// preview): carry on with it rather than opening it again.
  final bool continuePlaying;

  /// Leaving hands the live stream back to this owner (the TV guide's
  /// preview) instead of stopping it.
  final Object? handBackTo;

  /// How many player screens exist (a channel switch briefly has two):
  /// above zero, something is being watched — e.g. the update prompt waits.
  static int openCount = 0;

  /// Mirrors [openCount] for widgets that need to react to a player opening
  /// or closing (the browser guide hides itself under a full-screen player).
  static final ValueNotifier<int> openNotifier = ValueNotifier(0);
  static void _announceOpen() {
    // Not while the widget tree is locked (dispose runs inside a build).
    Future.microtask(() => openNotifier.value = openCount);
  }

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  late final PlaybackService _playbackService;
  bool _textureReady = false;
  bool _controlsVisible = true;
  Timer? _hideTimer;
  // Wraps the PlayerControls overlay so the hide-timer can check whether the
  // D-pad cursor is still somewhere inside it (ExcludeFocus below evicts any
  // focus inside once controls are hidden, handing focus back to the root
  // Focus so channel-up/down and the reveal-on-select key handler keep
  // working while the overlay is gone).
  final FocusNode _controlsFocusNode = FocusNode(
      debugLabel: 'PlayerControls',
      canRequestFocus: false,
      skipTraversal: true);
  // Focus lands here whenever the controls are revealed, so the D-pad can
  // navigate the overlay immediately without an extra "warm-up" press.
  final FocusNode _playPauseFocusNode = FocusNode(debugLabel: 'PlayPause');
  // Fallback target for the edge-aware Up/Left override below — Flutter's
  // own directional traversal has no good candidate directly above the
  // centered play/pause button, nor to the left of the CC button past the
  // (non-focusable) title text, so either press would otherwise silently do
  // nothing instead of reaching the screen-edge Back button.
  final FocusNode _backFocusNode = FocusNode(debugLabel: 'PlayerBack');
  // The screen's own surface, held while controls are hidden. ExcludeFocus
  // evicting a focused control doesn't reliably land focus back here on its
  // own (Flutter's default unfocus disposition can hand it to an outer
  // FocusScope instead, e.g. the Navigator's), so hiding the controls always
  // explicitly reclaims this node — otherwise a hidden screen's key handler
  // (channel up/down, reveal-on-select) silently stops receiving events.
  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'PlayerRoot');
  bool _resumeDialogShown = false;
  // Start true so the overlay covers corrupt decoder warmup frames.
  bool _isBuffering = true;
  // "Black screen while switching": covers the old picture the moment a
  // channel change starts.
  StreamSubscription<NativeVideoPlayerState>? _stateSub;
  StreamSubscription<NativePlaybackError>? _errorSub;
  StreamSubscription<String>? _noticeSub;
  // Set when the provider says a stream doesn't exist / isn't allowed —
  // shown instead of the generic "Stream unavailable".
  String? _errorMessage;

  // Multi-view (#52): the channel added alongside this one (null = off).
  // While it's on, MultiView owns the screen; this screen keeps running the
  // main player (its watchdog included) for the first tile.
  Channel? _multiAdded;
  final _multiKey = GlobalKey<MultiViewState>();
  // Multi-view removed the first tile: the main player is stopped and must
  // not be "reconnected".
  bool _mainParked = false;
  // True once the provider has refused this stream (see _errorSub). The
  // engine keeps emitting idle, non-buffering state afterwards, which would
  // otherwise read as "recovered" and hide the error overlay immediately.
  bool _playbackFailed = false;
  // Decoded CC/subtitle cue text — the native engine forwards this (Flutter,
  // not ExoPlayer, owns rendering, matching the previous mpv-based setup's
  // subtitle overlay). Empty string means "nothing showing right now".
  String _cueText = '';
  StreamSubscription<String>? _cueSub;
  // Tracks the last non-zero position independently of player state, so that
  // reconnection (which temporarily resets state.position to zero) doesn't
  // corrupt the progress save on dispose.
  Duration _lastKnownPosition = Duration.zero;
  Duration _lastKnownDuration = Duration.zero;

  // Set true once completion has been handled to prevent double-firing
  // (both the completed flag and the position-based fallback can fire).
  bool _completionHandled = false;
  // Set true once we've saved 100% progress on natural completion, so that
  // dispose()'s _saveProgressIfNeeded() doesn't overwrite with a stale value.
  bool _completionSaved = false;

  // Up Next state (episodes only).
  Episode? _nextEpisode;
  bool _showUpNext = false;
  // Set before pushReplacement so dispose() skips stop() and orientation-reset,
  // avoiding races with the new screen's play() on the shared engine.
  bool _navigatingToNext = false;
  // Guards position/duration/completed handling against stale state events
  // that fire before play() has actually started the new media. Without this,
  // the new PlayerScreen picks up the previous episode's end-position and
  // immediately triggers completion (skipping the new episode entirely).
  bool _playbackStarted = false;

  // Auto-recovery: the watchdog notices a stream that should be playing
  // but isn't (buffering, frozen, dropped) and this screen reconnects it.
  // Its patience follows the buffer setting: a bigger buffer takes longer
  // to refill, and reconnecting mid-refill would throw it away.
  late final _watchdog = () {
    final preset = ref.read(playbackServiceProvider).bufferPreset;
    return StreamWatchdog(
        freezeLimit: preset.freezeLimit, connectLimit: preset.connectLimit);
  }();
  Timer? _watchdogTimer;
  bool _reconnecting = false;
  // The watchdog stopped trying (a stream that never played).
  bool _gaveUp = false;
  bool _isRecovering = false;

  // Live pause/rewind. _currentUrl tracks whatever URL is actually open right
  // now (the plain live stream, or a dynamically-built catch-up window) —
  // widget.streamUrl only ever reflects the original live URL, so recovery/
  // reconnect logic must use _currentUrl instead once either tier kicks in.
  late String _currentUrl;
  Channel? _liveChannel;

  // Casting (#32). While [_casting], this screen's item plays on the cast
  // device: the local engine is stopped and CastRemoteView covers the
  // player. Starts when a device connects (or is already connected when
  // the player opens); stopping casting resumes here at the same point.
  late final CastService _cast;
  StreamSubscription<CastStatus>? _castSub;
  bool _casting = false;
  String? _castMessage;
  String? _castSubtitle;
  String? _castImage;
  Source? _liveSource;
  // True once a catch-up-enabled channel has been switched into full DVR
  // scrubbing (real seek bar via _VodControls) by pausing/rewinding.
  bool _liveDvrActive = false;
  static const _dvrWindowDefault = Duration(hours: 1);
  // Non-catch-up channels: local decoder-cache-only pause/rewind, hard-capped —
  // there is no server-side archive to fall back on beyond this.
  static const _maxLocalBuffer = Duration(seconds: 30);
  Duration _liveOffset = Duration.zero;
  DateTime? _livePausedAt;
  bool _isBehindLive = false;

  bool get _isLive =>
      widget.contentType == 'live' || widget.contentType == null;

  // The channel's live stream, at the live edge — no seekable timeline, no
  // progress to track. Also true for a screen opened on catch-up once Go
  // live has switched it to the channel.
  bool get _isPlainLive => _isChannelPlayback && !_liveDvrActive;

  // Channel-based playback (live or catch-up) as opposed to movie/episode
  // VOD — covers both ways a viewer ends up watching catch-up: pausing/
  // rewinding out of live (_enterLiveDvr, starts as 'live'), and picking a
  // specific past programme from the EPG guide directly (epg_panel.dart's
  // _playCatchup, starts as 'catchup'). Both need the same "Go Live"
  // affordance and the same live/catch-up controls switch, so this — not
  // widget.contentType, which never changes after construction — is what
  // drives that UI once _liveDvrActive can flip either way.
  // The error screen has its own buttons (Try again / Channels / Go back);
  // the regular controls would draw over it.
  bool get _playbackGaveUp => _gaveUp || _playbackFailed;
  bool get _showOverlayControls =>
      _controlsVisible && !_playbackGaveUp && !_casting;

  bool get _isChannelPlayback => _isLive || widget.contentType == 'catchup';

  // Captured while mounted and kept current via listenManual, because
  // reading ref from dispose() throws ("Cannot use ref after the widget was
  // disposed") — which previously made the exit-time progress save silently
  // skip, so leaving a movie/episode part-way never saved its position.
  String? _profileId;

  // Locked (parental or manual) content is never added to Continue Watching
  // or Recently Watched, even once the admin PIN opened it. True until
  // [_checkLocked] says otherwise, so nothing is saved by mistake.
  bool _lockedContent = true;

  Future<void> _checkLocked() async {
    final id = widget.contentId;
    if (id == null) return;
    try {
      final prefs = await ref.read(appPreferencesProvider.future);
      final db = _playbackService.db;
      Iterable<String>? categories;
      switch (widget.contentType) {
        case 'movie':
          categories = splitGenres((await db.watchMovieById(id).first)?.genre);
        case 'episode':
          final ep = await db.getEpisodeById(id);
          final show = ep == null ? null : await db.getSeriesById(ep.seriesId);
          if (show != null) categories = splitGenres(show.genre);
        default:
          categories = (await db.getChannelById(id))?.categories;
      }
      _lockedContent =
          categories != null && isLockedContent(categories, prefs);
    } catch (e) {
      debugPrint('[OTV-save] lock check failed: $e');
    }
  }

  @override
  void initState() {
    PlayerScreen.openCount++;
    PlayerScreen._announceOpen();
    super.initState();
    _profileId = ref.read(activeProfileIdProvider);
    ref.listenManual<int>(homeLeaveProvider, (_, __) => _onHomePressed());
    ref.listenManual<String?>(
        activeProfileIdProvider, (_, next) => _profileId = next);
    // Lock to landscape for immersive playback — unless this opens straight
    // onto a cast device, where the phone is just the remote.
    if (!ref.read(castServiceProvider).status.connected) _enterFullscreen();

    _playbackService = ref.read(playbackServiceProvider);
    // Safety net for the zoom's "controls wait" rule: never hold them back
    // (or an error screen) for more than a moment.
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      if (mounted && videoZoomProgress.value < 1) videoZoomProgress.value = 1;
    });
    // Taking over a stream that is already on screen (the guide pane going
    // full screen): no black loading cover and no spinner, the picture just
    // grows (#162).
    if (widget.continuePlaying &&
        _playbackService.nowPlaying.value?.url == widget.streamUrl &&
        _playbackService.lastState.hasVideo) {
      _watchdog.markPlaying();
      _isBuffering = false;
    }
    _playbackService.ensureTexture().then((_) {
      if (mounted) setState(() => _textureReady = true);
    });
    _currentUrl = widget.streamUrl;
    _cast = ref.read(castServiceProvider);
    _castSub = _cast.statusStream.listen(_onCastStatus);
    // Look for cast devices while the player is open so the Cast button
    // can appear (phones / tablets only — a TV is the screen itself).
    if (!PlatformHelper.isTVDevice) unawaited(_cast.startDiscovery());
    // A guide-picked catch-up programme starts life already "in DVR mode"
    // for this channel — there's no separate live-then-rewind transition to
    // flip it on, since this screen was launched straight into catch-up.
    _liveDvrActive = widget.contentType == 'catchup';
    if (_isChannelPlayback && widget.contentId != null) {
      unawaited(_loadLiveChannelInfo());
    }

    // Buffering overlay stays up until the first real frame arrives
    // (state.hasVideo), hiding blocky decoder-warmup artifacts. Also tracks
    // last real position/duration and drives completion + stall detection.
    // A failed stream goes idle rather than buffering, so without this the
    // overlay would hide and leave the last frame on screen with nothing
    // retrying. Permanent HTTP failures show a message right away; anything
    // else reconnects now instead of waiting for the stall timer.
    _noticeSub = NativeVideoPlayer.outputNotices.listen((feature) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      final text = switch (feature) {
        'audioDelay' => l10n.playerNoticeAudioDelay,
        'passthrough' => l10n.playerNoticePassthrough,
        _ => l10n.playerNoticeTunneled,
      };
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));
    });
    _errorSub = _playbackService.errorStream.listen((e) {
      if (!mounted || _casting) return;
      if (e.isPermanent) {
        final l10n = AppLocalizations.of(context);
        setState(() {
          _playbackFailed = true;
          _isRecovering = false;
          _isBuffering = true;
          _errorMessage = e.httpStatus == 401 || e.httpStatus == 403
              ? l10n.playerErrorProviderRefused
              : _isChannelPlayback
                  ? l10n.playerErrorChannelProvider
                  : l10n.playerErrorTitleProvider;
        });
      } else if (!_reconnecting && !_playbackGaveUp) {
        _applyWatchdog(_watchdog.onError(DateTime.now()));
      }
    });
    _stateSub = _playbackService.stateStream.listen((s) {
      if (!mounted || _casting) return;
      if (_playbackFailed) return;
      _runWatchdog();

      // Ignore stale state events until play() has actually started the new
      // media. Without this guard the new PlayerScreen picks up the previous
      // episode's end-position and immediately triggers completion.
      if (!_playbackStarted) return;
      if (!_isPlainLive) {
        if (s.position > Duration.zero) _lastKnownPosition = s.position;
        if (s.duration > Duration.zero) _lastKnownDuration = s.duration;
        if (!_completionHandled) {
          final remaining = _lastKnownDuration - s.position;
          final nearEnd = _lastKnownDuration > Duration.zero &&
              s.position > Duration.zero &&
              remaining.inSeconds <= 3;
          if (s.completed || nearEnd) {
            _completionHandled = true;
            _onPlaybackCompleted();
          }
        }
      }
    });

    // The engine goes quiet when a stream freezes, so the watchdog also runs
    // on a timer rather than only on state updates.
    _watchdogTimer = Timer.periodic(
        const Duration(milliseconds: 500), (_) => _runWatchdog());

    _cueSub = _playbackService.cueStream.listen((text) {
      if (mounted) setState(() => _cueText = text);
    });

    HardwareKeyboard.instance.addHandler(_onAnyKeyEvent);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startPlayback();
    });

    _showControls();
  }

  /// Something else (Android Auto) opened a stream on the shared player.
  bool _takenOver = false;

  // Home / PiP closed: the stream is dead on purpose. Never reconnect.
  bool _stoppedByUser = false;

  void _runWatchdog() {
    if (!mounted || _stoppedByUser || _takenOver || _mainParked) return;
    if (_playbackStarted &&
        !_casting &&
        _playbackService.owner != null &&
        !identical(_playbackService.owner, this)) {
      _onTakenOver();
      return;
    }
    _applyWatchdog(_watchdog.check(
      _playbackService.lastState,
      now: DateTime.now(),
      openCount: _playbackService.openCount,
      live: _isPlainLive,
      active:
          _playbackStarted && !_casting && !_reconnecting && !_playbackGaveUp,
    ));
  }

  void _applyWatchdog(WatchdogAction action) {
    if (!mounted || _stoppedByUser || _casting || _playbackGaveUp) return;
    switch (action) {
      case WatchdogAction.giveUp:
        debugPrint('[OTV-recovery] giving up after ${_watchdog.attempts} '
            'attempts (never played)');
        setState(() {
          _gaveUp = true;
          _isRecovering = false;
          _isBuffering = true;
        });
        return;
      case WatchdogAction.reconnect:
        unawaited(_reconnect());
        return;
      case WatchdogAction.none:
        final loading = _watchdog.loading;
        if (loading != _isBuffering ||
            (!loading && _isRecovering && !_reconnecting)) {
          setState(() {
            _isBuffering = loading;
            if (!loading) _isRecovering = false;
          });
        }
    }
  }

  /// The car (or another screen) now owns the player: stop watching and
  /// reconnecting this screen's stream, and close it without stopping
  /// what's playing now.
  // Home with Picture-in-Picture off: stop playing and close, so nothing
  // carries on behind the home screen.
  void _onHomePressed() {
    if (!mounted || _takenOver || _casting || _navigatingToNext) return;
    debugPrint('[OTV-play] home/PiP closed — stopping');
    // No reconnecting from here on, even if the screen can't close yet.
    _stoppedByUser = true;
    _watchdogTimer?.cancel();
    _saveProgressIfNeeded();
    _playbackService.stop();
    if (!kIsWeb) nowPlayingHandler.stop();
    if (ModalRoute.of(context)?.isCurrent ?? false) context.pop();
  }

  void _onTakenOver() {
    _takenOver = true;
    _watchdogTimer?.cancel();
    // This screen handed over to the next channel / episode itself: the
    // "other" player is its successor — nothing to do, and popping would
    // close the new screen that replaced this one.
    if (_navigatingToNext) return;
    debugPrint('[OTV-play] another player took over — closing this screen');
    _saveProgressIfNeeded();
    // Only ever close this screen, and only while it's the one showing.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      context.pop();
    }
  }

  // Reopens the current stream: live at the live edge, VOD/catch-up where
  // it was.
  Future<void> _reconnect() async {
    if (_reconnecting || _stoppedByUser || !mounted || _casting || _takenOver)
      return;
    if (_playbackService.owner != null &&
        !identical(_playbackService.owner, this)) {
      _onTakenOver();
      return;
    }
    _reconnecting = true;
    setState(() {
      _isRecovering = true;
      _isBuffering = true;
    });
    debugPrint('[OTV-recovery] reconnecting — attempt ${_watchdog.attempts}'
        ' (live=$_isPlainLive, played=${_watchdog.everPlayed})');
    final position = _isPlainLive ? null : _lastKnownPosition;
    try {
      await _playbackService.play(_currentUrl,
          startPosition: position, owner: this);
    } finally {
      _reconnecting = false;
    }
    if (_isPlainLive && _liveOffset > Duration.zero) {
      // Reconnecting a plain live stream always lands back at the live edge —
      // any local-buffer rewind offset no longer applies.
      _liveOffset = Duration.zero;
      _livePausedAt = null;
      if (mounted) setState(() => _isBehindLive = false);
    }
  }

  // Best-effort — only needed to know whether this channel supports catch-up
  // and to have credentials on hand if the user pauses/rewinds. A failure
  // just leaves the channel treated as non-catch-up (local buffer only).
  Future<void> _loadLiveChannelInfo() async {
    final id = widget.contentId;
    if (id == null) return;
    try {
      final channel = await _playbackService.db.getChannelById(id);
      if (!mounted || channel == null) return;
      Source? source;
      if (channel.hasCatchup) {
        source = await _playbackService.db.getSourceById(channel.sourceId);
      }
      if (!mounted) return;
      setState(() {
        _liveChannel = channel;
        _liveSource = source;
      });
    } catch (_) {
      // Ignore — falls back to non-catch-up behavior.
    }
  }

  bool get _liveHasCatchup => _liveChannel?.hasCatchup ?? false;

  Future<void> _onLivePlayPause() async {
    if (_liveDvrActive) return; // _VodControls owns play/pause once active.
    if (_liveHasCatchup) {
      await _enterLiveDvr(startPaused: true);
      return;
    }
    final playing = _playbackService.lastState.playWhenReady;
    if (playing) {
      _livePausedAt = DateTime.now();
      await _playbackService.pause();
    } else {
      if (_livePausedAt != null) {
        _liveOffset += DateTime.now().difference(_livePausedAt!);
        _livePausedAt = null;
      }
      if (_liveOffset > _maxLocalBuffer) {
        await _goLiveLocal();
        return;
      }
      await _playbackService.resume();
    }
    // Paused counts as behind live too — the offset only accrues on resume,
    // but "GO LIVE" should be available (and the badge say so) right away.
    if (mounted) {
      setState(() =>
          _isBehindLive = _livePausedAt != null || _liveOffset > Duration.zero);
    }
  }

  Future<void> _onLiveRewind() async {
    if (_liveDvrActive) return;
    final step = Duration(seconds: ref.read(skipSecondsProvider));
    if (_liveHasCatchup) {
      await _enterLiveDvr(initialRewind: step);
      return;
    }
    if (_liveOffset >= _maxLocalBuffer) return;
    await _playbackService.seekRelative(-step);
    _liveOffset = (_liveOffset + step) > _maxLocalBuffer
        ? _maxLocalBuffer
        : _liveOffset + step;
    if (mounted) setState(() => _isBehindLive = true);
  }

  Future<void> _onLiveForward() async {
    if (_liveDvrActive) return;
    if (_liveOffset <= Duration.zero) return;
    final step = Duration(seconds: ref.read(skipSecondsProvider));
    if (_liveOffset <= step) {
      await _goLiveLocal();
      return;
    }
    await _playbackService.seekRelative(step);
    _liveOffset -= step;
    if (mounted) setState(() {});
  }

  // Non-catch-up "jump to live" — just reopens the plain live URL fresh,
  // since there's no server-side archive to resume a stale position from.
  Future<void> _goLiveLocal() async {
    _liveOffset = Duration.zero;
    _livePausedAt = null;
    _currentUrl = widget.streamUrl;
    await _playbackService.play(widget.streamUrl, owner: this);
    if (mounted) setState(() => _isBehindLive = false);
  }

  // Switches a catch-up-enabled live channel into full DVR scrubbing: opens
  // a timeshift window ending at "now" and seeks to the tail of it (minus
  // [initialRewind]), so _VodControls' existing seek bar/skip/pause controls
  // take over from here — no separate scrubbing UI needed.
  Future<void> _enterLiveDvr({
    bool startPaused = false,
    Duration initialRewind = Duration.zero,
  }) async {
    final channel = _liveChannel;
    final source = _liveSource;
    if (channel?.streamId == null ||
        source?.xtreamHost == null ||
        source?.xtreamUsername == null ||
        source?.xtreamPassword == null) {
      return;
    }
    final maxWindow = Duration(days: channel!.catchupDays);
    final window =
        _dvrWindowDefault < maxWindow ? _dvrWindowDefault : maxWindow;
    if (window <= Duration.zero) return;
    final windowStart = DateTime.now().subtract(window);
    final client = XtreamClient.fromSource(source!);
    final url = client.buildCatchupUrl(channel.streamId!, windowStart, window);
    client.dispose();

    _completionHandled = false;
    _playbackStarted = false;
    _currentUrl = url;
    setState(() => _liveDvrActive = true);
    debugPrint('[OTV-dvr] _enterLiveDvr: _liveDvrActive set to true');
    final tail = window - initialRewind;
    // Route the initial seek through play()'s own startPosition handling —
    // it waits for the engine to report a real duration before seeking. A
    // bare seek() called right after play() can silently no-op if the
    // container hasn't been parsed yet, leaving the app's idea of "current
    // position" out of sync with the engine's actual position — every
    // subsequent relative rewind/forward then compounds off that wrong
    // position, which looked like rewind jumping to "random" times.
    await _playbackService.play(
      url,
      startPosition: tail.isNegative ? Duration.zero : tail,
      owner: this,
    );
    _playbackStarted = true;
    if (startPaused) await _playbackService.pause();
  }

  // Exits DVR mode back to true live — used both by the manual "Go Live"
  // button and by auto-snap when playback reaches the tail of the DVR window.
  //
  // widget.streamUrl is only the true live URL for the live-then-rewind
  // entry path; a guide-picked catch-up screen was launched with the
  // catch-up URL as widget.streamUrl, so _liveChannel's own streamUrl
  // (loaded in initState for both entry paths) is the real source of truth.
  Future<void> _goLive() async {
    _completionHandled = false;
    _playbackStarted = false;
    final liveUrl = _liveChannel?.streamUrl ?? widget.streamUrl;
    _currentUrl = liveUrl;
    setState(() => _liveDvrActive = false);
    debugPrint('[OTV-dvr] _goLive: _liveDvrActive set to false');
    await _playbackService.play(liveUrl, owner: this);
    _playbackStarted = true;
  }

  // Classic-cable-box channel up/down, driven by the D-pad/remote (see
  // _handleKeyEvent below). Re-tunes by pushReplacement-ing a fresh
  // PlayerScreen for the neighboring channel in allChannelsProvider's
  // order — the same shared-engine hand-off pattern catch-up uses, so it
  // needs the same markTransitioning() guard against this screen's dispose()
  // undoing the new screen's just-started playback.
  Future<void> _changeChannel(int delta) async {
    final channel = _liveChannel;
    if (channel == null) return;
    final channels = ref.read(allChannelsProvider).value;
    if (channels == null || channels.isEmpty) return;
    final index = channels.indexWhere((c) => c.id == channel.id);
    if (index == -1) return;
    final next = channels[
        ((index + delta) % channels.length + channels.length) %
            channels.length];
    if (next.id == channel.id) return;
    _tuneTo(next);
  }

  void _tuneTo(Channel next) {
    if (next.id == widget.contentId && !_liveDvrActive) return;
    _playbackService.markTransitioning();
    _navigatingToNext = true;
    _watchdogTimer?.cancel();
    context.pushReplacement('/player', extra: {
      'streamUrl': next.streamUrl,
      'title': next.name,
      'contentType': 'live',
      'contentId': next.id,
      if (widget.handBackTo != null) 'handBackTo': widget.handBackTo,
    });
  }

  // Multi-view: pick a channel to watch alongside this one.
  Future<void> _addChannel() async {
    final id = widget.contentId;
    if (_liveChannel == null || id == null) return;
    _hideTimer?.cancel();
    ref.read(playerOverlayOpenProvider.notifier).state = true;
    final picked = await showChannelSwitcher(context, id);
    ref.read(playerOverlayOpenProvider.notifier).state =
        picked != null && picked.id != id; // true if multi-view starts
    if (!mounted) return;
    if (picked == null || picked.id == id) {
      _showControls();
      return;
    }
    setState(() {
      _multiAdded = picked;
      _controlsVisible = false;
    });
    // Every tile plays (a paused channel would sit frozen in its tile).
    if (!_playbackService.lastState.playWhenReady) {
      unawaited(_playbackService.resume());
    }
  }

  // Multi-view swapped (or restarted) the channel on the main player.
  void _playOnMain(Channel channel) {
    _watchdog.reset();
    setState(() {
      _liveChannel = channel;
      _currentUrl = channel.streamUrl;
      _mainParked = false;
      _gaveUp = false;
      _playbackFailed = false;
      _errorMessage = null;
      _isBuffering = true;
    });
    unawaited(_playbackService.play(channel.streamUrl, owner: this));
  }

  void _parkMain() {
    _mainParked = true;
    unawaited(_playbackService.stop());
  }

  // Back (or Full screen) in multi-view: [channel] plays full screen.
  void _leaveMultiView(Channel channel, {required bool onMainPlayer}) {
    setState(() => _multiAdded = null);
    ref.read(playerOverlayOpenProvider.notifier).state = false;
    if (channel.id != widget.contentId) {
      _tuneTo(channel);
      return;
    }
    // This screen's own channel: carry on (restarting it if multi-view had
    // stopped or swapped it).
    if (!onMainPlayer || _mainParked || _currentUrl != channel.streamUrl) {
      _playOnMain(channel);
    }
  }

  // Slides in the channel list over the video; picking one tunes to it.
  Future<void> _openChannels() async {
    final id = widget.contentId;
    if (!_isChannelPlayback || id == null) return;
    _hideTimer?.cancel();
    // Mark that a transient overlay is open so pushPipAvailability()
    // suppresses the native PiP prompt — we don't want Home to shrink
    // the channel switcher into a tiny window.
    ref.read(playerOverlayOpenProvider.notifier).state = true;
    try {
      final picked = await showChannelSwitcher(context, id);
      if (!mounted) return;
      if (picked != null) {
        _tuneTo(picked);
      } else if (!_playbackGaveUp) {
        _showControls();
      }
      // (On the error screen, closing the list hands focus back to its own
      // Channels button — route pop restores it.)
    } finally {
      ref.read(playerOverlayOpenProvider.notifier).state = false;
    }
  }

  bool _muted = false;

  /// The keys a video player has in a browser or desktop window: Space / K
  /// pause and play, J / L (and Left / Right on a movie or episode with
  /// nothing focused) skip 10 seconds, M mutes, F toggles full screen.
  bool _handleWebKey(LogicalKeyboardKey key, FocusNode node) {
    Future<void> skip(bool forward) async {
      if (_isPlainLive) {
        await (forward ? _onLiveForward() : _onLiveRewind());
      } else {
        const step = Duration(seconds: 10);
        await _playbackService.seekRelative(forward ? step : -step);
      }
    }

    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.keyK) {
      unawaited(_isPlainLive
          ? _onLivePlayPause()
          : _playbackService.togglePlayPause());
    } else if (key == LogicalKeyboardKey.keyJ ||
        key == LogicalKeyboardKey.keyL ||
        (!_isChannelPlayback &&
            node.hasPrimaryFocus &&
            (key == LogicalKeyboardKey.arrowLeft ||
                key == LogicalKeyboardKey.arrowRight))) {
      unawaited(skip(key == LogicalKeyboardKey.keyL ||
          key == LogicalKeyboardKey.arrowRight));
    } else if (key == LogicalKeyboardKey.keyM) {
      _muted = !_muted;
      unawaited(_playbackService.setAudible(!_muted));
    } else if (key == LogicalKeyboardKey.keyF) {
      toggleBrowserFullscreen();
    } else {
      return false;
    }
    _showControls();
    return true;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // Multi-view handles its own keys.
    if (_multiAdded != null) return KeyEventResult.ignored;
    final key = event.logicalKey;

    // This only fires while the root Focus itself holds primary focus —
    // i.e. the controls are hidden (ExcludeFocus evicted them) and nothing
    // else claimed the key first. Reveal the overlay and hand focus to it
    // rather than acting on the press directly, matching remote-control
    // convention (press OK to bring up controls, press again to act).
    if (!_controlsVisible &&
        node.hasPrimaryFocus &&
        (key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.gameButtonA)) {
      _showControls();
      return KeyEventResult.handled;
    }

    if (kIsWeb) {
      final handled = _handleWebKey(key, node);
      if (handled) return KeyEventResult.handled;
    }

    // Seeking from the remote while the controls are hidden: the rewind /
    // fast-forward keys always, plus the arrow pair chosen in Settings →
    // Player → Remote Seek Keys (catch-up and movies only: on live TV the
    // arrows change channel and open the list).
    if (node.hasPrimaryFocus && !_isPlainLive && !_playbackGaveUp) {
      final mode = ref.read(seekKeysProvider);
      final back = key == LogicalKeyboardKey.mediaRewind ||
          (mode == 'leftRight' && key == LogicalKeyboardKey.arrowLeft) ||
          (mode == 'upDown' && key == LogicalKeyboardKey.arrowDown);
      final forward = key == LogicalKeyboardKey.mediaFastForward ||
          (mode == 'leftRight' && key == LogicalKeyboardKey.arrowRight) ||
          (mode == 'upDown' && key == LogicalKeyboardKey.arrowUp);
      if (back || forward) {
        final step = Duration(seconds: ref.read(skipSecondsProvider));
        unawaited(_playbackService.seekRelative(back ? -step : step));
        // Show the bar so the jump is visible.
        _showControls();
        return KeyEventResult.handled;
      }
    }

    if (!_isChannelPlayback) return KeyEventResult.ignored;
    // With the controls hidden, Right (or the remote's Guide/Info key)
    // brings up the channel list.
    if (node.hasPrimaryFocus &&
        (key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.guide)) {
      unawaited(_openChannels());
      return KeyEventResult.handled;
    }
    // Dedicated channel-up/down remote buttons always work; the arrow keys
    // only double as channel-up/down when this screen's own surface holds
    // focus directly (not one of the on-screen control buttons) — otherwise
    // they're left alone for normal control-to-control D-pad navigation.
    final isUp = key == LogicalKeyboardKey.channelUp ||
        (key == LogicalKeyboardKey.arrowUp && node.hasPrimaryFocus);
    final isDown = key == LogicalKeyboardKey.channelDown ||
        (key == LogicalKeyboardKey.arrowDown && node.hasPrimaryFocus);
    if (isUp) {
      unawaited(_changeChannel(1));
      return KeyEventResult.handled;
    }
    if (isDown) {
      unawaited(_changeChannel(-1));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // Shows the controls overlay (if hidden), (re)starts the auto-hide
  // countdown, and moves D-pad focus onto the play/pause button so arrow
  // keys can navigate the overlay immediately.
  void _showControls() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _resetHideTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _playPauseFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    PlayerScreen.openCount--;
    PlayerScreen._announceOpen();
    _hideTimer?.cancel();
    _watchdogTimer?.cancel();
    _stateSub?.cancel();
    _errorSub?.cancel();
    _noticeSub?.cancel();
    _cueSub?.cancel();
    _castSub?.cancel();
    if (!PlatformHelper.isTVDevice) unawaited(_cast.stopDiscovery());
    HardwareKeyboard.instance.removeHandler(_onAnyKeyEvent);
    _controlsFocusNode.dispose();
    _playPauseFocusNode.dispose();
    _backFocusNode.dispose();
    _rootFocusNode.dispose();
    // When transitioning to the next episode (pushReplacement from within
    // this same screen) or to a different content type entirely (e.g. an
    // external pushReplacement from the EPG panel into catch-up), skip the
    // orientation/UI reset and stop() so the new screen's landscape lock and
    // just-started playback aren't undone by this dispose() running after
    // the new screen's initState() already took over the shared engine.
    // Always consume the flag (it's set for exactly one hand-over).
    final transitioning = _playbackService.consumeTransitioning();
    final skipTeardown = _navigatingToNext || transitioning;
    if (!skipTeardown) {
      // A TV has no portrait mode at all — restoring one here would
      // letterbox the whole app into a small portrait compat box on every
      // exit from playback.
      if (!PlatformHelper.isTVDevice && !kIsWeb) {
        SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
      }
      if (!kIsWeb) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    // A failed progress save must never block the stop() below — that
    // regressed catch-up playback into running forever in the background
    // (see _profileId's ref-after-dispose note above).
    try {
      if (!_takenOver) _saveProgressIfNeeded();
    } catch (e) {
      debugPrint('[OTV-save] _saveProgressIfNeeded failed: $e');
    }
    // Taken over by the car: the screen closes as usual, but the car's
    // playback must keep going.
    if (!skipTeardown && !_takenOver) {
      final back = widget.handBackTo;
      debugPrint('[OTV-play] closing: handBack=${back != null} '
          'live=$_isPlainLive casting=$_casting failed=$_playbackFailed '
          'parked=$_mainParked');
      if (back != null &&
          (_isPlainLive || widget.contentType == 'catchup') &&
          !_casting &&
          !_playbackFailed &&
          !_mainParked) {
        // Opened from the TV guide's preview: the channel (or the catch-up
        // show) keeps playing there.
        _playbackService.adopt(back);
        if (!kIsWeb) nowPlayingHandler.endSession();
      } else {
        _playbackService.stop();
        if (!kIsWeb) nowPlayingHandler.stop();
      }
    }
    super.dispose();
  }

  Future<void> _startPlayback() async {
    // Stamp last-watched time for live channels so Recently Watched updates.
    final profileId = _profileId;
    await _checkLocked();
    if (_isLive &&
        !_lockedContent &&
        widget.contentId != null &&
        profileId != null) {
      unawaited(_playbackService.db
          .updateChannelLastWatched(profileId, widget.contentId!));
    }

    // Show resume dialog if there is a saved position and user didn't
    // explicitly choose "Start Over" (i.e. resumePosition != Duration.zero).
    if (!_isLive &&
        widget.resumePosition != null &&
        widget.resumePosition!.inSeconds > 0 &&
        widget.confirmResume &&
        !_resumeDialogShown) {
      _resumeDialogShown = true;
      if (!mounted) return;
      final resume = await _showResumeDialog(widget.resumePosition!);
      if (!mounted) return;
      // null = tapped outside dialog → exit the player
      if (resume == null) {
        context.pop();
        return;
      }
      _lastKnownPosition = Duration.zero;
      _lastKnownDuration = Duration.zero;
      await _playOrCast(resume ? widget.resumePosition : null);
      _playbackStarted = true;
    } else {
      _lastKnownPosition = Duration.zero;
      _lastKnownDuration = Duration.zero;
      await _playOrCast(widget.resumePosition == Duration.zero
          ? null
          : widget.resumePosition);
      _playbackStarted = true;
    }
    unawaited(_updateNowPlayingMetadata());
  }

  // The title as the user sees it in the app ("Clean Up Names"). Leaves the
  // app's own screens through the media session — notification, lock
  // screen, Android Auto — and the cast receiver, which can't apply the
  // setting themselves, so it's cleaned here.
  String get _shownTitle => _customTitle ?? (ref.read(cleanNamesProvider)
      ? cleanDisplayName(widget.title)
      : widget.title);

  // A channel's own name, when the user gave it one (hold OK → Rename).
  String? get _customTitle => widget.contentType == 'live' &&
          widget.contentId != null
      ? ref.read(channelCustomProvider).names[widget.contentId]
      : null;

  // The channel name for the on-screen controls.
  String get _titleForControls => _customTitle ?? widget.title;

  // Opening while a cast device is connected plays straight there.
  Future<void> _playOrCast(Duration? start) async {
    if (_cast.status.connected) {
      await _startCasting(start);
    } else if (widget.continuePlaying &&
        _playbackService.nowPlaying.value?.url == widget.streamUrl) {
      _playbackService.adopt(this);
    } else {
      await _playbackService.play(widget.streamUrl,
          startPosition: start, owner: this);
    }
  }

  void _onCastStatus(CastStatus s) {
    if (!mounted) return;
    if (s.connected && !_casting && _playbackStarted) {
      // A device just connected: hand over at the current point.
      unawaited(_startCasting(_isPlainLive ? null : _lastKnownPosition));
    } else if (_casting &&
        !s.connected &&
        s.session != CastSessionState.connecting) {
      // Casting stopped (here, from the notification, or the TV): carry on
      // on this device where the TV left off.
      _stopCasting(resumeAt: _isPlainLive ? null : _lastKnownPosition);
    } else if (_casting && !_isPlainLive && s.position > Duration.zero) {
      // Keep progress current so Continue Watching is right.
      _lastKnownPosition = s.position;
      if (s.duration > Duration.zero) _lastKnownDuration = s.duration;
    }
    if (_casting &&
        _castMessage == null &&
        s.playerState == CastPlayerState.idle &&
        s.idleReason == 'error') {
      setState(() => _castMessage = _castFailedMessage(s));
    }
  }

  String _castFailedMessage(CastStatus s) {
    final l10n = AppLocalizations.of(context);
    final device = s.device ?? l10n.castThisDevice;
    return _isChannelPlayback
        ? l10n.castFailedChannel(device)
        : l10n.castFailedTitle(device);
  }

  Future<void> _startCasting(Duration? start) async {
    setState(() {
      _casting = true;
      _castMessage = null;
      _isBuffering = false;
      _isRecovering = false;
      _controlsVisible = false;
    });
    _hideTimer?.cancel();
    // Free the provider connection first — many accounts allow only one.
    await _playbackService.stop();
    _playbackStarted = true;
    final accepted = await _cast.load(
      streamUrl: _currentUrl,
      title: _shownTitle,
      subtitle: _castSubtitle,
      imageUrl: _castImage,
      live: _isPlainLive,
      start: start,
    );
    if (!mounted || !_casting) return;
    if (accepted == null) {
      setState(() => _castMessage = _castFailedMessage(_cast.status));
    }
  }

  void _enterFullscreen() {
    if (!kIsWeb) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  void _stopCasting({Duration? resumeAt}) {
    _enterFullscreen();
    setState(() {
      _casting = false;
      _castMessage = null;
      _isBuffering = true;
      _gaveUp = false;
      _playbackFailed = false;
    });
    _watchdog.reset();
    unawaited(_playbackService.play(_currentUrl,
        startPosition: resumeAt, owner: this));
    _showControls();
  }

  // Best-effort — a lookup failure must never block or crash playback, so
  // errors here just fall back to the bare title with no artwork/subtitle.
  Future<void> _updateNowPlayingMetadata() async {
    String? artist;
    Uri? artUri;
    try {
      final id = widget.contentId;
      if (id != null) {
        if (_isLive) {
          final channel = await _playbackService.db.getChannelById(id);
          if (channel?.logoUrl != null) {
            artUri = Uri.tryParse(channel!.logoUrl!);
          }
          final programme =
              await ref.read(epgServiceProvider).getCurrentProgramme(id);
          artist = programme?.title;
        } else if (widget.contentType == 'movie') {
          final movie = await _playbackService.db.watchMovieById(id).first;
          if (movie?.posterUrl != null) {
            artUri = Uri.tryParse(movie!.posterUrl!);
          }
        } else if (widget.contentType == 'episode') {
          final episode = await _playbackService.db.getEpisodeById(id);
          if (episode?.stillUrl != null) {
            artUri = Uri.tryParse(episode!.stillUrl!);
          }
        }
      }
    } catch (_) {
      // Ignore — fall back to bare title below.
    }
    if (!mounted) return;
    setState(() {
      _castSubtitle = artist;
      _castImage = artUri?.toString();
    });
    if (!kIsWeb) nowPlayingHandler.setNowPlaying(_shownTitle,
        artist: artist, artUri: artUri);
  }

  // Returns true=resume, false=start over, null=dismissed (tap outside → exit).
  Future<bool?> _showResumeDialog(Duration position) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppLocalizations.of(ctx).playerResumeTitle),
        content: Text(
            AppLocalizations.of(ctx).playerResumeBody(formatClock(position))),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(AppLocalizations.of(ctx).playerStartOver),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(AppLocalizations.of(ctx).playerResume),
          ),
        ],
      ),
    );
  }

  void _saveProgressIfNeeded() {
    if (_isLive) return;
    // Completion already saved 100% — don't overwrite with stale position.
    if (_completionSaved) return;
    final id = widget.contentId;
    if (id == null) return;
    // Use _lastKnownPosition (tracked via the state stream) rather than
    // reading _playbackService.lastState.position directly — the latter can be zero
    // if a reconnection attempt called play() and the seek hasn't
    // completed yet.
    final position = _lastKnownPosition;
    // Prefer the stream-tracked duration; fall back to the last known state.
    final total = _lastKnownDuration > Duration.zero
        ? _lastKnownDuration
        : _playbackService.lastState.duration;
    debugPrint(
        '[OTV-save] type=${widget.contentType} id=$id pos=${position.inSeconds}s total=${total.inSeconds}s');
    final profileId = _profileId;
    if (profileId == null) return;
    _saveProgress(profileId, id, position, total);
  }

  // Dispatches to the movie or episode progress store; other content types
  // (live, catch-up) have no saved progress.
  Future<void> _saveProgress(
      String profileId, String id, Duration position, Duration total) async {
    if (_lockedContent) return;
    if (widget.contentType == 'movie') {
      await _playbackService.saveMovieProgress(profileId, id, position, total);
    } else if (widget.contentType == 'episode') {
      await _playbackService.saveEpisodeProgress(
          profileId, id, position, total);
    }
  }

  Future<void> _onPlaybackCompleted() async {
    if (!mounted) return;
    // Reached the tail of a catch-up DVR window — snap back to true live
    // instead of falling through to the movie/episode/pop logic below.
    if (_liveDvrActive) {
      await _goLive();
      return;
    }
    final id = widget.contentId;
    final total = _lastKnownDuration;

    // Save as fully watched.
    final profileId = _profileId;
    if (id != null && total > Duration.zero && profileId != null) {
      _completionSaved = true;
      await _saveProgress(profileId, id, total, total);
    }
    if (!mounted) return;

    // For episodes: look for the next episode in the series.
    if (widget.contentType == 'episode' && widget.seriesId != null) {
      final episodes = await _playbackService.db
          .getEpisodesForSeries(widget.seriesId!, profileId: profileId);
      final idx = episodes.indexWhere((e) => e.id == id);
      if (idx >= 0 && idx + 1 < episodes.length) {
        if (mounted) {
          setState(() {
            _nextEpisode = episodes[idx + 1];
            _showUpNext = true;
          });
        }
        return;
      }
    }

    // Movies, or last episode of a series: just exit the player.
    if (mounted) context.pop();
  }

  void _playNextEpisode() {
    final ep = _nextEpisode;
    if (ep == null || !mounted) return;
    _navigatingToNext = true;
    context.pushReplacement('/player', extra: {
      'streamUrl': ep.streamUrl,
      'title': '${ep.episodeLabel} – ${ep.displayTitle}',
      'contentId': ep.id,
      'contentType': 'episode',
      'seriesId': ep.seriesId,
      'resumePosition': ep.isInProgress ? ep.watchedDuration : null,
    });
  }

  void _resetHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(Duration(seconds: ref.read(panelTimeoutProvider)), () {
      if (!mounted) return;
      // The mouse is resting on a button or the seek bar: keep the controls.
      if (kIsWeb && playerControlsHover.value > 0) {
        _resetHideTimer();
        return;
      }
      // A sheet or the channel list is open on top: hiding now would pull
      // focus out of it (the TV remote would lose its place). Wait.
      if (ModalRoute.of(context)?.isCurrent == false) {
        _resetHideTimer();
        return;
      }
      // Like mainstream players, keep the controls up while paused (the
      // user is likely about to act on them); re-check until playback
      // resumes, then hide as normal.
      if (!_playbackService.lastState.playWhenReady && !_isBuffering) {
        _resetHideTimer();
        return;
      }
      _hideControls();
    });
  }

  // Arrow-key focus traversal within the controls is handled by Flutter's
  // default focus shortcuts, not by anything in this screen's own key
  // handlers — so it would otherwise never reset the hide countdown. This
  // raw, non-consuming hook sees every key press regardless of who ends up
  // handling it, which is what actually lets D-pad navigation count as
  // "still active" without keeping the controls up forever just because
  // some button happens to still have focus.
  bool _onAnyKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent && _controlsVisible) {
      _resetHideTimer();
    }
    return false;
  }

  void _hideControls() {
    setState(() => _controlsVisible = false);
    // The error screen owns focus (Try again / Channels / Go back); taking
    // it back to the surface would strand a TV remote.
    if (!_playbackGaveUp) _rootFocusNode.requestFocus();
  }

  // Browser and desktop app: a mouse moving anywhere in the window brings
  // the controls up; they stay while it rests on a button or the seek bar
  // and go after the usual timeout once it is still elsewhere. A mouse click
  // never hides them (touch still toggles).
  PointerDeviceKind _lastPointer = PointerDeviceKind.touch;

  Widget _wrapMouse(Widget child) {
    if (!kIsWeb) return child;
    return MouseRegion(
      cursor: _controlsVisible
          ? MouseCursor.defer
          : SystemMouseCursors.none,
      onHover: (_) => _revealForMouse(),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          _lastPointer = e.kind;
          if (e.kind == PointerDeviceKind.mouse) _revealForMouse();
        },
        child: child,
      ),
    );
  }

  void _revealForMouse() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    // No focus grab here: the mouse has no use for the play button's focus.
    _resetHideTimer();
  }

  void _onTap() {
    if (kIsWeb && _lastPointer == PointerDeviceKind.mouse) {
      _revealForMouse();
      return;
    }
    if (_controlsVisible) {
      _hideTimer?.cancel();
      _hideControls();
    } else {
      _showControls();
    }
  }

  Widget _buildVideoSurface() {
    if (!_textureReady) return const SizedBox.shrink();
    return VideoSurface(
      textureId: _playbackService.textureId,
      stateStream: _playbackService.stateStream,
      initialAspectRatio: _playbackService.lastState.aspectRatio,
      fit: ref.watch(videoFitProvider),
      useLayer: _useLayer,
    );
  }

  // TVs show the main player's picture on a real video layer (#162).
  bool get _useLayer =>
      videoLayerActive && PlatformHelper.isTV(context) && !_casting && !ref.read(pipActiveProvider);

  Widget _buildCueOverlay({bool liftForControls = true}) {
    if (_cueText.isEmpty) return const SizedBox.shrink();
    // Lifted clear of the controls' bottom panel while it's showing.
    return AnimatedPositioned(
      duration: motionDuration(const Duration(milliseconds: 250)),
      curve: Curves.easeOut,
      left: 24,
      right: 24,
      bottom: liftForControls && _controlsVisible ? 180 : 24,
      child: IgnorePointer(
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            color: Colors.black54,
            child: Text(
              _cueText,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 20),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final castAvailable = ref.watch(
        castStatusProvider.select((a) => a.value?.available ?? false));
    final inPip = ref.watch(pipActiveProvider);
    final added = _multiAdded;
    final main = _liveChannel;
    if (added != null && main != null && !inPip) {
      return PopScope(
        // Back leaves multi-view: the highlighted channel full screen.
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _multiKey.currentState?.leave();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: MultiView(
            key: _multiKey,
            playbackService: _playbackService,
            mainChannel: main,
            firstAdded: added,
            mainLoading: _isBuffering && !_playbackGaveUp,
            mainMessage: _playbackGaveUp
                ? (_errorMessage ??
                    AppLocalizations.of(context).playerChannelUnavailableNow)
                : null,
            onSwapMain: _playOnMain,
            onRemoveMain: _parkMain,
            onLeave: _leaveMultiView,
          ),
        ),
      );
    }
    if (inPip) {
      // Bare video surface only — no controls/overlays fit the tiny PiP window.
      return Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _buildVideoSurface(),
            _buildCueOverlay(liftForControls: false),
          ],
        ),
      );
    }
    // Back with the controls showing hides them; Back again leaves.
    return PopScope(
      canPop: !_controlsVisible || _casting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _hideTimer?.cancel();
        _hideControls();
      },
      child: Scaffold(
        backgroundColor: _useLayer ? Colors.transparent : Colors.black,
        body: Focus(
          focusNode: _rootFocusNode,
          autofocus: true,
          // Held only by explicit request (controls hidden). As a traversal
          // candidate its screen-sized rect sits "right of" / "below" any
          // button, so D-pad moves could land on it — an invisible focus from
          // which Up/Down change channel.
          skipTraversal: true,
          onKeyEvent: _handleKeyEvent,
          child: _wrapMouse(Semantics(
            button: true,
            label: AppLocalizations.of(context).playerVideoSemantics,
            hint: AppLocalizations.of(context).playerVideoSemanticsHint,
            child: GestureDetector(
            onTap: _onTap,
            // Swipe left (from anywhere) for the channel list on Live TV.
            onHorizontalDragEnd: _isChannelPlayback
                ? (d) {
                    if ((d.primaryVelocity ?? 0) < -400) {
                      unawaited(_openChannels());
                    }
                  }
                : null,
            behavior: HitTestBehavior.opaque,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _buildVideoSurface(),
                // Everything but the picture fades in with the zoom out of
                // the guide's pane (#162).
                ZoomFade(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                _buildCueOverlay(),
                // Retro Cable: fake static while a channel tunes in.
                if (_isBuffering &&
                    !_watchdog.everPlayed &&
                    !_playbackGaveUp &&
                    Theme.of(context).extension<GuideStyle>()?.retroFlair ==
                        true)
                  const IgnorePointer(child: StaticNoise()),
                // Terminal green: console output while a channel tunes in.
                if (_isBuffering &&
                    !_watchdog.everPlayed &&
                    !_playbackGaveUp &&
                    Theme.of(context).extension<GuideStyle>()?.ownLoader ==
                        true)
                  IgnorePointer(
                    child: TuningScreen(name: context.displayName(_titleForControls)),
                  ),
                // Buffering / recovery overlay.
                AnimatedOpacity(
                  opacity: _isBuffering ? 1.0 : 0.0,
                  duration: motionDuration(const Duration(milliseconds: 300)),
                  child: IgnorePointer(
                    ignoring: !_isBuffering,
                    child: Container(
                      // Before the first picture: solid, hiding decoder
                      // warm-up. Reconnecting mid-stream: the last frame
                      // stays visible, dimmed.
                      color: _watchdog.everPlayed && !_playbackGaveUp
                          ? Colors.black54
                          : (Theme.of(context)
                                      .extension<GuideStyle>()
                                      ?.retroFlair ==
                                  true
                              ? Colors.transparent
                              : Theme.of(context)
                                          .extension<GuideStyle>()
                                          ?.ownLoader ==
                                      true &&
                                  !_watchdog.everPlayed
                              ? Colors.transparent
                              : Colors.black),
                      child: Center(
                        child: _playbackGaveUp
                            ? _ErrorOverlay(
                                title: _titleForControls,
                                message: _errorMessage,
                                onBack: () => context.pop(),
                                onChannels: _isChannelPlayback &&
                                        widget.contentId != null
                                    ? _openChannels
                                    : null,
                                onRetry: () {
                                  _watchdog.reset();
                                  setState(() {
                                    _gaveUp = false;
                                    _isRecovering = false;
                                    _errorMessage = null;
                                    _playbackFailed = false;
                                  });
                                  _startPlayback();
                                },
                              )
                            : _LoadingView(
                                quiet: !_watchdog.everPlayed &&
                                    Theme.of(context)
                                            .extension<GuideStyle>()
                                            ?.ownLoader ==
                                        true,
                                // The controls already show the title and a
                                // spinner on the play button.
                                visible: !_controlsVisible,
                                title: _titleForControls,
                                status: _isRecovering
                                    ? _watchdog.everPlayed
                                        ? AppLocalizations.of(context)
                                            .playerReconnecting
                                        : AppLocalizations.of(context)
                                            .playerReconnectingAttempt(
                                                _watchdog.attempts,
                                                _watchdog
                                                    .maxAttemptsBeforePlaying)
                                    : null,
                              ),
                      ),
                    ),
                  ),
                ),
                // Controls overlay
                AnimatedOpacity(
                  opacity: _showOverlayControls ? 1.0 : 0.0,
                  duration: motionDuration(const Duration(milliseconds: 250)),
                  child: IgnorePointer(
                    ignoring: !_showOverlayControls,
                    child: ExcludeFocus(
                      excluding: !_showOverlayControls,
                      // Touch presses on the overlay restart the countdown, the
                      // same as D-pad presses do via _onAnyKeyEvent.
                      child: Listener(
                        onPointerDown: (_) {
                          if (_controlsVisible) _resetHideTimer();
                        },
                        child: Focus(
                          focusNode: _controlsFocusNode,
                          child: Actions(
                            actions: {
                              DirectionalFocusIntent:
                                  EdgeAwareDirectionalFocusAction(
                                directions: {
                                  TraversalDirection.up,
                                  TraversalDirection.left,
                                },
                                // TV has no on-screen Back (the remote's
                                // Back key does it) — nothing to move to.
                                onNoMove: () {
                                  if (_backFocusNode.context != null) {
                                    _backFocusNode.requestFocus();
                                  }
                                },
                              ),
                            },
                            child: PlayerControls(
                              title: _shownTitle,
                              handBackTo: widget.handBackTo,
                              contentType: _isChannelPlayback
                                  ? (_liveDvrActive ? 'catchup' : 'live')
                                  : widget.contentType,
                              contentId: widget.contentId,
                              isLive: _isChannelPlayback && !_liveDvrActive,
                              isLiveDvr: _liveDvrActive,
                              onLivePlayPause: _onLivePlayPause,
                              onLiveRewind: _onLiveRewind,
                              onLiveForward: _onLiveForward,
                              onGoLive: _liveDvrActive
                                  ? _goLive
                                  : _goLiveLocal,
                              isBehindLive: _isBehindLive,
                              playPauseFocusNode: _playPauseFocusNode,
                              backFocusNode: _backFocusNode,
                              buffering: _isBuffering && !_playbackGaveUp,
                              onChannels:
                                  _isChannelPlayback && widget.contentId != null
                                      ? _openChannels
                                      : null,
                              // Plain live only (not catch-up), once the
                              // channel is known.
                              onAddChannel: _isPlainLive && _liveChannel != null
                                  ? _addChannel
                                  : null,
                              // Casting is a phone/tablet feature (a TV is
                              // itself the screen), shown once a device is
                              // on the network.
                              onCast:
                                  castAvailable && !PlatformHelper.isTV(context)
                                      ? () => showCastPicker(context)
                                      : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // The one clock (#56): with the controls on TV, or always on
                // when the setting is set. Same spot as the controls' layout.
                if (!_casting)
                  Builder(builder: (context) {
                    final tv = PlatformHelper.isTV(context);
                    final always = ref.watch(playerClockAlwaysProvider);
                    final m = PlayerMetrics.of(context);
                    // A themed look carries the clock in its banner; only
                    // the "Always on" clock stays in the corner.
                    final inBanner =
                        Theme.of(context).extension<GuideStyle>() != null;
                    return Positioned(
                      top: tv ? m.tvEdge * 0.6 : 16,
                      right: tv ? m.tvEdge : 20,
                      child: IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: always ||
                                  (tv && _showOverlayControls && !inBanner)
                              ? 1
                              : 0,
                          duration: motionDuration(const Duration(milliseconds: 250)),
                          child: PlayerClock(fontSize: tv ? 20 : 15),
                        ),
                      ),
                    );
                  }),
                // Up Next banner — shown when an episode finishes and a next one exists.
                if (_showUpNext && _nextEpisode != null)
                  _UpNextBanner(
                    episode: _nextEpisode!,
                    onPlay: _playNextEpisode,
                    onDismiss: () => setState(() => _showUpNext = false),
                  ),
                if (_casting)
                  Positioned.fill(
                    child: CastRemoteView(
                      title: _titleForControls,
                      subtitle: _castSubtitle,
                      isLive: _isPlainLive,
                      message: _castMessage,
                      onBack: () => context.pop(),
                      onChannels: _isChannelPlayback && widget.contentId != null
                          ? _openChannels
                          : null,
                    ),
                  ),
                    ],
                  ),
                ),
              ],
            ),
          ))),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Up Next banner (episodes only)
// ---------------------------------------------------------------------------

class _UpNextBanner extends StatefulWidget {
  const _UpNextBanner({
    required this.episode,
    required this.onPlay,
    required this.onDismiss,
  });

  final Episode episode;
  final VoidCallback onPlay;
  final VoidCallback onDismiss;

  @override
  State<_UpNextBanner> createState() => _UpNextBannerState();
}

class _UpNextBannerState extends State<_UpNextBanner> {
  static const _totalSeconds = 7;
  int _remaining = _totalSeconds;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_remaining <= 1) {
        t.cancel();
        if (mounted) {
          widget.onPlay();
        }
      } else {
        setState(() => _remaining--);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ep = widget.episode;
    final still = ep.stillUrl;
    return Positioned(
      bottom: 32,
      right: 32,
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        elevation: 6,
        child: SizedBox(
          width: 340,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (still != null && still.isNotEmpty)
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: CachedNetworkImage(
                    imageUrl: still,
                    cacheManager: ImageCacheManager(),
                    memCacheWidth: context.imageDecodeWidth(680),
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) =>
                        ColoredBox(color: scheme.surfaceContainerHighest),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(AppLocalizations.of(context).playerUpNext,
                        style: theme.textTheme.labelLarge!
                            .copyWith(color: scheme.primary)),
                    const SizedBox(height: 4),
                    Text(
                      '${ep.episodeLabel} · ${ep.displayTitle}',
                      style: theme.textTheme.titleMedium!
                          .copyWith(fontWeight: FontWeight.w600),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TvActivatable(
                            autofocus: true,
                            onTap: widget.onPlay,
                            builder: (onTap) => FilledButton.icon(
                              onPressed: onTap,
                              style: FilledButton.styleFrom(
                                  shape: const StadiumBorder(),
                                  minimumSize: const Size.fromHeight(44)),
                              icon: SizedBox(
                                width: 26,
                                height: 26,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    CircularProgressIndicator(
                                      value: 1 - _remaining / _totalSeconds,
                                      strokeWidth: 2.2,
                                      color: scheme.onPrimary,
                                      backgroundColor: scheme.onPrimary
                                          .withValues(alpha: 0.3),
                                    ),
                                    Text('$_remaining',
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: scheme.onPrimary)),
                                  ],
                                ),
                              ),
                              label: Text(AppLocalizations.of(context).playerPlayNow),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TvActivatable(
                          onTap: widget.onDismiss,
                          builder: (onTap) => TextButton(
                            onPressed: onTap,
                            child: Text(AppLocalizations.of(context).commonCancel),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------

class _LoadingView extends StatelessWidget {
  const _LoadingView(
      {required this.title,
      this.status,
      this.visible = true,
      this.quiet = false});

  /// The look draws its own tuning screen: no spinner or title here, only a
  /// reconnect status.
  final bool quiet;

  final bool visible;
  final String title;
  // e.g. "Reconnecting… (2 of 5)"; the title alone while first loading.
  final String? status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final look = theme.extension<GuideStyle>();
    if (quiet && look != null) {
      if (status == null) return const SizedBox.shrink();
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black,
          border: Border.all(color: look.nowColor),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(status!,
              style: TextStyle(color: look.titleColor, fontSize: 16)),
        ),
      );
    }
    if (look != null && look.retroFlair) {
      // Over the static: a solid cream name block, like a station card.
      return AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: motionDuration(const Duration(milliseconds: 200)),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: look.channelColumn,
            border: Border.all(color: look.nowColor, width: 3),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    context.displayName(title).toUpperCase(),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: look.channelText,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (status != null)
                    Text(status!,
                        style: TextStyle(
                            color: look.channelText.withValues(alpha: 0.7),
                            fontSize: 16)),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: motionDuration(const Duration(milliseconds: 200)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 52,
            height: 52,
            child: ProgressIndicatorTheme(
              data:
                  ProgressIndicatorTheme.of(context).copyWith(year2023: false),
              child: CircularProgressIndicator(
                strokeWidth: 5,
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 20),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Text(
              context.displayName(title),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium!.copyWith(color: Colors.white),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (status != null) ...[
            const SizedBox(height: 6),
            Text(status!,
                style: theme.textTheme.bodyMedium!
                    .copyWith(color: Colors.white60)),
          ],
        ],
      ),
    );
  }
}

final _outlined = OutlinedButton.styleFrom(
  shape: const StadiumBorder(),
  foregroundColor: Colors.white,
  side: const BorderSide(color: Colors.white38),
);

class _ErrorOverlay extends StatefulWidget {
  const _ErrorOverlay({
    required this.title,
    required this.onRetry,
    required this.onBack,
    this.onChannels,
    this.message,
  });

  final String title;
  final VoidCallback onRetry;
  final VoidCallback onBack;
  // Live TV: pick another channel straight from the error screen.
  final VoidCallback? onChannels;
  // Specific reason when known; otherwise a generic message.
  final String? message;

  @override
  State<_ErrorOverlay> createState() => _ErrorOverlayState();
}

class _ErrorOverlayState extends State<_ErrorOverlay> {
  // The player surface already holds focus, so plain autofocus loses; claim
  // it explicitly so a TV remote lands on Try again.
  final _retryFocus = FocusNode(debugLabel: 'PlayerRetry');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _retryFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _retryFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = theme.colorScheme.error;
    final message = widget.message;
    final title = widget.title;
    final onRetry = widget.onRetry;
    final onBack = widget.onBack;
    final onChannels = widget.onChannels;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: error.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.cloud_off_rounded, color: error, size: 38),
            ),
            const SizedBox(height: 18),
            Text(
              message ?? AppLocalizations.of(context).playerStreamNotPlaying,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge!
                  .copyWith(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              context.displayName(title),
              textAlign: TextAlign.center,
              style:
                  theme.textTheme.bodyMedium!.copyWith(color: Colors.white60),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 24),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              alignment: WrapAlignment.center,
              children: [
                TvActivatable(
                  focusNode: _retryFocus,
                  onTap: onRetry,
                  builder: (onTap) => FilledButton.icon(
                    onPressed: onTap,
                    style: FilledButton.styleFrom(shape: const StadiumBorder()),
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(AppLocalizations.of(context).playerTryAgain),
                  ),
                ),
                if (onChannels != null)
                  TvActivatable(
                    onTap: onChannels,
                    builder: (onTap) => OutlinedButton.icon(
                      onPressed: onTap,
                      style: _outlined,
                      icon: const Icon(Icons.format_list_bulleted_rounded),
                      label: Text(AppLocalizations.of(context).playerChannels),
                    ),
                  ),
                TvActivatable(
                  onTap: onBack,
                  builder: (onTap) => OutlinedButton.icon(
                    onPressed: onTap,
                    style: _outlined,
                    icon: const Icon(Icons.arrow_back_rounded),
                    label: Text(AppLocalizations.of(context).playerGoBack),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
