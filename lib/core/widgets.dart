import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/nostr/relay_sync_service.dart';
import '../domain/config/session.dart';
import 'flow_lock.dart';
import 'i18n.dart';
import 'pin_dialog.dart';
import 'theme.dart';
import 'ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Shared UI building blocks for the POS screens.

/// [draw] rasterized once into a [width]×[height] px bitmap. Impeller has no
/// raster cache, so a static layer is re-shaded every frame anything on screen
/// animates; radial, sweep and diagonal gradients are slow on the Z92's GPU,
/// a bitmap of them is ~free.
ui.Image recordImage(int width, int height, void Function(Canvas canvas) draw) {
  final recorder = ui.PictureRecorder();
  draw(Canvas(recorder));
  final picture = recorder.endRecording();
  final image = picture.toImageSync(math.max(1, width), math.max(1, height));
  picture.dispose();
  return image;
}

/// [painter]'s QR drawn once into a bitmap, [size] wide or as wide as it can
/// be, like a `QrImageView` with no padding. A live `QrImageView` re-draws
/// every module each frame anything on screen animates (a spinner, a
/// breathing dot): ~28 ms a frame on the Z92.
class BakedQr extends StatefulWidget {
  const BakedQr(
      {super.key, required this.painter, required this.moduleCount, this.size});
  final QrPainter painter;

  /// The painted code's [QrCode.moduleCount]. QrPainter rounds a module to the
  /// nearest half pixel; rounded up, the code outgrows the bitmap and its
  /// edges are cut off. Sizing the bitmap to a whole number of half-pixel
  /// modules keeps every module in.
  final int moduleCount;
  final double? size;

  @override
  State<BakedQr> createState() => _BakedQrState();
}

class _BakedQrState extends State<BakedQr> {
  ui.Image? _image;
  QrPainter? _painter;

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final side = widget.size ?? box.biggest.shortestSide;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final n = widget.moduleCount;
        final module = (side * dpr / n * 2).floorToDouble() / 2;
        final px = (module * n).round();
        final painter = _painter;
        if (_image?.width != px ||
            painter == null ||
            widget.painter.shouldRepaint(painter)) {
          _image?.dispose();
          _image = recordImage(px, px,
              (c) => widget.painter.paint(c, Size.square(px.toDouble())));
          _painter = widget.painter;
        }
        return SizedBox.square(
          dimension: side,
          child: Center(
            child: Semantics(
              label: 'qr code',
              child: RawImage(
                  image: _image,
                  width: px / dpr,
                  height: px / dpr,
                  fit: BoxFit.fill),
            ),
          ),
        );
      });
}

/// The tone as light, not as a fill: a dome of the page tone from above and a
/// softer pool low on one side, on Night. One sits behind every route (see
/// app.dart); a page of another subject wraps itself in its own.
///
/// Baked once into a quarter-resolution bitmap: two full-screen radial
/// gradients are smooth enough that the upscale is invisible, and a blit is
/// far cheaper than re-shading every pixel under each animation frame.
class LwBackdrop extends StatelessWidget {
  const LwBackdrop({super.key, this.tone = LwTone.lightning, this.child});

  final LwTone tone;
  final Widget? child;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: CustomPaint(painter: _BackdropPainter(tone))),
          if (child != null) child!,
        ],
      );
}

class _BackdropPainter extends CustomPainter {
  const _BackdropPainter(this.tone);

  final LwTone tone;

  static const _scale = 4;
  // One per tone and size: the window's, and a page's own of another tone.
  static final _baked = <(LwTone, int, int), ui.Image>{};

  @override
  void paint(Canvas canvas, Size size) {
    final w = math.max(1, (size.width / _scale).ceil());
    final h = math.max(1, (size.height / _scale).ceil());
    var image = _baked[(tone, w, h)];
    if (image == null) {
      // A rotation or a resized window: drop what no longer fits.
      if (_baked.length >= 6) {
        for (final old in _baked.values) {
          old.dispose();
        }
        _baked.clear();
      }
      image = _baked[(tone, w, h)] = recordImage(w, h, (c) {
        final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
        c.drawRect(rect, Paint()..color = LwColors.night);
        void light(Color color, double alpha, Offset centre, double radius) =>
            c.drawRect(
                rect,
                Paint()
                  ..shader = ui.Gradient.radial(centre, radius, [
                    color.withValues(alpha: alpha),
                    color.withValues(alpha: alpha * 0.35),
                    color.withValues(alpha: 0),
                  ], const [
                    0,
                    0.55,
                    1
                  ]));
        // Sizes are relative to the width of the surface.
        light(tone.pool, tone.poolAlpha, Offset(w * tone.poolX, h * 0.66),
            w * 0.85);
        light(tone.tone, tone.domeAlpha, Offset(w * 0.5, h * 0.2), w * 1.05);
      });
    }
    canvas.drawImageRect(image, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Offset.zero & size, Paint()..filterQuality = FilterQuality.low);
  }

