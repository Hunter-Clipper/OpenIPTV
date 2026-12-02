import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:open_iptv/shared/utils/display_name.dart';
import 'package:open_iptv/shared/widgets/static_noise.dart';
import 'package:open_iptv/shared/widgets/terminal_loading.dart';
import 'package:flutter/scheduler.dart';
import 'package:open_iptv/shared/theme/guide_style.dart';
import 'package:open_iptv/shared/utils/genre_colors.dart';
import 'package:open_iptv/shared/utils/format.dart';
import 'package:open_iptv/core/services/guide_assignment_service.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_iptv/core/services/channel_order.dart';
import 'package:go_router/go_router.dart';
import 'package:open_iptv/shared/utils/motion.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/models/programme.dart';
import 'package:open_iptv/core/providers/channel_providers.dart';
import 'package:open_iptv/core/providers/theme_providers.dart';
import 'package:open_iptv/core/services/epg_service.dart';
import 'package:open_iptv/core/services/native_video_player.dart';
import 'package:open_iptv/core/services/parental_service.dart';
import 'package:open_iptv/core/services/playback_service.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/features/live_tv/catchup_launcher.dart';
import 'package:open_iptv/features/live_tv/category_tools.dart';
import 'package:open_iptv/features/live_tv/channel_list_screen.dart';
import 'package:open_iptv/features/reminders/programme_reminders.dart';
import 'package:open_iptv/features/reminders/reminders_providers.dart';
import 'package:open_iptv/features/live_tv/live_categories.dart';
import 'package:open_iptv/features/player/stream_watchdog.dart';
import 'package:open_iptv/shared/utils/genre_icons.dart';
import 'package:open_iptv/shared/widgets/error_state_view.dart';
import 'package:open_iptv/shared/widgets/marquee_text.dart';
import 'package:open_iptv/shared/widgets/parental_pin_dialog.dart';
import 'package:open_iptv/shared/widgets/skeleton.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:open_iptv/shared/widgets/tv_nav_rail_focus.dart';
import 'package:open_iptv/core/services/video_layer_mode.dart';
import 'package:open_iptv/features/player/player_screen.dart' show PlayerScreen;
import 'package:open_iptv/shared/widgets/video_surface.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';

// ---------------------------------------------------------------------------
// Layout
// ---------------------------------------------------------------------------

const _pxPerMinute = 4.0;
// Loaded once per visit: half an hour back, five and a half ahead.
const _windowBefore = Duration(minutes: 30);
const _windowAfter = Duration(hours: 5, minutes: 30);
const _categoryWidth = 200.0;
// With focus in the guide the column shrinks to its icons (#148).
const _categoryWidthCollapsed = 64.0;
const _channelWidth = 224.0;
const _paneHeight = 164.0;
const _headerHeight = 30.0;
const _rowHeight = 48.0;

// The column's fixed entries, ahead of the playlist's own categories.
const _favorites = '\u0001favorites';
const _recent = '\u0001recent';
const _all = '\u0001all';

/// The half hour [now] falls in: the guide's window hangs off it.
@visibleForTesting
DateTime guideSlot(DateTime now) =>
    DateTime(now.year, now.month, now.day, now.hour, now.minute < 30 ? 0 : 30);

/// The guide window for a clock reading: (start, end).
@visibleForTesting
(DateTime, DateTime) guideWindow(DateTime now) {
  final slot = guideSlot(now);
  return (slot.subtract(_windowBefore), slot.add(_windowAfter));
}

/// Scroll offset after the window moves from [oldStart] to [newStart]: the
/// same moment stays under the same pixel, kept inside the new window.
@visibleForTesting
double guideReanchoredOffset({
  required double offset,
  required DateTime oldStart,
  required DateTime newStart,
  required double maxOffset,
}) {
  final shift = newStart.difference(oldStart).inMinutes * _pxPerMinute;
  return (offset - shift).clamp(0.0, math.max(0.0, maxOffset));
}

typedef _RowKey = ({String channelId, DateTime start, DateTime end});

// One row's programmes, loaded as the row comes into view.
final _rowProgrammesProvider =
    FutureProvider.autoDispose.family<List<Programme>, _RowKey>((ref, k) async {
      ref.watch(guideRevisionProvider); // guide data changed: load again
      return guideRow(await ref
            .read(epgServiceProvider)
            .getProgrammesForChannelInRange(k.channelId, k.start, k.end));
    });

/// A row's programmes as the guide shows them: in order, one at a time.
/// Some providers' guides mix two schedules for a channel (e.g. a show
/// listed 12:00–12:30 *and* 12:12–12:48); drawn as they are, the later
/// cells covered the earlier ones and the row looked chopped up. A
/// programme that starts before the one already kept has ended is left
/// out — except for a couple of minutes' overlap, which only trims it.
@visibleForTesting
List<Programme> guideRow(List<Programme> programmes) {
  const slack = Duration(minutes: 2);
  final sorted = [...programmes]..sort((a, b) => a.start.compareTo(b.start));
  final kept = <Programme>[];
  for (final p in sorted) {
    if (kept.isNotEmpty && p.start.isBefore(kept.last.end.subtract(slack))) {
      continue;
    }
    kept.add(p);
  }
  return kept;
}

/// A stretch of a row the guide has nothing for. Drawn as a muted cell that
/// reads "No guide information", so the row never has a hole in it (and a
/// channel with no guide at all can still be scrolled through time).
class _NoGuide extends Programme {
  const _NoGuide(
      {required super.channelId,
      required super.start,
      required super.end,
      required super.title});
}

final _gapCache = Expando<({DateTime from, DateTime to, String label, List<Programme> rows})>();

/// [programmes] with a [_NoGuide] cell for every gap between [from] and [to].
List<Programme> _withGaps(String channelId, List<Programme> programmes,
    DateTime from, DateTime to, String label) {
  final hit = _gapCache[programmes];
  if (hit != null && hit.from == from && hit.to == to && hit.label == label) {
    return hit.rows;
  }
  const minGap = Duration(minutes: 1);
  final out = <Programme>[];
  var at = from;
  for (final p in programmes) {
    if (p.start.difference(at) >= minGap) {
      out.add(_NoGuide(channelId: channelId, start: at, end: p.start, title: label));
    }
    out.add(p);
    if (p.end.isAfter(at)) at = p.end;
  }
  if (to.difference(at) >= minGap) {
    out.add(_NoGuide(channelId: channelId, start: at, end: to, title: label));
  }
  // An empty list is const and shared: not a key worth remembering.
  if (programmes.isNotEmpty) {
    _gapCache[programmes] = (from: from, to: to, label: label, rows: out);
  }
  return out;
}

Programme? _airing(List<Programme> programmes) =>
    programmes.where((p) => p.isLive).firstOrNull;

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

/// Live TV on a TV: categories on the left, the focused programme and a
/// preview of the channel you picked at the top, and a channel × time guide
/// below. Phones keep the Live TV lists.
class TvGuideScreen extends ConsumerStatefulWidget {
  const TvGuideScreen({super.key});

  // Static bridge so the app shell (nav rail / Back handler) can move
  // focus into this screen's category column without holding a reference.
  static void Function()? requestCategoryFocus;

  /// True while focus is inside the guide (category column or grid): the TV
  /// nav rail shrinks to icons. The column itself shrinks only in the grid.
  static final ValueNotifier<bool> railCompact = ValueNotifier(false);

  /// One pace for every shrink/grow of the rail and category column.
  static const shiftDuration = Duration(milliseconds: 340);
  static const shiftCurve = Curves.easeInOutCubic;
  static void Function()? requestGridFocus;
  static bool Function()? categoryColumnHasFocus;

  /// Hold Back: back to the full-screen player of what's playing in the pane.
  static void Function()? resumeFullScreen;

  @override
  ConsumerState<TvGuideScreen> createState() => _TvGuideScreenState();
}

