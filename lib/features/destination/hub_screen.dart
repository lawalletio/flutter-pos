import 'dart:ui' show ImageFilter;

import 'package:go_router/go_router.dart';

import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../core/ui.dart';
import '../../core/widgets.dart';
import '../../data/nostr/catalog_service.dart';
import '../../data/nostr/profile_service.dart';
import '../../domain/config/address_history.dart';
import '../../domain/config/session.dart';
import '../../domain/config/settings_state.dart';
import '../../domain/order/order_reset.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Destination hub — shows the merchant's menu (only when they publish a
/// catalog on nostr) plus the POS modes. The address header is a full-width dropdown
/// listing the history of used Lightning Addresses (persisted), each removable
/// via an X, plus an "enter another address" action; opening it blurs the hub.
class HubScreen extends StatefulWidget {
  final String address;
  final bool openMenu; // preview affordance: auto-open the address dropdown
  const HubScreen({
    super.key,
    this.address = '',
    this.openMenu = false,
  });

  @override
  State<HubScreen> createState() => _HubScreenState();
}

class _HubScreenState extends State<HubScreen> {
  final GlobalKey _toggleKey = GlobalKey();
  OverlayEntry? _dropdownEntry;
  String? _avatar; // resolved Nostr profile picture for the current address

  bool get _isOpen => _dropdownEntry != null;

  @override
  void initState() {
    super.initState();
    _initOnce();
    _syncToAddress();
  }

  @override
  void didUpdateWidget(covariant HubScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.address == widget.address) return;

    // go_router keys its pages by PATH, not by query string, so picking another
    // merchant from the dropdown re-enters `/hub?address=…` on this very same
    // State and initState never runs again. Everything derived from the address
    // has to be redone here — otherwise the hub keeps showing the previous
    // merchant's avatar and never looks up the new one's catalog at all.
    _syncToAddress();
    addressHistory.add(widget.address).ignore(); // keep the MRU order honest
  }

  /// Everything keyed to the selected merchant. Runs on first build, and again
  /// on every switch.
  void _syncToAddress() {
    final address = widget.address;

    // The route is the source of truth for who we are selling as. Without this,
    // a cold start straight into `/hub?address=X` leaves `merchantAddress` at
    // its default, so the menu would come from one merchant while
    // PaymentScreen charges another.
    merchantAddress.value = address;
    if (address.trim().isEmpty) return;

    // Re-ask the relays rather than ensureLoaded: a different merchant is
    // exactly when the previous catalog is worthless, and switching back to one
    // seen minutes ago should still show today's prices, not the TTL's copy.
    // Also tells the menu card below whether this merchant publishes at all.
    catalog.revalidate(address).ignore();

    // Drop the previous merchant's picture immediately; do not leave their face
    // on somebody else's till. (Null on first build, so no setState needed.)
    if (_avatar != null) setState(() => _avatar = null);
    _resolveAvatar(address);
  }

  Future<void> _resolveAvatar(String address) async {
    final url = await nostrProfile.avatarFor(address);
    // A quick A→B switch can land A's avatar after B's; ignore the stale one.
    if (mounted && url != null && widget.address == address) {
      setState(() => _avatar = url);
    }
  }

  /// Avatar (if resolved) to the left of the address, else the storefront icon.
  Widget _leading() {
    final store = Icon(LucideIcons.store, color: context.tone.light);
    if (_avatar == null) return store;
    return ClipOval(
      child: Image.network(
        _avatar!,
        width: 34,
        height: 34,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => store,
      ),
    );
  }

  @override
  void dispose() {
    _dropdownEntry?.remove();
    _dropdownEntry = null;
    super.dispose();
  }

  /// Setup that does not depend on which merchant is selected. The history load
  /// must finish before the first add, or the add is clobbered by the read.
  Future<void> _initOnce() async {
    await addressHistory.load();
    await addressHistory.add(widget.address); // record the active address
    if (widget.openMenu) {
      // Seed a couple of extra addresses so the dropdown has a list to show.
      await addressHistory.add('merch@lacrypta.ar');
      await addressHistory.add('comida@lacrypta.ar');
      await addressHistory.add(widget.address);
      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openDropdown());
      }
    }
  }

  void _toggleDropdown() => _isOpen ? _closeDropdown() : _openDropdown();

  void _closeDropdown() {
    if (!_isOpen) return;
    _dropdownEntry?.remove();
    _dropdownEntry = null;
    if (mounted) setState(() {}); // flip the toggle arrow
  }

  void _openDropdown() {
    if (_isOpen) return;
    final box = _toggleKey.currentContext?.findRenderObject() as RenderBox?;
    final overlayBox =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlayBox == null) return;
    final size = box.size;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);

    _dropdownEntry = OverlayEntry(
      builder: (ctx) => Stack(
        children: [
          // Blur backdrop — tap anywhere outside to dismiss.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeDropdown,
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                child: Container(color: Colors.black.withValues(alpha: 0.28)),
              ),
            ),
          ),
          // Dropdown card — full width, aligned to the toggle.
          Positioned(
            left: topLeft.dx,
            top: topLeft.dy + size.height + 6,
            width: size.width,
            child: _dropdownCard(),
          ),
        ],
      ),
    );
    Overlay.of(context).insert(_dropdownEntry!);
    setState(() {}); // flip the toggle arrow
  }

  Widget _dropdownCard() {
    return Material(
      color: AppColors.surface,
      elevation: 6,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LwRadius.panel),
          side: const BorderSide(color: LwColors.rimStrong)),
      clipBehavior: Clip.antiAlias,
      child: ValueListenableBuilder<List<String>>(
        valueListenable: addressHistory.notifier,
        builder: (context, history, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 6),
            for (final addr in history) _addressItem(addr),
            if (history.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(context.tr('Sin historial'),
                    style:
                        const TextStyle(color: AppColors.muted, fontSize: 16)),
              ),
            const Divider(height: 1, indent: 14, endIndent: 14),
            _addNewAddressItem(),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }

  void _select(String addr) {
    _closeDropdown();
    merchantAddress.value = addr;
    context.go('/hub?address=${Uri.encodeComponent(addr)}');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const PosAppBar(showBack: false),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.only(bottom: 10, top: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: () {
                resetOrder();
                endSession();
                context.go('/');
              },
              style: lwGlassStyle(
                      height: LwSize.buttonSm, foreground: AppColors.error)
                  .copyWith(
                minimumSize:
                    const WidgetStatePropertyAll(Size(0, LwSize.buttonSm)),
                textStyle: const WidgetStatePropertyAll(TextStyle(
                    fontFamily: LwFonts.sans,
                    fontSize: 14,
                    fontWeight: FontWeight.w600)),
              ),
              icon: const Icon(LucideIcons.logOut, size: 18),
              label: Text(context.tr('Cerrar sesión')),
            ),
          ],
        ),
      ),
      body: PosBody(
        child: ListView(
          children: [
            LwRise(child: _addressToggle()),
            const SizedBox(height: LwSpace.s5),
            // The menu card exists only when this merchant actually publishes a
            // catalog on nostr. No bundled venue list to fall back on any more.
            ValueListenableBuilder<CatalogResult?>(
              valueListenable: catalog.notifier,
              builder: (context, result, _) {
                final forThisAddress =
                    result?.address == widget.address.trim().toLowerCase();
                if (!forThisAddress || !result!.hasProducts) {
                  return const SizedBox.shrink();
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _SectionLabel('Menú'),
                    PosCard(
                      icon: LucideIcons.utensilsCrossed,
                      label: context.tr('Menú'),
                      onTap: () => context.push('/cart'),
                    ),
                    const SizedBox(height: LwSpace.s5),
                  ],
                );
              },
            ),
            const _SectionLabel('Modos'),
            LwRise(
              index: 1,
              child: PosCard(
                icon: LucideIcons.calculator,
                label: context.tr('Caja registradora'),
                sublabel: context.tr('Cobrar un monto manual'),
                onTap: () => context.push('/paydesk'),
              ),
            ),
            const SizedBox(height: LwSpace.s3),
            LwRise(
              index: 2,
              child: PosCard(
                icon: LucideIcons.receiptText,
                label: context.tr('Órdenes'),
                sublabel: context.tr('Historial de la sesión'),
                onTap: () => context.push('/orders'),
              ),
            ),
            ValueListenableBuilder<SettingsState>(
              valueListenable: appSettings,
              builder: (context, s, _) => s.tabEnabled
                  ? Padding(
                      padding: const EdgeInsets.only(top: LwSpace.s3),
                      child: PosCard(
                        icon: LucideIcons.wallet,
                        label: context.tr('Cuentas abiertas'),
                        sublabel: context.tr('Tabs de clientes'),
                        onTap: () => context.push('/tab'),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  /// The address chip at the top: whose till this is. Opens the dropdown.
  Widget _addressToggle() {
    final tone = context.tone;
    return LwPressable(
      key: _toggleKey,
      radius: LwRadius.control,
      onTap: _toggleDropdown,
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: LwSpace.s4, vertical: LwSpace.s3),
        decoration: BoxDecoration(
          color: tone.tone.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(LwRadius.control),
          border: Border.all(color: tone.tone.withValues(alpha: 0.38)),
        ),
        child: Row(
          children: [
            _leading(),
            const SizedBox(width: LwSpace.s3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.tr('Dirección Lightning'),
                      upper: true,
                      style: TextStyle(
                          fontFamily: LwFonts.mono,
                          fontSize: 9,
                          fontWeight: FontWeight.w500,
                          letterSpacing: 0.9,
                          color: tone.light)),
                  const SizedBox(height: LwSpace.s1),
                  Text(widget.address,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w500)),
                ],
              ),
            ),
            Icon(_isOpen ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                color: LwColors.text2),
          ],
        ),
      ),
    );
  }

  Widget _addressItem(String addr) {
    final isCurrent = addr == widget.address;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: () => _select(addr),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              child: Row(
                children: [
                  if (isCurrent)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Icon(LucideIcons.check,
                          size: 18, color: AppColors.primaryLight),
                    ),
                  Expanded(
                    child: Text(addr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight:
                                isCurrent ? FontWeight.w600 : FontWeight.w400,
                            color: isCurrent ? AppColors.primaryLight : null)),
                  ),
                ],
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: context.tr('Eliminar del historial'),
          icon: const Icon(LucideIcons.x, size: 18, color: AppColors.muted),
          onPressed: () => addressHistory.remove(addr),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  /// Bottom entry of the address dropdown: enter a different Lightning Address.
  /// Logs out (clears the current order) and returns to the Home entry screen.
  Widget _addNewAddressItem() {
    return InkWell(
      onTap: () {
        _closeDropdown();
        resetOrder();
        endSession();
        context.go('/');
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        child: Row(
          children: [
            const Icon(LucideIcons.circlePlus,
                size: 20, color: AppColors.primaryLight),
            const SizedBox(width: 10),
            Text(context.tr('Ingresar otra dirección'),
                style: const TextStyle(
                    fontSize: 16,
                    color: AppColors.primaryLight,
                    fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: LwSpace.s3, left: LwSpace.s1),
        child: LwLabel(context.tr(text.toUpperCase())),
      );
}
