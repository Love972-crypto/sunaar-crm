import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// The **Async state block** — one component for eleven of the thirty states the
/// route ledger declares (`tools/state-homes.json`).
///
/// Measured from component set `12:51` in Figma file `bIRI07j8SI8A8AOzCxHGfg`,
/// variant by variant, on 8-Sep-2026 (`D-364`). The eleven variants are
/// `12:9` Loading · `12:13` Skeleton · `12:17` Empty · `12:23` Error ·
/// `12:29` Offline · `12:35` Timeout · `12:41` Permission denied ·
/// `12:47` Success · `154:183` No results after filter · `154:189` Not found ·
/// `156:179` Related empty.
///
/// ## Why one widget and not three
///
/// The app expresses this family with three separate legacy widgets —
/// `brand_loading_view.dart` (13 of the 19 W2 screens), `empty_state.dart` (11)
/// and `app_error_state.dart` (5). They are one approved component with eleven
/// variants, so they become one widget. Two of the eleven states,
/// `skeleton` and `permission-denied`, are declared on **every** W2 surface and
/// had no implementation anywhere in `app/lib` before this file (`D-363`).
///
/// ## The copy is the screen's, not the component's
///
/// [title] is required and [message] has no default **on purpose**. Every
/// variant carries specimen copy in Figma — Empty reads *"Nothing here yet"*,
/// No-results reads *"There are 63 records here…"* — and `D-236` recorded what
/// happens when a screen inherits it: the attendance register drew the generic
/// *"Nothing here yet"* while the route ships *"No employees in this range"*.
/// A component that defaults its copy makes that the easy path. The specimen
/// strings are quoted against each [AnvState] value for reference only.
///
/// ## The one place this is not glyph-exact
///
/// The frames use the file's own icon components — `action/refresh`,
/// `status/empty`, `status/error`, `status/warning`, `zone/today`,
/// `nav/governance`, `action/filter`, `action/search`, `nav/imports`. Neither
/// `anvatrix_ds` nor the app bundles those vectors, and there is no asset
/// pipeline for them, so each maps to the nearest Material glyph below. The
/// **disc** around it is exact — size, radius and tone all come from the
/// contract — which is the part `D-242` found load-bearing: in dark mode all
/// four status foregrounds are near-white tints and a bare glyph loses its tone
/// entirely, so the tinted disc is what carries it.

/// Which of the eleven variants to draw.
enum AnvState {
  /// `12:9` — specimen copy *"Loading" / "Fetching records…"*. No action.
  loading,

  /// `12:13` — three bars, no icon, no title, no message. Ignores [title].
  skeleton,

  /// `12:17` — *"Nothing here yet" / "When records are added they appear here."*
  empty,

  /// `12:23` — *"Could not load" / "Something went wrong on our side. Nothing
  /// was changed."*
  error,

  /// `12:29` — *"You are offline" / "Showing the last data we had. Changes will
  /// sync when you reconnect."*
  offline,

  /// `12:35` — *"This is taking too long" / "The request timed out. Nothing was
  /// submitted."*
  timeout,

  /// `12:41` — *"Not available to your role" / "You tried to open a screen your
  /// role cannot see. Here is what you can do instead."*
  ///
  /// The G2 §7 answer: name what was attempted and the nearest thing the person
  /// *can* do, without revealing that the specific data exists.
  permissionDenied,

  /// `12:47` — *"Done" / "The change was saved."*. No action.
  success,

  /// `154:183` — distinct from [empty] because the sentence is different: there
  /// ARE records, none match. Saying "nothing here yet" would be false.
  noResultsAfterFilter,

  /// `154:189` — *"That record does not exist"*. A link, not a list.
  notFound,

  /// `156:179` — a section inside a record that plainly exists. Draws in the
  /// dense form; see [AnvStateBlock.compact].
  relatedEmpty,
}

/// The tone of the icon disc. Six variants are neutral, one danger, two warning,
/// one success — measured, not assigned here.
enum _Tone { neutral, danger, warning, success }