class _TvGuideScreenState extends ConsumerState<TvGuideScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // The category you were in, for the next visit (this run of the app).
  static String? _rememberedCategory;

  // The window the rows are loaded for. It follows the clock (see
  // [_reanchor]): left alone, a guide kept open for hours ended up with "now"
  // outside it and a timeline with nowhere left to scroll.
  late DateTime _rangeStart;
  late DateTime _rangeEnd;
  // The channel whose row had focus when the window moved; its cell takes
  // focus back once the row has loaded for the new window.
  String? _refocusChannelId;
  final Map<String, List<Programme>> _rowCache = {};
  String? _focusedChannelId;
  // What the guide's lists were last worked out from (see _buildGuide).
  Object? _baseKey;
  Object? _channelsKey;
  List<Channel> _favorites_ = const [];
  List<Channel> _recent_ = const [];
  List<String> _realCategories = const [];
  List<Channel> _channels = const [];
  DateTime? _focusedStart;
  // Where the timeline is heading while it animates.
  double _timeTarget = 0;
  // How far the timeline is scrolled, in pixels; every row follows it.
  late final AnimationController _time;
  double _timelineWidth = 0;
  Timer? _nowTicker;

  String? _focusedCategory;
  String? _shownCategory;
  Timer? _categoryDebounce;
  final Map<String, FocusNode> _categoryNodes = {};
  final _columnNode = FocusNode(
      debugLabel: 'GuideCategories', canRequestFocus: false, skipTraversal: true);
  final _gridNode = FocusNode(
      debugLabel: 'GuideGrid', canRequestFocus: false, skipTraversal: true);
  // The first row's way in: what's on now (or its "No guide" cell).
  final _firstRowNode = FocusNode(debugLabel: 'GuideFirstRow');
  FocusNode? _lastGridFocus;
  // True while focus is inside the guide: the category column shows icons only.
  // In a browser or desktop window the categories start as icons and open
  // on hover or when keyboard focus is in them; on a TV they follow focus.
  bool _collapsed = kIsWeb;
  // A mouse over the narrow category column opens it again (no remote to
  // press Left with).
  bool _hoverCategories = false;
  // The last mouse / trackpad / wheel event anywhere in the guide.
  DateTime _lastPointerAt = DateTime.fromMillisecondsSinceEpoch(0);
  void _onPointer(PointerEvent _) => _lastPointerAt = DateTime.now();
  // The category list is lazy: a category scrolled out of sight has no
  // widget, so its focus node isn't attached and requestFocus does nothing.
  final _categoryScroll = ScrollController();
  List<String> _categoryKeys = const [];
  static const _categoryRowHeight = 42.0;
  bool _initialCategoryFocusDone = false;
  // On a cell with nothing to its left in the row ("No guide"): Left goes
  // straight to the categories.
  bool _exitsLeft = false;

  // ---- Looking back (hold Left at the left edge) ----
  // The default window start at the last anchor; [_rangeStart] sits earlier
  // than this once the guide has been opened up to the past.
  late DateTime _homeStart;
  // How many days of the past can be browsed (the longest catch-up window).
  int _backDays = 3;
  bool _leftIsRepeat = false;
  // Left reached the edge on a fresh press: leave on release, or open up the
  // past if the key is held.
  bool _pendingExit = false;
  bool _holdingLeft = false;

  /// Pixels from the window's start to the default (now) start.
  double get _homeOffset =>
      _homeStart.difference(_rangeStart).inMinutes * _pxPerMinute;

  late final _pane = _PaneModel(ref.read(playbackServiceProvider));

  _RowKey _rowKey(Channel c) =>
      (channelId: c.id, start: _rangeStart, end: _rangeEnd);

  @override
  void initState() {
    super.initState();
    ref.listenManual<int>(homeLeaveProvider, (_, __) => _pane.stopPreview());
    TvGuideScreen.requestCategoryFocus = () {
      if (!mounted) return;
      // Backing out of the guide: next time it opens at the default spot,
      // the current half hour on the left.
      if (_gridNode.hasFocus) _resetToNow();
      _focusCategory(_focusedCategory ?? _shownCategory);
    };
    TvGuideScreen.requestGridFocus = () {
      if (!mounted) return;
      final last = _lastGridFocus;
      if (last != null && last.context != null && last.canRequestFocus) {
        last.requestFocus();
      } else if (_firstRowNode.context != null) {
        _firstRowNode.requestFocus();
      }
    };
    TvGuideScreen.categoryColumnHasFocus = () => _columnNode.hasFocus;
    TvGuideScreen.resumeFullScreen = _resumeFullScreen;
    _pane.onCatchupEnded = _continueAfterCatchup;
    _gridNode.addListener(_syncCollapsed);
    reduceAnimationsSetting.addListener(_onReduceChanged);
    _columnNode.addListener(_syncCollapsed);
    // Opened with the current half hour at the left edge.
    final w = guideWindow(DateTime.now());
    _rangeStart = w.$1;
    _homeStart = w.$1;
    _rangeEnd = w.$2;
    ref.read(appDatabaseProvider).getMaxCatchupDays().then((d) {
      if (mounted) _backDays = d.clamp(1, 7);
    }).catchError((_) {});
    _time = AnimationController.unbounded(
        vsync: this, value: _windowBefore.inMinutes * _pxPerMinute);
    _nowTicker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      // Slides the window along once it is out of date, unless the remote is
      // in the guide (that is left to the next edge press, so the cell you
      // are on never disappears under you).
      if (!_gridNode.hasFocus) _reanchor();
      setState(() {});
    });
    WidgetsBinding.instance.addObserver(this);
    if (_guidePerf) SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  // Dev only (--dart-define=OPENIPTV_GUIDE_PERF=true): frame times in logcat.
  static const _guidePerf = bool.fromEnvironment('OPENIPTV_GUIDE_PERF');
  final List<FrameTiming> _timings = [];
  void _onTimings(List<FrameTiming> t) {
    _timings.addAll(t);
    if (_timings.length < 60) return;
    final build = [for (final f in _timings) f.buildDuration.inMicroseconds / 1000]
      ..sort();
    final raster = [for (final f in _timings) f.rasterDuration.inMicroseconds / 1000]
      ..sort();
    final total = [for (final f in _timings) f.totalSpan.inMicroseconds / 1000]
      ..sort();
    double pct(List<double> l, double p) => l[(l.length * p).floor().clamp(0, l.length - 1)];
    final slow = total.where((x) => x > 33).length;
    debugPrint('[OTV-perf] frames=${total.length} slow(>33ms)=$slow '
        'build p50=${pct(build, .5).toStringAsFixed(1)} p95=${pct(build, .95).toStringAsFixed(1)} max=${build.last.toStringAsFixed(1)} '
        'raster p50=${pct(raster, .5).toStringAsFixed(1)} p95=${pct(raster, .95).toStringAsFixed(1)} '
        'total p95=${pct(total, .95).toStringAsFixed(1)} max=${total.last.toStringAsFixed(1)}');
    _timings.clear();
  }

  /// True once the half hour at the left edge is [by] or more behind now.
  bool _windowOlderThan(Duration by) =>
      guideWindow(DateTime.now()).$1.difference(_homeStart) >= by;

  /// Moves the window to the clock, keeping the same moment under the same
  /// pixel so nothing jumps. Returns whether it moved.
  bool _reanchor({Duration olderThan = const Duration(hours: 2)}) {
    if (!_windowOlderThan(olderThan)) return false;
    final oldStart = _rangeStart;
    final w = guideWindow(DateTime.now());
    // Keeps any stretch of the past the remote has opened up.
    final back = _homeStart.difference(_rangeStart);
    _homeStart = w.$1;
    _rangeStart = w.$1.subtract(back);
    _rangeEnd = w.$2;
    _time.stop();
    _time.value = guideReanchoredOffset(
        offset: _time.value,
        oldStart: oldStart,
        newStart: _rangeStart,
        maxOffset: _maxOffset);
    _lastGridFocus = null;
    if (mounted) setState(() {});
    return true;
  }

  /// Back to the default view: the window on the clock, the current half hour
  /// at the left edge, and the next visit to the grid starting at what's on.
  void _resetToNow() {
    final oldStart = _rangeStart;
    final w = guideWindow(DateTime.now());
    _rangeStart = w.$1;
    _homeStart = w.$1;
    _rangeEnd = w.$2;
    _time.stop();
    _time.value = guideReanchoredOffset(
        offset: _time.value,
        oldStart: oldStart,
        newStart: _rangeStart,
        maxOffset: double.infinity);
    _timeTarget = _windowBefore.inMinutes * _pxPerMinute;
    _time.animateTo(_timeTarget,
        duration: motionDuration(const Duration(milliseconds: 300)),
        curve: Curves.easeOutCubic);
    _lastGridFocus = null;
    _refocusChannelId = null;
    if (mounted) setState(() {});
  }

  /// A key that can't move any further along the timeline: if the window is
  /// out of date, bring it up to now and put focus back on the same channel.
  bool _refreshAtEdge() {
    final id = _focusedChannelId;
    if (!_reanchor(olderThan: const Duration(minutes: 30))) return false;
    _refocusChannelId = id;
    return true;
  }

  void _onReduceChanged() {
    if (mounted) setState(() {});
  }

  void _syncCollapsed() {
    // A dialog or sheet (start over / live) takes focus off the grid: keep
    // the layout as it is instead of expanding the rail and categories.
    if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
      return;
    }
    // The window lost focus (another app or tab came forward): Flutter drops
    // focus altogether. Keep the layout as it was instead of expanding.
    if (FocusManager.instance.primaryFocus == null) return;
    final inGrid = _gridNode.hasFocus;
    TvGuideScreen.railCompact.value = inGrid || _columnNode.hasFocus;
    var collapsed = kIsWeb ? !_columnNode.hasFocus : inGrid;
    // Scrolling the channels can drop focus from a row that left the screen
    // and hand it back to the category last clicked. With a mouse or
    // trackpad that is not a request to open the categories.
    if (kIsWeb &&
        !collapsed &&
        !_hoverCategories &&
        DateTime.now().difference(_lastPointerAt) <
            const Duration(milliseconds: 800)) {
      collapsed = true;
    }
    if (collapsed != _collapsed && mounted) setState(() => _collapsed = collapsed);
  }

  @override
  void dispose() {
    if (_guidePerf) SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _gridNode.removeListener(_syncCollapsed);
    reduceAnimationsSetting.removeListener(_onReduceChanged);
    _columnNode.removeListener(_syncCollapsed);
    TvGuideScreen.requestCategoryFocus = null;
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => TvGuideScreen.railCompact.value = false);
    TvGuideScreen.requestGridFocus = null;
    TvGuideScreen.categoryColumnHasFocus = null;
    TvGuideScreen.resumeFullScreen = null;
    WidgetsBinding.instance.removeObserver(this);
    _nowTicker?.cancel();
    _categoryDebounce?.cancel();
    _time.dispose();
    _pane.dispose();
    for (final n in _categoryNodes.values) {
      n.dispose();
    }
    _categoryScroll.dispose();
    _columnNode.dispose();
    _gridNode.dispose();
    _firstRowNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_gridNode.hasFocus) {
      _reanchor();
    }
    // The preview's stream is let go while the app is out of sight.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _pane.stopPreview();
    }
  }

  // ---- Timeline ----------------------------------------------------------

  double get _maxOffset => math.max(
      0,
      _rangeEnd.difference(_rangeStart).inMinutes * _pxPerMinute -
          _timelineWidth);

  // How far ahead the guide can be scrolled (the guide data rarely goes
  // further; past it the rows are simply empty).
  static const _maxAhead = Duration(days: 7);

  /// Grows the window as the timeline nears its end, so scrolling right
  /// never runs out. Rows reload for the longer window but keep showing
  /// what they had, so focus stays put.
  void _extendFor(double x) {
    final limit = guideWindow(DateTime.now()).$1.add(_maxAhead);
    var grew = false;
    while (_rangeEnd.isBefore(limit) &&
        x + _timelineWidth + 90 * _pxPerMinute >
            _rangeEnd.difference(_rangeStart).inMinutes * _pxPerMinute) {
      _rangeEnd = _rangeEnd.add(const Duration(hours: 6));
      grew = true;
    }
    if (grew && mounted) setState(() {});
  }

  /// Opens the window further into the past as the timeline nears its start
  /// (up to the longest catch-up window). The view stays on the same moment:
  /// the offset moves by what was added. Returns the pixels added.
  double _extendBackFor(double x) {
    final limit = _homeStart.subtract(Duration(days: _backDays));
    var shift = 0.0;
    while (_rangeStart.isAfter(limit) &&
        x + shift < 90 * _pxPerMinute) {
      _rangeStart = _rangeStart.subtract(const Duration(hours: 6));
      shift += 6 * 60 * _pxPerMinute;
    }
    if (shift == 0) return 0;
    _time.stop();
    _time.value += shift;
    _timeTarget += shift;
    if (mounted) setState(() {});
    return shift;
  }

  /// Left in the guide's first moments: a tap goes to the categories on
  /// release, a hold opens up the past. Called as the key goes down, repeats
  /// and comes up.
  KeyEventResult _onGridKey(FocusNode node, KeyEvent e) {
    if (e.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent) {
      _leftIsRepeat = false;
    } else if (e is KeyRepeatEvent) {
      _leftIsRepeat = true;
      if (_pendingExit) {
        _pendingExit = false;
        _holdingLeft = true;
        _extendBackFor(_time.value);
      }
    } else if (e is KeyUpEvent) {
      final leave = _pendingExit;
      _pendingExit = false;
      _holdingLeft = false;
      _leftIsRepeat = false;
      if (leave) _exitToCategories();
    }
    return KeyEventResult.ignored;
  }

  /// The grid has nothing further left. A fresh press waits to see if the
  /// key is held; a key already held on arrival just stops here.
  void _edgeLeft() {
    if (!_leftIsRepeat) _pendingExit = true;
  }

  void _scrollTimeTo(double x) {
    _extendFor(x);
    x += _extendBackFor(x);
    final target = x.clamp(0.0, _maxOffset);
    _timeTarget = target;
    // A muted ticker (the guide covered by another page) never advances an
    // animation: jump, so the timeline can't be left behind the focus.
    if (!mounted || !TickerMode.valuesOf(context).enabled) {
      _time.value = target;
      return;
    }
    // Held key (presses close together): a short linear glide, so the
    // timeline flows instead of restarting an ease on every press.
    final now = DateTime.now();
    final held = _lastScrollAt != null &&
        now.difference(_lastScrollAt!) < const Duration(milliseconds: 260);
    _lastScrollAt = now;
    _time.animateTo(target,
        duration: motionDuration(Duration(milliseconds: held ? 120 : 200)),
        curve: held ? Curves.linear : Curves.easeOutCubic);
  }

  DateTime? _lastScrollAt;

  // A programme cell came into focus: bring its start into view if it isn't.
  // When the remote last moved the timeline on its own (no cell further on).
  DateTime? _manualScrollAt;
  double _manualDx = 0;

  // Up/Down between rows must never move the timeline (the guide used to jolt
  // left or right to the start of whichever programme it landed on). The
  // vertical key marks the focus change that follows so the reveal skips it,
  // and the column the remote is in is remembered (`_pinX`, from the
  // timeline's left edge) so the next Up/Down comes back to the same time.
  DateTime? _verticalMoveAt;
  double? _pinX;

  void _revealTime(double x, double end, {bool gap = false}) {
    final vertical = _verticalMoveAt;
    _verticalMoveAt = null;
    if (vertical != null &&
        DateTime.now().difference(vertical) < const Duration(milliseconds: 400)) {
      return;
    }
    _revealTimeNow(x, end, gap: gap);
    // The column the remote is in: the now line if this programme is airing
    // and now is in view, else where the programme's visible part starts.
    final heading = _time.isAnimating ? _timeTarget : _time.value;
    final nowContent =
        DateTime.now().difference(_rangeStart).inSeconds / 60 * _pxPerMinute;
    final nowInView = nowContent >= heading && nowContent < heading + _timelineWidth;
    _pinX = !gap && nowInView && x <= nowContent && nowContent < end
        ? nowContent - heading
        : math.max(x, heading) - heading + 1;
  }

  void _revealTimeNow(double x, double end, {bool gap = false}) {
    // Putting focus back on the cell you were on (after a key that found no
    // cell to move to) must not pull the timeline back to that cell: that
    // pinned the guide in place at the end of a row.
    final manual = _manualScrollAt;
    if (manual != null &&
        DateTime.now().difference(manual) < const Duration(milliseconds: 500)) {
      final heading = _time.isAnimating ? _timeTarget : _time.value;
      // Only the pull back against the way it was just moved is ignored.
      if (_manualDx > 0 ? x < heading : x > heading) return;
    }
    // Compared with where the timeline is heading, not where it is mid-move.
    final offset = _time.isAnimating ? _timeTarget : _time.value;
    final w = _timelineWidth;
    // A cell that already fills the view (a long gap, a very long show) is
    // where the remote should be: never pull the timeline to its start. A
    // "no guide" gap that shows at all is left where it is, too.
    if (x <= offset && end >= offset + w) return;
    if (gap && end > offset && x < offset + w) return;
    if (x < offset) {
      // Behind the left edge: bring its start to the edge.
      _scrollTimeTo(x);
    } else if (end > offset + w) {
      // Past the right edge: move just far enough to show all of it (or, for
      // a cell wider than the screen, its start), not a whole screen.
      _scrollTimeTo(math.min(x, end - w + 24));
    }
  }

  // ---- Categories --------------------------------------------------------

  FocusNode _categoryNode(String key) => _categoryNodes.putIfAbsent(
      key, () => FocusNode(debugLabel: 'GuideCategory'));

  void _onCategoryFocused(String key) {
    _focusedCategory = key;
    // Scrolling through the list doesn't reload the guide on every step.
    _categoryDebounce?.cancel();
    if (key == _shownCategory) return;
    _categoryDebounce =
        Timer(const Duration(milliseconds: 300), () => _showCategory(key));
  }

  void _showCategory(String key) {
    _categoryDebounce?.cancel();
    if (!mounted || key == _shownCategory) return;
    setState(() {
      _shownCategory = key;
      _rowCache.clear();
      _rememberedCategory = key;
      _lastGridFocus = null;
    });
  }

  Future<void> _openCategory(String key) async {
    if (_isRealCategory(key) &&
        !await ensureCategoryUnlocked(context, ref, key)) {
      return;
    }
    if (!mounted) return;
    // A mouse click doesn't focus the row first. Focus it now: with focus in
    // the guide, swapping the rows below dropped focus onto the first
    // category ("All Channels"), whose focus handler then swapped the guide
    // straight back. Then go into the guide once its new rows are built.
    _focusedCategory = key;
    final node = _categoryNode(key);
    if (node.context != null) node.requestFocus();
    _showCategory(key);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _enterGrid();
    });
  }

  // Right from the column (or OK on a category): into the guide, back to
  // the channel you left there.
  void _enterGrid() {
    void focusGrid() {
      if (!mounted) return;
      final last = _lastGridFocus;
      if (last != null && last.context != null && last.canRequestFocus) {
        last.requestFocus();
      } else if (_firstRowNode.context != null) {
        _firstRowNode.requestFocus();
      }
    }

    final key = _focusedCategory;
    if (key == null || key == _shownCategory) return focusGrid();
    // The guide changes first; its rows exist after the next frame.
    _showCategory(key);
    WidgetsBinding.instance.addPostFrameCallback((_) => focusGrid());
  }

  // Left out of the guide: to the category it's showing.
  void _exitToCategories() {
    // The guide's own moves keep the column out of the search for a moment.
    _columnNode.descendantsAreFocusable = true;
    _focusCategory(_shownCategory);
  }

  // Focuses a category, scrolling it into the lazy list first when it isn't
  // built. Never leaves the user stranded: falls back to any built category,
  // then to the guide's first row.
  void _focusCategory(String? key) {
    // Never pull focus out of a dialog that opened meanwhile (the first-run
    // question about anonymous reports can open just as the categories
    // finish loading): its buttons would stop responding.
    final held = FocusManager.instance.primaryFocus?.context;
    if (held != null && ModalRoute.of(held) is PopupRoute) return;
    void fallback() {
      final built = _categoryNodes.values.where((n) => n.context != null);
      if (built.isNotEmpty) {
        built.first.requestFocus();
      } else if (_firstRowNode.context != null) {
        _firstRowNode.requestFocus();
      }
    }

    if (key == null) return fallback();
    final node = _categoryNode(key);
    if (node.context != null) {
      node.requestFocus();
      return;
    }
    final i = _categoryKeys.indexOf(key);
    if (i < 0 || !_categoryScroll.hasClients) return fallback();
    final pos = _categoryScroll.position;
    final target = i * _categoryRowHeight +
        12 -
        (pos.viewportDimension - _categoryRowHeight) / 2;
    _categoryScroll.jumpTo(target.clamp(0.0, pos.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (node.context != null) {
        node.requestFocus();
      } else {
        fallback();
      }
    });
  }

  static bool _isRealCategory(String key) =>
      key != _favorites && key != _recent && key != _all;

  // ---- Grid --------------------------------------------------------------

  void _onCellFocused(Channel channel, Programme? programme,
      {required bool exitsLeft}) {
    _exitsLeft = exitsLeft;
    _focusedChannelId = channel.id;
    _focusedStart = programme?.start;
    if (_refocusChannelId == channel.id) _refocusChannelId = null;
    // In the guide: no category switch still to come (entering the guide
    // shows the focused category straight away).
    _categoryDebounce?.cancel();
    _lastGridFocus = FocusManager.instance.primaryFocus;
    _pane.show(channel, programme);
  }

  Future<void> _activate(Channel channel, Programme? programme) async {
    await _activateInner(channel, programme);
    if (mounted) _syncCollapsed();
  }

  Future<void> _activateInner(Channel channel, Programme? programme) async {
    // An earlier programme plays from catch-up where the channel has it;
    // anything else (on now, later, no catch-up) plays the channel live.
    final now = DateTime.now();
    if (programme != null &&
        !programme.end.isAfter(now) &&
        channel.hasCatchup) {
      await _playCatchup(channel, programme);
      return;
    }
    if (_pane.playingId == channel.id) {
      // Already playing in the pane: full screen carries on with the same
      // stream, and Back hands it back here.
      // The player's controls wait until the picture has zoomed to full
      // screen (#162).
      if (videoLayerActive) videoZoomProgress.value = 0;
      unawaited(context.push('/player', extra: {
        'streamUrl': channel.streamUrl,
        'title': channel.name,
        'contentType': 'live',
        'contentId': channel.id,
        'continuePlaying': true,
        'handBackTo': _pane,
      }));
    } else {
      // A catch-up channel with a show underway: start over or live?
      await openChannelWithStartChoice(
        context: context,
        ref: ref,
        channel: channel,
        programme: programme,
        handBackTo: _pane,
        beforeCatchup: _pane.stopPreview,
        playLive: () => _pane.startPreview(channel),
      );
    }
  }

  // The catch-up show in the pane is over: play what follows it from
  // catch-up if that is well underway, otherwise live.
  Future<void> _continueAfterCatchup(Channel channel, Programme done) async {
    final db = ref.read(appDatabaseProvider);
    final next = await db.getProgrammeStartingFrom(channel.id, done.end);
    final source = await db.getSourceById(channel.sourceId);
    if (!mounted || !_pane.previewing) return;
    final now = DateTime.now();
    final url = next != null &&
            source != null &&
            channel.hasCatchup &&
            now.difference(next.start) >= const Duration(minutes: 2)
        ? catchupUrlFor(channel, source, next)
        : null;
    if (url != null) {
      _pane.rememberCatchup(url, channel, next!);
      await _pane.service.play(url, owner: _pane);
    } else {
      _pane.startPreview(channel);
    }
  }

  void _resumeFullScreen() {
    if (!mounted || (ModalRoute.of(context)?.isCurrent ?? true) == false) {
      return;
    }
    final url = _pane.service.nowPlaying.value?.url;
    final channel = _pane.playing;
    if (url == null || channel == null) return;
    final cu = _pane.catchup;
    if (videoLayerActive) videoZoomProgress.value = 0;
    unawaited(context.push('/player', extra: {
      'streamUrl': url,
      'title': cu?.programme.title ?? channel.name,
      'contentType': cu != null ? 'catchup' : 'live',
      'contentId': channel.id,
      'continuePlaying': true,
      'handBackTo': _pane,
    }));
  }

  Future<void> _playCatchup(Channel channel, Programme programme) async {
    final source =
        await ref.read(appDatabaseProvider).getSourceById(channel.sourceId);
    if (source == null || !mounted) return;
    _pane.stopPreview();
    await launchCatchup(
      context: context,
      ref: ref,
      channel: channel,
      source: source,
      programme: programme,
      handBackTo: _pane,
      replace: false,
    );
  }

  // ---- Build -------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final channelsAsync = ref.watch(allChannelsProvider);
    final scaffold = Scaffold(
      body: channelsAsync.when(
        loading: () => const SkeletonList(leadingSize: 28),
        error: (e, _) => ErrorStateView(
          message: AppLocalizations.of(context).liveTvLoadError,
          onRetry: () => ref.invalidate(allChannelsProvider),
        ),
        data: _buildGuide,
      ),
    );
    if (!(kIsWeb && videoLayerActive)) return scaffold;
    // In a browser, channel logos can be HTML image elements, and those split
    // the page's drawing into layers: the full-screen player's see-through
    // hole then can't clear the guide drawn underneath, and the guide shows
    // over the video. So the guide steps aside while a player is open; its
    // state is kept, and it comes back when the player closes.
    return ValueListenableBuilder<int>(
      valueListenable: PlayerScreen.openNotifier,
      builder: (context, open, child) {
        final hidden = open > 0;
        if (_wasHidden && !hidden) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) TvGuideScreen.requestGridFocus?.call();
          });
        }
        _wasHidden = hidden;
        // It fades out with the zoom instead of cutting away, and only then
        // leaves the tree's painting (so no image elements remain under it).
        if (!hidden) _guideGone = false;
        if (hidden && reduceMotion) _guideGone = true;
        return Visibility(
          visible: !_guideGone,
          maintainState: true,
          child: AnimatedOpacity(
            opacity: hidden ? 0 : 1,
            duration: motionDuration(TvGuideScreen.shiftDuration * 1.3),
            curve: Curves.easeInOut,
            onEnd: () {
              if (mounted && PlayerScreen.openNotifier.value > 0) {
                setState(() => _guideGone = true);
              }
            },
            child: child!,
          ),
        );
      },
      child: scaffold,
    );
  }

  bool _wasHidden = false;
  bool _guideGone = false;

  Widget _buildGuide(List<Channel> all) {
    _pane.channels = all;
    final profile = ref.watch(activeProfileProvider).value;
    final prefs = ref.watch(appPreferencesProvider).value;
    final unlocked = ref.watch(parentalSessionUnlockedProvider);
    final sortMode = ref.watch(contentSortProvider);
    final az = sortMode == 'az';
    final myOrder = sortMode == 'custom'
        ? ref.watch(channelCustomProvider.select((c) => c.order))
        : const <String>[];
    final isKid = profile?.isKidsProfile ?? false;
    final favIds = (profile?.favoriteChannelIds ?? const <String>[]).toSet();
    bool allowed(Channel c) => !isKid || !c.categories.any(isAdultCategory);

    // These scan the whole catalogue (tens of thousands of channels): worked
    // out again only when what they come from has changed, not on every
    // rebuild (a rebuild took 70-240 ms on the Chromecast).
    final recentRaw = ref.watch(recentChannelsProvider).value;
    final baseKey = (
      identityHashCode(all),
      identityHashCode(profile),
      identityHashCode(recentRaw),
      az,
      identityHashCode(myOrder),
      isKid,
    );
    if (_baseKey != baseKey) {
      _baseKey = baseKey;
      _channelsKey = null;
      _favorites_ = [
        for (final c in all)
          if (favIds.contains(c.id) && allowed(c)) c
      ];
      _recent_ = [
        for (final c in recentRaw ?? const <Channel>[])
          if (allowed(c)) c
      ];
      _realCategories = liveCategories(all,
          hidden: (profile?.hiddenCategories ?? const []).toSet(),
          isKid: isKid,
          az: az,
          order: profile?.categoryOrder ?? const []);
    }
    final favorites = _favorites_;
    final recent = _recent_;
    final realCategories = _realCategories;
    final showFavorites = ref.watch(showFavoritesCategoryProvider);
    final showRecent = ref.watch(showRecentCategoryProvider);
    final showAll = ref.watch(showAllCategoryProvider);
    final categories = [
      if (favorites.isNotEmpty && showFavorites) _favorites,
      if (recent.isNotEmpty && showRecent) _recent,
      if (showAll &&
          !(profile?.hiddenCategories ?? const <String>[]).contains(_all))
        _all,
      ...realCategories,
    ];
    // With everything switched off or hidden, still show something.
    if (categories.isEmpty) categories.add(_all);
    if (_shownCategory == null || !categories.contains(_shownCategory)) {
      _shownCategory = categories.contains(_rememberedCategory)
          ? _rememberedCategory
          : categories.first;
      _focusedCategory = _shownCategory;
    }
    final shown = _shownCategory!;
    _categoryKeys = categories;
    if (!_initialCategoryFocusDone) {
      _initialCategoryFocusDone = true;
      // Browsers keep the categories shut until the mouse or keyboard asks.
      if (!kIsWeb) WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Future.delayed(const Duration(milliseconds: 100), () {
          if (!mounted) return;
          _focusCategory(_focusedCategory ?? _shownCategory);
        });
      });
    }
    bool locked(String key) =>
        _isRealCategory(key) &&
        prefs != null &&
        isCategoryLocked(key, prefs, unlocked);

    List<Channel> sorted(Iterable<Channel> list) {
      final out = list.toList();
      if (az) out.sort((a, b) => a.name.compareTo(b.name));
      if (sortMode == 'custom') return applyChannelOrder(out, myOrder);
      return out;
    }

    if (_channelsKey != (baseKey, shown)) {
      _channelsKey = (baseKey, shown);
      _channels = switch (shown) {
        _favorites => sorted(favorites),
        _recent => recent,
        _all => sorted(all.where(allowed)),
        _ => sorted(all.where((c) => c.categories.contains(shown))),
      };
    }
    final channels = _channels;

    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, outer) {
    // The grid is laid out once at its final width and only revealed by the
    // shrinking column (clip), so the shift never re-lays-out every row on
    // every frame — that was what dropped it below 30 fps on the TV.
    final collapsed =
        _collapsed && !_hoverCategories && !reduceAnimationsSetting.value;
    final gridWidth = math.max(
        0.0,
        outer.maxWidth -
            (collapsed ? _categoryWidthCollapsed : _categoryWidth));
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointer,
      onPointerMove: _onPointer,
      onPointerSignal: _onPointer,
      onPointerPanZoomUpdate: _onPointer,
      child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ---- Category column ----
        MouseRegion(
         onEnter: (_) {
           if (_collapsed && !_hoverCategories) {
             setState(() => _hoverCategories = true);
           }
         },
         onExit: (_) {
           if (_hoverCategories) setState(() => _hoverCategories = false);
         },
         child: AnimatedContainer(
          duration: motionDuration(TvGuideScreen.shiftDuration),
          curve: TvGuideScreen.shiftCurve,
          width: collapsed ? _categoryWidthCollapsed : _categoryWidth,
          clipBehavior: Clip.hardEdge,
          decoration: BoxDecoration(color: theme.colorScheme.surfaceContainerLow),
          child: Focus(
            focusNode: _columnNode,
            canRequestFocus: false,
            skipTraversal: true,
            child: Actions(
              actions: {
                DirectionalFocusIntent: _ColumnDirectionalAction(
                  columnNode: _columnNode,
                  gridNode: _gridNode,
                  onRight: _enterGrid,
                  onLeft: () =>
                      TvNavRailFocus.maybeOf(context)?.requestFocus(),
                ),
              },
              child: ListView.builder(
                controller: _categoryScroll,
                itemExtent: _categoryRowHeight,
                padding: const EdgeInsets.symmetric(vertical: 12),
                itemCount: categories.length,
                // Rows follow their category when one is moved, so the
                // focus ring moves with the focused row.
                findChildIndexCallback: (k) {
                  final i = k is ValueKey<String> ? categories.indexOf(k.value) : -1;
                  return i < 0 ? null : i;
                },
                itemBuilder: (context, i) {
                  final key = categories[i];
                  return _CategoryItem(
                    key: ValueKey(key),
                    focusNode: _categoryNode(key),
                    icon: switch (key) {
                      _favorites => Icons.star_rounded,
                      _recent => Icons.history_rounded,
                      _all => Icons.live_tv_outlined,
                      _ => genreIcon(key, fallback: Icons.folder_outlined),
                    },
                    label: switch (key) {
                      _favorites => AppLocalizations.of(context).liveTvFavorites,
                      _recent =>
                        AppLocalizations.of(context).liveTvRecentlyWatched,
                      _all => AppLocalizations.of(context).liveTvAllChannels,
                      _ => categoryLabel(context, profile, key),
                    },
                    selected: key == shown,
                    locked: locked(key),
                    compact: collapsed,
                    onFocus: () => _onCategoryFocused(key),
                    onTap: () => _openCategory(key),
                    onLongPress: (_isRealCategory(key) || key == _all) && profile != null
                        ? () => showCategoryOptions(
                            context, ref, profile.id, key,
                            label: key == _all
                                ? AppLocalizations.of(context).liveTvAllChannels
                                : null,
                            visible: realCategories)
                        : null,
                  );
                },
              ),
            ),
          ),
         ),
        ),
        // ---- Programme pane + guide ----
        Expanded(
          child: ClipRect(
           child: OverflowBox(
            alignment: Alignment.centerLeft,
            minWidth: gridWidth,
            maxWidth: gridWidth,
            child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: _paneHeight,
                child: _TopPane(
                  model: _pane,
                  rowKey: _rowKey,
                  onOpen: _resumeFullScreen,
                ),
              ),
              _TimeHeader(
                rangeStart: _rangeStart,
                rangeEnd: _rangeEnd,
                time: _time,
              ),
              Expanded(
                child: locked(shown)
                    ? _GuideMessage(
                        icon: Icons.lock_outline_rounded,
                        text: AppLocalizations.of(context).tvGuideCategoryLocked,
                      )
                    : channels.isEmpty
                        ? _GuideMessage(
                            icon: Icons.live_tv_outlined,
                            text: AppLocalizations.of(context).liveTvNoChannels,
                          )
                        : _buildGrid(channels, favIds, profile?.id),
              ),
            ],
          ),
           ),
          ),
        ),
      ],
    ),
    );
    });
  }

  Widget _buildGrid(
      List<Channel> channels, Set<String> favIds, String? profileId) {
    return LayoutBuilder(builder: (context, box) {
      _timelineWidth = math.max(0, box.maxWidth - _channelWidth);
      return Focus(
        focusNode: _gridNode,
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onGridKey,
        child: Actions(
          actions: {
            DirectionalFocusIntent: _GridDirectionalAction(
              gridNode: _gridNode,
              columnNode: _columnNode,
              exitsLeft: () =>
                  _exitsLeft && !_holdingLeft && _time.value <= _homeOffset + 0.5,
              scrollTimeBy: (dx) {
                _manualScrollAt = DateTime.now();
                _manualDx = dx;
                // At the end of the window and it is out of date: slide it.
                if (dx > 0 && _time.value >= _maxOffset - 0.5 && _refreshAtEdge()) {
                  return;
                }
                _scrollTimeTo(_time.value + dx);
              },
              canScrollBack: () =>
                  _time.value > 0.5 &&
                  (_holdingLeft || (_time.value - _homeOffset).abs() > 0.5),
              onExitLeft: _edgeLeft,
              onVerticalMove: () => _verticalMoveAt = DateTime.now(),
              pinX: () => _pinX,
              nowX: () =>
                  DateTime.now().difference(_rangeStart).inSeconds /
                      60 *
                      _pxPerMinute -
                  _time.value,
            ),
          },
          child: Stack(
            children: [
              ListView.builder(
                key: ValueKey(_shownCategory),
                itemCount: channels.length,
                itemExtent: _rowHeight,
                itemBuilder: (context, i) {
                  final channel = channels[i];
                  // Rebuilds when the playing channel changes.
                  return ValueListenableBuilder<String?>(
                    valueListenable: _pane.playingIdNotifier,
                    builder: (context, playingId, _) => _GuideRow(
                    channel: channel,
                    rowKey: _rowKey(channel),
                    playing: playingId == channel.id,
                    number: i + 1,
                    time: _time,
                    entryNode: i == 0 ? _firstRowNode : null,
                    autofocus: _refocusChannelId == null
                        ? i == 0
                        : _refocusChannelId == channel.id,
                    onCellFocused: _onCellFocused,
                    onRevealTime: _revealTime,
                    onActivate: _activate,
                    rowCache: _rowCache,
                    rowVersion: (favIds.contains(channel.id), profileId),
                    focusedStart: () =>
                        _focusedChannelId == channel.id ? _focusedStart : null,
                    onLongPress: profileId == null
                        ? null
                        : (programme) => showChannelOptions(
                            context, ref, channel, profileId,
                            favIds.contains(channel.id),
                            recent: _shownCategory == _recent,
                            programme: programme),
                  ),
                  );
                },
              ),
              _NowLine(rangeStart: _rangeStart, time: _time),
            ],
          ),
        ),
      );
    });
  }
}

