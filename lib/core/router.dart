import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../domain/config/session.dart';
import '../domain/order/orders_store.dart';
import '../features/home/home_screen.dart';
import '../features/destination/hub_screen.dart';
import '../features/cart/menu_screen.dart';
import '../features/paydesk/paydesk_screen.dart';
import '../features/tip/tip_screen.dart';
import '../features/payment/payment_screen.dart';
import '../features/orders/invoice_debug_screen.dart';
import '../features/orders/orders_screen.dart';
import '../features/tab/tab_screen.dart';
import '../features/relays/relay_sync_screen.dart';
import '../features/prize/prize_wheel_screen.dart';
import '../features/settings/pin_settings_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/cards/cards_screen.dart';
import '../features/miniapps/rueda_screen.dart';
import '../features/miniapps/zape_screen.dart';
import '../features/wapu/wapu_history_screen.dart';
import '../features/wapu/wapu_screen.dart';
import '../features/wapu/wapu_settings_screen.dart';
import 'flow_lock.dart';
import 'theme.dart';

/// Every route changes with the brand's screen transition.
Page<void> _page(Widget child) => CustomTransitionPage<void>(
      child: child,
      transitionDuration: LwMotion.base,
      reverseTransitionDuration: LwMotion.fast,
      transitionsBuilder: (context, animation, secondaryAnimation, child) =>
          LwPageTransition(
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        child: child,
      ),
    );

final appRouter = GoRouter(
  initialLocation: '/',
  redirect: (c, s) => lockRedirect(s.uri.path),
  routes: [
    GoRoute(path: '/', pageBuilder: (c, s) => _page(const HomeScreen())),
    GoRoute(
      path: '/hub',
      pageBuilder: (c, s) => _page(
        HubScreen(
          address: hubAddressOr(s.uri.queryParameters['address']),
          openMenu: s.uri.queryParameters['menu'] == '1',
        ),
      ),
    ),
    // One cart route: the catalog is per merchant, resolved from the configured
    // Lightning Address, so there is nothing to name in the path.
    GoRoute(
      path: '/cart',
      pageBuilder: (c, s) => _page(MenuScreen(
        demo: s.uri.queryParameters['demo'] == '1',
      )),
    ),
    GoRoute(
        path: '/paydesk', pageBuilder: (c, s) => _page(const PaydeskScreen())),
    GoRoute(
      path: '/tip',
      pageBuilder: (c, s) {
        final sats = int.tryParse(s.uri.queryParameters['sats'] ?? '') ?? 0;
        return _page(
            TipScreen(amountSats: sats, back: s.uri.queryParameters['back']));
      },
    ),
    GoRoute(
      path: '/ruleta',
      pageBuilder: (c, s) {
        final back = s.uri.queryParameters['back'];
        return _page(PrizeWheelScreen(
          singleSpin: true,
          returnTo: back != null && back.isNotEmpty ? back : '/hub',
        ));
      },
    ),
    GoRoute(
      path: '/payment',
      pageBuilder: (c, s) {
        final sats = int.tryParse(s.uri.queryParameters['sats'] ?? '') ?? 0;
        final paid = s.uri.queryParameters['paid'] == '1';
        final order = s.extra;
        if (order is OrderRecord) {
          return _page(
              PaymentScreen.paid(order, back: s.uri.queryParameters['back']));
        }
        return _page(PaymentScreen(
          amountSats: sats,
          tipSats: int.tryParse(s.uri.queryParameters['tip'] ?? '') ?? 0,
          initiallyPaid: paid,
          openAddTab: s.uri.queryParameters['addtab'] == '1',
          back: s.uri.queryParameters['back'],
        ));
      },
    ),
    GoRoute(
        path: '/orders', pageBuilder: (c, s) => _page(const OrdersScreen())),
    GoRoute(
      path: '/invoice-debug',
      pageBuilder: (c, s) => _page(const InvoiceDebugScreen()),
    ),
    GoRoute(path: '/tab', pageBuilder: (c, s) => _page(const TabScreen())),
    GoRoute(
      path: '/settings',
      pageBuilder: (c, s) => _page(const SettingsScreen()),
      routes: [
        for (final section in SettingsSection.values)
          GoRoute(
            path: section.path,
            pageBuilder: (c, s) =>
                _page(SettingsSectionScreen(section: section)),
          ),
        GoRoute(
          path: 'pin',
          pageBuilder: (c, s) => _page(const PinSettingsScreen()),
        ),
      ],
    ),
    GoRoute(path: '/zape', pageBuilder: (c, s) => _page(const ZapeScreen())),
    GoRoute(path: '/cards', pageBuilder: (c, s) => _page(const CardsScreen())),
    GoRoute(
      path: '/rueda',
      pageBuilder: (c, s) => _page(const RuedaScreen()),
      routes: [
        GoRoute(
          path: 'config',
          pageBuilder: (c, s) => _page(const WheelSettingsScreen()),
        ),
      ],
    ),
    GoRoute(
      path: '/wapu',
      pageBuilder: (c, s) => _page(const WapuScreen()),
      routes: [
        GoRoute(
          path: 'config',
          pageBuilder: (c, s) => _page(const WapuSettingsScreen()),
        ),
        GoRoute(
          path: 'historial',
          pageBuilder: (c, s) => _page(const WapuHistoryScreen()),
        ),
      ],
    ),
    GoRoute(
        path: '/relays', pageBuilder: (c, s) => _page(const RelaySyncScreen())),
  ],
);
