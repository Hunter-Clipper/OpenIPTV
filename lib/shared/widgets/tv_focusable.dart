import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:open_iptv/shared/utils/motion.dart';
import 'package:open_iptv/shared/theme/app_theme.dart';
import 'package:open_iptv/shared/widgets/tv_nav_rail_focus.dart';
import 'package:open_iptv/core/services/tv_text_input.dart';
import 'package:open_iptv/ui/platform_helper.dart';

/// The one focus look for the whole TV interface: a soft accent-tinted pill
/// and a gentle grow (the look the side menu always had). No outline, no
/// glow. Everything that shows focus on TV uses these so it stays cohesive.
class TvFocusStyle {
  const TvFocusStyle._();

  static const duration = Duration(milliseconds: 160);
  static const curve = Curves.easeOut;

  /// A stronger pill for picture cards, whose artwork covers most of the
  /// area and would otherwise leave only a thin rim of tint.
  static Color cardFill(BuildContext context) =>
      Theme.of(context).colorScheme.primary.withValues(alpha: 0.30);

  /// The pill colour for the current accent.
  static Color fill(BuildContext context) =>
      Theme.of(context).colorScheme.primary.withValues(alpha: 0.20);
}

/// Wraps [child] so it can receive D-pad/keyboard focus: shows an animated
/// accent focus ring (matching AppTheme.focusDecoration) when focused,
/// activates [onTap] on remote OK/Enter, and scrolls itself into view when
/// focused inside a scrollable list/grid. Focus/key handling is unconditional
/// (harmless on phone/tablet — a Bluetooth keyboard or switch-access user
/// still benefits), but the visible ring itself is TV-only: a phone/tablet
/// has no D-pad cursor to show, and touch users would otherwise see a stray
/// blue outline flash on whatever they last tapped.
class TvFocusable extends StatefulWidget {
  const TvFocusable({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.autofocus = false,
    this.borderRadius,
    this.onFocusChange,
    this.ensureVisibleOnFocus = false,
    this.wrapsGesture = true,
    this.focusNode,
    this.showFocusRing = true,
    this.focusScale = 1.0,
    this.lighten = false,
  });

  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool autofocus;
  final BorderRadius? borderRadius;
  // Supply this when a caller needs to explicitly request focus later (e.g.
  // a wizard page requesting focus on its first control at the moment the
  // user actually navigates to it). Without an externally-owned node here,
  // `autofocus` is the only lever — and `autofocus` only ever fires once, at
  // this exact widget's own first build, which for pages that are all built
  // up front (like a PageView's non-lazy children) can happen long before
  // the page is ever actually shown, and lose the initial focus race to
  // whatever built (and autofocused) first.
  final FocusNode? focusNode;
  // False for callers that already have their own GestureDetector for
  // pointer taps (e.g. one also driving a press-down/press-up animation) —
  // nesting a second GestureDetector claiming the same tap gesture risks
  // double-invoking onTap or fighting the gesture arena. When false, this
  // widget contributes only the focus node/ring/key-activation/scroll-into-
  // view; the caller's own GestureDetector remains the sole pointer handler.
  final bool wrapsGesture;
  // Extra hook for callers that need to react to focus changes themselves
  // (e.g. the TV guide grid syncing its shared scroll position) — runs
  // alongside, not instead of, this widget's own focus-ring/scroll handling.
  // Wrapping a TvFocusable in a second Focus widget for this instead would
  // create a second, competing FocusNode in the traversal order.
  final ValueChanged<bool>? onFocusChange;
  // Opt-in, not a default: Scrollable.ensureVisible walks up to the NEAREST
  // Scrollable ancestor, whatever that is — if a TvFocusable sits directly
  // on a page (not inside a real scrolling list), that nearest ancestor is
  // often a PageView, and ensureVisible would nudge/animate the whole page
  // horizontally on every single focus change (reported as the screen
  // "bouncing left and back" while navigating the onboarding wizard with a
  // TV remote). Only set this true for items that actually live inside a
  // scrollable list/grid that benefits from auto-scrolling the focused item
  // into view.
  final bool ensureVisibleOnFocus;
  // False for callers that paint their own bespoke focus treatment (e.g. the
  // TV nav rail's glowing pill) off the `onFocusChange` callback instead of
  // this widget's generic accent-border box. Focus/key handling and
  // scroll-into-view behavior are unaffected — only the built-in ring is
  // skipped.
  final bool showFocusRing;
  // How much the item grows while focused. Off by default: wide rows and
  // cells would spill over their neighbours; small items opt in.
  final double focusScale;
  // For accent-filled children (a FilledButton): a tint of the same hue would
  // vanish on them, so the focus pill lightens them with white instead.
  final bool lighten;

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _focused = false;
  // Lets a held-down select/OK on the remote reach [onLongPress] the same way
  // a touch long-press does — e.g. the favorite-toggle overlay on a poster
  // card sits fully inside the card's own focus rectangle, so D-pad
  // directional navigation can never land on it as a separate stop; holding
  // select on the card itself is the only way a remote user can reach it.
  Timer? _longPressTimer;
  bool _longPressFired = false;
  // Guards against an orphaned KeyUpEvent: a select press that triggers a
  // synchronous navigation (e.g. the nav rail's context.go) can autofocus a
  // brand-new widget instance — with its own fresh _TvFocusableState — before
  // the remote's key-up for that SAME physical press is delivered. That
  // key-up then lands on the new widget, which never saw the matching
  // key-down, so _longPressFired is still false and it would otherwise look
  // exactly like a valid completed short-press and fire onTap a second time
  // on whatever the user just landed on. Only treat a key-up as real if this
  // widget instance actually recorded the key-down that started it.
  bool _keyDownActive = false;

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }

  void _handleFocusChange(bool focused) {
    setState(() => _focused = focused);
    widget.onFocusChange?.call(focused);
    if (focused && widget.ensureVisibleOnFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          alignment: 0.5,
          duration: motionDuration(const Duration(milliseconds: 200)),
          curve: Curves.easeOut,
        );
      });
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final isActivationKey = key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.gameButtonA;
    if (!isActivationKey) return KeyEventResult.ignored;

    // No long-press handler: behave exactly as before this hold-to-long-press
    // support was added — fire once on key-down and ignore the matching
    // key-up entirely. (Handling both would double-fire onTap on every plain
    // select press, which silently cancels itself out for a toggle callback.)
    if (widget.onLongPress == null) {
      if (event is KeyDownEvent) widget.onTap();
      return KeyEventResult.handled;
    }

    if (event is KeyUpEvent) {
      // Orphaned key-up (this instance never saw the key-down) — see
      // _keyDownActive's doc comment. Swallow it without firing onTap.
      if (!_keyDownActive) return KeyEventResult.handled;
      _keyDownActive = false;
      final firedLongPress = _longPressFired;
      _longPressTimer?.cancel();
      _longPressTimer = null;
      if (!firedLongPress) widget.onTap();
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent) {
      _keyDownActive = true;
      // Ignore auto-repeat KeyDownEvents while a hold is already in
      // progress — only the first press of a hold should start the timer.
      if (_longPressTimer == null) {
        _longPressFired = false;
        _longPressTimer = Timer(const Duration(milliseconds: 500), () {
          _longPressFired = true;
          widget.onLongPress!();
        });
      }
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) {
      // Android only starts repeating a held key after its own long-press
      // timeout, so the first repeat *is* the platform's long-press — don't
      // wait out the rest of our timer.
      if (_keyDownActive && !_longPressFired) {
        _longPressTimer?.cancel();
        _longPressFired = true;
        widget.onLongPress!();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The theme the child sees on TV: no ink focus fill (the pill is the
  /// indicator) and, for accent-filled buttons, a clearly lighter fill with a
  /// label colour re-picked for it while focused.
  ThemeData _tvTheme(BuildContext context, bool lit) {
    final base = Theme.of(context).copyWith(focusColor: Colors.transparent);
    if (!(lit && widget.lighten)) return base;
    final bg = Color.lerp(base.colorScheme.primary, Colors.white, 0.55)!;
    return base.copyWith(
      filledButtonTheme: FilledButtonThemeData(
        style: (base.filledButtonTheme.style ?? const ButtonStyle()).copyWith(
          backgroundColor: WidgetStatePropertyAll(bg),
          foregroundColor: WidgetStatePropertyAll(AppTheme.onAccent(bg)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    var content = widget.child;
    if (widget.showFocusRing) {
      final lit = _focused && PlatformHelper.isTV(context);
      // Painted as a foreground ring so it takes no layout space: as a
      // regular (transparent-until-focused) border it inset every focusable
      // widget by 3px, misaligning it against non-focusable siblings (e.g.
      // the active, non-tappable row in a list of tappable ones).
      content = AnimatedScale(
        scale: lit ? widget.focusScale : 1.0,
        duration: motionDuration(TvFocusStyle.duration),
        curve: TvFocusStyle.curve,
        child: AnimatedContainer(
          duration: motionDuration(TvFocusStyle.duration),
          curve: TvFocusStyle.curve,
          // The pill is painted over the child so it takes no layout space.
          foregroundDecoration: BoxDecoration(
            color: lit
                ? (widget.lighten
                    ? Colors.transparent
                    : TvFocusStyle.fill(context))
                : Colors.transparent,
            borderRadius: widget.borderRadius ??
                BorderRadius.circular(AppTheme.cardRadius),
          ),
          child: PlatformHelper.isTV(context)
              // The pill is the focus indicator on TV. A wrapped ListTile or
              // button would also paint its own ink focus fill — a second,
              // differently-sized highlight under it.
              ? Theme(
                  data: _tvTheme(context, lit),
                  child: widget.child,
                )
              : widget.child,
        ),
      );
    }
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: _handleFocusChange,
      onKeyEvent: _handleKeyEvent,
      child: widget.wrapsGesture
          ? GestureDetector(
              onTap: widget.onTap,
              onLongPress: widget.onLongPress,
              child: content,
            )
          : content,
    );
  }
}

/// Pairs a widget that already handles its own pointer taps (a button, a
/// [ListTile], a [SwitchListTile], …) with [TvFocusable]'s D-pad/remote
/// activation, without writing the action out twice: [builder] is handed the
/// very same [onTap] the remote fires.
///
/// A null [onTap] means disabled — [builder] receives null (so the underlying
/// control renders and behaves as disabled) and no focus node is added at
/// all, keeping it out of the D-pad traversal order the way a disabled
/// Material control already is.
/// Overrides the default D-pad directional-focus action so a press in one of
/// [directions] that finds nothing to move to (Flutter's own traversal,
/// tried first via [FocusNode.focusInDirection]) falls back to [onNoMove]
/// instead of silently doing nothing. Every other direction, and every press
/// that has a real neighbor to move to, behaves exactly like Flutter's
/// built-in traversal already does.
///
/// Flutter's traversal weighs how much a candidate overlaps the current
/// node on the perpendicular axis, not just same-row/column adjacency — a
/// screen-edge button far off to one side can lose out to something closer
/// but only loosely aligned. That leaves real gaps: the player's centered
/// play/pause button has no good candidate directly above it even though
/// the screen-edge Back button is the obvious target moving up, the CC
/// button has the same gap moving left past the (non-focusable) title text
/// to that same Back button, and a content grid can have the equivalent gap
/// moving left into a side nav rail.
/// Moves focus in a direction, treating "a focus node is still being laid
/// out" as "nowhere to go". Flutter's search reads every candidate's size, and
/// one inside a page that is still sliding in (or just built) has none yet, so
/// a D-pad press during a transition threw a StateError (TCL TV reports,
/// 0.14.100). The next press, a moment later, works.
bool focusInDirectionSafely(FocusNode? node, TraversalDirection direction) {
  try {
    return node?.focusInDirection(direction) ?? false;
  } on StateError {
    return false;
  }
}

/// The app-wide D-pad action: Flutter's own, minus that crash.
class SafeDirectionalFocusAction extends Action<DirectionalFocusIntent> {
  @override
  Object? invoke(DirectionalFocusIntent intent) =>
      focusInDirectionSafely(primaryFocus, intent.direction);
}

/// The app's default actions (see [SafeDirectionalFocusAction]).
final Map<Type, Action<Intent>> appActions = {
  DirectionalFocusIntent: SafeDirectionalFocusAction(),
};

class EdgeAwareDirectionalFocusAction extends Action<DirectionalFocusIntent> {
  EdgeAwareDirectionalFocusAction({
    required this.directions,
    required this.onNoMove,
  });

  final Set<TraversalDirection> directions;
  final VoidCallback onNoMove;

  @override
  Object? invoke(DirectionalFocusIntent intent) {
    final moved = focusInDirectionSafely(primaryFocus, intent.direction);
    if (!moved && directions.contains(intent.direction)) {
      onNoMove();
    }
    return moved;
  }
}

/// The app's shortcuts: Flutter's defaults, except that OK / Enter / select
/// activate once per press. Flutter's own activation shortcuts also fire on
/// key *repeats*, so holding OK on a remote to open a sheet (the first
/// repeat is [TvFocusable]'s long-press) went on to click whatever the sheet
/// autofocused while the key was still down.
final Map<ShortcutActivator, Intent> appShortcuts = {
      for (final e in WidgetsApp.defaultShortcuts.entries)
        if (e.key case final SingleActivator a
            when a.includeRepeats && e.value is ActivateIntent)
          SingleActivator(a.trigger, includeRepeats: false): e.value
        else
          e.key: e.value,
      // A browser's default shortcuts make the arrow keys scroll the page;
      // here they are the D-pad, as on a TV remote.
      if (kIsWeb) ...{
        const SingleActivator(LogicalKeyboardKey.arrowLeft):
            const DirectionalFocusIntent(TraversalDirection.left),
        const SingleActivator(LogicalKeyboardKey.arrowRight):
            const DirectionalFocusIntent(TraversalDirection.right),
        const SingleActivator(LogicalKeyboardKey.arrowUp):
            const DirectionalFocusIntent(TraversalDirection.up),
        const SingleActivator(LogicalKeyboardKey.arrowDown):
            const DirectionalFocusIntent(TraversalDirection.down),
      },
    };

class TvActivatable extends StatelessWidget {
  const TvActivatable({
    super.key,
    required this.onTap,
    required this.builder,
    this.autofocus = false,
    this.borderRadius,
    this.focusNode,
    this.round = false,
    this.focusScale,
  });

  final VoidCallback? onTap;
  final Widget Function(VoidCallback? onTap) builder;
  final bool autofocus;
  final BorderRadius? borderRadius;
  // A round control (icon button): the focus pill is a circle and the
  // control grows a little.
  final bool round;
  final double? focusScale;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final tap = onTap;
    final child = builder(tap);
    if (tap == null) return child;
    return TvFocusable(
      wrapsGesture: false,
      onTap: tap,
      autofocus: autofocus,
      borderRadius: round ? BorderRadius.circular(40) : borderRadius,
      focusScale: focusScale ?? (round ? 1.12 : 1.0),
      // A filled (accent) button lightens when focused.
      lighten: child is FilledButton,
      focusNode: focusNode,
      child: child,
    );
  }
}

/// App-wide D-pad escape from text fields on TV. A single-line TextField
/// maps Up/Down to caret moves that go nowhere, swallowing them before the
/// directional focus system sees them — so a remote could get *into* a
/// field but never back out (the setup wizard's last field trapped focus
/// above its "Load My Playlist" button). Sitting above every route, this
/// sees the key first (bubbling from the focused field, before the app's
/// text-editing shortcuts) and moves focus up/down instead.
class TvTextFieldEscape extends StatelessWidget {
  const TvTextFieldEscape({super.key, required this.child});

  final Widget child;

  static KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || !PlatformHelper.isTVDevice) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.arrowDown;
    if (!down && key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final focused = FocusManager.instance.primaryFocus;
    final editable =
        focused?.context?.findAncestorWidgetOfExactType<EditableText>();
    if (focused == null || editable == null || editable.maxLines != 1) {
      return KeyEventResult.ignored;
    }
    final moved = focused.focusInDirection(
            down ? TraversalDirection.down : TraversalDirection.up) ||
        (down ? focused.nextFocus() : focused.previousFocus());
    return moved ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: child,
      );
}

/// Popup menu items have no focus ring of their own — only an ink fill,
/// which at the default strength is invisible from across the room. Wrap a
/// PopupMenuButton in this (the menu inherits the button's theme).
class TvMenuTheme extends StatelessWidget {
  const TvMenuTheme({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Theme(
        data: Theme.of(context)
            .copyWith(focusColor: TvFocusStyle.fill(context)),
        child: child,
      );
}

/// On TV, focuses the nearest enclosing focusable (the ink of a
/// [PopupMenuItem], say) when first shown. Popup menus open with nothing
/// focused, so the remote's OK and arrows had no visible target; wrap the
/// first item's child in this.
class TvInitialFocus extends StatefulWidget {
  const TvInitialFocus({super.key, required this.child});

  final Widget child;

  @override
  State<TvInitialFocus> createState() => _TvInitialFocusState();
}

class _TvInitialFocusState extends State<TvInitialFocus> {
  @override
  void initState() {
    super.initState();
    if (!PlatformHelper.isTVDevice) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Focus.maybeOf(context)?.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Keeps Left/Right inside one horizontal row on TV. Flutter's directional
/// search considers every focusable on screen, so at the start of a row
/// whose neighbour row was scrolled, Left jumped to a half-hidden poster in
/// the other row instead of the side menu. Here Left/Right move to the
/// nearest item of this row; Left past the first goes to the nav rail,
/// Right past the last stays put. Up/Down are handed on unchanged.
class TvRowFocus extends StatefulWidget {
  const TvRowFocus({super.key, required this.child});

  final Widget child;

  @override
  State<TvRowFocus> createState() => _TvRowFocusState();
}

class _TvRowFocusState extends State<TvRowFocus> {
  final _row = FocusNode(canRequestFocus: false, skipTraversal: true);

  @override
  void dispose() {
    _row.dispose();
    super.dispose();
  }

  Object? _move(DirectionalFocusIntent intent) {
    final dir = intent.direction;
    if (dir == TraversalDirection.up || dir == TraversalDirection.down) {
      // This State's context sits above the Actions built below, so this
      // reaches whatever handled the press before (shell, app default).
      return Actions.maybeInvoke(context, intent);
    }
    final current = FocusManager.instance.primaryFocus;
    if (current == null) return null;
    final from = current.rect.center.dx;
    final sign = dir == TraversalDirection.right ? 1 : -1;
    FocusNode? best;
    var bestDistance = double.infinity;
    for (final node in _row.traversalDescendants) {
      if (identical(node, current) || node.context == null) continue;
      // A card's own nested focusables share its centre — skip those.
      final distance = (node.rect.center.dx - from) * sign;
      if (distance > 1 && distance < bestDistance) {
        best = node;
        bestDistance = distance;
      }
    }
    if (best != null) {
      best.requestFocus();
      Scrollable.ensureVisible(
        best.context!,
        duration: motionDuration(const Duration(milliseconds: 150)),
        curve: Curves.easeOut,
        alignmentPolicy: sign > 0
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    } else if (dir == TraversalDirection.left) {
      TvNavRailFocus.maybeOf(context)?.requestFocus();
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (!PlatformHelper.isTV(context)) return widget.child;
    return Actions(
      actions: {
        DirectionalFocusIntent:
            CallbackAction<DirectionalFocusIntent>(onInvoke: _move),
      },
      child: Focus(focusNode: _row, child: widget.child),
    );
  }
}

/// A text field the TV remote can move past without the on-screen keyboard
/// popping up (#29). On TV the field's outline is the focus stop and OK
/// opens the keyboard. Typing goes through a native Android text box
/// ([TvTextInput]) — Google TV's keyboard ignores the remote while a
/// Flutter field owns the input — and is mirrored into the TextField's
/// controller, so the Flutter field never takes focus on TV. The keyboard's
/// action key runs `onSubmitted` (and "Next" moves on to the next field);
/// Back, or Up/Down once the keyboard is gone, hands the remote back to the
/// outline. The selected field is also scrolled into view.
///
/// [builder] must return a [TextField] with a controller; it receives the
/// node to give it. [focusNode], when given, is the outline's node, so a
/// screen can still move the remote to a particular field. On phones and
/// tablets this is the plain field.
class TvTextFieldGate extends StatefulWidget {
  const TvTextFieldGate({
    super.key,
    required this.builder,
    this.focusNode,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.autofocus = false,
    this.openOnShow = false,
  });

  final Widget Function(BuildContext context, FocusNode fieldNode) builder;
  final FocusNode? focusNode;
  final BorderRadius borderRadius;

  /// TV: the outline takes the remote when first shown. (The TextField
  /// itself must not autofocus on TV — pass `autofocus: !isTV`.)
  final bool autofocus;

  /// TV: also opens the keyboard straight away (a PIN prompt).
  final bool openOnShow;

  @override
  State<TvTextFieldGate> createState() => _TvTextFieldGateState();
}

class _TvTextFieldGateState extends State<TvTextFieldGate> {
  // Set when the keyboard's "Next" moves the remote on: the next field's
  // gate opens the keyboard as soon as it takes focus, so typing carries on
  // without pressing OK on every field.
  static bool _continueTyping = false;

  // Room kept above and below the field when it's brought into view: its
  // label above, its helper / error line below.
  static const _labelRoom = 28.0;
  static const _helperRoom = 28.0;

  // In a dialog the keyboard squeezes the content to a strip: the field
  // being typed in is lined up with its label at the top of that strip,
  // and this much room is added below it so even the last field can be —
  // otherwise slivers of the neighbouring fields showed above or below.
  static const _dialogTypingRoom = 160.0;

  bool get _inDialog => ModalRoute.of(context) is PopupRoute;

  FocusNode? _ownGate;
  FocusNode get _gate => widget.focusNode ?? (_ownGate ??= FocusNode());
  // The TextField's own node. On TV it's never focused (that would open
  // Flutter's input, which the TV keyboard can't be driven through).
  final _field = FocusNode(skipTraversal: true);
  bool _gateFocused = false;
  // The native keyboard is open for this field.
  bool _typing = false;
  Timer? _keepVisible;
  TextField? _textField;

  @override
  void initState() {
    super.initState();
    if (widget.openOnShow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !PlatformHelper.usesNativeTvKeyboard) return;
        _gate.requestFocus();
        _startTyping();
      });
    }
  }

  @override
  void dispose() {
    _keepVisible?.cancel();
    if (_typing) TvTextInput.close();
    _field.dispose();
    _ownGate?.dispose();
    super.dispose();
  }

  // Brings the field into view together with its label above and helper
  // line below, with the smallest scroll that does it (a field already in
  // view doesn't move). Only the nearest *vertical* scrollable moves:
  // Scrollable.ensureVisible would also move every scrollable above it — in
  // the setup wizard that's the sideways page view, which jolted the page
  // left on each move.
  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject();
      var scrollable = Scrollable.maybeOf(context);
      while (scrollable != null &&
          scrollable.axisDirection != AxisDirection.down &&
          scrollable.axisDirection != AxisDirection.up) {
        scrollable = Scrollable.maybeOf(scrollable.context);
      }
      if (box is! RenderBox || !box.hasSize || scrollable == null) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final position = scrollable.position;
      final area = Rect.fromLTRB(0, -_labelRoom, box.size.width,
          box.size.height + _helperRoom);
      final showTop = viewport.getOffsetToReveal(box, 0, rect: area).offset;
      final showBottom = viewport.getOffsetToReveal(box, 1, rect: area).offset;
      // Taller than the space (a squeezed dialog): the label and field win
      // over the helper line. Typing in a dialog: label at the top.
      final target = (showBottom > showTop || (_typing && _inDialog)
              ? showTop
              : position.pixels.clamp(showBottom, showTop))
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      if ((target - position.pixels).abs() < 1) return;
      position.animateTo(target,
          duration: motionDuration(const Duration(milliseconds: 200)), curve: Curves.easeOut);
    });
  }

  KeyEventResult _onGateKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.gameButtonA) {
      _startTyping();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _startTyping() {
    final tf = _textField;
    final controller = tf?.controller;
    if (tf == null || controller == null || tf.enabled == false) return;
    setState(() => _typing = true);
    // The keyboard takes the bottom of the screen (TvKeyboardInset) and the
    // layout shrinks over the next frames (a dialog animates its inset, and
    // hides the inset from its contents, so there's nothing to listen to):
    // keep bringing this field back into view for the first second.
    _keepVisible?.cancel();
    var ticks = 0;
    _keepVisible = Timer.periodic(const Duration(milliseconds: 100), (t) {
      if (!mounted || !_typing || ++ticks > 10) {
        t.cancel();
        return;
      }
      _reveal();
      WidgetsBinding.instance.scheduleFrame();
    });
    TvTextInput.open(
      controller: controller,
      keyboardType: tf.keyboardType,
      obscureText: tf.obscureText,
      enableSuggestions: tf.enableSuggestions && (tf.autocorrect ?? true),
      textInputAction: tf.textInputAction,
      maxLength: tf.maxLength ??
          tf.inputFormatters
              ?.whereType<LengthLimitingTextInputFormatter>()
              .firstOrNull
              ?.maxLength,
      onChanged: tf.onChanged,
      onAction: () {
        tf.onSubmitted?.call(controller.text.trim());
        if (tf.textInputAction != TextInputAction.next) return;
        // The keyboard stays up on "Next" (native): carry on in the next
        // field, or put it away if the next stop isn't a field.
        if (!mounted) {
          TvTextInput.close();
          return;
        }
        setState(() => _typing = false);
        _continueTyping = true;
        // After the next layout: "next" is picked by position, and while
        // typing in a dialog this field has extra room below it that would
        // put the following field after the dialog's buttons.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) {
            _continueTyping = false;
            TvTextInput.close();
            return;
          }
          _gate.nextFocus();
          _afterNext(0);
        });
      },
      onClosed: (how) {
        if (!mounted) return;
        setState(() => _typing = false);
        switch (how) {
          case TvTextInputClose.up:
            _gate.focusInDirection(TraversalDirection.up);
          case TvTextInputClose.down:
            _gate.focusInDirection(TraversalDirection.down);
          case TvTextInputClose.back:
            _gate.requestFocus();
          case TvTextInputClose.action:
          case TvTextInputClose.blur:
            break;
        }
      },
    );
  }

  // After "Next": focus changes are applied in a microtask, so look once
  // they have. Still inside this field (its show-password button): move on
  // again. Another field took the remote: it has reopened the keyboard
  // (and cleared [_continueTyping]). Anything else: put the keyboard away.
  void _afterNext(int tries) {
    Future.microtask(() {
      final now = FocusManager.instance.primaryFocus;
      if (mounted && tries < 4 && now != null && now != _gate &&
          _gate.hasFocus) {
        now.nextFocus();
        _afterNext(tries + 1);
        return;
      }
      if (!_continueTyping) return;
      _continueTyping = false;
      TvTextInput.close();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!PlatformHelper.usesNativeTvKeyboard) {
      return widget.builder(context, widget.focusNode ?? _field);
    }
    final built = widget.builder(context, _field);
    _textField = built is TextField ? built : null;
    final scheme = Theme.of(context).colorScheme;
    return Focus(
      focusNode: _gate,
      autofocus: widget.autofocus || widget.openOnShow,
      onKeyEvent: _onGateKey,
      onFocusChange: (f) {
        setState(() => _gateFocused = f);
        if (!f) return;
        _reveal();
        // Only when the field itself takes the remote — not one of its own
        // buttons (show password): Next passes through those.
        if (_continueTyping && _gate.hasPrimaryFocus) {
          _continueTyping = false;
          _startTyping();
        }
      },
      child: Padding(
        // Always here (only its size changes): swapping widgets around the
        // field would rebuild it and close the keyboard.
        padding: EdgeInsets.only(
            bottom: _typing && _inDialog ? _dialogTypingRoom : 0),
        child: Container(
        // Focused: the shared pill. Typing: an accent outline, so it is clear
        // the field is open for input.
        foregroundDecoration: BoxDecoration(
          color: _gateFocused && !_typing
              ? TvFocusStyle.fill(context)
              : Colors.transparent,
          border: Border.all(
              color: _typing ? scheme.primary : Colors.transparent, width: 3),
          borderRadius: widget.borderRadius,
        ),
        // The field never has focus on TV (typing goes through the native
        // box), so it draws no cursor of its own: show one while typing.
        child: Stack(children: [
          built,
          if (_typing && _textField?.controller != null)
            Positioned.fill(
              child: IgnorePointer(
                child: _TvCaret(
                  controller: _textField!.controller!,
                  color: scheme.primary,
                ),
              ),
            ),
        ]),
      ),
      ),
    );
  }
}

/// Scrolls this whole widget into view whenever focus lands anywhere inside
/// it. Flutter's D-pad traversal only reveals the focused node itself, so a
/// small button in a row (a playlist's refresh or ⋮) could be on screen
/// while the rest of its row was cut off at the edge.
class TvRevealOnFocus extends StatelessWidget {
  const TvRevealOnFocus({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!PlatformHelper.isTV(context)) return child;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused) _reveal(context);
      },
      child: child,
    );
  }

  static void _reveal(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final box = context.findRenderObject();
      final scrollable = Scrollable.maybeOf(context);
      if (box == null || scrollable == null) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final position = scrollable.position;
      // Smallest scroll that shows both the top and the bottom edge.
      final showTop = viewport.getOffsetToReveal(box, 0).offset;
      final showBottom = viewport.getOffsetToReveal(box, 1).offset;
      final lo = showBottom < showTop ? showBottom : showTop;
      final hi = showBottom < showTop ? showTop : showBottom;
      final target = position.pixels
          .clamp(lo, hi)
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      if ((target - position.pixels).abs() < 1) return;
      position.animateTo(target,
          duration: motionDuration(const Duration(milliseconds: 150)), curve: Curves.easeOut);
    });
  }
}