// ---------------------------------------------------------------------------
// What the top pane shows: the focused channel and programme, and the
// preview of the channel you picked.
// ---------------------------------------------------------------------------

/// The preview is the app's main player: going full screen carries on with
/// the same stream (no restart), and the player hands it back here on Back
/// (it owns the stream meanwhile). This model is the owner while the pane
/// plays.
class _PaneModel extends ChangeNotifier implements CatchupAware {
  _PaneModel(this.service) {
    service.nowPlaying.addListener(_onNowPlaying);
    _stateSub = service.stateStream.listen((st) {
      if (st.hasVideo != _hasVideo) {
        _hasVideo = st.hasVideo;
        if (!_disposed) notifyListeners();
      }
      _check();
    });
    _errorSub = service.errorStream.listen(_onError);
  }

  /// Changes only when the playing channel does, so guide rows can mark it
  /// without rebuilding on every focus move.
  final playingIdNotifier = ValueNotifier<String?>(null);

  @override
  void notifyListeners() {
    super.notifyListeners();
    final id = playingId;
    if (playingIdNotifier.value != id) playingIdNotifier.value = id;
  }

  final PlaybackService service;

  /// Set by the guide: what plays when a catch-up show in the pane ends.
  Future<void> Function(Channel channel, Programme programme)? onCatchupEnded;
  bool _advancing = false;
  // Right after a switch the engine still reports the old stream's end.
  DateTime _quietUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Channel? channel;
  Programme? programme;
  bool _disposed = false;