  @override
  bool shouldRepaint(_BackdropPainter old) => old.tone != tone;
}

/// A toast: what happened, with the icon that says whether it went well.
/// Red and green never speak alone.
SnackBar lwToast(String message, {bool error = false}) {
  final color = error ? LwColors.danger : LwColors.success;
  return SnackBar(
    content: Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15), shape: BoxShape.circle),
          child: Icon(error ? LucideIcons.x : LucideIcons.check,
              size: 18, color: color),
        ),
        const SizedBox(width: LwSpace.s3),
        Expanded(child: Text(message, softWrap: true)),
      ],
    ),
  );
}

/// Press feedback for anything tappable that is not a Material button: it
/// scales down a touch and comes back. The InkWell inside keeps the tap
/// click (see `withButtonSound`) and the semantics.
class LwPressable extends StatefulWidget {
  const LwPressable({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.radius = LwRadius.panel,
    this.scale = LwMotion.rowPressScale,
  });

  final Widget child;
  final VoidCallback? onTap; // null: disabled
  final VoidCallback? onLongPress;
  final double radius;
  final double scale;

  @override
  State<LwPressable> createState() => _LwPressableState();
}

class _LwPressableState extends State<LwPressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) => AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: LwMotion.press,
        curve: Curves.easeOut,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(widget.radius),
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            onHighlightChanged: (down) => setState(() => _down = down),
            child: widget.child,
          ),
        ),
      );
}

/// The brand card: a diagonal gradient lit from the top left that falls to
/// black at the bottom right, with a 1 px rim. No shadow; the rim does the
/// work. [lit] marks the chosen one: a rim and a tint in the page tone.
class LwCard extends StatelessWidget {
  const LwCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(LwSpace.s4),
    this.radius = LwRadius.panel,
    this.lit = false,
    this.onTap,
    this.onLongPress,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool lit;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final card = DecoratedBox(
      decoration:
          LwCardDecoration(radius: radius, lit: lit ? context.tone.tone : null),
      child: Padding(padding: padding, child: child),
    );
    if (onTap == null && onLongPress == null) return card;
    return LwPressable(
        radius: radius, onTap: onTap, onLongPress: onLongPress, child: card);
  }
}

/// The look of [LwCard] as a [Decoration], for a Container that only needs
/// the surface. [lit] is the colour of a chosen card's rim and tint.
class LwCardDecoration extends Decoration {
  const LwCardDecoration({this.radius = LwRadius.panel, this.lit});

  final double radius;
  final Color? lit;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _CardPainter(radius, lit);

  // A Container with a clipBehavior clips its child to this.
  @override
  Path getClipPath(Rect rect, TextDirection textDirection) =>
      Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));

  @override
  bool operator ==(Object other) =>
      other is LwCardDecoration && other.radius == radius && other.lit == lit;

  @override
  int get hashCode => Object.hash(radius, lit);
}

class _CardPainter extends BoxPainter {
  _CardPainter(this.radius, this.lit);

  final double radius;
  final Color? lit;

