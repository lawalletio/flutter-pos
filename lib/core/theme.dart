import 'sounds.dart';
import 'tokens.dart';
import 'ui.dart';

export 'tokens.dart';

/// The app's semantic colours, all from the brand tokens. The Lightning tone
/// is the till's default; a page of another subject builds its theme with
/// another [LwTone] and reads it through `context.tone`.
class AppColors {
  /// The canvas.
  static const background = LwColors.night;

  /// Opaque surface of what floats: sheets, dialogs, menus.
  static const surface = LwColors.raised;

  /// The Lightning tone. In a themed subtree prefer `context.tone.tone`.
  static const primary = Color(0xFF4C8DFF);

  /// Text in the Lightning tone.
  static const primaryLight = Color(0xFF82AFFF);

  /// The Lightning tone's deep end, for a gradient's dark stop.
  static const primaryDark = Color(0xFF3660AC);
  static const error = LwColors.danger;
  static const success = LwColors.success;
  static const warning = LwColors.warning;
  static const onDark = LwColors.text;

  /// Sentences and secondary text.
  static const muted = LwColors.text2;
}

/// The tone of this page, set by [buildAppTheme].
extension LwToneContext on BuildContext {
  LwTone get tone =>
      Theme.of(this).extension<_ToneExtension>()?.tone ?? LwTone.lightning;
}

class _ToneExtension extends ThemeExtension<_ToneExtension> {
  const _ToneExtension(this.tone);
  final LwTone tone;

  @override
  _ToneExtension copyWith() => this;

  @override
  _ToneExtension lerp(_ToneExtension? other, double t) =>
      t < 0.5 ? this : other ?? this;
}

/// The main action: a pill in [fill], lit from above. Default of every
/// [FilledButton] with the page tone; pass [LwColors.dangerStrong] for a
/// destructive one.
ButtonStyle lwFilledStyle(
  Color fill, {
  double height = LwSize.buttonLg,
  Color foreground = LwColors.white,
}) =>
    _pillStyle(
      height: height,
      fontSize: 18,
      foreground: foreground,
      face: (states, child) =>
          _ButtonFace(states: states, fill: fill, child: child),
    );

/// A quiet action: a glass pill. Default of every [OutlinedButton].
ButtonStyle lwGlassStyle({double height = LwSize.button, Color? foreground}) =>
    _pillStyle(
      height: height,
      fontSize: 16,
      foreground: foreground ?? LwColors.paper,
      face: (states, child) => _ButtonFace(states: states, child: child),
    );

ButtonStyle _pillStyle({
  required double height,
  required double fontSize,
  required Color foreground,
  required Widget Function(Set<WidgetState>, Widget?) face,
}) =>
    ButtonStyle(
      enableFeedback: false,
      // The face paints the fill, so it can scale with the label on a press.
      backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      elevation: const WidgetStatePropertyAll(0),
      side: const WidgetStatePropertyAll(BorderSide.none),
      shape: const WidgetStatePropertyAll(StadiumBorder()),
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(height)),
      padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: LwSpace.s5)),
      foregroundColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.disabled)
              ? foreground.withValues(alpha: 0.5)
              : foreground),
      iconColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.disabled)
              ? foreground.withValues(alpha: 0.5)
              : foreground),
      textStyle: WidgetStatePropertyAll(TextStyle(
          fontFamily: LwFonts.sans,
          fontSize: fontSize,
          fontWeight: FontWeight.w600)),
      backgroundBuilder: (context, states, child) => face(states, child),
    );

/// A button's fill, lit from above: the tone plus light at the top, the tone
/// less light at the bottom, a bright top edge. Glass when [fill] is null.
/// A press dims it and scales it, with its label, to 96%.
class _ButtonFace extends StatelessWidget {
  const _ButtonFace({required this.states, this.fill, this.child});

  final Set<WidgetState> states;
  final Color? fill;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final pressed = states.contains(WidgetState.pressed);
    return AnimatedScale(
      scale: pressed ? LwMotion.pressScale : 1,
      duration: LwMotion.press,
      curve: Curves.easeOut,
      child: CustomPaint(
        painter: LitPillPainter(
          fill: fill,
          pressed: pressed,
          disabled: states.contains(WidgetState.disabled),
        ),
        child: child,
      ),
    );
  }
}

/// Paints the lit fill of a pill or circle (see [_ButtonFace]).
class LitPillPainter extends CustomPainter {
  const LitPillPainter(
      {this.fill, this.pressed = false, this.disabled = false});