  // The preview's own freeze check, like the full-screen player's: a stuck
  // or refused stream reconnects, and a dead one says so instead of
  // staying black.
  StreamWatchdog? _dog;
  Timer? _timer;
  late final StreamSubscription<NativeVideoPlayerState> _stateSub;
  late final StreamSubscription<NativePlaybackError> _errorSub;
  bool _wasPreviewing = false;
  bool _hasVideo = false;

  /// The new stream's first frame is in: until then the texture still holds
  /// the last frame of whatever played before.
  bool get showPicture => previewing && _hasVideo;

  /// The preview that couldn't play, and why.
  ({String channelId, bool denied})? failed;

  /// The preview is (re)connecting.
  bool get loading => previewing && (_dog?.loading ?? true);

  // The full-screen player has the stream (it zooms out of the pane).
  bool _wasHandedOver = false;

  void _onNowPlaying() {
    final now = previewing;
    final handedOver = !now && service.nowPlaying.value != null;
    // Started here, or handed back by the full-screen player: watch it
    // afresh. A stream that comes back already playing needs no loading
    // spinner.
    if (now && !_wasPreviewing) {
      _watch();
      if (_wasHandedOver) _dog?.markPlaying();
    }
    _wasHandedOver = handedOver;
    if (!now) {
      _timer?.cancel();
      _timer = null;
    }
    _wasPreviewing = now;
    notifyListeners();
  }