class AnvStateBlock extends StatelessWidget {
  const AnvStateBlock({
    super.key,
    required this.state,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.icon,
    this.compact,
  });

  /// Draws the three bars and nothing else. [title] is unused, so this
  /// constructor does not ask for one.
  const AnvStateBlock.skeleton({super.key, this.compact})
    : state = AnvState.skeleton,
      title = '',
      message = null,
      actionLabel = null,
      onAction = null,
      icon = null;

  final AnvState state;

  /// What is empty, missing or wrong — in this screen's own words.
  final String title;

  /// The second line. Optional, and deliberately without a default.
  final String? message;

  /// Shown only when [onAction] is also given. Eight of the eleven variants
  /// carry a primary action in the frames; Loading, Skeleton and Success do not.
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Overrides the glyph for this state. The disc, its size and its tone are
  /// contract values and are not overridable.
  final IconData? icon;

  /// The dense form: 20px padding, a 4px gap and a 14/20 title. Defaults to true
  /// for [AnvState.relatedEmpty], which is the variant drawn that way, and false
  /// everywhere else.
  final bool? compact;

  bool get _compact => compact ?? state == AnvState.relatedEmpty;

  _Tone get _tone => switch (state) {
    AnvState.error => _Tone.danger,
    AnvState.offline || AnvState.timeout => _Tone.warning,
    AnvState.success => _Tone.success,
    _ => _Tone.neutral,
  };

  /// Nearest Material glyph per variant. See the class doc: the Figma vectors
  /// are not bundled, so this is the component's one inexact hop.
  IconData get _glyph => switch (state) {
    AnvState.loading => Icons.refresh_rounded, // action/refresh 3604:2
    AnvState.skeleton => Icons.refresh_rounded, // unused
    AnvState.empty => Icons.inbox_outlined, // status/empty 3604:14
    AnvState.error => Icons.error_outline_rounded, // status/error 3555:2
    AnvState.offline => Icons.warning_amber_rounded, // status/warning 3555:7
    AnvState.timeout => Icons.schedule_rounded, // zone/today 31:5
    AnvState.permissionDenied => Icons.shield_outlined, // nav/governance 31:128
    AnvState.success =>
      Icons.check_circle_outline_rounded, // status/success 3555:17
    AnvState.noResultsAfterFilter =>
      Icons.filter_alt_outlined, // action/filter 31:140
    AnvState.notFound => Icons.search_rounded, // action/search 31:137
    AnvState.relatedEmpty => Icons.upload_file_outlined, // nav/imports 31:133
  };

  Color _slotBg(AnvColors c) => switch (_tone) {
    _Tone.neutral => c.bgSunken,
    _Tone.danger => c.statusDangerBg,
    _Tone.warning => c.statusWarningBg,
    _Tone.success => c.statusSuccessBg,
  };

  Color _glyphInk(AnvColors c) => switch (_tone) {
    _Tone.neutral => c.textPrimary,
    _Tone.danger => c.statusDangerFg,
    _Tone.warning => c.statusWarningFg,
    _Tone.success => c.statusSuccessFg,
  };

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final bool dense = _compact;
    final double gap = dense
        ? AnvComponentGeometry.stateBlockCompactGap
        : AnvComponentGeometry.stateBlockGap;