  final Color? fill;
  final bool pressed;
  final bool disabled;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = RRect.fromRectAndRadius(
        rect.deflate(0.5), Radius.circular(size.shortestSide / 2));
    final fill = this.fill;
    final List<Color> colors;
    final List<Color> rim;
    if (fill == null) {
      colors = pressed
          ? const [LwColors.glass, LwColors.glass]
          : const [LwColors.glassStrong, Color(0x0FFFFFFF)];
      rim = const [Color(0x38FFFFFF), Color(0x14FFFFFF)];
    } else {
      // Tone + 14% white and the top light; the tone; tone - 38% black.
      var top = Color.lerp(
          Color.lerp(fill, LwColors.white, 0.14), LwColors.white, 0.2)!;
      var mid = fill;
      var bottom = Color.lerp(fill, Colors.black, 0.38)!;
      if (pressed) {
        top = Color.lerp(top, Colors.black, 0.18)!;
        mid = Color.lerp(mid, Colors.black, 0.18)!;
        bottom = Color.lerp(bottom, Colors.black, 0.18)!;
      }
      colors = [top, mid, bottom];
      rim = const [Color(0x73FFFFFF), Color(0x24FFFFFF)];
    }
    final alpha = disabled ? 0.36 : 1.0;
    Shader shade(List<Color> c) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [for (final x in c) x.withValues(alpha: x.a * alpha)],
        ).createShader(rect);
    canvas.drawRRect(shape, Paint()..shader = shade(colors));
    canvas.drawRRect(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..shader = shade(rim));
  }

  @override
  bool shouldRepaint(LitPillPainter old) =>
      old.fill != fill || old.pressed != pressed || old.disabled != disabled;
}

TextTheme _textTheme() {
  const figures = [FontFeature.tabularFigures()];
  // Tight and heavy at the top, open and regular below.
  TextStyle heavy(double size, double tracking, double height) => TextStyle(
        fontFamily: LwFonts.sans,
        fontSize: size,
        fontWeight: FontWeight.w800,
        letterSpacing: size * tracking,
        height: height,
        color: LwColors.text,
        fontFeatures: figures,
      );
  TextStyle plain(double size, FontWeight weight,
          [Color color = LwColors.text]) =>
      TextStyle(
        fontFamily: LwFonts.sans,
        fontSize: size,
        fontWeight: weight,
        letterSpacing: 0,
        color: color,
        fontFeatures: figures,
      );
  return TextTheme(
    displayLarge: heavy(57, -0.04, 0.95),
    displayMedium: heavy(45, -0.04, 0.95),
    displaySmall: heavy(36, -0.04, 1),
    headlineLarge: heavy(32, -0.03, 1.05),
    headlineMedium: heavy(28, -0.03, 1.05),
    headlineSmall: heavy(24, -0.03, 1.1),
    titleLarge: plain(22, FontWeight.w700).copyWith(letterSpacing: -0.4),
    titleMedium: plain(16, FontWeight.w600),
    titleSmall: plain(14, FontWeight.w600),
    bodyLarge: plain(16, FontWeight.w400),
    bodyMedium: plain(14, FontWeight.w400),
    bodySmall: plain(12, FontWeight.w400, LwColors.text2),
    labelLarge: plain(14, FontWeight.w600),
    labelMedium: plain(12, FontWeight.w600),
    labelSmall: plain(11, FontWeight.w500, LwColors.text2),
  );
}