  void _watch() {
    final preset = service.bufferPreset;
    _dog = StreamWatchdog(
        freezeLimit: preset.freezeLimit, connectLimit: preset.connectLimit);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _check());
  }

  // A catch-up show that has run its course (the stream ends, or dies once
  // the show's scheduled end has passed — it can't go past it).
  bool _catchupOver(({Channel channel, Programme programme}) cu) {
    final s = service.lastState;
    final dur = s.duration > Duration.zero ? s.duration : cu.programme.duration;
    return s.completed ||
        (s.position > Duration.zero &&
            dur - s.position <= const Duration(seconds: 3));
  }

  void _advance(({Channel channel, Programme programme}) cu) {
    final cb = onCatchupEnded;
    if (_advancing || cb == null) return;
    _advancing = true;
    unawaited(cb(cu.channel, cu.programme).whenComplete(() {
      _advancing = false;
      _quietUntil = DateTime.now().add(const Duration(seconds: 6));
    }));
  }

  void _check() {
    final dog = _dog;
    if (!previewing || dog == null) return;
    final cu = catchup;
    if (cu != null &&
        DateTime.now().isAfter(_quietUntil) &&
        _catchupOver(cu)) {
      _advance(cu);
      return;
    }
    final wasLoading = dog.loading;
    _act(dog.check(service.lastState,
        now: DateTime.now(),
        openCount: service.openCount,
        live: catchup == null));
    if (wasLoading != dog.loading && !_disposed) notifyListeners();
  }

  void _onError(NativePlaybackError e) {
    final dog = _dog;
    if (!previewing || dog == null) return;
    if (e.isPermanent) {
      _fail(denied: e.httpStatus == 401 || e.httpStatus == 403);
    } else {
      _act(dog.onError(DateTime.now()));
    }
  }

  void _act(WatchdogAction action) {
    final url = service.nowPlaying.value?.url;
    switch (action) {
      case WatchdogAction.reconnect:
        final cu = catchup;
        if (cu != null && !cu.programme.end.isAfter(DateTime.now())) {
          // Dead after the show's end time: carry on with what follows.
          _advance(cu);
        } else if (url != null) {
          // A catch-up show picks up where it froze; live just reconnects.
          final pos = catchup == null ? null : service.lastState.position;
          unawaited(service.play(url, startPosition: pos, owner: this));
        }
      case WatchdogAction.giveUp:
        _fail(denied: false);
      case WatchdogAction.none:
        break;
    }
  }

  void _fail({required bool denied}) {
    final id = playingId;
    if (id != null) failed = (channelId: id, denied: denied);
    stopPreview();
  }

  // Catch-up shows launched from here, by stream URL — their channel isn't
  // found by URL like a live stream.
  final Map<String, ({Channel channel, Programme programme})> _catchups = {};

  @override
  void rememberCatchup(String url, Channel channel, Programme programme) {
    _catchups[url] = (channel: channel, programme: programme);
  }

  /// The catch-up show playing in the pane, if that's what it is.
  ({Channel channel, Programme programme})? get catchup {
    final url = service.nowPlaying.value?.url;
    return previewing && url != null ? _catchups[url] : null;
  }

  Map<String, Channel> _byUrl = const {};
  List<Channel>? _channels;

  /// The channels the playing stream is looked up in.
  set channels(List<Channel> all) {
    if (identical(all, _channels)) return;
    _channels = all;
    _byUrl = {for (final c in all) c.streamUrl: c};
  }

  bool get previewing => service.nowPlaying.value?.owner == this;

  /// The channel playing in the pane (full screen may have switched it).
  Channel? get playing => !previewing
      ? null
      : _byUrl[service.nowPlaying.value!.url] ?? catchup?.channel;
  String? get playingId => playing?.id;

  void show(Channel c, Programme? p) {
    if (c.id == channel?.id && p == programme) return;
    channel = c;
    programme = p;
    notifyListeners();
  }

  void startPreview(Channel c) {
    failed = null;
    // The texture exists once the player has opened.
    service.play(c.streamUrl, owner: this).then((_) {
      if (!_disposed) notifyListeners();
    });
  }

  void stopPreview() {
    if (previewing) unawaited(service.stop());
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_stateSub.cancel());
    unawaited(_errorSub.cancel());
    service.nowPlaying.removeListener(_onNowPlaying);
    stopPreview();
    super.dispose();
  }
}

class _TopPane extends ConsumerWidget {
  const _TopPane({
    required this.model,
    required this.rowKey,
    required this.onOpen,
  });

  /// Clicking the playing picture opens it full screen.
  final VoidCallback onOpen;
  final _PaneModel model;
  final _RowKey Function(Channel) rowKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        final channel = model.channel;
        // The channel itself is focused: what's on it now.
        final programme = model.programme ??
            (channel == null
                ? null
                : _airing(ref.watch(_rowProgrammesProvider(rowKey(channel)))
                        .value ??
                    const []));
        final service = model.service;
        // While the full-screen player has taken the stream over (it zooms
        // out of this pane and back), the picture stays mounted here so the
        // zoom starts and ends on the pane's own rectangle (#162).
        final handedOver = !model.previewing &&
            service.hasTexture &&
            service.nowPlaying.value != null;
        final previewing = (model.previewing || handedOver) && service.hasTexture;
        final gs = Theme.of(context).extension<GuideStyle>();
        return DecoratedBox(
          decoration: gs == null
              ? const BoxDecoration()
              : BoxDecoration(gradient: gs.headerGradient),
          child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 24, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: model.previewing ? onOpen : null,
                  child: MouseRegion(
                  cursor: model.previewing
                      ? SystemMouseCursors.click
                      : MouseCursor.defer,
                  child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: ColoredBox(
                    color: Colors.black,
                    child: previewing
                        ? Stack(fit: StackFit.expand, children: [
                            // Always mounted while previewing: unmounting it
                            // between channels lets go of the video layer,
                            // which rebuilds the player twice (a flash, a
                            // black gap, a slow switch). The placeholder is
                            // drawn over it instead.
                            VideoSurface(
                              textureId: service.textureId,
                              stateStream: service.stateStream,
                              initialAspectRatio:
                                  service.lastState.aspectRatio,
                              useLayer: videoLayerActive,
                            ),
                            if (!model.showPicture && !handedOver)
                              ColoredBox(
                                color: Colors.black,
                                child: Theme.of(context).extension<GuideStyle>()?.retroFlair == true
                                    ? const StaticNoise()
                                    : Theme.of(context)
                                                .extension<GuideStyle>()
                                                ?.ownLoader ==
                                            true
                                        ? TuningScreen(
                                            name: context.displayName(
                                                model.channel?.name ?? ''))
                                        : const _PreviewPlaceholder(),
                              ),
                            if (!handedOver &&
                                Theme.of(context).extension<GuideStyle>()?.retroFlair != true &&
                                Theme.of(context).extension<GuideStyle>()?.ownLoader != true &&
                                (model.loading || !model.showPicture))
                              const Center(
                                child: SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2.5,
                                      color: Colors.white70),
                                ),
                              ),
                          ])
                        // Nothing to say until a channel is picked, except that
                        // the one that was tried didn't work.
                        : _PreviewPlaceholder(
                            hint: channel != null &&
                                    model.failed?.channelId == channel.id
                                ? (model.failed!.denied
                                    ? AppLocalizations.of(context)
                                        .tvGuideStreamDenied
                                    : AppLocalizations.of(context)
                                        .tvGuideChannelUnavailable)
                                : null,
                          ),
                  ),
                ),
                ),
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: channel == null
                    ? const SizedBox.shrink()
                    : _ProgrammeInfo(channel: channel, programme: programme),
              ),
            ],
          ),
          ),
        );
      },
    );
  }
}

