import 'package:flutter/widgets.dart';

/// LaWallet brand tokens: the values of `tokens/lawallet.tokens.json` in
/// github.com/lawalletio/branding. The only place a colour, radius, size,
/// duration or curve is typed; screens and components read them from here.
///
/// The canvas is [LwColors.night] with one network colour of light at a time
/// (see [LwTone]). There is no light theme.
abstract final class LwColors {
  static const night = Color(0xFF0A0A0A);
  static const paper = Color(0xFFF4F4F4);
  static const white = Color(0xFFFFFFFF);

  static const neutral900 = Color(0xFF171717);
  static const neutral800 = Color(0xFF262626);
  static const neutral700 = Color(0xFF404040);
  static const neutral500 = Color(0xFF737373);
  static const neutral400 = Color(0xFFA3A3A3);
  static const neutral200 = Color(0xFFE5E5E5);

  /// Headlines, figures, labels.
  static const text = white;

  /// Sentences: white 60%. Never lower for body copy.
  static const text2 = Color(0x99FFFFFF);

  /// Captions: white 50%. The floor for any text.
  static const text3 = Color(0x80FFFFFF);

  /// Confirms, and marks money coming in. Always with an icon, sign or word.
  static const success = Color(0xFF4ADE80);

  /// Blocks. Always with an icon, sign or word.
  static const danger = Color(0xFFF87171);

  /// Fill of a destructive button only.
  static const dangerStrong = Color(0xFFEF4444);
  static const warning = Color(0xFFFBBF24);

  /// Glass: fields and quiet controls.
  static const glass = Color(0x0DFFFFFF); // white 5%
  static const glassStrong = Color(0x24FFFFFF); // white 14%
  static const rim = Color(0x17FFFFFF); // white 9%
  static const rimStrong = Color(0x24FFFFFF); // white 14%

  /// Hairline between sections: white 6%.
  static const hairline = Color(0x0FFFFFFF);

  /// The card gradient, lit from the top left (stops 0, 38%, 100%).
  static const cardGradient = [
    Color(0xFF222224),
    Color(0xFF141415),
    Color(0xFF070707),
  ];
  static const cardGradientStops = [0.0, 0.38, 1.0];

  /// Opaque surface of what floats: sheets, dialogs, menus, toasts.
  static const raised = Color(0xFF161617);
}

/// The network colour of a page. One per page, chosen by its subject;
/// [lightning] is the default. Components read it through `context.tone`.
@immutable
class LwTone {
  const LwTone._({
    required this.tone,
    required this.light,
    required this.dark,
    required this.pool,
    required this.domeAlpha,
    required this.poolAlpha,
    required this.poolX,
  });

  /// Fills: buttons, active pills, progress.
  final Color tone;

  /// Text in the tone: labels, links, focus rings.
  final Color light;

  /// Pressed and deep fills.
  final Color dark;

  /// The backdrop: a dome of [tone] from above at [domeAlpha], and a softer
  /// pool of [pool] at [poolAlpha], low on the side [poolX] (0 left, 1 right).
  final Color pool;
  final double domeAlpha;
  final double poolAlpha;
  final double poolX;

  static const lightning = LwTone._(
    tone: Color(0xFF4C8DFF),
    light: Color(0xFF82AFFF),
    dark: Color(0xFF3660AC),
    pool: Color(0xFF38BDF8),
    domeAlpha: 0.32,
    poolAlpha: 0.12,
    poolX: 1,
  );

  /// Onchain, self-custody, keys.
  static const bitcoin = LwTone._(
    tone: Color(0xFFF7931A),
    light: Color(0xFFFFB547),
    dark: Color(0xFFA66415),
    pool: Color(0xFFFFB547),
    domeAlpha: 0.34,
    poolAlpha: 0.14,
    poolX: 0,
  );

  /// Dollars (USDT) and swaps.
  static const tether = LwTone._(
    tone: Color(0xFF009393),
    light: Color(0xFF4CB3B3),
    dark: Color(0xFF036464),
    pool: Color(0xFF50AF95),
    domeAlpha: 0.42,
    poolAlpha: 0.14,
    poolX: 1,
  );

  /// Bank and fiat topics. Neutral, not a network.
  static const bank = LwTone._(
    tone: Color(0xFF94A3B8),
    light: Color(0xFFCBD5E1),
    dark: Color(0xFF64748B),
    pool: Color(0xFFCBD5E1),
    domeAlpha: 0.22,
    poolAlpha: 0.06,
    poolX: 1,
  );
}

abstract final class LwRadius {
  /// Menu items, small controls.
  static const small = 10.0;

  /// Icon squares.
  static const tile = 14.0;

  /// Fields, alerts, toasts, keys.
  static const control = 16.0;

  /// Rows and inner panels.
  static const panel = 24.0;

  /// Cards, dialogs.
  static const card = 28.0;

  /// Sheets, on the open edges.
  static const sheet = 30.0;
}

/// The 4-point scale. Screen and card padding is [s4]; groups are [s5] or
/// more apart; related items [s2] or [s3].
abstract final class LwSpace {
  static const s1 = 4.0;
  static const s2 = 8.0;
  static const s3 = 12.0;
  static const s4 = 16.0;
  static const s5 = 24.0;
  static const s6 = 32.0;
  static const s7 = 48.0;
}

abstract final class LwSize {
  /// The main action. The kit's is 56; the till keeps its larger targets.
  static const buttonLg = 64.0;
  static const button = 52.0;
  static const buttonSm = 40.0;

  /// Touch targets are never smaller.
  static const touch = 48.0;
  static const icon = 24.0;

  /// An icon square: tile radius, 20–22 px icon.
  static const tile = 44.0;
}

abstract final class LwFonts {
  /// Everything people read.
  static const sans = 'Geist';

  /// Labels, addresses, amounts in data, code.
  static const mono = 'GeistMono';
}

/// Fast in, faster out. Only opacity and transform are animated.
abstract final class LwMotion {
  static const press = Duration(milliseconds: 80);
  static const control = Duration(milliseconds: 140);
  static const fast = Duration(milliseconds: 200);
  static const base = Duration(milliseconds: 300);
  static const slow = Duration(milliseconds: 600);

  /// Controls: colour and state changes.
  static const ui = Cubic(0.2, 0.7, 0.3, 1);

  /// Overlays and toasts arriving, with a small overshoot.
  static const pop = Cubic(0.3, 1.3, 0.5, 1);

  /// Entering: fast start, soft landing.
  static const enter = Cubic(0.33, 1, 0.68, 1);

  /// Leaving.
  static const exit = Cubic(0.4, 0, 1, 1);

  /// A press scales a control to this.
  static const pressScale = 0.96;

  /// A press scales a row or card to this.
  static const rowPressScale = 0.985;
}
