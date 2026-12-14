import 'package:flutter/material.dart' as m;
import 'package:flutter/material.dart' hide Text, showDialog;

import 'tokens.dart';

export 'package:flutter/material.dart' hide Text, showDialog;

/// Screens import this instead of `package:flutter/material.dart`, so every
/// [Text] in the app follows the POS look: one line that shrinks to fit the
/// width instead of being cut off. Sentence case, as written.
///
/// A text that should wrap opts in with `softWrap: true` or `maxLines` > 1.
class Text extends m.Text {
  const Text(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    this.upper = false,
  });

  /// Rendered in capitals: mono labels only. [data] keeps the string as
  /// written, so finders still match it.
  final bool upper;

  bool get _wraps => softWrap == true || (maxLines ?? 1) > 1;

  @override
  Widget build(BuildContext context) {
    // Material's build, run in place, so the tree holds this one Text and not
    // a second one that finders would also match.
    final text = m.Text(
      upper ? data!.toUpperCase() : data!,
      style: style,
      strutStyle: strutStyle,
      textAlign: textAlign,
      textDirection: textDirection,
      locale: locale,
      softWrap: _wraps ? softWrap : false,
      overflow: _wraps ? overflow : TextOverflow.visible,
      textScaler: textScaler,
      maxLines: maxLines,
      semanticsLabel: semanticsLabel,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
      selectionColor: selectionColor,
    ).build(context);
    if (_wraps) return text;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: switch (textAlign) {
        TextAlign.center => Alignment.center,
        TextAlign.right || TextAlign.end => AlignmentDirectional.centerEnd,
        _ => AlignmentDirectional.centerStart,
      },
      child: text,
    );
  }
}

/// Material's [m.showDialog] with the brand motion: the dialog pops in from
/// 86% with a small overshoot and leaves faster than it came.
Future<T?> showDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  return navigator.push<T>(_PopDialogRoute<T>(
    pageBuilder: (context, _, __) =>
        SafeArea(child: themes.wrap(Builder(builder: builder))),
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  ));
}

class _PopDialogRoute<T> extends RawDialogRoute<T> {
  _PopDialogRoute({
    required super.pageBuilder,
    super.barrierDismissible,
    super.barrierLabel,
  }) : super(
          barrierColor: const Color(0x99000000),
          transitionDuration: LwMotion.base,
          transitionBuilder: _pop,
        );

  static final _scale = Tween<double>(begin: 0.86, end: 1);

  static Widget _pop(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    final fade = animation.drive(CurveTween(curve: const Interval(0, 0.6)));
    // Reduced motion: the fade alone.
    if (MediaQuery.disableAnimationsOf(context)) {
      return FadeTransition(opacity: fade, child: child);
    }
    final scale = animation.status == AnimationStatus.reverse
        ? animation.drive(_scale)
        : animation.drive(_scale.chain(CurveTween(curve: LwMotion.pop)));
    return FadeTransition(
      opacity: fade,
      child: ScaleTransition(scale: scale, child: child),
    );
  }

  @override
  Duration get reverseTransitionDuration => LwMotion.fast;
}