/// A blinking text cursor at the end of the text field in the same Stack
/// (see [TvTextFieldGate]). Placed from the field's own text layout
/// (RenderEditable), so it follows the font, padding and password dots.
class _TvCaret extends StatefulWidget {
  const _TvCaret({required this.controller, required this.color});

  final TextEditingController controller;
  final Color color;

  @override
  State<_TvCaret> createState() => _TvCaretState();
}

class _TvCaretState extends State<_TvCaret> {
  Timer? _blink;
  bool _on = true;
  Rect? _rect;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_moved);
    _restartBlink();
    _place();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_moved);
    _blink?.cancel();
    super.dispose();
  }

  // Typing shows the cursor steadily; it blinks again when idle.
  void _moved() {
    _restartBlink();
    _place();
  }

  void _restartBlink() {
    _blink?.cancel();
    if (mounted) setState(() => _on = true);
    _blink = Timer.periodic(const Duration(milliseconds: 530), (_) {
      if (mounted) setState(() => _on = !_on);
    });
  }

  void _place() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Up to the gate's Stack (this sits in it, fills it, at 0,0), then
      // down to the field's text layout.
      RenderObject? stack = context.findRenderObject()?.parent;
      while (stack != null && stack is! RenderStack) {
        stack = stack.parent;
      }
      if (stack is! RenderStack || !stack.hasSize) return;
      RenderEditable? editable;
      void find(RenderObject o) {
        if (editable != null) return;
        if (o is RenderEditable) {
          editable = o;
          return;
        }
        o.visitChildren(find);
      }
      stack.visitChildren(find);
      final e = editable;
      if (e == null || !e.hasSize) return;
      final value = widget.controller.value;
      final caret = value.selection.isValid
          ? value.selection.extentOffset.clamp(0, value.text.length)
          : value.text.length;
      final local = e.getLocalRectForCaret(TextPosition(offset: caret));
      final topLeft = e.localToGlobal(local.topLeft, ancestor: stack);
      // Long text runs past the end of an unfocused field: keep the cursor
      // inside the box.
      final maxX =
          e.localToGlobal(Offset(e.size.width, 0), ancestor: stack).dx;
      final rect = Rect.fromLTWH(
          topLeft.dx.clamp(0, maxX), topLeft.dy, 2, local.height);
      if (rect != _rect) setState(() => _rect = rect);
    });
  }

  @override
  Widget build(BuildContext context) {
    final r = _rect;
    if (r == null || !_on) return const SizedBox.expand();
    return Stack(children: [
      Positioned.fromRect(
        rect: r,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: widget.color,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
      ),
    ]);
  }
}