/// The empty black preview: no logo and no instruction (owner's choice),
/// only a note when the channel that was tried could not be played.
class _PreviewPlaceholder extends StatelessWidget {
  const _PreviewPlaceholder({this.hint});

  final String? hint;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (hint != null) _PreviewLabel(text: hint!),
      ],
    );
  }
}

class _PreviewLabel extends StatelessWidget {
  const _PreviewLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Color(0xCC000000), Color(0x00000000)],
          ),
        ),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context)
              .textTheme
              .labelMedium!
              .copyWith(color: Colors.white),
        ),
      ),
    );
  }
}

class _ProgrammeInfo extends StatefulWidget {
  const _ProgrammeInfo({required this.channel, required this.programme});

  final Channel channel;
  final Programme? programme;

  @override
  State<_ProgrammeInfo> createState() => _ProgrammeInfoState();
}

class _ProgrammeInfoState extends State<_ProgrammeInfo> {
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
    final channel = widget.channel;
    final programme = widget.programme;
    final p = programme;
    final name = context.channelName(channel);
    final description = p?.description?.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarqueeText(
          p?.title ?? name,
          style: theme.textTheme.titleLarge!
              .copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        MarqueeText(
          p == null
              ? AppLocalizations.of(context).tvGuideNoInfo
              : '${_hm(context, p.start)} – ${_hm(context, p.end)}  ·  $name',
          style: theme.textTheme.bodyMedium!
              .copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        if (p != null && p.isLive) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: 220,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: p.progressAt(DateTime.now()).clamp(0.0, 1.0),
                minHeight: 3,
              ),
            ),
          ),
        ],
        if (description != null && description.isNotEmpty) ...[
          const SizedBox(height: 8),
          Expanded(
            child: Text(
              description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ],
    );
  }
}

String _hm(BuildContext context, DateTime t) =>
    formatSystemTime(context, t);

class _GuideMessage extends StatelessWidget {
  const _GuideMessage({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(text,
              textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Category column
// ---------------------------------------------------------------------------

class _CategoryItem extends StatelessWidget {
  const _CategoryItem({
    super.key,
    required this.focusNode,
    required this.icon,
    required this.label,
    required this.selected,
    required this.locked,
    required this.compact,
    required this.onFocus,
    required this.onTap,
    this.onLongPress,
  });

  final FocusNode focusNode;
  final IconData icon;
  final String label;
  final bool selected;
  final bool locked;
  // Icon only (focus is in the guide).
  final bool compact;
  final VoidCallback onFocus;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color =
        selected ? theme.colorScheme.primary : theme.colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: _RowFocus(
       builder: (context, focused) => TvFocusable(
        focusNode: focusNode,
        ensureVisibleOnFocus: true,
        borderRadius: BorderRadius.circular(10),
        onFocusChange: (f) {
          if (f) onFocus();
        },
        onTap: onTap,
        onLongPress: onLongPress,
        child: AnimatedContainer(
          duration: motionDuration(TvGuideScreen.shiftDuration),
          curve: TvGuideScreen.shiftCurve,
          height: 40,
          // Icon-only: the same padding that centres the icon in the narrow
          // column, so it glides there instead of jumping.
          padding: EdgeInsets.symmetric(horizontal: compact ? 15 : 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
          ),
          // Selected = accent text plus a thin bar; a tinted fill is kept
          // for focus alone, so the two never look alike.
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: -6,
                top: 8,
                bottom: 8,
                width: 3,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: selected
                          ? theme.colorScheme.primary
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
              Row(
            children: [
              Icon(icon, size: 18, color: color),
              AnimatedContainer(
                duration: motionDuration(TvGuideScreen.shiftDuration),
                curve: TvGuideScreen.shiftCurve,
                width: compact ? 0 : 10,
              ),
              Expanded(
                // The name fades out as the column narrows (and stays
                // laid out, so nothing pops). A long name scrolls while
                // the row is focused.
                child: AnimatedOpacity(
                  duration: motionDuration(TvGuideScreen.shiftDuration),
                  opacity: compact ? 0 : 1,
                  child: MarqueeText(
                    label,
                    active: focused && !compact,
                    style: theme.textTheme.bodyMedium!.copyWith(
                      color: color,
                      fontWeight: selected ? FontWeight.w600 : null,
                    ),
                  ),
                ),
              ),
              if (locked && !compact)
                Icon(Icons.lock_outline_rounded,
                    size: 16, color: theme.colorScheme.onSurfaceVariant),
            ],
          ),
            ],
          ),
        ),
       ),
      ),
    );
  }
}

/// D-pad in the category column: Up/Down stay in the column, Right goes
/// into the guide, Left to the side menu.
class _ColumnDirectionalAction extends Action<DirectionalFocusIntent> {
  _ColumnDirectionalAction({
    required this.columnNode,
    required this.gridNode,
    required this.onRight,
    required this.onLeft,
  });

  final FocusNode columnNode;
  final FocusNode gridNode;
  final VoidCallback onRight;
  final VoidCallback onLeft;

  @override
  Object? invoke(DirectionalFocusIntent intent) {
    switch (intent.direction) {
      case TraversalDirection.right:
        onRight();
      case TraversalDirection.left:
        onLeft();
      case TraversalDirection.up:
      case TraversalDirection.down:
        // At the first/last category the key stops: with the guide left
        // out of the search, focus (and so scrolling) can never reach it.
        final before = primaryFocus;
        if (before == null) break;
        gridNode.descendantsAreFocusable = false;
        try {
          before.focusInDirection(intent.direction);
        } finally {
          scheduleMicrotask(() => gridNode.descendantsAreFocusable = true);
        }
        scheduleMicrotask(() {
          if (!columnNode.hasFocus) before.requestFocus();
        });
    }
    return true;
  }
}

// ---------------------------------------------------------------------------
// Time header and "now" line
// ---------------------------------------------------------------------------

/// "Yesterday", "Today", "Tomorrow", else the date without the year.
String _dayLabel(BuildContext context, DateTime at, DateTime now) {
  final l10n = AppLocalizations.of(context);
  final days = DateTime(at.year, at.month, at.day)
      .difference(DateTime(now.year, now.month, now.day))
      .inDays;
  return switch (days) {
    -1 => l10n.tvGuideYesterday,
    0 => l10n.tvGuideToday,
    1 => l10n.tvGuideTomorrow,
    _ => DateFormat.MMMd(Localizations.localeOf(context).toString()).format(at),
  };
}

class _TimeHeader extends StatelessWidget {
  const _TimeHeader({
    required this.rangeStart,
    required this.rangeEnd,
    required this.time,
  });