/// The brand theme in [tone]: Night canvas, Geist, pills, glass.
ThemeData buildAppTheme([LwTone tone = LwTone.lightning]) {
  final scheme = ColorScheme.dark(
    primary: tone.tone,
    onPrimary: LwColors.white,
    primaryContainer: tone.tone.withValues(alpha: 0.16),
    onPrimaryContainer: tone.light,
    secondary: tone.tone,
    onSecondary: LwColors.white,
    secondaryContainer: tone.tone.withValues(alpha: 0.16),
    onSecondaryContainer: tone.light,
    tertiary: tone.light,
    onTertiary: LwColors.night,
    surface: LwColors.raised,
    onSurface: LwColors.text,
    onSurfaceVariant: LwColors.text2,
    surfaceContainerLowest: LwColors.night,
    surfaceContainerLow: LwColors.raised,
    surfaceContainer: LwColors.raised,
    surfaceContainerHigh: LwColors.neutral900,
    surfaceContainerHighest: LwColors.neutral800,
    surfaceTint: Colors.transparent,
    outline: LwColors.rimStrong,
    outlineVariant: LwColors.rim,
    error: LwColors.danger,
    onError: LwColors.night,
    errorContainer: const Color(0x24F87171),
    onErrorContainer: LwColors.danger,
  );
  const rim = BorderSide(color: LwColors.rimStrong);
  OutlineInputBorder field(BorderSide side) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(LwRadius.control), borderSide: side);
  final text = _textTheme();

  final theme = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    extensions: [_ToneExtension(tone)],
    fontFamily: LwFonts.sans,
    textTheme: text,
    // One backdrop sits behind every route (see LwBackdrop in app.dart).
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: LwColors.raised,
    dividerColor: LwColors.hairline,
    // The default sparkle is a fragment shader per splash; the till's GPU
    // has better things to do. A press is shown by the control itself.
    splashFactory: InkRipple.splashFactory,
    highlightColor: const Color(0x14FFFFFF),
    splashColor: const Color(0x14FFFFFF),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: LwPageTransitionsBuilder(),
      TargetPlatform.iOS: LwPageTransitionsBuilder(),
      TargetPlatform.macOS: LwPageTransitionsBuilder(),
    }),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      foregroundColor: LwColors.text,
      titleTextStyle: text.titleLarge!.copyWith(fontSize: 19),
    ),
    iconTheme: const IconThemeData(color: LwColors.text, size: LwSize.icon),
    filledButtonTheme: FilledButtonThemeData(style: lwFilledStyle(tone.tone)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: lwGlassStyle()),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        enableFeedback: false,
        foregroundColor: tone.light,
        overlayColor: LwColors.white,
        shape: const StadiumBorder(),
        minimumSize: const Size.fromHeight(LwSize.touch),
        textStyle: const TextStyle(
            fontFamily: LwFonts.sans,
            fontSize: 16,
            fontWeight: FontWeight.w600),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
          enableFeedback: false, foregroundColor: LwColors.text),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        enableFeedback: false,
        backgroundColor: LwColors.glass,
        foregroundColor: LwColors.text2,
        selectedBackgroundColor: tone.tone,
        selectedForegroundColor: LwColors.white,
        side: rim,
        shape: const StadiumBorder(),
        textStyle: text.labelLarge,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: LwColors.glass,
      hintStyle: const TextStyle(color: LwColors.text3),
      labelStyle: const TextStyle(color: LwColors.text2),
      floatingLabelStyle: TextStyle(color: tone.light),
      errorStyle: const TextStyle(color: LwColors.danger),
      contentPadding: const EdgeInsets.symmetric(
          horizontal: LwSpace.s4, vertical: LwSpace.s4),
      border: field(rim),
      enabledBorder: field(rim),
      disabledBorder: field(const BorderSide(color: LwColors.rim)),
      focusedBorder: field(BorderSide(color: tone.light, width: 1.5)),
      errorBorder: field(const BorderSide(color: LwColors.danger, width: 1.5)),
      focusedErrorBorder:
          field(const BorderSide(color: LwColors.danger, width: 1.5)),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: tone.light,
      selectionColor: tone.tone.withValues(alpha: 0.35),
      selectionHandleColor: tone.light,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: LwColors.raised,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LwRadius.card),
          side: const BorderSide(color: LwColors.rim)),
      titleTextStyle: text.headlineSmall!.copyWith(fontSize: 22),
      contentTextStyle: text.bodyLarge!.copyWith(color: LwColors.text2),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: LwColors.raised,
      modalBackgroundColor: LwColors.raised,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalElevation: 0,
      dragHandleColor: Color(0x38FFFFFF),
      shape: RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(LwRadius.sheet)),
          side: BorderSide(color: LwColors.rim)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: LwColors.neutral900,
      elevation: 6,
      contentTextStyle: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
      actionTextColor: tone.light,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LwRadius.control),
          side: const BorderSide(color: LwColors.rimStrong)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: LwColors.raised,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LwRadius.control),
          side: const BorderSide(color: LwColors.rimStrong)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(LwColors.white),
      trackColor: WidgetStateProperty.resolveWith((s) =>
          s.contains(WidgetState.selected)
              ? tone.tone
              : const Color(0x1FFFFFFF)),
      trackOutlineColor: const WidgetStatePropertyAll(LwColors.rimStrong),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      side: const BorderSide(color: Color(0x47FFFFFF), width: 1.5),
      checkColor: const WidgetStatePropertyAll(LwColors.white),
      fillColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? tone.tone : LwColors.glass),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: tone.tone,
      inactiveTrackColor: const Color(0x14FFFFFF),
      thumbColor: LwColors.white,
      overlayColor: tone.tone.withValues(alpha: 0.25),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: tone.light,
      linearTrackColor: const Color(0x14FFFFFF),
      circularTrackColor: Colors.transparent,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: LwColors.glass,
      side: rim,
      shape: const StadiumBorder(),
      labelStyle: text.labelLarge,
    ),
    dividerTheme:
        const DividerThemeData(color: LwColors.hairline, thickness: 1),
    listTileTheme: const ListTileThemeData(
      enableFeedback: false,
      iconColor: LwColors.text,
      textColor: LwColors.text,
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      shape: Border(),
      collapsedShape: Border(),
      iconColor: LwColors.text2,
      collapsedIconColor: LwColors.text2,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
          color: LwColors.neutral800,
          borderRadius: BorderRadius.circular(LwRadius.small)),
      textStyle: text.labelMedium,
    ),
  );
  // Every InkWell and Material button splashes on press, including the numpad
  // and the hub cards. One factory covers them without wiring each onTap.
  return withButtonSound(theme);
}