    // The specimen is 420 wide and, for three variants, 240 tall. Neither is a
    // contract value: in the app the block fills its column and hugs its
    // content, which is why `width` is absent from the contract entirely.
    //
    // DecoratedBox + Padding, NOT Container. Every stroke in this file's
    // component sets is `strokeAlign: INSIDE`, so the frame's box INCLUDES the
    // border and its padding is measured from the outer edge. Flutter's
    // Container adds a border's width to its child's inset, which would make
    // every block 2px larger than the frame in each axis. DecoratedBox paints
    // without taking part in layout, which is what an inside stroke does.
    return SizedBox(
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.bgSurface,
          border: Border.all(
            color: c.borderSubtle,
            width: AnvComponentGeometry.dividerThickness,
          ),
          borderRadius: BorderRadius.circular(
            AnvComponentGeometry.stateBlockRadius,
          ),
        ),
        child: Padding(
          padding: dense
              ? const EdgeInsets.all(AnvComponentGeometry.stateBlockCompactPad)
              : const EdgeInsets.symmetric(
                  horizontal: AnvComponentGeometry.stateBlockPadX,
                  vertical: AnvComponentGeometry.stateBlockPadY,
                ),
          child: state == AnvState.skeleton
              ? _skeleton(c)
              : _content(context, c, dense, gap),
        ),
      ),
    );
  }

  /// Three bars, top-aligned, filling the content box. No icon, no text — so it
  /// is excluded from semantics rather than announced as an empty container.
  Widget _skeleton(AnvColors c) => ExcludeSemantics(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (
          int i = 0;
          i < AnvComponentGeometry.stateBlockSkeletonBars;
          i++
        ) ...<Widget>[
          if (i > 0)
            const SizedBox(height: AnvComponentGeometry.stateBlockSkeletonGap),
          Container(
            height: AnvComponentGeometry.stateBlockSkeletonBarHeight,
            decoration: BoxDecoration(
              color: c.bgHover,
              borderRadius: BorderRadius.circular(
                AnvComponentGeometry.stateBlockSkeletonBarRadius,
              ),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _content(BuildContext context, AnvColors c, bool dense, double gap) {
    final bool hasAction =
        onAction != null && actionLabel != null && actionLabel!.isNotEmpty;
    final bool hasMessage = message != null && message!.isNotEmpty;

    // The dense title is 14/20 Semi Bold, a step the Type collection does not
    // carry — `body/md` is 14/20 Regular and `label/md` is 14/20 Medium. The
    // measured numbers come from the contract rather than being written here.
    final TextStyle titleStyle = dense
        ? AnvType.bodyMd.copyWith(
            fontSize: AnvComponentGeometry.stateBlockCompactTitleSize,
            height:
                AnvComponentGeometry.stateBlockCompactTitleLine /
                AnvComponentGeometry.stateBlockCompactTitleSize,
            fontWeight: FontWeight.values.firstWhere(
              (FontWeight w) =>
                  w.value == AnvComponentGeometry.stateBlockCompactTitleWeight,
            ),
            color: c.textPrimary,
          )
        : AnvType.headingSm.copyWith(color: c.textPrimary);

    final TextStyle messageStyle = (dense ? AnvType.bodySm : AnvType.bodyMd)
        .copyWith(color: c.textSecondary);

    return Semantics(
      container: true,
      liveRegion: state == AnvState.loading,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          // The disc is the part that carries the tone in both modes (D-242).
          Container(
            width: AnvComponentGeometry.stateBlockIconSlot,
            height: AnvComponentGeometry.stateBlockIconSlot,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _slotBg(c),
              borderRadius: BorderRadius.circular(
                AnvComponentGeometry.stateBlockIconSlotRadius,
              ),
            ),
            child: Icon(
              icon ?? _glyph,
              size: AnvComponentGeometry.stateBlockIcon,
              color: _glyphInk(c),
            ),
          ),
          SizedBox(height: gap),
          Text(title, style: titleStyle, textAlign: TextAlign.center),
          if (hasMessage) ...<Widget>[
            SizedBox(height: gap),
            // The frames hold the message at 320 inside a 356 content box, so
            // the measure is narrower than the column it sits in.
            ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AnvComponentGeometry.stateBlockMessageMaxWidth,
              ),
              child: Text(
                message!,
                style: messageStyle,
                textAlign: TextAlign.center,
              ),
            ),
          ],
          if (hasAction) ...<Widget>[
            SizedBox(height: gap),
            // Every action in the frames is the Primary button, State=Default
            // (main component 6:3) — D-221 replaced eight hand-drawn slots with
            // real instances. Inside AnvTheme a plain FilledButton already takes
            // that geometry from AnvButtonStyles.primary, so no wrapper here.
            FilledButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}