  /// The gradient, baked once and stretched corner to corner: a texture
  /// lookup per pixel instead of a gradient shader under every animation.
  static const _px = 64;
  static ui.Image? _gradient;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size!;
    final image = _gradient ??= recordImage(
        _px,
        _px,
        (c) => c.drawRect(
            const Rect.fromLTWH(0, 0, 64, 64),
            Paint()
              ..shader = ui.Gradient.linear(Offset.zero, const Offset(64, 64),
                  LwColors.cardGradient, LwColors.cardGradientStops)));
    final shape = RRect.fromRectAndRadius(
        (offset & size).deflate(0.5), Radius.circular(radius));
    final stretch = Float64List(16)
      ..[0] = size.width / _px
      ..[5] = size.height / _px
      ..[10] = 1
      ..[12] = offset.dx
      ..[13] = offset.dy
      ..[15] = 1;
    canvas.drawRRect(
        shape,
        Paint()
          ..shader = ui.ImageShader(
              image, TileMode.clamp, TileMode.clamp, stretch,
              filterQuality: FilterQuality.low));
    final lit = this.lit;
    if (lit != null) {
      canvas.drawRRect(shape, Paint()..color = lit.withValues(alpha: 0.09));
    }
    canvas.drawRRect(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = lit?.withValues(alpha: 0.55) ?? LwColors.rim);
  }
}

/// A card surface that ink can splash on: what a `Material` of the surface
/// colour used to be. Its child's InkWells are clipped to its corners.
class LwSurface extends StatelessWidget {
  const LwSurface({
    super.key,
    required this.child,
    this.radius = LwRadius.panel,
    this.lit,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final double radius;
  final Color? lit;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: LwCardDecoration(radius: radius, lit: lit),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(radius),
          clipBehavior: clipBehavior,
          child: child,
        ),
      );
}

/// Glass: white at 5% with a 1 px rim. Fields, keys and quiet controls.
class LwGlass extends StatelessWidget {
  const LwGlass({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = LwRadius.control,
    this.onTap,
    this.pressScale = LwMotion.pressScale,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final VoidCallback? onTap;
  final double pressScale;

  @override
  Widget build(BuildContext context) {
    final glass = DecoratedBox(
      decoration: BoxDecoration(
        color: LwColors.glass,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: LwColors.rimStrong),
      ),
      child: Padding(padding: padding, child: child),
    );
    if (onTap == null) return glass;
    return LwPressable(
        radius: radius, scale: pressScale, onTap: onTap, child: glass);
  }
}

/// An eyebrow: mono capitals in the light step of the tone, led by `//`.
class LwLabel extends StatelessWidget {
  const LwLabel(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? context.tone.light;
    final style = TextStyle(
      fontFamily: LwFonts.mono,
      fontSize: 11,
      fontWeight: FontWeight.w500,
      letterSpacing: 11 * 0.14,
      height: 1,
      color: color,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('// ',
            style: style.copyWith(color: color.withValues(alpha: 0.45))),
        Flexible(child: Text(text, upper: true, style: style)),
      ],
    );
  }
}

/// An icon in its square: a tint of [color] (the page tone when null).
class LwIconTile extends StatelessWidget {
  const LwIconTile(this.icon, {super.key, this.color, this.size = LwSize.tile});

  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tone = context.tone;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: (color ?? tone.tone).withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(LwRadius.tile),
        border: Border.all(color: (color ?? tone.tone).withValues(alpha: 0.38)),
      ),
      child: Icon(icon, size: size * 0.5, color: color ?? tone.light),
    );
  }
}

/// The LaWallet logo, [height] tall. Always the file; never retyped.
class LwLogo extends StatelessWidget {
  const LwLogo({super.key, this.height = 26});

  final double height;

  @override
  Widget build(BuildContext context) => Image.asset(
        'assets/images/lawallet_logo.png',
        height: height,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'LaWallet',
      );
}