  final DateTime rangeStart;
  final DateTime rangeEnd;
  final Animation<double> time;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final gs = theme.extension<GuideStyle>();
    final style = gs == null
        ? theme.textTheme.labelMedium!
            .copyWith(color: theme.colorScheme.onSurfaceVariant)
        : theme.textTheme.labelLarge!.copyWith(
            color: gs.headerText, fontSize: 14, fontWeight: FontWeight.w700);
    final minutes = rangeEnd.difference(rangeStart).inMinutes;
    final now = DateTime.now();
    final loc = MaterialLocalizations.of(context);
    return DecoratedBox(
      decoration: gs == null ? const BoxDecoration() : BoxDecoration(gradient: gs.headerGradient),
      child: SizedBox(
      height: _headerHeight,
      child: Row(
        children: [
          SizedBox(
            width: _channelWidth,
            child: Padding(
              padding: const EdgeInsets.only(left: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: gs == null
                    ? Text(
                        '${loc.formatMediumDate(now)}, ${_hm(context, now)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      )
                    // The day under the strip's left edge, following the
                    // timeline as it is scrolled through midnight.
                    : AnimatedBuilder(
                        animation: time,
                        builder: (context, _) => Text(
                          '${_dayLabel(context, rangeStart.add(Duration(minutes: (time.value / _pxPerMinute).round())), now)} \u25C2',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style,
                        ),
                      ),
              ),
            ),
          ),
          Expanded(
            child: ClipRect(
              // Labels near the screen only, built once and slid along (a
              // week-long window has hundreds of them).
              child: LayoutBuilder(
                builder: (context, box) => _RowCells(
                  time: time,
                  width: box.maxWidth,
                  signature: (rangeStart, gs != null),
                  cells: (cull, memo) {
                    final from = math.max(0, ((cull - box.maxWidth) / _pxPerMinute / 30).floor());
                    final to = math.min(minutes ~/ 30,
                        ((cull + 2 * box.maxWidth) / _pxPerMinute / 30).ceil());
                    return [
                      for (var i = from; i <= to; i++)
                        Positioned(
                          left: i * 30 * _pxPerMinute,
                          top: 0,
                          bottom: 0,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: gs == null
                                ? Text(
                                    _hm(context,
                                        rangeStart.add(Duration(minutes: i * 30))),
                                    style: style,
                                  )
                                // A tick before each time, like the old guides.
                                : Row(mainAxisSize: MainAxisSize.min, children: [
                                    Container(
                                        width: 2,
                                        height: 16,
                                        color: gs.headerText
                                            .withValues(alpha: 0.6)),
                                    const SizedBox(width: 8),
                                    Text(
                                      _hm(context,
                                          rangeStart.add(Duration(minutes: i * 30))),
                                      style: style,
                                    ),
                                  ]),
                          ),
                        ),
                    ];
                  },
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }
}

/// The current time across the guide. A direct Stack child (it's a
/// Positioned — wrapping it throws in release).
class _NowLine extends StatelessWidget {
  const _NowLine({required this.rangeStart, required this.time});

  final DateTime rangeStart;
  final Animation<double> time;

  @override
  Widget build(BuildContext context) {
    final x = DateTime.now().difference(rangeStart).inSeconds /
        60 *
        _pxPerMinute;
    final color = Theme.of(context).colorScheme.primary;
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: time,
          builder: (context, _) {
            final left = _channelWidth + x - time.value;
            if (left < _channelWidth) return const SizedBox.shrink();
            return Stack(children: [
              Positioned(
                left: left,
                top: 0,
                bottom: 0,
                width: 2,
                child: ColoredBox(color: color),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// One channel's row: logo and name, then its programmes
// ---------------------------------------------------------------------------

class _GuideRow extends ConsumerWidget {
  const _GuideRow({
    required this.channel,
    required this.rowKey,
    required this.time,
    required this.onCellFocused,
    required this.onRevealTime,
    required this.onActivate,
    required this.rowCache,
    required this.focusedStart,
    this.number,
    this.rowVersion,
    this.onLongPress,
    this.entryNode,
    this.autofocus = false,
    this.playing = false,
  });

  // Where the channel sits in the list (shown by looks that number them).
  final int? number;
  // The last programmes each channel loaded: shown while the row reloads for
  // a longer window, so the cells (and focus) stay where they are.
  final Map<String, List<Programme>> rowCache;
  // The start of this row's focused cell, if it has focus: always built, so
  // scrolling it out of sight never loses the remote's place.
  final DateTime? Function() focusedStart;
  // What the row's long-press menu was built from (favourite, profile): when
  // it changes the cells are rebuilt so they never hold a stale callback.
  final Object? rowVersion;
  // This channel is the one playing in the pane.
  final bool playing;
  final Channel channel;
  final _RowKey rowKey;
  final Animation<double> time;
  final void Function(Channel, Programme?, {required bool exitsLeft})
      onCellFocused;
  final void Function(double x, double end, {bool gap}) onRevealTime;
  final void Function(Channel, Programme?) onActivate;
  // Hold OK on a cell: the channel's options, with the programme under
  // the cursor (null on a "No guide" gap).
  final void Function(Programme? programme)? onLongPress;
  // The cell Right from the categories lands on in this row.
  final FocusNode? entryNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final guideStyle = theme.extension<GuideStyle>();
    final loaded = ref.watch(_rowProgrammesProvider(rowKey));
    // Display options (Settings → Live TV).
    final showNames = ref.watch(guideShowNamesProvider);
    final twoLineNames = ref.watch(guideTwoLineNamesProvider);
    final twoLineTitles = ref.watch(guideTwoLineTitlesProvider);
    final markPlaying = playing && ref.watch(guideHighlightPlayingProvider);
    final fresh = loaded.value;
    if (fresh != null) rowCache[channel.id] = fresh;
    final shown = fresh ?? rowCache[channel.id] ?? const <Programme>[];
    // Gaps (or a whole row with no guide) become "No guide information"
    // cells once the row has loaded; until then, and while a longer window
    // is loading over cached rows, nothing is invented.
    final programmes = loaded.hasValue
        ? _withGaps(channel.id, shown, rowKey.start, rowKey.end,
            AppLocalizations.of(context).tvGuideNoInfo)
        : shown;
    final totalMinutes = rowKey.end.difference(rowKey.start).inMinutes;
    double xOf(DateTime t) => (t.difference(rowKey.start).inSeconds / 60 *
            _pxPerMinute)
        .clamp(0.0, totalMinutes * _pxPerMinute);

    return _RowFocus(
      builder: (context, rowFocused) => Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
              color: theme.colorScheme.outline.withValues(alpha: 0.15)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ---- The channel ----
          // Its own layer: while the programmes slide sideways the channel
          // block does not change, so it is not drawn again each frame.
          RepaintBoundary(
          child: GestureDetector(
            // Pointer only (never a focus stop for the remote): clicking the
            // channel plays it live, like clicking a programme.
            behavior: HitTestBehavior.opaque,
            onTap: () => onActivate(channel, null),
            child: MouseRegion(
            cursor: SystemMouseCursors.click,
          child: Container(
            width: _channelWidth,
            color: guideStyle?.channelColumn,
            // A label, not a stop for the remote: the programmes are.
            child: Stack(
              children: [
                // Marks the channel that is playing (accent bar + text).
                Positioned(
                  left: 0,
                  top: 12,
                  bottom: 12,
                  width: 3,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: markPlaying
                          ? _markColor(guideStyle, theme)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                // Filling the block keeps the logo and name vertically centred.
                Positioned.fill(
                  child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 3, 8, 3),
                  child: Row(
                    children: [
                      if (guideStyle != null && number != null) ...[
                        SizedBox(
                          width: 26,
                          child: Text('$number',
                              maxLines: 1,
                              style: theme.textTheme.bodyMedium!.copyWith(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: guideStyle.channelText)),
                        ),
                      ],
                      // Bare logos with a soft shadow in every look: a light
                      // wash on dark looks so dark logos show, a dark shadow on
                      // light ones.
                      LogoTile(
                          url: channel.logoUrl,
                          width: 58,
                          transparent: true,
                          dropShadow: _logoShadow(theme, guideStyle)),
                      const SizedBox(width: 8),
                      // Long names get a second line rather than being cut
                      // (or no name at all, if that is switched off).
                      Expanded(
                        child: showNames
                            ? MarqueeText(
                                context.channelName(channel),
                                maxLines: twoLineNames ? 2 : 1,
                                active: rowFocused,
                                style: theme.textTheme.bodyMedium!.copyWith(
                                    fontSize: 13,
                                    height: 1.15,
                                    fontWeight: markPlaying ||
                                            guideStyle != null
                                        ? FontWeight.w700
                                        : null,
                                    color: guideStyle != null
                                        ? guideStyle.channelText
                                        : markPlaying
                                            ? theme.colorScheme.primary
                                            : null),
                              )
                            : const SizedBox.shrink(),
                      ),
                      if (channel.hasCatchup) ...[
                        const SizedBox(width: 4),
                        Icon(Icons.history_rounded,
                            size: 15,
                            color: guideStyle?.channelText ??
                                theme.colorScheme.onSurfaceVariant),
                      ],
                      if (markPlaying)
                        Icon(Icons.graphic_eq_rounded,
                            size: 18, color: _markColor(guideStyle, theme)),
                    ],
                  ),
                ),
                ),
              ],
            ),
          ),
            ),
          ),
          ),
          // ---- Its programmes ----
          Expanded(
            child: ClipRect(
                    child: LayoutBuilder(builder: (context, box) {
                      // Only the cells near the screen are built (a row can
                      // hold days of programmes): one screen of room each
                      // side, so the next cell is always there to move to.
                      // They are built once and slid with the timeline, so a
                      // scroll frame costs a repaint, not a rebuild.
                      final width = box.maxWidth;
                      final entry = _entry(programmes);
                      return _RowCells(
                        time: time,
                        width: width,
                        phase: channel.id.hashCode,
                        // Anything but the timeline's position that the
                        // cells depend on: when it changes they are rebuilt.
                        signature: (
                          identityHashCode(programmes),
                          twoLineTitles,
                          channel.hasCatchup,
                          autofocus,
                          onLongPress == null,
                          rowKey.start,
                          rowVersion,
                          guideStyle != null,
                        ),
                        cells: (cull, memo) {
                          final keep = focusedStart();
                          final from = cull - width;
                          final to = cull + 2 * width;
                          return [
                            for (final p in programmes)
                              if (identical(p, entry) ||
                                  p.start == keep ||
                                  (xOf(p.end) > from && xOf(p.start) < to))
                                _positioned(context, p, xOf(p.start),
                                    xOf(p.end),
                                    entry: identical(p, entry),
                                    twoLine: twoLineTitles,
                                    guideStyle: guideStyle,
                                    memo: memo),
                          ];
                        },
                      );
                    }),
                  ),
          ),
        ],
      ),
    ));
  }

  // The shadow under a channel logo: the look's own, else a light wash on a
  // dark page and a dark shadow on a light one.
  static Color _logoShadow(ThemeData theme, GuideStyle? gs) =>
      gs?.logoShadow ??
      (theme.brightness == Brightness.dark
          ? const Color(0x73FFFFFF)
          : const Color(0x66101828));

  // The colour that marks the channel playing in the pane: the look's own,
  // chosen to show on its channel column.
  static Color _markColor(GuideStyle? gs, ThemeData theme) => gs == null
      ? theme.colorScheme.primary
      : gs.outlined
          ? gs.airingOutline
          : gs.cellColor;

  // Where the remote enters the row: what's on now, else what's next.
  static Programme? _entry(List<Programme> programmes) {
    final now = DateTime.now();
    return _airing(programmes) ??
        programmes.where((p) => p.end.isAfter(now)).firstOrNull ??
        programmes.lastOrNull;
  }

  Widget _positioned(BuildContext context, Programme p, double start,
      double end,
      {required bool entry,
      required bool twoLine,
      required GuideStyle? guideStyle,
      required Widget Function(Object, Object, Widget Function()) memo}) {
    final now = DateTime.now();
    final past = !p.end.isAfter(now);
    final gap = p is _NoGuide;
    return memo(p.start, (p.end, p.title, p.isLive, past, entry, twoLine),
        () => Positioned(
      key: ValueKey(p.start),
      left: start,
      width: math.max(end - start, 6),
      top: 0,
      bottom: 0,
      child: _ProgrammeCell(
        title: p.title,
        live: !gap && p.isLive,
        muted: gap || !p.end.isAfter(now),
        catchup: !gap && channel.hasCatchup && !p.end.isAfter(now),
        // Keeps the title in view while the programme's start is scrolled
        // past the left edge.
        genre: guideStyle == null || gap
            ? null
            : genreBucket(p.category, channel.categories),
        time: time,
        startX: start,
        maxInset: math.max(0, end - start - 60),
        twoLine: twoLine,
        focusNode: entry ? entryNode : null,
        autofocus: entry && autofocus,
        onFocus: () {
          onCellFocused(channel, gap ? null : p, exitsLeft: false);
          onRevealTime(start, end, gap: gap);
        },
        onTap: () => onActivate(channel, gap ? null : p),
        onLongPress: onLongPress == null
            ? null
            : () => onLongPress!(gap ? null : p),
        reminderId: gap || !p.start.isAfter(now)
            ? null
            : reminderId(channel.id, p.start),
      ),
    ));
  }
}

/// Tells its builder whether anything inside it has focus.
class _RowFocus extends StatefulWidget {
  const _RowFocus({required this.builder});

  final Widget Function(BuildContext context, bool focused) builder;

  @override
  State<_RowFocus> createState() => _RowFocusState();
}

class _RowFocusState extends State<_RowFocus> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) => setState(() => _focused = f),
      child: widget.builder(context, _focused),
    );
  }
}

class _ProgrammeCell extends StatefulWidget {
  const _ProgrammeCell({
    required this.title,
    required this.onFocus,
    required this.onTap,
    this.live = false,
    this.muted = false,
    this.catchup = false,
    this.genre,
    this.time,
    this.startX = 0,
    this.maxInset = 0,
    this.twoLine = false,
    this.focusNode,
    this.autofocus = false,
    this.onLongPress,
    this.reminderId,
  });

  final String title;
  // Set for a programme that has not started: shows a bell when a reminder
  // is set for it.
  final String? reminderId;
  final bool live;
  final bool muted;
  final bool catchup;
  // Set for a cell near the left edge: its title follows the timeline so it
  // stays in view while the programme's start is scrolled past.
  final Animation<double>? time;
  // The kind of programme, for looks that colour cells by it.
  final GenreBucket? genre;
  final double startX;
  final double maxInset;
  final bool twoLine;
  final VoidCallback onFocus;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final bool autofocus;
  // Hold OK: the channel's options.
  final VoidCallback? onLongPress;

  @override
  State<_ProgrammeCell> createState() => _ProgrammeCellState();
}

class _ProgrammeCellState extends State<_ProgrammeCell> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = widget.title;
    final live = widget.live;
    final muted = widget.muted;
    final catchup = widget.catchup;
    final gs = theme.extension<GuideStyle>();
    // A look with its own guide colours the cell by kind of programme and
    // fills it white under the remote; otherwise the normal cell.
    final colors = gs?.colorsFor(widget.genre ?? GenreBucket.other);
    final fill = gs == null
        ? (live
            ? theme.colorScheme.primary.withValues(alpha: 0.20)
            : theme.colorScheme.surfaceContainerHigh)
        : _focused
            ? gs.focusFill
            : (muted
                ? Color.lerp(colors!.fill, theme.scaffoldBackgroundColor, 0.5)!
                : colors!.fill);
    // The terminal looks draw cells as outlines (brighter for what's on now);
    // under the remote the cell fills solid instead.
    final border = gs != null && gs.outlined && !_focused
        ? Border.all(
            color: live ? gs.airingOutline : gs.outlineColor,
            width: live ? 2 : 1)
        : null;
    final textColor = gs == null
        ? (muted
            ? theme.colorScheme.onSurfaceVariant
            : theme.colorScheme.onSurface)
        : _focused
            ? gs.focusText
            : colors!.text;
    final radius = BorderRadius.circular(gs?.cellRadius ?? 6);
    return Padding(
      padding: gs == null
          ? const EdgeInsets.fromLTRB(1, 3, 1, 3)
          : const EdgeInsets.fromLTRB(1, 2, 1, 2),
      child: TvFocusable(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        onLongPress: widget.onLongPress,
        showFocusRing: gs == null,
        borderRadius: radius,
        onFocusChange: (f) {
          setState(() => _focused = f);
          if (f) widget.onFocus();
        },
        onTap: widget.onTap,
        child: Container(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: radius,
            border: border,
          ),
          alignment: Alignment.centerLeft,
          child: _TitleInset(
            time: widget.time,
            startX: widget.startX,
            maxInset: widget.maxInset,
            child: Row(
            children: [
              Expanded(
                child: MarqueeText(
                  title,
                  active: _focused,
                  maxLines: widget.twoLine ? 2 : 1,
                  style: theme.textTheme.bodyMedium!.copyWith(
                    color: textColor,
                    fontWeight: live || gs != null ? FontWeight.w700 : null,
                  ),
                ),
              ),
              if (widget.reminderId != null)
                Consumer(builder: (context, ref, _) {
                  final set = ref.watch(reminderIdsProvider
                      .select((ids) => ids.contains(widget.reminderId)));
                  return set
                      ? Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Icon(Icons.notifications_active_rounded,
                              size: 14,
                              color: gs == null
                                  ? theme.colorScheme.primary
                                  : textColor),
                        )
                      : const SizedBox.shrink();
                }),
              if (catchup)
                Icon(Icons.replay_rounded,
                    size: 14,
                    color: gs == null ? theme.colorScheme.primary : textColor),
            ],
          ),
          ),
        ),
      ),
    );
  }
}