/// TV: keeps the focused row in the middle of the page while the remote moves
/// through a long vertical list (the same centring the guide and the category
/// list have). Wrap a settings page's list in it. Does nothing off TV, and
/// only reacts to focus inside this list's own scrollable (dialogs, the app
/// bar and other lists are left alone).
class TvFollowFocus extends StatefulWidget {
  const TvFollowFocus({
    super.key,
    required this.child,
    this.alignment = 0.5,
    this.focusFirst = false,
  });

  final Widget child;
  final double alignment;

  /// On TV, start with the first row focused (a pushed page that has no row
  /// of its own to autofocus; otherwise the first Down press lands on the
  /// back arrow).
  final bool focusFirst;

  @override
  State<TvFollowFocus> createState() => _TvFollowFocusState();
}

class _TvFollowFocusState extends State<TvFollowFocus> {
  final _scope = FocusNode(
      debugLabel: 'TvFollowFocus', canRequestFocus: false, skipTraversal: true);

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_follow);
    if (widget.focusFirst) {
      // After the list has built its first rows.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _focusFirst());
      });
    }
  }

  void _focusFirst() {
    if (!mounted || !PlatformHelper.isTV(context)) return;
    // Something inside already has focus (the person got there first).
    if (_scope.hasFocus) return;
    for (final n in _scope.descendants) {
      if (n.canRequestFocus && !n.skipTraversal) {
        n.requestFocus();
        return;
      }
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_follow);
    _scope.dispose();
    super.dispose();
  }

  void _follow() {
    if (!mounted || !PlatformHelper.isTV(context)) return;
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null || !ctx.mounted) return;
    // Only focus that lives inside this widget.
    var inside = false;
    final mine = context;
    ctx.visitAncestorElements((e) {
      if (identical(e, mine)) {
        inside = true;
        return false;
      }
      return true;
    });
    if (!inside) return;
    final scrollable = Scrollable.maybeOf(ctx);
    if (scrollable == null || scrollable.axisDirection != AxisDirection.down) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !ctx.mounted) return;
      Scrollable.ensureVisible(ctx,
          alignment: widget.alignment,
          duration: motionDuration(const Duration(milliseconds: 200)),
          curve: Curves.easeOut);
    });
  }

  @override
  Widget build(BuildContext context) => Focus(
        focusNode: _scope,
        canRequestFocus: false,
        skipTraversal: true,
        child: widget.child,
      );
}