/// The segmented switch: a glass pill whose active segment takes the tone and
/// slides to the choice.
class LwSegmented<T> extends StatelessWidget {
  const LwSegmented({
    super.key,
    required this.values,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final List<T> values;
  final String Function(T) label;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final index = math.max(0, values.indexOf(value));
    // -1 at the first segment, 1 at the last.
    final x = values.length < 2 ? 0.0 : index / (values.length - 1) * 2 - 1;
    return Container(
      height: LwSize.touch,
      padding: const EdgeInsets.all(LwSpace.s1),
      decoration: const ShapeDecoration(
        color: LwColors.glass,
        shape: StadiumBorder(side: BorderSide(color: LwColors.rimStrong)),
      ),
      child: Stack(
        children: [
          AnimatedAlign(
            alignment: Alignment(x, 0),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 280),
            curve: LwMotion.pop,
            child: FractionallySizedBox(
              widthFactor: 1 / values.length,
              heightFactor: 1,
              child:
                  CustomPaint(painter: LitPillPainter(fill: context.tone.tone)),
            ),
          ),
          Row(
            children: [
              for (final v in values)
                Expanded(
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      customBorder: const StadiumBorder(),
                      onTap: () => onChanged(v),
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: LwMotion.control,
                          style: TextStyle(
                            fontFamily: LwFonts.sans,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: v == value ? LwColors.white : LwColors.text2,
                          ),
                          child: Text(label(v)),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Content that rises 24 dp and fades in, [index] × 80 ms after its
/// siblings: the intro of a home screen. Five items at most; the rest of a
/// list appears together.
class LwRise extends StatefulWidget {
  const LwRise({super.key, this.index = 0, required this.child});

  final int index;
  final Widget child;

  @override
  State<LwRise> createState() => _LwRiseState();
}

class _LwRiseState extends State<LwRise> with SingleTickerProviderStateMixin {
  static const _rise = 560;
  static const _gap = 80;

  late final int _delay = math.min(widget.index, 4) * _gap;
  // One controller covers the wait and the rise, so there is no timer to
  // outlive the widget.
  late final _ctrl = AnimationController(
      vsync: this, duration: Duration(milliseconds: _delay + _rise));
  late final _t = CurvedAnimation(
      parent: _ctrl,
      curve: Interval(_delay / (_delay + _rise), 1, curve: LwMotion.enter));

  @override
  void initState() {
    super.initState();
    _ctrl.forward();
  }

  @override
  void dispose() {
    _t.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    return FadeTransition(
      opacity: _t,
      child: AnimatedBuilder(
        animation: _t,
        builder: (context, child) => Transform.translate(
            offset: Offset(0, 24 * (1 - _t.value)), child: child),
        child: widget.child,
      ),
    );
  }
}

/// Top app bar with an optional back button and a settings gear (mirrors the
/// webapp's `layout/top.tsx` + `Navbar`).
///
/// Also the till's lock: [lockFlow] screens show a lock that keeps the till in
/// that flow (see [lockableFlows]). While locked every screen of the flow
/// shows only the unlock, which asks for the PIN and goes back to the hub.
class PosAppBar extends StatelessWidget implements PreferredSizeWidget {
  final String? title;
  final bool showBack;
  final bool showSettings;

  /// Where the gear goes. The rueda points it at its own config.
  final String settingsRoute;

  /// Relay replication indicator, left of the settings gear. Spins while a
  /// sync is running; tapping it opens the progress and the log.
  final bool showSync;

  /// Screen-specific buttons, before the sync indicator and the gear.
  final List<Widget> actions;

  /// Opens the on-device log of every generated invoice.
  final bool showInvoiceDebug;

  /// Replaces the default pop. The payment wheel uses this to skip success.
  final VoidCallback? onBack;

  /// The flow this screen starts, a key of [lockableFlows]. Shows the lock.
  final String? lockFlow;

  const PosAppBar({
    super.key,
    this.title,
    this.showBack = true,
    this.showSettings = true,
    this.settingsRoute = '/settings',
    this.showSync = true,
    this.actions = const [],
    this.showInvoiceDebug = true,
    this.onBack,
    this.lockFlow,
  });

  @override
  Size get preferredSize => const Size.fromHeight(72);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: lockedFlow,
      builder: (context, locked, _) {
        final isLocked = locked != null;
        // The flow's first screen has nothing of the flow behind it.
        final atStart = isLocked && locked == lockFlow;
        return PopScope(
          canPop: !atStart,
          child: _bar(context, isLocked: isLocked, atStart: atStart),
        );
      },
    );
  }

  Widget _bar(BuildContext context,
      {required bool isLocked, required bool atStart}) {
    final back = showBack && !atStart;
    return AppBar(
      toolbarHeight: 72,
      leadingWidth: 68,
      titleSpacing: back ? LwSpace.s2 : LwSpace.s4,
      centerTitle: false,
      automaticallyImplyLeading: false,
      leading: back
          ? Padding(
              padding: const EdgeInsets.only(left: LwSpace.s4),
              child: Center(
                child: LwGlass(
                  radius: 26,
                  onTap: onBack ??
                      () =>
                          context.canPop() ? context.pop() : context.go('/hub'),
                  child: const SizedBox(
                    width: 50,
                    height: 50,
                    child: Icon(LucideIcons.arrowLeft, size: 24),
                  ),
                ),
              ),
            )
          : null,
      title: title == null ? null : Text(title!),
      actions: [
        ...actions,
        if (showInvoiceDebug && !isLocked)
          IconButton(
            tooltip: context.tr('Invoices generadas').toUpperCase(),
            icon: const Icon(LucideIcons.bug, size: 24, color: LwColors.text2),
            onPressed: () => context.push('/invoice-debug'),
          ),
        if (showSync && !isLocked) const _SyncAction(),
        // Not mid-charge or mid-print: those screens hide back too.
        FlowLockButton(flow: lockFlow, enabled: showBack),
        if (showSettings && !isLocked)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IconButton(
              icon: const Icon(LucideIcons.settings, size: 24),
              onPressed: () => context.push(settingsRoute),
            ),
          ),
      ],
    );
  }
}

/// The till's lock (see [lockableFlows]). Unlocked, on a [flow] screen, it
/// locks to that flow; locked, on any screen, it asks for the PIN, unlocks and
/// goes back to the hub. Nothing otherwise.
class FlowLockButton extends StatelessWidget {
  const FlowLockButton({super.key, this.flow, this.enabled = true, this.color});

  final String? flow;
  final bool enabled;

  /// Of the open lock; the closed one is always the primary color.
  final Color? color;

  Future<void> _unlock(BuildContext context) async {
    if (!await confirmMiniappPin(context, action: 'Desbloquear')) return;
    lockedFlow.value = null;
    if (context.mounted) {
      context.go(merchantAddress.value.isEmpty ? '/' : '/hub');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: lockedFlow,
      builder: (context, locked, _) {
        if (locked != null) {
          return IconButton(
            key: const Key('flow-unlock'),
            tooltip: context.tr('Desbloquear').toUpperCase(),
            icon: Icon(LucideIcons.lock, size: 24, color: context.tone.light),
            onPressed: enabled ? () => _unlock(context) : null,
          );
        }
        if (flow == null) return const SizedBox.shrink();
        return IconButton(
          key: const Key('flow-lock'),
          tooltip: context.tr('Bloquear').toUpperCase(),
          icon: Icon(LucideIcons.lockOpen, size: 24, color: color),
          onPressed: () => lockedFlow.value = flow,
        );
      },
    );
  }
}

/// Large tappable card used on the hub for venues and modes.
class PosCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? sublabel;
  final VoidCallback? onTap; // null: disabled
  const PosCard({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.sublabel,
  });

  @override
  Widget build(BuildContext context) {
    return LwCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(
          vertical: LwSpace.s4 + 2, horizontal: LwSpace.s4),
      child: Row(
        children: [
          LwIconTile(icon),
          const SizedBox(width: LwSpace.s4 - 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w600)),
                if (sublabel != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(sublabel!,
                        style: const TextStyle(
                            fontSize: 13, color: AppColors.muted)),
                  ),
              ],
            ),
          ),
          const Icon(LucideIcons.chevronRight, size: 22, color: LwColors.text3),
        ],
      ),
    );
  }
}