/// The room left of a cell's title: 10 px, plus however far the cell's start
/// has scrolled past the left edge (when [time] is given), so the title
/// stays readable.
class _TitleInset extends StatelessWidget {
  const _TitleInset(
      {this.time, this.startX = 0, this.maxInset = 0, required this.child});

  final Animation<double>? time;
  final double startX;
  // The most it moves over: once a cell is mostly scrolled away its title
  // stops (and so stops being laid out again every frame).
  final double maxInset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = time;
    if (t == null) {
      return Padding(
          padding: const EdgeInsets.only(left: 10, right: 8), child: child);
    }
    return AnimatedBuilder(
      animation: t,
      child: child,
      builder: (context, child) => Padding(
        padding: EdgeInsets.only(
            left: 10 + (t.value - startX).clamp(0.0, maxInset), right: 8),
        child: child,
      ),
    );
  }
}

/// A row's programme cells, laid out at their own positions on the timeline
/// and slid along with it. They are rebuilt only when the timeline has moved
/// far enough that a different set is needed (a quarter of the width).
class _RowCells extends StatefulWidget {
  const _RowCells({
    required this.time,
    required this.width,
    required this.cells,
    required this.signature,
    this.phase = 0,
  });

  final Animation<double> time;
  final double width;
  // Everything the cells depend on besides the timeline's position.
  final Object signature;
  // Spreads the rebuilds of different rows over different frames.
  final int phase;
  final List<Widget> Function(
      double cullOffset, Widget Function(Object, Object, Widget Function()) memo)
      cells;

  @override
  State<_RowCells> createState() => _RowCellsState();
}

class _RowCellsState extends State<_RowCells> {
  late double _cull = widget.time.value;
  // Cells already built, by key: a rebuild only makes the ones that are new.
  // An identical widget is skipped by the framework, so a cell that stays on
  // screen costs nothing (its title is not measured again).
  final Map<Object, (Object, Widget)> _built = {};

  @override
  void initState() {
    super.initState();
    widget.time.addListener(_onTime);
  }

  @override
  void didUpdateWidget(_RowCells old) {
    super.didUpdateWidget(old);
    if (old.signature != widget.signature) _built.clear();
    if (old.time != widget.time) {
      old.time.removeListener(_onTime);
      widget.time.addListener(_onTime);
    }
  }

  @override
  void dispose() {
    widget.time.removeListener(_onTime);
    super.dispose();
  }

  void _onTime() {
    final quantum = widget.width / 3 + (widget.phase.abs() % 8) * 12;
    if ((widget.time.value - _cull).abs() > quantum) {
      setState(() => _cull = widget.time.value);
    }
  }

  List<Widget> _cells() {
    final used = <Object>{};
    final out = widget.cells(_cull, (key, sig, make) {
      used.add(key);
      final hit = _built[key];
      if (hit != null && hit.$1 == sig) return hit.$2;
      final w = make();
      _built[key] = (sig, w);
      return w;
    });
    _built.removeWhere((k, _) => !used.contains(k));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.time,
      // Built once per set of cells, not per frame.
      child: Stack(clipBehavior: Clip.none, children: _cells()),
      builder: (context, child) =>
          Transform.translate(offset: Offset(-widget.time.value, 0), child: child),
    );
  }
}

// ---------------------------------------------------------------------------
// D-pad in the guide
// ---------------------------------------------------------------------------

/// The screen x that Up/Down aim for in the next row: the column the remote
/// is in ([pin], from the timeline's left edge; the now line when it landed
/// on an airing programme), else the now line while the cell you are on is
/// airing and in view, else the visible start of the cell. It never depends
/// on the cell the move lands on, so moving down a column of programmes of
/// different lengths (or through a wide "No guide" cell) keeps the same time.
@visibleForTesting
double guideVerticalProbeX({
  required double fromLeft,
  required double fromRight,
  required double timelineLeft,
  required double timelineWidth,
  required double now,
  double? pin,
}) {
  if (pin != null && pin >= 0 && pin < timelineWidth) return timelineLeft + pin;
  final nowVisible = now >= timelineLeft && now < timelineLeft + timelineWidth;
  if (nowVisible && fromLeft <= now && now < fromRight) return now;
  return math.max(fromLeft, timelineLeft) + 1;
}

/// Left/Right move along the row; with nothing further that way the
/// timeline moves by half an hour instead (Flutter's own search would jump
/// diagonally into another row). Left from a "No guide" cell, or at the
/// start of the timeline, goes to the categories. Up/Down move between rows and
/// never leave the guide.
class _GridDirectionalAction extends Action<DirectionalFocusIntent> {
  _GridDirectionalAction({
    required this.gridNode,
    required this.columnNode,
    required this.exitsLeft,
    required this.scrollTimeBy,
    required this.canScrollBack,
    required this.onExitLeft,
    required this.nowX,
    required this.onVerticalMove,
    required this.pinX,
  });

  /// Called just before Up/Down moves focus, so the timeline stays put.
  final VoidCallback onVerticalMove;

  /// The screen column (from the timeline's left edge) Up/Down aim for.
  final double? Function() pinX;

  /// Where now is, from the timeline's left edge (as scrolled).
  final double Function() nowX;
  final FocusNode gridNode;
  final FocusNode columnNode;
  final bool Function() exitsLeft;
  final void Function(double dx) scrollTimeBy;
  final bool Function() canScrollBack;
  final VoidCallback onExitLeft;

  static const _step = 30 * _pxPerMinute;

  // Up/Down: the cell in the next row at the same time — now, if the cell
  // you're on is airing, else the start of its visible part. Flutter's own
  // search went by the middle of the cell, so from a wide "No guide" cell
  // it landed on a programme hours ahead.
  FocusNode? _rowNeighbour(FocusNode from, {required bool down}) {
    final timelineLeft = gridNode.rect.left + _channelWidth;
    final x = guideVerticalProbeX(
      fromLeft: from.rect.left,
      fromRight: from.rect.right,
      timelineLeft: timelineLeft,
      timelineWidth: gridNode.rect.width - _channelWidth,
      now: timelineLeft + nowX(),
      pin: pinX(),
    );
    final y = from.rect.center.dy + (down ? _rowHeight : -_rowHeight);
    FocusNode? best;
    var bestGap = double.infinity;
    for (final n in gridNode.traversalDescendants) {
      if (identical(n, from) || !n.canRequestFocus) continue;
      final r = n.rect;
      if ((r.center.dy - y).abs() > _rowHeight / 2) continue;
      final gap = x < r.left
          ? r.left - x
          : x >= r.right
              ? x - r.right
              : 0.0;
      if (gap < bestGap) {
        best = n;
        bestGap = gap;
      }
    }
    return best;
  }

  // Flutter's search for the next stop, with the categories left out: it
  // used to land on whichever category sat nearest — only for a moment,
  // but enough to switch the guide to it.
  bool _search(FocusNode from, TraversalDirection dir) {
    columnNode.descendantsAreFocusable = false;
    try {
      return from.focusInDirection(dir);
    } finally {
      // After the focus change has been applied.
      scheduleMicrotask(() => columnNode.descendantsAreFocusable = true);
    }
  }

  static DateTime? _lastCentred;

  /// Keeps the focused row in the middle of the list, like a camera
  /// following it. Every key press re-aims the scroll; while a key is held
  /// (presses close together) it glides with a short linear move instead of
  /// restarting an ease on each row, which looked like jerking.
  static void _centreRow(BuildContext row) {
    final now = DateTime.now();
    final held = _lastCentred != null &&
        now.difference(_lastCentred!) < const Duration(milliseconds: 220);
    _lastCentred = now;
    Scrollable.ensureVisible(
      row,
      alignment: 0.5,
      duration: motionDuration(Duration(milliseconds: held ? 110 : 200)),
      curve: held ? Curves.linear : Curves.easeOutCubic,
    );
  }

  @override
  Object? invoke(DirectionalFocusIntent intent) {
    final dir = intent.direction;
    final before = primaryFocus;
    if (before == null) return true;

    if (dir == TraversalDirection.up || dir == TraversalDirection.down) {
      final next = _rowNeighbour(before, down: dir == TraversalDirection.down);
      if (next != null) {
        onVerticalMove();
        next.requestFocus();
        final c = next.context;
        if (c != null) _centreRow(c);
      }
      return true;
    }

    final left = dir == TraversalDirection.left;
    if (left && exitsLeft()) {
      onExitLeft();
      return true;
    }
    final from = before.rect;
    void cannotMove() {
      if (left && !canScrollBack()) {
        onExitLeft();
      } else {
        scrollTimeBy(left ? -_step : _step);
      }
    }

    if (!_search(before, dir)) {
      cannotMove();
      return true;
    }
    // Focus changes apply a moment later — judge where it actually landed.
    scheduleMicrotask(() {
      final after = primaryFocus;
      if (after == null) return;
      if (identical(after, before)) {
        cannotMove();
        return;
      }
      final sameRow =
          (after.rect.center.dy - from.center.dy).abs() < from.height / 2;
      if (sameRow && gridNode.hasFocus) return;
      // Out of the guide or into another row: stay, move through time.
      before.requestFocus();
      cannotMove();
    });
    return true;
  }
}