/// Screen change: the old screen fades out, then the new one fades in while
/// sliding in from a tenth of the width. Back plays it the other way round.
class LwPageTransitionsBuilder extends PageTransitionsBuilder {
  const LwPageTransitionsBuilder();

  @override
  Duration get transitionDuration => LwMotion.base;

  @override
  Duration get reverseTransitionDuration => LwMotion.fast;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      LwPageTransition(
          animation: animation,
          secondaryAnimation: secondaryAnimation,
          child: child);
}

/// The motion of [LwPageTransitionsBuilder], also used by the router.
class LwPageTransition extends StatefulWidget {
  const LwPageTransition({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<LwPageTransition> createState() => _LwPageTransitionState();
}

class _LwPageTransitionState extends State<LwPageTransition> {
  // Entering: wait out the old screen's fade (the first 30%), then arrive.
  // Leaving on back: gone in the first 30%.
  late CurvedAnimation _fadeIn;
  late CurvedAnimation _slide;
  // Covered by a new screen: gone in its first 30%. Uncovered on back: back
  // once the screen on top has left.
  late CurvedAnimation _cover;

  static final _offset =
      Tween<Offset>(begin: const Offset(0.1, 0), end: Offset.zero);
  static final _uncovered = Tween<double>(begin: 1, end: 0);

  @override
  void initState() {
    super.initState();
    _wire();
  }

  @override
  void didUpdateWidget(LwPageTransition old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation ||
        old.secondaryAnimation != widget.secondaryAnimation) {
      _unwire();
      _wire();
    }
  }

  void _wire() {
    _fadeIn = CurvedAnimation(
      parent: widget.animation,
      curve: const Interval(0.3, 1, curve: LwMotion.enter),
      reverseCurve: const Interval(0.7, 1),
    );
    _slide = CurvedAnimation(
      parent: widget.animation,
      curve: LwMotion.enter,
      reverseCurve: const Interval(0.7, 1),
    );
    _cover = CurvedAnimation(
      parent: widget.secondaryAnimation,
      curve: const Interval(0, 0.3),
      reverseCurve: const Interval(0, 0.7),
    );
  }

  void _unwire() {
    _fadeIn.dispose();
    _slide.dispose();
    _cover.dispose();
  }

  @override
  void dispose() {
    _unwire();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Reduced motion: no slide, the fades stay.
    final still = MediaQuery.disableAnimationsOf(context);
    Widget child = widget.child;
    if (!still) {
      child = SlideTransition(position: _offset.animate(_slide), child: child);
    }
    return FadeTransition(
      opacity: _uncovered.animate(_cover),
      child: FadeTransition(opacity: _fadeIn, child: child),
    );
  }
}

/// [theme] with the tap click on every InkWell.
ThemeData withButtonSound(ThemeData theme) =>
    theme.copyWith(splashFactory: _ButtonSoundSplash(theme.splashFactory));

class _ButtonSoundSplash extends InteractiveInkFeatureFactory {
  const _ButtonSoundSplash(this._delegate);

  final InteractiveInkFeatureFactory _delegate;

  @override
  InteractiveInkFeature create({
    required MaterialInkController controller,
    required RenderBox referenceBox,
    required Offset position,
    required Color color,
    required TextDirection textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    ShapeBorder? customBorder,
    double? radius,
    VoidCallback? onRemoved,
  }) {
    AppSounds.play(AppSound.button);
    return _delegate.create(
      controller: controller,
      referenceBox: referenceBox,
      position: position,
      color: color,
      textDirection: textDirection,
      containedInkWell: containedInkWell,
      rectCallback: rectCallback,
      borderRadius: borderRadius,
      customBorder: customBorder,
      radius: radius,
      onRemoved: onRemoved,
    );
  }
}