/// Centered content column with a max width (POS runs portrait/narrow).
class PosBody extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const PosBody({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(
        horizontal: LwSpace.s4, vertical: LwSpace.s2),
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Relay replication status in the app bar.
///
/// Shows a spinner while events are being pushed to relays that were missing
/// them, a red badge when a relay refused, and nothing eye-catching once
/// everything is in sync — the point is to be ignorable until it matters.
class _SyncAction extends StatelessWidget {
  const _SyncAction();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncReport>(
      valueListenable: relaySync.notifier,
      builder: (context, r, _) {
        if (r.phase == SyncPhase.idle && r.relays.isEmpty) {
          return const SizedBox.shrink();
        }
        // Red only when the sync as a whole failed — i.e. no relay was
        // reachable. Policy refusals are expected on a backfill, and a single
        // dead relay is normal; alarming on either just teaches the operator to
        // ignore this icon.
        final failed = r.phase == SyncPhase.failed;
        return IconButton(
          tooltip: context.tr('Relays').toUpperCase(),
          onPressed: () => context.push('/relays'),
          icon: r.isRunning
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                )
              : Icon(
                  failed ? LucideIcons.cloudOff : LucideIcons.cloudCheck,
                  size: 24,
                  color: failed ? AppColors.error : null,
                ),
        );
      },
    );
  }
}