/// TV, app wide: when the remote moves focus up onto a page's app bar (the
/// back arrow and its buttons), the page's list scrolls back to the top, so
/// the headings above the first row show instead of staying scrolled away.
/// Fires once as focus arrives on the bar, only for that bar's own Scaffold,
/// and leaves horizontal lists, dialogs and the nav rail alone. Put it once
/// above the Navigator.
class TvAppBarScroll extends StatefulWidget {
  const TvAppBarScroll({super.key, required this.child});

  final Widget child;

  @override
  State<TvAppBarScroll> createState() => _TvAppBarScrollState();
}

class _TvAppBarScrollState extends State<TvAppBarScroll> {
  bool _onBar = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_changed);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted || !PlatformHelper.isTV(context)) return;
    final ctx = FocusManager.instance.primaryFocus?.context;
    final onBar = ctx != null &&
        ctx.mounted &&
        ctx.findAncestorWidgetOfExactType<AppBar>() != null;
    final arrived = onBar && !_onBar;
    _onBar = onBar;
    if (!arrived) return;
    final scaffold = ctx.findAncestorStateOfType<ScaffoldState>();
    if (scaffold == null) return;
    // The page's own vertical list: the first (outermost) one in its body.
    ScrollPosition? found;
    void walk(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is ScrollableState) {
        final st = e.state as ScrollableState;
        if (st.axisDirection == AxisDirection.down ||
            st.axisDirection == AxisDirection.up) {
          found = st.position;
          return;
        }
      }
      e.visitChildren(walk);
    }

    (scaffold.context as Element).visitChildren(walk);
    final position = found;
    if (position == null || position.pixels <= position.minScrollExtent) return;
    position.animateTo(position.minScrollExtent,
        duration: motionDuration(const Duration(milliseconds: 220)),
        curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
