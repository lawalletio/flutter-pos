import 'dart:async';
import 'dart:convert';

import 'package:bech32/bech32.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lawallet_pos/core/flow_lock.dart';
import 'package:lawallet_pos/core/i18n.dart';
import 'package:lawallet_pos/core/router.dart';
import 'package:lawallet_pos/core/sounds.dart';
import 'package:lawallet_pos/core/theme.dart';
import 'package:lawallet_pos/data/lnurl/lnurl_service.dart';
import 'package:lawallet_pos/domain/config/miniapp_pin.dart';
import 'package:lawallet_pos/domain/config/session.dart';
import 'package:lawallet_pos/domain/config/settings_state.dart';
import 'package:lawallet_pos/features/cards/cards_api.dart'
    show cardOwnerAddress;
import 'package:lawallet_pos/features/cards/cards_widgets.dart'
    show TokenScanPage;
import 'package:lawallet_pos/features/miniapps/miniapps.dart';
import 'package:lawallet_pos/features/wapu/wapu_account.dart';
import 'package:lawallet_pos/features/wapu/wapu_api.dart';
import 'package:lawallet_pos/features/wapu/wapu_receipt.dart'
    show shortDestination;
import 'package:lawallet_pos/features/wapu/wapu_screen.dart';
import 'package:lawallet_pos/features/wapu/wapu_settings_screen.dart';
import 'package:lawallet_pos/features/wapu/wapu_status_view.dart'
    show WapuStatusView;
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

const _me = 'shop@lacrypta.ar';
const _other = 'other@lacrypta.ar';

const _signIn = 'Ingresá con la dirección del comercio para usar Wapu';
const _configure = 'Configurá tu API key de Wapu';
const _invalidInvoice = 'El invoice no es válido';
const _notMainnet = 'El invoice no es de la red principal de Bitcoin';
const _noAmount = 'El invoice no tiene monto. Pedile al cliente uno con monto.';
const _expiresSoon =
    'El invoice vence en menos de 15 minutos. Pedile al cliente uno nuevo.';
const _lnurlHint = 'Eso es un LNURL. Pedile al cliente su lightning address';
const _notAnAddress = 'La lightning address no es válida';
const _unverified = 'No se pudo verificar la lightning address';
const _reconnecting = 'Problema en la conexión. Intentando reconectar.';

/// Looks like an invoice, and is too short to be one.
const _brokenInvoice = 'lnbc10u1p3xyz';
const _lnurl =
    'LNURL1DP68GURN8GHJ7UM5V93KKETJ9EHX2AMN9UH8WETVDSKKKMN0WAHZ7MRWW4'
    'EXCUP0DAJX2MRV92X9XP';

/// Answers each WapuPay request with [routes]`[METHOD path]` → (status, body).
class FakeNet implements HttpClientAdapter {
  FakeNet(this.routes);
  final Map<String, (int, Object)> routes;
  final calls = <String>[];

  /// The query of each of [calls].
  final queries = <Map<String, String>>[];

  /// The JSON body of each of [calls], or null when it sent none.
  final bodies = <Object?>[];

  /// The host each of [calls] went to.
  final hosts = <String>[];

  /// The API key each of [calls] carried.
  final keys = <Object?>[];

  /// Routes that fail as a transport error instead of answering.
  final failures = <String, DioException>{};

  /// Holds each request until the future it returns completes, when set. The
  /// answer is the one routed when the request came in, not when it is let go.
  Future<void> Function(RequestOptions o)? hold;

  @override
  Future<ResponseBody> fetch(
      RequestOptions o, Stream<Uint8List>? _, Future<void>? __) async {
    final key = '${o.method} ${o.uri.path}';
    calls.add(key);
    hosts.add(o.uri.host);
    keys.add(o.headers['X-API-Key']);
    queries.add(o.uri.queryParameters);
    bodies.add(o.data is String ? jsonDecode(o.data as String) : null);
    final failure = failures[key];
    final (code, body) = routes[key] ?? (404, {'error': 'nope'});
    await hold?.call(o);
    if (failure != null) throw failure;
    return ResponseBody.fromString(jsonEncode(body), code, headers: {
      'content-type': ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

/// Resolves nothing on the network: it records each address it is asked to
/// validate, then fails or waits when told to, and [resolve] answers the
/// addresses of [callbacks] alone.
class FakeLnurl extends LnurlService {
  /// Thrown by [validate].
  Object? fail;

  /// Holds [validate] until it completes, when set.
  Completer<void>? hold;

  final validated = <String>[];

  /// The callback [resolve] answers for each address it knows.
  final callbacks = <String, String>{};

  final resolved = <String>[];

  @override
  Future<void> validate(String address) async {
    validated.add(address);
    await hold?.future;
    if (fail != null) throw fail!;
  }

  @override
  Future<LnurlPayParams> resolve(String address) async {
    resolved.add(address);
    final callback = callbacks[address];
    if (callback == null) {
      throw LnurlException('La dirección no es una Lightning Address válida');
    }
    return LnurlPayParams(
        callback: callback, minSendable: 1000, maxSendable: 100000000);
  }
}

/// Answers [load] for the merchants in [holds] only when their completer does.
class SlowAccounts extends WapuAccounts {
  final holds = <String, Completer<WapuCredentials?>>{};

  @override
  Future<WapuCredentials?> load(String merchantAddress) =>
      holds[merchantAddress]?.future ?? super.load(merchantAddress);
}

/// A camera that shows nothing and scans what the test hands it.
class FakeScanner extends MobileScannerPlatform {
  final scans = StreamController<BarcodeCapture?>.broadcast();

  @override
  Stream<BarcodeCapture?> get barcodesStream => scans.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async =>
      const MobileScannerViewAttributes(
          cameraDirection: CameraFacing.back,
          currentTorchMode: TorchState.unavailable,
          size: Size(720, 1280));
  @override
  Future<void> stop() async {}
  @override
  Future<void> updateScanWindow(Rect? window) async {}
  @override
  Future<void> dispose() async {}
}

/// A device that already holds a key for each merchant of [keys].
void seed(Map<String, String> keys) =>
    FlutterSecureStorage.setMockInitialValues({
      'wapu.accounts': jsonEncode({
        for (final e in keys.entries)
          e.key: {'apiKey': e.value, 'baseUrl': kWapuDefaultBaseUrl},
      }),
    });

const _quoteRoute = 'GET /transactions/direct-fiat/quote';

/// The backend's answer to a quote. By default $ 15.000 buys 12.500 sats, with
/// a 1,5% fee in the price, a $ 1.000 minimum and liquidity.
(int, Object) quoteReply({
  int ars = 1500000,
  int out = 12500,
  int min = 100000,
  bool liquidity = true,
}) =>
    (
      200,
      {
        'amount_ars_cents': ars,
        'amount_out': out,
        'network_fee_out': 21,
        'total_amount_usdt': 10000,
        'fee_amount_usdt': 150,
        'min_amount_ars_cents': min,
        'liquidity_ok': liquidity,
      }
    );

/// An API whose quote fails in a way the client never reports.
class BrokenApi extends WapuApi {
  BrokenApi() : super(baseUrl: kWapuDefaultBaseUrl, apiKey: 'key-1');

  @override
  Future<WapuQuote> quote({int? arsCents, int? sats}) =>
      Future.error(StateError('boom'));
}

/// An API that quotes as usual and whose create fails in a way the client never
/// reports.
class BrokenCreateApi extends WapuApi {
  BrokenCreateApi(Dio dio)
      : super(baseUrl: kWapuDefaultBaseUrl, apiKey: 'key-1', dio: dio);

  @override
  Future<WapuOrder> createOrder(
          {required String address, int? arsCents, int? sats}) =>
      Future.error(StateError('boom'));
}

const _tentatives = '/transactions/direct-fiat/tentatives';
const _createRoute = 'POST $_tentatives';
const _fundRoute = 'POST $_tentatives/t1/funding';
const _detailRoute = 'GET $_tentatives/t1';

const _alias = 'mi.alias.cobro';
const _cvu = '0000003100012345678901';
const _hash =
    '3f9a1c0be2d84a76b5c3d1e0f9a8b7c6d5e4f30211223344556677889900aabb';

/// The backend's answer for the order [id]: by default one that waits for the
/// transfer, funded at $ 15.000,37. Only the orders that have bank details send
/// them: pass [bank] false for the others.
(int, Object) orderReply({
  String id = 't1',
  String status = 'FUNDING_ISSUED',
  String payout = 'waiting_ars',
  bool watch = true,
  bool bank = true,
  String alias = _alias,
  int ars = 1500037,
  int code = 200,
  String? hash,
  String? errorCode,
  Duration expiresIn = const Duration(minutes: 15),
}) =>
    (
      code,
      {
        'tentative_id': id,
        'type': 'crypto_purchase',
        'status': status,
        'payout_status': payout,
        'payout_address': 'alice@example.com',
        'amount_ars_cents': ars,
        'amount_out': 12500,
        'network_fee_out': 21,
        'expires_at': DateTime.now().toUtc().add(expiresIn).toIso8601String(),
        'late_watch_until': null,
        'watch_pending': watch,
        if (bank) 'alias': alias,
        if (bank) 'cvu': _cvu,
        'payment_hash': hash,
        'error_code': errorCode,
      }
    );

/// An order just created: the quoted amount, and no bank details yet.
(int, Object) createdReply(
        {String id = 't1', Duration expiresIn = const Duration(minutes: 15)}) =>
    orderReply(
        id: id,
        status: 'CREATED',
        watch: false,
        bank: false,
        ars: 1500000,
        code: 201,
        expiresIn: expiresIn);

/// What the backend says once the transfer was seen and the sats went out.
(int, Object) completedReply() => orderReply(
    status: 'COMPLETED',
    payout: 'completed',
    watch: false,
    bank: false,
    hash: _hash);

/// What the backend says when the customer's invoice expired before the sats
/// went out: the ARS were credited to the merchant's Wapu balance.
(int, Object) expiredInvoiceReply() => orderReply(
    status: 'SETTLED_TO_BALANCE',
    payout: 'settled_to_balance',
    watch: false,
    bank: false,
    errorCode: 'invoice_expired');

const _profileRoute = 'GET /users/profile';

/// The profile of the Wapu account whose username is [name].
(int, Object) profileReply(String name) => (
      200,
      {
        'username': name,
        'phone': '+5491100000000',
        'telegram': null,
        'email': 'shop@example.com',
        'npub': 'npub1x',
        'beta_version': true,
      }
    );

/// The message of an order credited to the balance after its invoice expired,
/// up to the account: its username follows, or `tu cuenta de Wapu.` when the
/// username is not known.
const _expiredInvoice = 'La orden expiró pero se detectó el depósito en ARS, '
    'el saldo fue acreditado en';

/// A BOLT11 invoice as a wallet makes it, but for the signature, which nothing
/// checks. By default it is a mainnet invoice for [sats] that has [left] to live
/// from now; [hrp] is the network and the amount when it is another.
String invoiceFor({
  int sats = 2500,
  String? hrp,
  Duration left = const Duration(hours: 1),
}) {
  // The words of [n], most significant first: [count] of them, or the fewest.
  List<int> words(int n, [int? count]) {
    count ??= (n.bitLength + 4) ~/ 5;
    return [for (var i = count - 1; i >= 0; i--) (n >> (5 * i)) & 31];
  }

  // A field is its type, its length in two words, and its words.
  List<int> field(int type, List<int> data) =>
      [type, ...words(data.length, 2), ...data];
  return Bech32Codec().encode(
    Bech32(hrp ?? 'lnbc${sats * 10}n', [
      ...words(DateTime.now().millisecondsSinceEpoch ~/ 1000, 7),
      ...field(1, List.filled(52, 0)), // `p`: the payment hash
      ...field(6, words(left.inSeconds)), // `x`: the expiry
      ...List.filled(104, 0), // the signature
    ]),
    4000,
  );
}

/// The [value] on the quote line named [label].
Finder line(String label, String value) => find.descendant(
    of: find.widgetWithText(Wrap, label), matching: find.text(value));

/// Taps [digits] on the pad, one key at a time.
Future<void> typeDigits(WidgetTester tester, String digits) async {
  for (final d in digits.split('')) {
    await tester.tap(find.text(d));
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final realLnurl = lnurl;
  final realAccounts = wapuAccounts;
  final realApiFor = wapuApiFor;
  late FakeLnurl fake;
  late FakeScanner camera;
  late FakeNet net;

  final destination = find.byKey(const Key('wapu-destination'));
  final next = find.byKey(const Key('wapu-continue'));
  final gear = find.byKey(const Key('wapu-config'));
  final setup = find.byKey(const Key('wapu-setup'));
  final amount = find.byKey(const Key('wapu-amount'));
  final confirm = find.byKey(const Key('wapu-confirm'));
  final inSats = find.byKey(const Key('wapu-mode-sats'));
  final inArs = find.byKey(const Key('wapu-mode-ars'));
  final newSale = find.byKey(const Key('wapu-new-sale'));
  final history = find.byKey(const Key('wapu-history'));
  final fundButton = find.byKey(const Key('wapu-fund'));
  final reconnecting = find.byKey(const Key('wapu-reconnecting'));
  final errorDetail = find.byKey(const Key('wapu-error-detail'));
  final details = find.byKey(const Key('wapu-quote-details'));
  final detailsClose = find.byKey(const Key('wapu-quote-details-close'));

  /// The two ways back from a step: the app bar's arrow, and the system button.
  final backs = <(String, Future<void> Function(WidgetTester))>[
    (
      'the app bar back',
      (tester) => tester.tap(find.byIcon(LucideIcons.arrowLeft))
    ),
    (
      'the system back',
      (tester) async {
        await tester.binding.handlePopRoute();
      }
    ),
  ];

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    fake = FakeLnurl();
    lnurl = fake;
    camera = FakeScanner();
    MobileScannerPlatform.instance = camera;
    // mobile_scanner keeps one camera session across controllers; a scanner
    // left starting by the last test would hold it.
    MobileScannerController.resetPlatformSessionOwner();
    // The config screen reads the account's beta flag with the saved key.
    net = FakeNet({
      'GET /users/user-settings': (200, {'beta_version': true}),
    });
    wapuApiFor = (baseUrl, apiKey) => WapuApi(
        baseUrl: baseUrl, apiKey: apiKey, dio: Dio()..httpClientAdapter = net);
  });

  tearDown(() {
    lockedFlow.value = null;
    miniappPin.value = null;
    lnurl = realLnurl;
    merchantAddress.value = '';
    wapuAccounts = realAccounts;
    wapuApiFor = realApiFor;
  });

  /// Lets the storage and the fake network answer (Dio hops through zero-delay
  /// timers, which a bare pump() does not fire) and a route finish moving. Not
  /// pumpAndSettle: a spinner on screen never settles.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Pumps /wapu behind the till's lock redirect, on a portrait screen, signed
  /// in as [merchant] (nobody, when empty). The screen is 720x1440 at 2x unless
  /// [screen] and [density] say another. With [overHub] the sale is pushed on
  /// top of the hub, so that a back has somewhere to go. The History is a
  /// stand-in: here it is only a screen on top of the sale.
  Future<void> open(WidgetTester tester,
      {String merchant = _me,
      bool english = false,
      bool overHub = false,
      Size screen = const Size(720, 1440),
      double density = 2}) async {
    tester.view
      ..physicalSize = screen
      ..devicePixelRatio = density;
    addTearDown(tester.view.reset);
    merchantAddress.value = merchant;
    final router = GoRouter(
      initialLocation: overHub ? '/hub' : '/wapu',
      redirect: (c, s) => lockRedirect(s.uri.path),
      routes: [
        GoRoute(path: '/hub', builder: (_, __) => const Text('hub')),
        GoRoute(
          path: '/wapu',
          builder: (_, __) => const WapuScreen(),
          routes: [
            GoRoute(
                path: 'config', builder: (_, __) => const WapuSettingsScreen()),
            GoRoute(
                path: 'historial', builder: (_, __) => const Text('historial')),
          ],
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(
      theme: buildAppTheme(),
      locale: english ? const Locale('en') : null,
      localizationsDelegates:
          english ? const [AppLocalizationsDelegate()] : null,
      // The app scales its text by 1.3 (lib/app.dart).
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child!,
      ),
      routerConfig: router,
    ));
    if (overHub) unawaited(router.push('/wapu'));
    await settle(tester);
  }

  /// Types [text] into the destination field and taps Continuar.
  Future<void> submit(WidgetTester tester, String text) async {
    await tester.enterText(destination, text);
    await tester.tap(next);
    await settle(tester);
  }

  String fieldText(WidgetTester tester) =>
      tester.widget<TextField>(destination).controller!.text;

  /// Taps the info button, scrolled into view first (two warnings and the line
  /// do not fit under the amount on a small screen), and lets the card of the
  /// rest of the quote open.
  Future<void> openDetails(WidgetTester tester) async {
    await tester.ensureVisible(details);
    await tester.tap(details);
    await settle(tester);
  }

  Future<void> enterPin(WidgetTester tester, String pin) async {
    await tester.enterText(find.byKey(const Key('miniapp-pin')), pin);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
  }

  /// What the device holds for [merchant]. The storage mock answers on real
  /// async.
  Future<WapuCredentials?> stored(WidgetTester tester, String merchant) =>
      tester.runAsync<WapuCredentials?>(() => wapuAccounts.load(merchant));

  testWidgets('asks for a POS user first', (tester) async {
    await open(tester, merchant: '');

    expect(find.text(_signIn), findsOneWidget);
    expect(gear, findsNothing); // there is nobody to keep a key for
    expect(setup, findsNothing);
    expect(destination, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('asks to configure when the merchant has no key', (tester) async {
    await open(tester);

    expect(find.text(_configure), findsOneWidget);
    expect(setup, findsOneWidget);
    expect(find.text('Configurar'), findsOneWidget);
    expect(gear, findsOneWidget);
    expect(destination, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the gear asks for the PIN when one is set', (tester) async {
    miniappPin.value = '1234';
    seed({_me: 'key-1'});
    await open(tester);
    expect(find.byIcon(LucideIcons.settings), findsOneWidget,
        reason: "ours is the only gear: the app bar's own has no PIN gate");

    await tester.tap(gear);
    await settle(tester);
    expect(find.byKey(const Key('miniapp-pin')), findsOneWidget);
    expect(find.byType(WapuSettingsScreen), findsNothing);

    await tester.tap(find.byKey(const Key('pin-cancel')));
    await settle(tester);
    expect(find.byKey(const Key('miniapp-pin')), findsNothing);
    expect(find.byType(WapuSettingsScreen), findsNothing);
    expect(destination, findsOneWidget, reason: 'still on /wapu');

    await tester.tap(gear);
    await settle(tester);
    await enterPin(tester, '0000');
    expect(find.byKey(const Key('miniapp-pin')), findsOneWidget,
        reason: 'a wrong PIN keeps asking');
    expect(find.byType(WapuSettingsScreen), findsNothing);

    await enterPin(tester, '1234');
    expect(find.byKey(const Key('miniapp-pin')), findsNothing);
    expect(find.byType(WapuSettingsScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the gear is hidden while locked', (tester) async {
    seed({_me: 'key-1'});
    lockedFlow.value = '/wapu';
    await open(tester);

    expect(gear, findsNothing);
    expect(find.byKey(const Key('flow-unlock')), findsOneWidget);
    expect(destination, findsOneWidget);

    lockedFlow.value = null;
    await tester.pump();
    expect(gear, findsOneWidget);

    await tester.tap(find.byKey(const Key('flow-lock'))); // the app bar's lock
    await tester.pump();
    expect(lockedFlow.value, '/wapu');
    expect(gear, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  group('without a key, while locked', () {
    const unlockCopy = 'Desbloqueá el POS para configurar Wapu';

    testWidgets('Configurar gives way to the unlock copy', (tester) async {
      lockedFlow.value = '/wapu';
      await open(tester); // this user has no key

      expect(find.text(_configure), findsOneWidget);
      expect(find.text(unlockCopy), findsOneWidget);
      expect(setup, findsNothing, reason: 'no way into the config');
      expect(find.text('Configurar'), findsNothing);
      expect(gear, findsNothing);

      lockedFlow.value = null; // unlocked at the navbar: the way is back
      await tester.pump();
      expect(setup, findsOneWidget);
      expect(find.text(unlockCopy), findsNothing);

      lockedFlow.value = '/wapu'; // and locked again
      await tester.pump();
      expect(setup, findsNothing);
      expect(find.text(unlockCopy), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the unlock copy is translated', (tester) async {
      lockedFlow.value = '/wapu';
      await open(tester, english: true);

      expect(find.text('Unlock the POS to set up Wapu'), findsOneWidget);
      expect(find.text('Set up your Wapu API key'), findsOneWidget);
      expect(setup, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the config route bounces to the sale', (tester) async {
      seed({_me: 'key-1'});
      lockedFlow.value = '/wapu';
      await open(tester);
      expect(lockRedirect('/wapu/config'), '/wapu');

      final router = GoRouter.of(tester.element(find.byType(WapuScreen)));
      unawaited(router.push('/wapu/config'));
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(destination, findsOneWidget, reason: 'still on the sale');
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('rejects broken invoices and lnurls with a hint', (tester) async {
    seed({_me: 'key-1'});
    await open(tester);

    await submit(tester, _brokenInvoice);
    expect(find.text(_invalidInvoice), findsOneWidget);

    await submit(tester, _lnurl);
    expect(find.text(_lnurlHint), findsOneWidget);
    expect(find.text(_invalidInvoice), findsNothing,
        reason: 'one hint at a time');

    await submit(tester, 'hello');
    expect(find.text(_notAnAddress), findsOneWidget);
    expect(find.text(_lnurlHint), findsNothing);

    expect(fake.validated, isEmpty, reason: 'nothing was looked up');
    expect(destination, findsOneWidget, reason: 'still on the first step');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('normalizes and validates the address', (tester) async {
    seed({_me: 'key-1'});
    await open(tester);
    expect(find.text('nombre@dominio.com'), findsOneWidget);
    expect(
        find.text('Lightning address o invoice del cliente'), findsOneWidget);

    await submit(tester, '  LIGHTNING:Alice@Example.COM ');

    expect(fake.validated, ['alice@example.com']);
    expect(destination, findsNothing, reason: 'the step advanced');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("switching POS user resets to that user's state", (tester) async {
    seed({_me: 'key-1'});
    await open(tester);
    await tester.enterText(destination, 'alice@example.com');
    expect(destination, findsOneWidget);

    merchantAddress.value = _other; // has no key
    await settle(tester);
    expect(find.text(_configure), findsOneWidget);
    expect(setup, findsOneWidget);
    expect(destination, findsNothing);

    merchantAddress.value = ''; // signed out
    await settle(tester);
    expect(find.text(_signIn), findsOneWidget);
    expect(gear, findsNothing);
    expect(setup, findsNothing);

    merchantAddress.value = _me; // a returning user is not asked again
    await settle(tester);
    expect(destination, findsOneWidget);
    expect(fieldText(tester), isEmpty, reason: 'the old sale is gone');
    expect(find.text(_configure), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a switch drops a destination that was already validated',
      (tester) async {
    seed({_me: 'key-1', _other: 'key-2'});
    await open(tester);
    await submit(tester, 'alice@example.com');
    expect(destination, findsNothing, reason: 'past the first step');

    merchantAddress.value = _other;
    await settle(tester);

    expect(destination, findsOneWidget, reason: 'back to the first step');
    expect(fieldText(tester), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the done key of the keyboard continues', (tester) async {
    seed({_me: 'key-1'});
    await open(tester);

    await tester.enterText(destination, 'alice@example.com');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    expect(fake.validated, ['alice@example.com']);
    expect(destination, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a slow read for the previous user does not take over',
      (tester) async {
    final slow = SlowAccounts()..holds[_me] = Completer();
    wapuAccounts = slow;
    await open(tester); // _me has a key, but the read is still pending
    expect(destination, findsNothing);
    expect(find.text(_configure), findsNothing, reason: 'nothing is known yet');

    merchantAddress.value = _other; // has no key
    await settle(tester);
    expect(find.text(_configure), findsOneWidget);

    slow.holds[_me]!.complete(const WapuCredentials(apiKey: 'key-1'));
    await settle(tester);

    expect(find.text(_configure), findsOneWidget,
        reason: "the new user does not get the previous user's key");
    expect(destination, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an answer that comes after a POS switch is dropped',
      (tester) async {
    seed({_me: 'key-1', _other: 'key-2'});
    fake.hold = Completer<void>();
    await open(tester);
    await submit(tester, 'alice@example.com');
    expect(fake.validated, ['alice@example.com']);

    merchantAddress.value = _other;
    await settle(tester);
    expect(destination, findsOneWidget);
    expect(tester.widget<TextField>(destination).enabled, isTrue,
        reason: 'the new user is not left waiting for the old lookup');

    fake.hold!.complete();
    await settle(tester);

    expect(destination, findsOneWidget, reason: 'the new sale did not move');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a failed lookup says why and keeps the address', (tester) async {
    seed({_me: 'key-1'});
    await open(tester);

    fake.fail =
        LnurlException('La dirección no es una Lightning Address válida');
    await submit(tester, 'alice@example.com');
    expect(find.text('La dirección no es una Lightning Address válida'),
        findsOneWidget);
    expect(find.text(_unverified), findsNothing);
    expect(fieldText(tester), 'alice@example.com');

    fake.fail = StateError('boom');
    await tester.tap(next);
    await settle(tester);
    expect(find.text(_unverified), findsOneWidget);
    expect(find.text('La dirección no es una Lightning Address válida'),
        findsNothing);
    expect(find.textContaining('boom'), findsNothing,
        reason: 'only our own copy reaches the operator');

    fake.fail = null;
    await tester.tap(next);
    await settle(tester);
    expect(fake.validated, hasLength(3));
    expect(destination, findsNothing, reason: 'it resolves now');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the lookup shows progress and waits for its answer',
      (tester) async {
    seed({_me: 'key-1'});
    fake.hold = Completer<void>();
    await open(tester);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await submit(tester, 'alice@example.com');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(tester.widget<FilledButton>(next).onPressed, isNull);
    expect(tester.widget<TextField>(destination).enabled, isFalse);

    await tester.tap(next); // ignored: the button is off
    await settle(tester);
    expect(fake.validated, hasLength(1));

    fake.hold!.complete();
    await settle(tester);
    expect(destination, findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Escanear QR puts the scanned text in the field', (tester) async {
    seed({_me: 'key-1'});
    await open(tester);

    Future<void> openScanner() async {
      await tester.tap(find.text('Escanear QR'));
      await settle(tester);
      expect(find.text('Escaneá la lightning address o el invoice del cliente'),
          findsOneWidget);
    }

    await openScanner();
    await tester.tap(find.byIcon(LucideIcons.x)); // the X: nothing was scanned
    await settle(tester);
    expect(find.byType(TokenScanPage), findsNothing);
    expect(fieldText(tester), isEmpty);

    await openScanner();
    camera.scans.add(BarcodeCapture(
        barcodes: [Barcode(rawValue: 'lightning:Bob@Example.com')]));
    await settle(tester);
    expect(find.byType(TokenScanPage), findsNothing);
    expect(fieldText(tester), 'lightning:Bob@Example.com',
        reason: 'the raw text: Continuar normalizes it');

    await tester.tap(next);
    await settle(tester);
    expect(fake.validated, ['bob@example.com']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a scan clears the message of the last try', (tester) async {
    seed({_me: 'key-1'});
    await open(tester);
    await submit(tester, 'hello');
    expect(find.text(_notAnAddress), findsOneWidget);

    await tester.tap(find.text('Escanear QR'));
    await settle(tester);
    camera.scans
        .add(BarcodeCapture(barcodes: [Barcode(rawValue: 'bob@example.com')]));
    await settle(tester);

    expect(fieldText(tester), 'bob@example.com');
    expect(find.text(_notAnAddress), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  group('card tap', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const nfc = MethodChannel('pos/nfc');
    const tags = EventChannel('pos/nfc/tags');

    /// What a LaWallet card sends: where its info is, then the SUN that spends
    /// it.
    const card = 'lnurlw://beta.lawallet.io/api/cards/c1/scan?p=A1B2&c=C3D4';
    const otherCard = 'lnurlw://bolt.example.com/withdraw?p=A1B2&c=C3D4';
    const infoRoute = 'GET /api/cards/c1/scan';
    const settingsRoute = 'GET /api/settings';
    const reading = 'Leyendo la tarjeta…';

    /// The methods the sale called on the reader.
    final nfcCalls = <String>[];

    /// Hands the sale a tap while it listens to the reader: null before it
    /// does, and once it let go.
    MockStreamHandlerEventSink? reader;

    /// Answers the reader's methods, as a till with a reader when [available].
    void nfcReplies({bool available = true}) =>
        messenger.setMockMethodCallHandler(nfc, (call) async {
          nfcCalls.add(call.method);
          return switch (call.method) {
            'isAvailable' => available,
            'startSession' => true,
            _ => null,
          };
        });

    setUp(() {
      seed({_me: 'key-1'});
      nfcCalls.clear();
      reader = null;
      nfcReplies();
      wapuCardAddress =
          (url) => cardOwnerAddress(url, dio: Dio()..httpClientAdapter = net);
      net.routes[infoRoute] = (
        200,
        {
          'id': 'c1',
          'paired': true,
          'user': {'pubkey': 'ab12', 'username': 'ana'},
        }
      );
      net.routes[settingsRoute] = (200, {'domain': 'lawallet.io'});
      fake.callbacks['ana@lawallet.io'] =
          'https://beta.lawallet.io/api/lud16/ana/callback';
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(nfc, null);
      messenger.setMockStreamHandler(tags, null);
      wapuCardAddress = cardOwnerAddress;
    });

    /// Opens the sale on a till whose reader hands its taps to [reader]. The
    /// reader is mocked here, in the test's own zone: mocked in setUp, its taps
    /// would only land on real time, which the pumps never let run.
    Future<void> openWithReader(WidgetTester tester,
        {bool english = false}) async {
      messenger.setMockStreamHandler(
          tags,
          MockStreamHandler.inline(
            onListen: (_, sink) {
              reader = sink;
            },
            onCancel: (_) {
              reader = null;
            },
          ));
      await open(tester, english: english);
    }

    /// Taps [url] on the reader and lets its lookup answer.
    Future<void> tap(WidgetTester tester, [String url = card]) async {
      reader!.success(url);
      await settle(tester);
    }

    /// The taps the till took, by its buzz.
    int buzzes() => nfcCalls.where((c) => c == 'vibrate').length;

    /// Holds the card's lookup until the returned completer completes.
    Completer<void> holdLookup() {
      final held = Completer<void>();
      net.hold =
          (o) => o.uri.path.startsWith('/api/') ? held.future : Future.value();
      return held;
    }

    /// A reply of the card's instance that gives no address, and why, in
    /// Spanish and in English.
    final failures = [
      (
        (404, {'error': 'Card not found'}),
        'No encontramos esa tarjeta',
        'That card was not found'
      ),
      (
        (200, {'id': 'c1', 'paired': false, 'user': null}),
        'La tarjeta no tiene una lightning address',
        'The card has no lightning address'
      ),
      (
        (400, {'error': 'Bad request'}), // an instance older than the info
        'No se pudo leer la tarjeta',
        'The card could not be read'
      ),
    ];

    testWidgets("a LaWallet card puts its owner's address in the field",
        (tester) async {
      await openWithReader(tester);
      expect(nfcCalls, ['isAvailable', 'startSession']);
      await submit(tester, 'hello'); // typed, and refused
      expect(find.text(_notAnAddress), findsOneWidget);

      await tap(tester);

      expect(fieldText(tester), 'ana@lawallet.io',
          reason: 'over what was typed');
      expect(find.text(_notAnAddress), findsNothing);
      expect(buzzes(), 1);
      expect(net.calls, [infoRoute, settingsRoute]);
      expect(net.hosts.toSet(), {'beta.lawallet.io'});
      expect(net.queries.first, isEmpty, reason: 'the SUN stays on the card');
      expect(fake.validated, isEmpty, reason: 'Continuar was not pressed');
      expect(destination, findsOneWidget);

      await tester.tap(next);
      await settle(tester);
      expect(fake.validated, ['ana@lawallet.io']);
      expect(amount, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the step waits while the card is read', (tester) async {
      final held = holdLookup();
      await openWithReader(tester);
      await tap(tester);
      expect(find.text(reading), findsOneWidget);
      expect(tester.widget<TextField>(destination).enabled, isFalse);
      expect(tester.widget<FilledButton>(next).onPressed, isNull);
      await tester.tap(find.text('Escanear QR'));
      await settle(tester);
      expect(find.byType(TokenScanPage), findsNothing,
          reason: 'the scanner would race the card for the field');

      await tap(tester); // another card, while the first is read
      expect(buzzes(), 1, reason: 'one card at a time');
      expect(net.calls, [infoRoute]);

      held.complete();
      await settle(tester);
      expect(find.text(reading), findsNothing);
      expect(fieldText(tester), 'ana@lawallet.io');
      expect(tester.widget<TextField>(destination).enabled, isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an answer for a sale that was left is dropped',
        (tester) async {
      final held = holdLookup();
      await openWithReader(tester);
      await tap(tester);
      expect(find.text(reading), findsOneWidget);

      await tester.tap(newSale);
      await settle(tester);
      expect(find.text(reading), findsNothing);
      expect(tester.widget<TextField>(destination).enabled, isTrue);

      held.complete();
      await settle(tester);
      expect(fieldText(tester), isEmpty, reason: "the old sale's card");

      await tap(tester); // the new sale reads its own
      expect(fieldText(tester), 'ana@lawallet.io');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('says why a card gave no address', (tester) async {
      await openWithReader(tester);
      // The blank one first: no message is on screen yet to pass for its own.
      for (final tag in ['', otherCard]) {
        await tap(tester, tag); // a blank tag, then another Boltcard
        expect(find.text('Esa tarjeta no es de LaWallet'), findsOneWidget,
            reason: tag);
      }
      expect(buzzes(), 2, reason: 'both were taken, neither dropped');
      expect(net.calls, isEmpty, reason: 'not ours: nothing to ask');
      expect(fake.resolved, isEmpty);

      for (final (reply, copy, _) in failures) {
        net.routes[infoRoute] = reply;
        await tap(tester);
        expect(find.text(copy), findsOneWidget, reason: copy);
      }
      expect(fieldText(tester), isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a tap past the first step is not read', (tester) async {
      net.routes[_quoteRoute] = quoteReply();
      net.routes[_createRoute] = createdReply();
      net.routes[_fundRoute] = orderReply(code: 201);
      net.routes[_detailRoute] = orderReply();
      await openWithReader(tester);
      await submit(tester, 'alice@example.com');
      expect(amount, findsOneWidget);
      await tap(tester);

      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(confirm);
      await settle(tester);
      expect(find.text(_alias), findsOneWidget, reason: 'on the status');
      await tap(tester);

      expect(buzzes(), 0);
      expect(net.calls, isNot(contains(infoRoute)));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a tap under another screen is not read', (tester) async {
      await openWithReader(tester);
      final router = GoRouter.of(tester.element(find.byType(WapuScreen)));

      await tester.tap(gear);
      await settle(tester);
      expect(find.byType(WapuSettingsScreen), findsOneWidget);
      await tap(tester);
      await tester.tap(find.byIcon(LucideIcons.arrowLeft));
      await settle(tester);

      await tester.tap(history);
      await settle(tester);
      expect(find.text('historial'), findsOneWidget);
      await tap(tester);
      router.pop();
      await settle(tester);

      await tester.tap(find.text('Escanear QR'));
      await settle(tester);
      expect(find.byType(TokenScanPage), findsOneWidget);
      await tap(tester);
      await tester.tap(find.byIcon(LucideIcons.x));
      await settle(tester);

      expect(buzzes(), 0);
      expect(net.calls, isNot(contains(infoRoute)));
      expect(fieldText(tester), isEmpty);

      await tap(tester); // back on the sale, the reader is still on
      expect(fieldText(tester), 'ana@lawallet.io');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a tap while Continuar checks the address is not read',
        (tester) async {
      fake.hold = Completer<void>();
      await openWithReader(tester);
      await submit(tester, 'bob@example.com');
      expect(fake.validated, ['bob@example.com'], reason: 'the check is held');

      await tap(tester);
      expect(buzzes(), 0);
      expect(net.calls, isEmpty, reason: 'nothing was asked of the card');
      expect(fieldText(tester), 'bob@example.com',
          reason: 'the card did not write over it');

      fake.hold!.complete();
      await settle(tester);
      expect(amount, findsOneWidget);
      net.routes[_quoteRoute] = quoteReply();
      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      await openDetails(tester);
      expect(line('Para', 'bob@example.com'), findsOneWidget,
          reason: 'the sale is for the address that was checked');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a tap without a key is not read', (tester) async {
      FlutterSecureStorage.setMockInitialValues({}); // this user has no key
      await openWithReader(tester);
      expect(find.text(_configure), findsOneWidget);
      expect(reader, isNotNull, reason: 'the reader listens with no key too');

      await tap(tester);
      expect(buzzes(), 0);
      expect(net.calls, isEmpty, reason: 'nothing was asked of the card');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the reader is let go with the sale', (tester) async {
      await openWithReader(tester);
      expect(reader, isNotNull);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(reader, isNull);
    });

    testWidgets('without a reader nothing listens', (tester) async {
      nfcReplies(available: false);
      await openWithReader(tester);

      expect(nfcCalls, ['isAvailable']);
      expect(reader, isNull);
      expect(destination, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the card copy is translated', (tester) async {
      final held = holdLookup();
      await openWithReader(tester, english: true);
      await tap(tester);
      expect(find.text('Reading the card…'), findsOneWidget);
      held.complete();
      await settle(tester);

      await tap(tester, otherCard);
      expect(find.text('That card is not a LaWallet card'), findsOneWidget);
      for (final (reply, _, copy) in failures) {
        net.routes[infoRoute] = reply;
        await tap(tester);
        expect(find.text(copy), findsOneWidget, reason: copy);
      }
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('after the config closes', () {
    testWidgets('a saved key brings the sale in', (tester) async {
      await open(tester);
      expect(find.text(_configure), findsOneWidget);

      await tester.tap(setup); // no PIN is set: straight in
      await settle(tester);
      expect(find.byType(WapuSettingsScreen), findsOneWidget);
      await tester.enterText(find.byKey(const Key('wapu-key')), 'new-key');
      await tester.tap(find.byKey(const Key('wapu-save')));
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(find.text(_configure), findsNothing);
      expect(destination, findsOneWidget);
      expect((await stored(tester, _me))?.apiKey, 'new-key');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a close with no result reloads the key all the same',
        (tester) async {
      await open(tester);
      await tester.tap(setup);
      await settle(tester);
      expect(find.byType(WapuSettingsScreen), findsOneWidget);

      // A partial save leaves the config open, and the back pops null.
      await tester.runAsync(() =>
          wapuAccounts.save(_me, const WapuCredentials(apiKey: 'late-key')));
      await tester.tap(find.byIcon(LucideIcons.arrowLeft));
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(destination, findsOneWidget);
      expect(find.text(_configure), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a forgotten key brings the setup back', (tester) async {
      seed({_me: 'key-1'});
      await open(tester);
      expect(destination, findsOneWidget);

      await tester.tap(gear);
      await settle(tester);
      await tester.tap(find.byKey(const Key('wapu-forget')));
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(find.text(_configure), findsOneWidget);
      expect(destination, findsNothing);
      expect(await stored(tester, _me), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('the screen is translated', (tester) async {
    seed({_me: 'key-1'});
    await open(tester, english: true);

    expect(
        find.text("Customer's Lightning address or invoice"), findsOneWidget);
    expect(find.text('name@domain.com'), findsOneWidget);
    expect(find.text('Scan QR'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);

    for (final (text, copy) in [
      (_brokenInvoice, 'The invoice is not valid'),
      (
        _lnurl,
        'That is an LNURL. Ask the customer for their Lightning address'
      ),
      ('hello', 'The Lightning address is not valid'),
    ]) {
      await submit(tester, text);
      expect(find.text(copy), findsOneWidget, reason: text);
    }
    fake.fail = StateError('boom');
    await submit(tester, 'alice@example.com');
    expect(find.text('The Lightning address could not be verified'),
        findsOneWidget);

    await tester.tap(find.text('Scan QR'));
    await settle(tester);
    expect(find.text("Scan the customer's Lightning address or invoice"),
        findsOneWidget);
    await tester.tap(find.byIcon(LucideIcons.x));
    await settle(tester);

    merchantAddress.value = _other;
    await settle(tester);
    expect(find.text('Set up your Wapu API key'), findsOneWidget);
    expect(find.text('Set up'), findsOneWidget);

    merchantAddress.value = '';
    await settle(tester);
    expect(find.text('Sign in with the merchant address to use Wapu'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  group('amount', () {
    setUp(() {
      seed({_me: 'key-1'});
      net.routes[_quoteRoute] = quoteReply();
    });

    /// Opens the sale and gets past the first step.
    Future<void> toAmount(WidgetTester tester,
        {String address = 'alice@example.com', bool english = false}) async {
      await open(tester, english: english);
      await submit(tester, address);
      expect(amount, findsOneWidget, reason: 'the address was taken');
    }

    VoidCallback? confirmAction(WidgetTester tester) =>
        tester.widget<FilledButton>(confirm).onPressed;

    testWidgets('quotes in pesos after the debounce', (tester) async {
      await toAmount(tester);
      expect(find.text('\$ 0'), findsOneWidget, reason: 'pesos by default');
      expect(confirmAction(tester), isNull, reason: 'no amount, no order');

      await typeDigits(tester, '15000');
      expect(find.text('\$ 15.000'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget,
          reason: 'the price is on its way');

      await tester.pump(const Duration(milliseconds: 400));
      expect(net.calls, isEmpty, reason: 'the operator may still be typing');

      await tester.pump(const Duration(milliseconds: 200));
      expect(net.calls, [_quoteRoute]);
      expect(net.queries.single, containsPair('amount_ars_cents', '1500000'));
      expect(net.queries.single, isNot(contains('amount_out')));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget,
          reason: 'one plain line under the amount');
      // The cash register's type scale: a large amount at the brand's amount
      // weight, and under it a small muted line.
      final typedStyle = tester.widget<Text>(find.text(r'$ 15.000')).style!;
      final lineStyle = tester
          .widget<Text>(find.text('El cliente recibe 12.500 sats'))
          .style!;
      expect(typedStyle.fontSize, 44);
      expect(typedStyle.fontWeight, FontWeight.w600);
      expect(lineStyle.fontSize, 16);
      expect(lineStyle.color, AppColors.muted);
      expect(confirmAction(tester), isNotNull);

      // The rest of the quote is in the card, not on the screen.
      expect(find.text('Tipo de cambio'), findsNothing);
      expect(find.text('Comisión incluida'), findsNothing);
      expect(find.text('Fee de red estimado'), findsNothing);
      await openDetails(tester);
      expect(line('Tipo de cambio', '\$ 120.000.000 por BTC'), findsOneWidget);
      expect(line('Comisión incluida', '1,50%'), findsOneWidget);
      expect(line('Fee de red estimado', '21 sats'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('sats mode quotes amount_out', (tester) async {
      net.routes[_quoteRoute] = quoteReply(ars: 1000000, out: 50000);
      await toAmount(tester);

      await tester.tap(inSats);
      await tester.pump();
      expect(find.text('0 sats'), findsOneWidget);

      await typeDigits(tester, '50000');
      expect(find.text('50.000 sats'), findsOneWidget,
          reason: 'what was typed');
      await tester.pump(const Duration(milliseconds: 600));

      expect(net.calls, [_quoteRoute]);
      expect(net.queries.single, containsPair('amount_out', '50000'));
      expect(net.queries.single, isNot(contains('amount_ars_cents')));
      expect(find.text('El cliente paga \$ 10.000,00'), findsOneWidget);
      expect(confirmAction(tester), isNotNull);
      await openDetails(tester);
      expect(line('Tipo de cambio', '\$ 20.000.000 por BTC'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('sats mode shows the ARS the customer pays', (tester) async {
      net.routes[_quoteRoute] = quoteReply(ars: 22400, out: 50000);
      await toAmount(tester);

      await tester.tap(inSats);
      await tester.pump();
      await typeDigits(tester, '50000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El cliente paga \$ 224,00'), findsOneWidget);
      expect(find.text('50.000 sats'), findsOneWidget,
          reason: 'the amount typed is what the customer receives');
      expect(find.textContaining('El cliente recibe'), findsNothing);

      // To the centavo, with the thousands grouped by dots.
      net.routes[_quoteRoute] = quoteReply(ars: 123456705, out: 500000);
      await typeDigits(tester, '0');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El cliente paga \$ 1.234.567,05'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('pesos mode has no El cliente paga line', (tester) async {
      net.routes[_quoteRoute] = quoteReply(ars: 22400, out: 50000);
      await toAmount(tester);

      await typeDigits(tester, '224');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El cliente recibe 50.000 sats'), findsOneWidget);
      expect(find.textContaining('El cliente paga'), findsNothing,
          reason: 'what was typed is what the customer pays');
      expect(find.textContaining('224,00'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    group('stale quotes are ignored', () {
      testWidgets('two edits less than 500 ms apart send one request',
          (tester) async {
        await toAmount(tester);
        await typeDigits(tester, '1');
        await tester.pump(const Duration(milliseconds: 300));
        await typeDigits(tester, '2');
        await tester.pump(const Duration(milliseconds: 300));
        expect(net.calls, isEmpty,
            reason: '600 ms after the first edit, 300 after the second');

        await tester.pump(const Duration(milliseconds: 200));
        expect(net.calls, [_quoteRoute]);
        expect(net.queries.single, containsPair('amount_ars_cents', '1200'));
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('a reply that lands after a newer amount is dropped',
          (tester) async {
        final first = Completer<void>();
        net.routes[_quoteRoute] = quoteReply(ars: 100, out: 1111);
        net.hold = (_) => first.future;
        await toAmount(tester);

        await typeDigits(tester, '1');
        await tester.pump(const Duration(milliseconds: 500));
        expect(net.queries, hasLength(1), reason: 'the first price is held');

        net.routes[_quoteRoute] = quoteReply(ars: 1200, out: 2222);
        net.hold = null;
        await typeDigits(tester, '2');
        await tester.pump(const Duration(milliseconds: 500));
        expect(net.queries, hasLength(2));
        expect(net.queries.last, containsPair('amount_ars_cents', '1200'));
        expect(find.text('El cliente recibe 2.222 sats'), findsOneWidget,
            reason: 'the second price came back first');

        first.complete(); // the first price lands last
        await settle(tester);
        expect(find.text('El cliente recibe 2.222 sats'), findsOneWidget);
        expect(find.textContaining('1.111'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('below the minimum disables confirm', (tester) async {
      net.routes[_quoteRoute] = quoteReply(ars: 99900, min: 100000);
      await toAmount(tester);

      await typeDigits(tester, '999');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El mínimo es \$ 1.000'), findsOneWidget);
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget,
          reason: 'the price is still the price');
      expect(
          tester.getTopLeft(find.text('El mínimo es \$ 1.000')).dy,
          lessThan(
              tester.getTopLeft(find.text('El cliente recibe 12.500 sats')).dy),
          reason: 'why Confirmar is off comes before the line');
      expect(confirmAction(tester), isNull);

      // The minimum itself is enough.
      net.routes[_quoteRoute] = quoteReply(ars: 100000, min: 100000);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byIcon(LucideIcons.delete));
        await tester.pump();
      }
      await typeDigits(tester, '1000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('El mínimo es'), findsNothing);
      expect(confirmAction(tester), isNotNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no liquidity disables confirm', (tester) async {
      net.routes[_quoteRoute] = quoteReply(liquidity: false);
      await toAmount(tester);

      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(
          find.text('No hay liquidez disponible ahora. Probá en unos minutos.'),
          findsOneWidget);
      expect(find.textContaining('El mínimo es'), findsNothing);
      expect(confirmAction(tester), isNull);

      net.routes[_quoteRoute] = quoteReply();
      await typeDigits(tester, '0');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('No hay liquidez'), findsNothing);
      expect(confirmAction(tester), isNotNull, reason: 'liquidity is back');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a quote error is shown and confirm stays disabled',
        (tester) async {
      net.routes[_quoteRoute] = (422, {'error': 'amount out of range'});
      await toAmount(tester);

      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El monto está fuera de los límites'), findsOneWidget);
      expect(find.text('amount out of range'), findsOneWidget,
          reason: "the backend's own words, small, under the copy");
      expect(find.textContaining('El cliente recibe'), findsNothing);
      expect(details, findsNothing, reason: 'no price, nothing to detail');
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(confirmAction(tester), isNull);

      // The next edit asks again, and the error was the old amount's.
      net.routes[_quoteRoute] = quoteReply();
      await typeDigits(tester, '0');
      expect(find.text('El monto está fuera de los límites'), findsNothing);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
      expect(confirmAction(tester), isNotNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a failure of our own shows the generic copy', (tester) async {
      wapuApiFor = (_, __) => BrokenApi();
      await toAmount(tester);

      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('No se pudo completar la operación'), findsOneWidget);
      expect(find.textContaining('boom'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing,
          reason: 'it does not wait for ever');
      expect(confirmAction(tester), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('switching the unit clears the amount and its price',
        (tester) async {
      await toAmount(tester);
      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);

      await tester.tap(inArs); // the unit it is in already: nothing to clear
      await tester.pump();
      expect(find.text('\$ 15.000'), findsOneWidget);
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);

      await tester.tap(inSats);
      await tester.pump();
      expect(find.text('0 sats'), findsOneWidget);
      expect(find.textContaining('El cliente recibe'), findsNothing);
      expect(confirmAction(tester), isNull);

      await settle(tester);
      expect(net.calls, hasLength(1), reason: 'there is nothing to price');

      await tester.tap(inArs);
      await tester.pump();
      expect(find.text('\$ 0'), findsOneWidget);
      await settle(tester);
      expect(net.calls, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the pad takes 12 digits, no leading zeros, and backspaces',
        (tester) async {
      await toAmount(tester);
      await tester.tap(find.text('0'));
      await tester.tap(find.text('00'));
      await tester.pump();
      expect(find.text('\$ 0'), findsOneWidget, reason: 'zeros are no amount');

      await typeDigits(tester, '12345678901');
      expect(find.text('\$ 12.345.678.901'), findsOneWidget);
      await tester.tap(find.text('00')); // two more would be 13
      await tester.pump();
      expect(find.text('\$ 12.345.678.901'), findsOneWidget);

      await typeDigits(tester, '2'); // the 12th
      expect(find.text('\$ 123.456.789.012'), findsOneWidget);
      await typeDigits(tester, '3'); // the 13th
      expect(find.text('\$ 123.456.789.012'), findsOneWidget);

      await tester.tap(find.byIcon(LucideIcons.delete));
      await tester.pump();
      expect(find.text('\$ 12.345.678.901'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the amount step has no header: no address, no pencil',
        (tester) async {
      await toAmount(tester, address: '  LIGHTNING:Alice@Example.COM ');
      expect(find.text('alice@example.com'), findsNothing);
      expect(find.byIcon(LucideIcons.pencil), findsNothing);
      expect(find.byTooltip('CAMBIAR DIRECCIÓN'), findsNothing);

      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('alice@example.com'), findsNothing,
          reason: 'nor with the price in: it is in the card');
      expect(find.byIcon(LucideIcons.pencil), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    group('the card of the rest of the quote', () {
      final card = find.byType(AlertDialog);

      testWidgets('the info button opens it, and its X closes it',
          (tester) async {
        await toAmount(tester, address: '  LIGHTNING:Alice@Example.COM ');
        expect(details, findsNothing, reason: 'no price yet');
        await typeDigits(tester, '15000');
        expect(details, findsNothing, reason: 'the price is on its way');
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.widget<IconButton>(details).onPressed, isNotNull);
        expect(card, findsNothing, reason: 'it is opened, not shown');

        await tester.tap(details);
        await settle(tester);
        expect(card, findsOneWidget);
        expect(find.descendant(of: card, matching: find.text('Detalle')),
            findsOneWidget);
        expect(
            line('Tipo de cambio', r'$ 120.000.000 por BTC'), findsOneWidget);
        expect(line('Comisión incluida', '1,50%'), findsOneWidget);
        expect(line('Fee de red estimado', '21 sats'), findsOneWidget);
        expect(line('Para', 'alice@example.com'), findsOneWidget,
            reason: 'the normalized address, in full: where the sats go');

        await tester.tap(detailsClose);
        await settle(tester);
        expect(card, findsNothing);
        expect(amount, findsOneWidget, reason: 'the sale is where it was');
        expect(find.text(r'$ 15.000'), findsOneWidget);
        expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
        expect(confirmAction(tester), isNotNull);

        await openDetails(tester); // as often as the operator wants
        expect(card, findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('a tap outside closes it too', (tester) async {
        await toAmount(tester);
        await typeDigits(tester, '15000');
        await tester.pump(const Duration(milliseconds: 600));
        await openDetails(tester);
        expect(card, findsOneWidget);

        await tester.tapAt(const Offset(2, 2)); // on the barrier
        await settle(tester);
        expect(card, findsNothing);
        expect(amount, findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('the system back closes it, and does not leave the step',
          (tester) async {
        await toAmount(tester);
        await typeDigits(tester, '15000');
        await tester.pump(const Duration(milliseconds: 600));
        await openDetails(tester);
        expect(card, findsOneWidget);

        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(card, findsNothing);
        expect(amount, findsOneWidget, reason: 'the card went first');
        expect(destination, findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      // Ahem draws every glyph an em wide, so on the Z92 the rate row is
      // wider than any card. The window is wide enough for the card's own
      // width to be what is under test.
      testWidgets('the rows keep their value on their line', (tester) async {
        await open(tester, screen: const Size(1800, 1920), density: 1.5);
        await submit(tester, 'alice@example.com');
        await typeDigits(tester, '15000');
        await tester.pump(const Duration(milliseconds: 600));
        await openDetails(tester);

        for (final (label, value) in [
          ('Tipo de cambio', r'$ 120.000.000 por BTC'),
          ('Comisión incluida', '1,50%'),
          ('Fee de red estimado', '21 sats'),
          ('Para', 'alice@example.com'),
        ]) {
          expect(tester.getTopLeft(find.text(value)).dy,
              closeTo(tester.getTopLeft(find.text(label)).dy, 2),
              reason: '$value is on the line of $label');
        }
        await tester.pumpWidget(const SizedBox());
      });
    });

    group('back', () {
      for (final (what, goBack) in backs) {
        testWidgets('$what goes back to the address, which keeps the amount',
            (tester) async {
          await open(tester, overHub: true);
          await submit(tester, '  LIGHTNING:Alice@Example.COM ');
          expect(amount, findsOneWidget);
          await typeDigits(tester, '15000');
          await tester.pump(const Duration(milliseconds: 600));
          expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);

          await goBack(tester);
          await settle(tester);
          expect(destination, findsOneWidget);
          expect(amount, findsNothing);
          expect(find.text('hub'), findsNothing, reason: 'a step, not out');
          expect(fieldText(tester), '  LIGHTNING:Alice@Example.COM ',
              reason: 'what was typed stays, to be fixed');

          await submit(tester, 'Bob@Example.com');
          expect(fake.validated, ['alice@example.com', 'bob@example.com']);
          expect(find.text('\$ 15.000'), findsOneWidget,
              reason: 'the amount does not depend on the address');
          expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
          await openDetails(tester);
          expect(line('Para', 'bob@example.com'), findsOneWidget);
          expect(find.text('alice@example.com'), findsNothing);
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('$what still leaves the sale from the address step',
            (tester) async {
          await open(tester, overHub: true);
          expect(destination, findsOneWidget);

          await goBack(tester);
          await settle(tester);
          expect(find.text('hub'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
        });
      }

      testWidgets('locked, the system back goes back from the amount too',
          (tester) async {
        await open(tester, overHub: true);
        await submit(tester, 'alice@example.com');
        lockedFlow.value = '/wapu'; // tearDown lets it go
        await tester.pump();
        expect(find.byIcon(LucideIcons.arrowLeft), findsNothing,
            reason: 'locked, the bar has no back: only the system one is left');

        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(destination, findsOneWidget);
        expect(amount, findsNothing);
        expect(fieldText(tester), 'alice@example.com');

        // The first step of the locked sale has nothing behind it.
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(destination, findsOneWidget);
        expect(find.text('hub'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('a POS switch drops the amount and the price on its way',
        (tester) async {
      seed({_me: 'key-1', _other: 'key-2'});
      final held = Completer<void>();
      net.hold = (_) => held.future;
      await toAmount(tester);
      await tester.tap(inSats);
      await tester.pump();
      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 500));
      expect(net.queries, hasLength(1), reason: 'the price is held');

      merchantAddress.value = _other;
      await settle(tester);
      expect(destination, findsOneWidget, reason: 'the other user starts over');

      held.complete(); // the first user's price lands
      await settle(tester);
      net.hold = null;
      await submit(tester, 'bob@example.com');
      expect(find.text('\$ 0'), findsOneWidget, reason: 'a new sale, in pesos');
      expect(find.textContaining('El cliente'), findsNothing);
      expect(net.queries, hasLength(1), reason: 'nothing asked again');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a base URL changed in the config starts the sale over',
        (tester) async {
      await toAmount(tester);
      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
      expect(confirmAction(tester), isNotNull);
      expect(net.hosts.last, 'be-prod.wapu.app');

      await tester.tap(gear); // no PIN is set: straight in
      await settle(tester);
      await tester.tap(find.byType(ExpansionTile)); // Avanzado
      await settle(tester);
      await tester.enterText(
          find.byKey(const Key('wapu-url')), 'be-stage.wapu.app');
      await tester.tap(find.byKey(const Key('wapu-save'))); // keeps the key
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(destination, findsOneWidget,
          reason: 'a sale on the old backend does not go on on the new one');
      expect(amount, findsNothing);
      expect(fieldText(tester), isEmpty);

      await submit(tester, 'alice@example.com');
      expect(find.text('\$ 0'), findsOneWidget);
      expect(find.textContaining('El cliente recibe'), findsNothing,
          reason: "the old backend's price is not the new one's");
      expect(confirmAction(tester), isNull);

      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
      expect(confirmAction(tester), isNotNull);
      expect(net.hosts.last, 'be-stage.wapu.app',
          reason: 'the new price is asked of the new backend');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a config closed with the same account keeps the amount',
        (tester) async {
      await toAmount(tester);
      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));

      await tester.tap(gear);
      await settle(tester);
      expect(find.byType(WapuSettingsScreen), findsOneWidget);
      await tester.tap(find.byIcon(LucideIcons.arrowLeft)); // nothing changed
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(find.text('\$ 15.000'), findsOneWidget);
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
      expect(confirmAction(tester), isNotNull);
      await tester.pumpWidget(const SizedBox());
    });

    // The Z92 is 720x1280 px at 240 dpi. Android takes 108 px of that for its
    // status and navigation bars, and leaves the sale 720x1172.
    group('on the Z92', () {
      const screens = [Size(720, 1280), Size(720, 1172)];
      const density = 1.5;
      final pad = find.byIcon(LucideIcons.delete);

      /// Opens the sale on [screen], at the app's text scale, and takes
      /// alice@example.com to the amount step.
      Future<void> toAmountOn(WidgetTester tester, Size screen) async {
        await open(tester, screen: screen, density: density);
        await submit(tester, 'alice@example.com');
        expect(amount, findsOneWidget, reason: 'the address was taken');
      }

      /// What the operator works with lies inside the screen, the amount above
      /// the line, the info button a touch target beside it, and what is under
      /// the amount is all in view as it is: it does not need to be scrolled.
      /// [typed] and [priced] are the amount and the line under it, [warning]
      /// what comes before the line, if anything.
      void expectItFits(WidgetTester tester, Size screen,
          {required Finder typed,
          required Finder priced,
          Finder? warning,
          bool withPad = true}) {
        final view = Offset.zero & (screen / density);
        final rects = {
          'the amount': tester.getRect(typed),
          if (warning != null) 'the warning': tester.getRect(warning),
          'the line': tester.getRect(priced),
          'the info button': tester.getRect(details),
          if (withPad) 'the pad': tester.getRect(pad),
          'Confirmar': tester.getRect(confirm),
        };
        rects.forEach((what, rect) {
          expect(view.expandToInclude(rect), view,
              reason: '$what, $rect, is out of $view');
        });
        final info = rects['the info button']!;
        final lineRect = rects['the line']!;
        expect(info.width, greaterThanOrEqualTo(40), reason: 'touch target');
        expect(info.height, greaterThanOrEqualTo(40), reason: 'touch target');
        expect(lineRect.right, lessThanOrEqualTo(info.left + 0.5),
            reason: 'beside the line, not under it');
        expect((info.center.dy - lineRect.center.dy).abs(), lessThan(2),
            reason: 'on the row of the line');
        expect(rects['the amount']!.bottom,
            lessThanOrEqualTo(rects['the line']!.top),
            reason: 'the amount is above the line');
        final scroll = find.descendant(
            of: amount, matching: find.byType(SingleChildScrollView));
        expect(
            tester
                .state<ScrollableState>(find.descendant(
                    of: scroll, matching: find.byType(Scrollable)))
                .position
                .maxScrollExtent,
            0,
            reason: 'under the amount, nothing is out of view');
        expect(tester.takeException(), isNull);
      }

      for (final screen in screens) {
        final on = '${screen.width.toInt()}x${screen.height.toInt()}';

        testWidgets('pesos with a price fit on $on', (tester) async {
          await toAmountOn(tester, screen);
          await typeDigits(tester, '15000');
          await tester.pump(const Duration(milliseconds: 600));

          expectItFits(tester, screen,
              typed: find.text(r'$ 15.000'),
              priced: find.text('El cliente recibe 12.500 sats'));
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('sats with a price fit on $on', (tester) async {
          net.routes[_quoteRoute] = quoteReply(ars: 1000000, out: 50000);
          await toAmountOn(tester, screen);
          await tester.tap(inSats);
          await tester.pump();
          await typeDigits(tester, '50000');
          await tester.pump(const Duration(milliseconds: 600));

          expectItFits(tester, screen,
              typed: find.text('50.000 sats'),
              priced: find.text(r'El cliente paga $ 10.000,00'));
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('an invoice fits on $on', (tester) async {
          net.routes[_quoteRoute] = quoteReply(ars: 300000, out: 2500);
          await open(tester, screen: screen, density: density);
          await submit(tester, invoiceFor());
          expect(amount, findsOneWidget, reason: 'the invoice was taken');

          expectItFits(tester, screen,
              typed: find.text('2.500 sats'),
              priced: find.text(r'El cliente paga $ 3.000,00'),
              withPad: false);
          expect(find.text('Monto fijado por el invoice'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('twelve digits fit on $on', (tester) async {
          await toAmountOn(tester, screen);
          final oneLine = tester.getRect(find.text(r'$ 0')).height;
          await typeDigits(tester, '123456789012');

          final view = Offset.zero & (screen / density);
          final typed = tester.getRect(find.text(r'$ 123.456.789.012'));
          expect(view.expandToInclude(typed), view);
          expect(typed.height, lessThanOrEqualTo(oneLine + 0.5),
              reason: 'one line, shrunk to the width, not wrapped');
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('the amount takes at most half of the room on $on',
            (tester) async {
          await toAmountOn(tester, screen);
          await typeDigits(tester, '15000');
          await tester.pump(const Duration(milliseconds: 600));

          final room = tester
              .getSize(find
                  .descendant(of: amount, matching: find.byType(LayoutBuilder))
                  .first)
              .height;
          expect(tester.getRect(find.text(r'$ 15.000')).height,
              lessThanOrEqualTo(room / 2 + 0.5),
              reason: 'the cash register gives it half of the room');
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('the amount stays put as its price comes and goes on $on',
            (tester) async {
          await toAmountOn(tester, screen);
          final typed = find.byWidgetPredicate(
              (w) => w is Text && (w.data == r'$ 0' || w.data == r'$ 1'));
          final nothingTyped = tester.getTopLeft(typed).dy;

          await typeDigits(tester, '1');
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          expect(tester.getTopLeft(typed).dy, nothingTyped,
              reason: 'while the price is on its way');

          await tester.pump(const Duration(milliseconds: 600));
          expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
          expect(tester.getTopLeft(typed).dy, nothingTyped,
              reason: 'when it lands');
          await tester.pumpWidget(const SizedBox());
        });

        // Typing 1, 5, 0, 0, 0 goes below the minimum for the first digits: the
        // warning has to fit with the line, with the amount giving way.
        testWidgets('the warning of the minimum fits on $on', (tester) async {
          net.routes[_quoteRoute] = quoteReply(ars: 99900, min: 100000);
          await toAmountOn(tester, screen);
          await typeDigits(tester, '999');
          await tester.pump(const Duration(milliseconds: 600));

          expectItFits(tester, screen,
              typed: find.text(r'$ 999'),
              warning: find.text(r'El mínimo es $ 1.000'),
              priced: find.text('El cliente recibe 12.500 sats'));
          expect(confirmAction(tester), isNull);
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('a long error scrolls under the amount on $on',
            (tester) async {
          final long =
              List.filled(40, 'too many open purchase orders').join(' ');
          net.routes[_createRoute] = (429, {'error': long});
          await toAmountOn(tester, screen);
          await typeDigits(tester, '15000');
          await tester.pump(const Duration(milliseconds: 600));
          await tester.tap(confirm);
          await settle(tester);
          expect(errorDetail, findsOneWidget, reason: 'the long error is on');

          final view = Offset.zero & (screen / density);
          for (final (what, finder) in [
            ('the amount', find.text(r'$ 15.000')),
            ('the pad', pad),
            ('Confirmar', confirm),
          ]) {
            expect(view.expandToInclude(tester.getRect(finder)), view,
                reason: '$what is out of $view');
          }
          final scroll = find.descendant(
              of: amount, matching: find.byType(SingleChildScrollView));
          final scrollable = tester.state<ScrollableState>(
              find.descendant(of: scroll, matching: find.byType(Scrollable)));
          expect(scrollable.position.maxScrollExtent, greaterThan(0),
              reason: 'what does not fit is scrolled');
          expect(tester.takeException(), isNull);

          await tester.ensureVisible(details);
          await tester.pump();
          await tester.tap(details);
          await settle(tester);
          expect(find.byType(AlertDialog), findsOneWidget,
              reason: 'the line and its button are within reach');
          await tester.pumpWidget(const SizedBox());
        });

        for (final english in [false, true]) {
          final language = english ? 'English' : 'Spanish';
          testWidgets('the card fits on $on in $language', (tester) async {
            await open(tester,
                english: english, screen: screen, density: density);
            await submit(
                tester, 'a-rather-long-name@a-rather-long-domain.example.com');
            await typeDigits(tester, '15000');
            await tester.pump(const Duration(milliseconds: 600));
            await openDetails(tester);

            final card = find.byType(AlertDialog);
            expect(card, findsOneWidget);
            final view = Offset.zero & (screen / density);
            final within = tester.getRect(card);
            expect(view.expandToInclude(within), view);
            for (final finder in [
              find.text(english ? 'Details' : 'Detalle'),
              detailsClose,
              find.text('a-rather-long-name@a-rather-long-domain.example.com'),
            ]) {
              expect(within.expandToInclude(tester.getRect(finder)), within);
            }
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
          });
        }
      }
    });

    testWidgets('the amount step is translated', (tester) async {
      net.routes[_quoteRoute] =
          quoteReply(ars: 50000, min: 2000000, liquidity: false);
      await toAmount(tester, english: true);
      expect(find.text('Confirm'), findsOneWidget);

      await typeDigits(tester, '500');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('The customer receives 12.500 sats'), findsOneWidget);
      expect(find.byTooltip('SHOW DETAILS'), findsOneWidget);
      expect(find.text('The minimum is \$ 20.000'), findsOneWidget);
      expect(
          find.text('No liquidity available right now. Try again in a few '
              'minutes.'),
          findsOneWidget);

      await openDetails(tester);
      expect(find.text('Details'), findsOneWidget);
      expect(find.byTooltip('CLOSE'), findsOneWidget);
      expect(line('Exchange rate', '\$ 4.000.000 per BTC'), findsOneWidget);
      expect(find.text('Fee included'), findsOneWidget);
      expect(find.text('Estimated network fee'), findsOneWidget);
      expect(line('To', 'alice@example.com'), findsOneWidget);
      await tester.tap(detailsClose);
      await settle(tester);

      net.routes[_quoteRoute] = (422, {'error': 'out'});
      await typeDigits(tester, '0');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('The amount is out of range'), findsOneWidget);

      net.routes[_quoteRoute] = quoteReply(ars: 22400, out: 50000);
      await tester.tap(inSats);
      await tester.pump();
      await typeDigits(tester, '5');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('The customer pays \$ 224,00'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('invoice', () {
    setUp(() {
      seed({_me: 'key-1'});
      // The price of the 2,500 sats of the invoices below.
      net.routes[_quoteRoute] = quoteReply(ars: 300000, out: 2500);
      net.routes[_createRoute] = createdReply();
      net.routes[_fundRoute] = orderReply(code: 201);
    });

    final setByInvoice = find.text('Monto fijado por el invoice');
    final pad = find.byIcon(LucideIcons.delete);

    VoidCallback? confirmAction(WidgetTester tester) =>
        tester.widget<FilledButton>(confirm).onPressed;

    /// Opens the sale and pastes a good invoice, which it returns. It is made
    /// after the sale opens, so that it has all its life.
    Future<String> toInvoice(WidgetTester tester,
        {bool overHub = false}) async {
      await open(tester, overHub: overHub);
      final invoice = invoiceFor();
      await submit(tester, invoice);
      expect(amount, findsOneWidget, reason: 'the invoice was taken');
      return invoice;
    }

    testWidgets('an invoice sets the amount, which cannot be typed over',
        (tester) async {
      await open(tester);
      final text = invoiceFor();
      await tester.enterText(destination, 'LIGHTNING:${text.toUpperCase()}');
      await tester.tap(next);
      await tester.pump(const Duration(milliseconds: 100));

      expect(amount, findsOneWidget);
      expect(net.calls, [_quoteRoute],
          reason: 'asked at once, not after the 500 ms of the pad');
      expect(net.queries.single, containsPair('amount_out', '2500'));
      expect(net.queries.single, isNot(contains('amount_ars_cents')));
      expect(fake.validated, isEmpty, reason: 'an invoice is not looked up');
      await settle(tester);

      expect(find.text(shortDestination(text)), findsNothing,
          reason: 'the invoice is in the card, not in a header');
      expect(find.text('2.500 sats'), findsOneWidget,
          reason: 'the amount, which is what the customer receives');
      expect(setByInvoice, findsOneWidget);
      expect(inArs, findsNothing);
      expect(inSats, findsNothing);
      expect(pad, findsNothing);
      // The line of the sats mode: what the customer pays.
      expect(find.text(r'El cliente paga $ 3.000,00'), findsOneWidget);
      expect(find.textContaining('El cliente recibe'), findsNothing);
      expect(confirmAction(tester), isNotNull);

      await openDetails(tester);
      expect(line('Para', shortDestination(text)), findsOneWidget,
          reason: 'the invoice, short, as the receipt says it');
      expect(find.text(text), findsNothing);
      expect(line('Tipo de cambio', r'$ 120.000.000 por BTC'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('confirm creates the order for the invoice and its sats',
        (tester) async {
      final text = await toInvoice(tester);

      await tester.tap(confirm);
      await settle(tester);

      expect(net.calls, [_quoteRoute, _createRoute, _fundRoute]);
      expect(net.bodies[1], {
        'type': 'crypto_purchase',
        'payout_currency': 'SAT',
        'payout_network': 'LIGHTNING',
        'payout_address': text,
        'amount_out': 2500,
      });
      expect(find.text(_alias), findsOneWidget, reason: 'the order is funded');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an invoice with 14 minutes left is refused at Continuar',
        (tester) async {
      await open(tester);

      await submit(tester, invoiceFor(left: const Duration(minutes: 14)));
      expect(find.text(_expiresSoon), findsOneWidget);
      expect(destination, findsOneWidget, reason: 'still on the first step');
      expect(net.calls, isEmpty, reason: 'nothing was priced');
      expect(fake.validated, isEmpty);

      await submit(tester, invoiceFor());
      expect(amount, findsOneWidget, reason: 'a good one is taken');
      await tester.tap(find.byIcon(LucideIcons.arrowLeft));
      await tester.pump();
      expect(destination, findsOneWidget, reason: 'a step back, not out');
      expect(find.text(_expiresSoon), findsNothing,
          reason: 'the message was about the last invoice');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('says why any other invoice is refused', (tester) async {
      await open(tester);

      for (final (text, message) in [
        (invoiceFor(hrp: 'lntb25u'), _notMainnet),
        (invoiceFor(hrp: 'lnbcrt25u'), _notMainnet),
        (invoiceFor(hrp: 'lnbc'), _noAmount),
        (invoiceFor(hrp: 'lnbc1p'), _invalidInvoice), // a tenth of a sat
        (invoiceFor(left: const Duration(seconds: 1)), _expiresSoon),
        (_brokenInvoice, _invalidInvoice),
      ]) {
        await submit(tester, text);
        expect(find.text(message), findsOneWidget, reason: text);
      }
      expect(destination, findsOneWidget);
      expect(net.calls, isEmpty);
      expect(fake.validated, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an invoice that crossed the 15-minute line is not paid',
        (tester) async {
      await open(tester);
      // 3 s over the line: it passes the first step, and not the third.
      final text = invoiceFor(left: const Duration(minutes: 15, seconds: 3));
      await submit(tester, text);
      expect(amount, findsOneWidget, reason: 'it had more than 15 minutes');
      expect(confirmAction(tester), isNotNull);

      // The invoice reads the device's clock, which a test cannot move: let it
      // really go by.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3100)));
      await tester.tap(confirm);
      await settle(tester);

      expect(net.calls, [_quoteRoute], reason: 'no order was made');
      expect(find.text(_expiresSoon), findsOneWidget);
      expect(destination, findsOneWidget, reason: 'back, to ask for another');
      expect(amount, findsNothing);
      expect(fieldText(tester), text, reason: 'the old one, to be replaced');

      final fresh = invoiceFor();
      await submit(tester, fresh);
      await tester.tap(confirm);
      await settle(tester);
      expect(net.calls, [_quoteRoute, _quoteRoute, _createRoute, _fundRoute]);
      expect(net.bodies[2], containsPair('payout_address', fresh));
      await tester.pumpWidget(const SizedBox());
    });

    for (final (what, goBack) in backs) {
      testWidgets('$what drops the invoice and its amount', (tester) async {
        final text = await toInvoice(tester, overHub: true);

        await goBack(tester);
        await settle(tester);
        expect(destination, findsOneWidget);
        expect(find.text('hub'), findsNothing, reason: 'a step, not out');
        expect(fieldText(tester), text, reason: 'what was typed stays');

        await submit(tester, 'alice@example.com');
        expect(fake.validated, ['alice@example.com']);
        expect(find.text(r'$ 0'), findsOneWidget, reason: 'a sale in pesos');
        expect(inArs, findsOneWidget);
        expect(inSats, findsOneWidget);
        expect(pad, findsOneWidget);
        expect(setByInvoice, findsNothing);
        expect(confirmAction(tester), isNull,
            reason: "the invoice's sats went");

        await typeDigits(tester, '15000');
        await tester.pump(const Duration(milliseconds: 600));
        expect(net.queries.last, containsPair('amount_ars_cents', '1500000'));
        expect(net.queries.last, isNot(contains('amount_out')));
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('Nueva venta after an invoice starts an ordinary sale',
        (tester) async {
      await toInvoice(tester);

      await tester.tap(newSale); // nothing waits for a transfer: no question
      await settle(tester);
      expect(destination, findsOneWidget);
      expect(fieldText(tester), isEmpty);

      await submit(tester, 'alice@example.com');
      expect(find.text(r'$ 0'), findsOneWidget);
      expect(inSats, findsOneWidget);
      expect(pad, findsOneWidget);
      expect(setByInvoice, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the invoice copy is translated', (tester) async {
      await open(tester, english: true);

      for (final (text, copy) in [
        (
          invoiceFor(hrp: 'lntb25u'),
          'The invoice is not for the Bitcoin mainnet'
        ),
        (
          invoiceFor(hrp: 'lnbc'),
          'The invoice has no amount. Ask the customer for one with an amount.'
        ),
        (
          invoiceFor(left: const Duration(minutes: 14)),
          'The invoice expires in less than 15 minutes. '
              'Ask the customer for a new one.'
        ),
      ]) {
        await submit(tester, text);
        expect(find.text(copy), findsOneWidget, reason: text);
      }

      await submit(tester, invoiceFor());
      expect(find.text('Amount set by the invoice'), findsOneWidget);
      expect(find.text('The customer pays \$ 3.000,00'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('status', () {
    /// What the till asked the speaker to play, by name.
    final played = <String>[];

    setUp(() async {
      seed({_me: 'key-1'});
      net.routes[_quoteRoute] = quoteReply();
      net.routes[_createRoute] = createdReply();
      net.routes[_fundRoute] = orderReply(code: 201);
      net.routes[_detailRoute] = orderReply();
      played.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('pos/sounds'),
              (call) async {
        if (call.method == 'play') {
          played.add((call.arguments as Map)['name'] as String);
        }
        return null;
      });
      appSettings.value = const SettingsState();
      await AppSounds.prepare();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('pos/sounds'), null);
    });

    /// How many times the till called [route].
    int calls(String route) => net.calls.where((c) => c == route).length;

    /// How many times the paid cue played, not counting the buttons' clicks.
    int paid() => played.where((n) => n == 'arpeggio').length;

    VoidCallback? confirmAction(WidgetTester tester) =>
        tester.widget<FilledButton>(confirm).onPressed;

    /// Holds the requests to [path] until the returned completer completes.
    Completer<void> holdOn(String method, String path) {
      final held = Completer<void>();
      net.hold = (o) => o.method == method && o.uri.path == path
          ? held.future
          : Future.value();
      return held;
    }

    /// Opens the sale and gets past the first step.
    Future<void> toAmount(WidgetTester tester,
        {bool english = false, bool overHub = false}) async {
      await open(tester, english: english, overHub: overHub);
      await submit(tester, 'alice@example.com');
      expect(amount, findsOneWidget, reason: 'the address was taken');
    }

    /// Types $ 15.000 and waits for its price.
    Future<void> price(WidgetTester tester) async {
      await typeDigits(tester, '15000');
      await tester.pump(const Duration(milliseconds: 600));
    }

    /// Types $ 15.000, waits for its price and taps Confirmar.
    Future<void> priceAndConfirm(WidgetTester tester) async {
      await price(tester);
      await tester.tap(confirm);
      await settle(tester);
    }

    /// The sale, up to an order that waits for the transfer.
    Future<void> toWaiting(WidgetTester tester, {bool english = false}) async {
      await toAmount(tester, english: english);
      await priceAndConfirm(tester);
      expect(find.text(_alias), findsOneWidget, reason: 'the order is funded');
    }

    /// Taps the Nueva venta of the dialog that asks first.
    Future<void> confirmDialog(WidgetTester tester) async {
      await tester.tap(find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Nueva venta')));
      await settle(tester);
    }

    const unknownOutcome = 'No sabemos si la orden se creó. '
        'Revisá el Historial antes de reintentar.';

    testWidgets('confirm creates, funds and shows the funded amount',
        (tester) async {
      await toAmount(tester);
      await price(tester);
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);

      await tester.tap(confirm);
      await settle(tester);

      expect(net.calls, [_quoteRoute, _createRoute, _fundRoute]);
      expect(net.bodies[1], {
        'type': 'crypto_purchase',
        'payout_currency': 'SAT',
        'payout_network': 'LIGHTNING',
        'payout_address': 'alice@example.com',
        'amount_ars_cents': 1500000,
      });
      expect(amount, findsNothing);
      expect(find.text('Esperando la transferencia'), findsOneWidget);
      expect(find.text(_alias), findsOneWidget);
      expect(find.text(r'$ 15.000,37'), findsOneWidget,
          reason: 'what funding says the customer pays');
      expect(find.text(r'$ 15.000,00'), findsNothing,
          reason: "not the quote's amount");
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('sats mode creates the order for the sats typed',
        (tester) async {
      net.routes[_quoteRoute] = quoteReply(ars: 1000000, out: 50000);
      await toAmount(tester);
      await tester.tap(inSats);
      await tester.pump();
      await typeDigits(tester, '50000');
      await tester.pump(const Duration(milliseconds: 600));

      await tester.tap(confirm);
      await settle(tester);

      expect(net.bodies[1], containsPair('amount_out', 50000));
      expect(net.bodies[1], isNot(contains('amount_ars_cents')));
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a create timeout says to check the history and does not retry',
        (tester) async {
      net.failures[_createRoute] = DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.receiveTimeout);
      await toAmount(tester);
      await priceAndConfirm(tester);

      expect(find.text(unknownOutcome), findsOneWidget);
      expect(find.byKey(const Key('wapu-error-detail')), findsNothing,
          reason: "'timeout' is the API's word, and the copy says it");
      expect(amount, findsOneWidget, reason: 'the sale stays on the amount');
      expect(confirmAction(tester), isNotNull,
          reason: 'the operator decides when to try again');

      await tester.pump(const Duration(seconds: 60));
      expect(calls(_createRoute), 1, reason: 'never retried on its own');
      expect(calls(_fundRoute), 0);

      await typeDigits(tester, '0'); // the error was the old amount's
      expect(find.text(unknownOutcome), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no connection on create leaves the outcome unknown too',
        (tester) async {
      net.failures[_createRoute] = DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.connectionError);
      await toAmount(tester);
      await priceAndConfirm(tester);

      expect(find.text(unknownOutcome), findsOneWidget);
      expect(amount, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a failure of our own on create leaves the outcome unknown',
        (tester) async {
      wapuApiFor = (_, __) => BrokenCreateApi(Dio()..httpClientAdapter = net);
      await toAmount(tester);
      await priceAndConfirm(tester);

      expect(find.text(unknownOutcome), findsOneWidget);
      expect(find.textContaining('boom'), findsNothing);
      expect(amount, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('only a create that surely made no order may be tried again',
        (tester) async {
      await toAmount(tester);
      await price(tester);

      for (final (code, said, copy, unknown) in [
        (500, 'internal error', unknownOutcome, true),
        (
          400,
          'lightning address rejected: no such user',
          'La lightning address o el monto no son válidos',
          false,
        ),
        (
          503,
          'payout provider unavailable',
          'El servicio no está disponible. Probá más tarde.',
          false,
        ),
        (
          429,
          'too many open purchase orders',
          'Hay demasiadas órdenes abiertas. Esperá a que venzan.',
          false,
        ),
      ]) {
        net.routes[_createRoute] = (code, {'error': said});
        await tester.tap(confirm);
        await settle(tester);

        expect(find.text(copy), findsOneWidget, reason: '$code');
        expect(find.text(said), findsOneWidget,
            reason: "the backend's own words, under the copy");
        expect(
            find.text(unknownOutcome), unknown ? findsOneWidget : findsNothing,
            reason: '$code');
        expect(amount, findsOneWidget);
        expect(confirmAction(tester), isNotNull);
      }
      expect(calls(_createRoute), 4);

      net.routes[_createRoute] = createdReply();
      await tester.tap(confirm);
      await settle(tester);
      expect(find.text(_alias), findsOneWidget);
      expect(find.textContaining('Hay demasiadas'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('going back to the address drops the error of the create',
        (tester) async {
      net.routes[_createRoute] =
          (429, {'error': 'too many open purchase orders'});
      await toAmount(tester);
      await priceAndConfirm(tester);
      expect(find.textContaining('Hay demasiadas'), findsOneWidget);

      await tester.tap(find.byIcon(LucideIcons.arrowLeft));
      await tester.pump();
      await submit(tester, 'bob@example.com');

      expect(amount, findsOneWidget);
      expect(find.textContaining('Hay demasiadas'), findsNothing,
          reason: 'it was about the old address');
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a second tap while the order is created sends no second one',
        (tester) async {
      final held = holdOn('POST', _tentatives);
      await toAmount(tester);
      await price(tester);

      await tester.tap(confirm);
      await tester.tap(confirm); // before a rebuild: the screen guards itself
      await tester.pump();
      expect(confirmAction(tester), isNull, reason: 'it waits for the order');
      expect(
          find.descendant(
              of: confirm, matching: find.byType(CircularProgressIndicator)),
          findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);

      await tester.tap(confirm, warnIfMissed: false);
      await settle(tester);
      expect(calls(_createRoute), 1);

      held.complete();
      await settle(tester);
      expect(calls(_createRoute), 1);
      expect(calls(_fundRoute), 1);
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the card of the quote waits while an order is created',
        (tester) async {
      final held = holdOn('POST', _tentatives);
      await toAmount(tester);
      await price(tester);
      expect(tester.widget<IconButton>(details).onPressed, isNotNull);
      final stale = tester.widget<IconButton>(details).onPressed!;

      await tester.tap(confirm);
      await settle(tester);
      expect(calls(_createRoute), 1, reason: 'the create is out');
      expect(tester.widget<IconButton>(details).onPressed, isNull);
      await tester.tap(details, warnIfMissed: false);
      stale(); // a press that was on its way before the button went off
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(amount, findsOneWidget, reason: 'the sale is where it was');

      held.complete();
      await settle(tester);
      expect(find.text(_alias), findsOneWidget, reason: 'the order shows');
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    /// What the three app bar buttons would run if they were pressed now.
    List<VoidCallback> pressesOfAppBar(WidgetTester tester) => [
          for (final button in [newSale, history, gear])
            tester.widget<IconButton>(button).onPressed!,
        ];

    /// Taps Nueva venta, Historial and the gear, and runs [stale], the presses
    /// that were on their way before the buttons went off. None may do a thing.
    Future<void> expectAppBarWaits(
        WidgetTester tester, List<VoidCallback> stale) async {
      for (final button in [newSale, history, gear]) {
        expect(tester.widget<IconButton>(button).onPressed, isNull);
        await tester.tap(button, warnIfMissed: false);
      }
      for (final press in stale) {
        press();
      }
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(WapuSettingsScreen), findsNothing);
    }

    testWidgets('the app bar waits while an order is created', (tester) async {
      final held = holdOn('POST', _tentatives);
      await toAmount(tester);
      await price(tester);
      final stale = pressesOfAppBar(tester);

      await tester.tap(confirm);
      await settle(tester);
      expect(calls(_createRoute), 1, reason: 'the create is out');
      await expectAppBarWaits(tester, stale);
      expect(amount, findsOneWidget, reason: 'the sale is where it was');
      expect(find.text(r'$ 15.000'), findsOneWidget);

      held.complete();
      await settle(tester);
      expect(find.text(_alias), findsOneWidget, reason: 'the order shows');
      expect(calls(_createRoute), 1);
      expect(calls(_fundRoute), 1);
      for (final button in [newSale, history, gear]) {
        expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the app bar waits while the funding is asked for',
        (tester) async {
      final held = holdOn('POST', '$_tentatives/t1/funding');
      await toAmount(tester);
      await price(tester);
      final stale = pressesOfAppBar(tester);

      await tester.tap(confirm);
      await settle(tester);
      expect(find.text('Orden creada'), findsOneWidget);
      await expectAppBarWaits(tester, stale);
      expect(find.text('Orden creada'), findsOneWidget);

      held.complete();
      await settle(tester);
      expect(find.text(_alias), findsOneWidget);
      for (final button in [newSale, history, gear]) {
        expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      }
      await tester.pumpWidget(const SizedBox());
    });

    final back = find.byIcon(LucideIcons.arrowLeft);

    /// Taps the app bar's back, then sends the system back as the Android
    /// button does. Neither may leave the sale for the hub under it.
    Future<void> expectBackIsShut(WidgetTester tester) async {
      await tester.tap(back);
      await settle(tester);
      expect(find.text('hub'), findsNothing,
          reason: "the app bar's back left the sale");

      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('hub'), findsNothing,
          reason: 'the system back left the sale');
      expect(find.byType(WapuScreen), findsOneWidget);
    }

    testWidgets('the way back is shut while an order is created',
        (tester) async {
      final held = holdOn('POST', _tentatives);
      await toAmount(tester, overHub: true);
      await price(tester);
      await tester.tap(confirm);
      await settle(tester);
      expect(calls(_createRoute), 1, reason: 'the create is out');

      await expectBackIsShut(tester);
      expect(amount, findsOneWidget, reason: 'the sale is where it was');

      held.complete(); // the reply lands in the screen that is still there
      await settle(tester);
      expect(find.text(_alias), findsOneWidget, reason: 'the order shows');
      expect(calls(_createRoute), 1);
      expect(calls(_fundRoute), 1);

      // Once the order is made the way back is open again.
      await tester.tap(back);
      await settle(tester);
      expect(find.text('hub'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the way back is shut while the funding is asked for',
        (tester) async {
      final held = holdOn('POST', '$_tentatives/t1/funding');
      await toAmount(tester, overHub: true);
      await price(tester);
      await tester.tap(confirm);
      await settle(tester);
      expect(find.text('Orden creada'), findsOneWidget);

      await expectBackIsShut(tester);
      expect(find.text('Orden creada'), findsOneWidget);

      held.complete();
      await settle(tester);
      expect(find.text(_alias), findsOneWidget);

      await tester.binding.handlePopRoute(); // free again
      await settle(tester);
      expect(find.text('hub'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('locked, the back stays shut and the unlock is not held',
        (tester) async {
      final lock = find.byKey(const Key('flow-lock'));
      final unlock = find.byKey(const Key('flow-unlock'));
      final held = holdOn('POST', _tentatives);
      await toAmount(tester, overHub: true);
      await price(tester);
      await tester.tap(lock);
      await tester.pump();
      expect(lockedFlow.value, '/wapu');
      expect(back, findsNothing, reason: 'locked, the sale has no back');

      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('hub'), findsNothing, reason: 'locked, idle');
      expect(destination, findsOneWidget, reason: 'a step back, not out');

      await tester.tap(next); // the address is still in the field
      await settle(tester);
      expect(amount, findsOneWidget);
      expect(confirmAction(tester), isNotNull, reason: 'its price stayed');
      await tester.tap(confirm);
      await settle(tester);
      expect(calls(_createRoute), 1, reason: 'the create is out');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('hub'), findsNothing, reason: 'locked, busy');
      expect(back, findsNothing);
      expect(tester.widget<IconButton>(unlock).onPressed, isNotNull,
          reason: 'an order that is being made does not hold the unlock');

      held.complete();
      await settle(tester);
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the amount cannot be retyped under a pending create',
        (tester) async {
      net.failures[_createRoute] = DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.receiveTimeout);
      final held = holdOn('POST', _tentatives);
      await toAmount(tester);
      await price(tester);
      await tester.tap(confirm);
      await settle(tester);
      expect(calls(_createRoute), 1, reason: 'the create is out');
      expect(find.text(r'$ 15.000'), findsOneWidget);

      await tester.tap(find.text('7'));
      await tester.tap(find.byIcon(LucideIcons.delete));
      await tester.tap(inSats);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text(r'$ 15.000'), findsOneWidget,
          reason: 'the amount is the one being created');
      expect(find.text('0 sats'), findsNothing, reason: 'still in pesos');
      expect(calls(_quoteRoute), 1, reason: 'no price was asked for');

      held.complete(); // the create fails: the sale is where it was
      await settle(tester);
      expect(find.text(r'$ 15.000'), findsOneWidget);
      expect(confirmAction(tester), isNotNull,
          reason: 'its price still stands');
      expect(calls(_quoteRoute), 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Confirmar waits while the key is read again after the config',
        (tester) async {
      final slow = SlowAccounts();
      wapuAccounts = slow;
      await toAmount(tester);
      await price(tester);
      expect(confirmAction(tester), isNotNull);

      await tester.tap(gear); // no PIN is set: straight in
      await settle(tester);
      slow.holds[_me] = Completer(); // the read after the config closes
      await tester.tap(find.byIcon(LucideIcons.arrowLeft));
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(confirmAction(tester), isNull,
          reason: 'the key on screen may not be the one the config left');
      await tester.tap(confirm, warnIfMissed: false);
      await settle(tester);
      expect(calls(_createRoute), 0, reason: 'nothing was created');

      slow.holds[_me]!.complete(const WapuCredentials(apiKey: 'key-1'));
      await settle(tester);
      expect(confirmAction(tester), isNotNull,
          reason: 'the same account: its price stays');
      expect(find.text('El cliente recibe 12.500 sats'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('funding failure offers a retry', (tester) async {
      net.routes[_fundRoute] = (503, {'error': 'payout provider unavailable'});
      await toAmount(tester);
      await priceAndConfirm(tester);

      expect(find.text('Orden creada'), findsOneWidget);
      expect(fundButton, findsOneWidget);
      expect(find.text('El servicio no está disponible. Probá más tarde.'),
          findsOneWidget);
      expect(find.text(_alias), findsNothing);
      expect(calls(_createRoute), 1);

      final held = holdOn('POST', '$_tentatives/t1/funding');
      net.routes[_fundRoute] = orderReply(code: 201);
      await tester.tap(fundButton);
      await tester.pump();
      expect(tester.widget<FilledButton>(fundButton).onPressed, isNull,
          reason: 'it waits for the details');
      expect(find.text('El servicio no está disponible. Probá más tarde.'),
          findsNothing,
          reason: 'it is being tried again');
      held.complete();
      await settle(tester);

      expect(calls(_fundRoute), 2);
      expect(calls(_createRoute), 1, reason: 'the order is not created again');
      expect(fundButton, findsNothing);
      expect(find.text(_alias), findsOneWidget);
      expect(find.text(r'$ 15.000,37'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a funding that gets no answer can be asked for again',
        (tester) async {
      net.failures[_fundRoute] = DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.receiveTimeout);
      await toAmount(tester);
      await priceAndConfirm(tester);

      expect(find.text('El servidor no respondió. Probá de nuevo.'),
          findsOneWidget);
      expect(reconnecting, findsNothing,
          reason: 'nothing tries a funding again by itself');
      expect(fundButton, findsOneWidget);

      net.failures.clear();
      await tester.tap(fundButton);
      await settle(tester);
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('polling advances to done and plays once', (tester) async {
      await toWaiting(tester);
      expect(calls(_detailRoute), 0, reason: 'the order was just funded');

      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1);
      expect(find.text('Esperando la transferencia'), findsOneWidget);

      net.routes[_detailRoute] =
          orderReply(status: 'EXECUTED', payout: 'sending', bank: false);
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 2);
      expect(find.text('Pago recibido'), findsOneWidget);
      expect(find.text(_alias), findsNothing,
          reason: 'a paid order has no bank details to show');
      expect(paid(), 0);

      net.routes[_detailRoute] = completedReply();
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(calls(_detailRoute), 3);
      expect(
          find.text('¡Listo! El cliente recibió 12.500 sats'), findsOneWidget);
      expect(find.byKey(const Key('wapu-receipt')), findsOneWidget);
      expect(find.text('t1'), findsOneWidget, reason: 'the id, in the receipt');
      expect(find.text('Comprado'), findsOneWidget);
      expect(find.text('12.521 SAT'), findsOneWidget, reason: 'purchased');
      expect(find.text('21 SAT'), findsOneWidget, reason: 'the network fee');
      expect(find.text('12.500 SAT'), findsOneWidget, reason: 'the total');
      expect(find.text('Depósito del cliente'), findsOneWidget);
      expect(find.text('15.000,37 ARS'), findsOneWidget);
      expect(find.text(_hash), findsNothing,
          reason: 'the receipt has the order id, not the payment hash');
      expect(paid(), 1);

      await tester.pump(const Duration(seconds: 30));
      expect(calls(_detailRoute), 3, reason: 'polling stopped');
      expect(paid(), 1, reason: 'the cue plays once');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a completed order that is still watched plays the cue once',
        (tester) async {
      await toWaiting(tester);
      net.routes[_detailRoute] = orderReply(
          status: 'COMPLETED', payout: 'completed', bank: false, hash: _hash);

      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();

      expect(calls(_detailRoute), 2, reason: 'still watched, so still read');
      expect(find.textContaining('¡Listo!'), findsOneWidget);
      expect(paid(), 1, reason: 'only the transition into COMPLETED plays');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an order that went to the balance stops the polling quietly',
        (tester) async {
      await toWaiting(tester);
      net.routes[_detailRoute] = orderReply(
          status: 'SETTLED_TO_BALANCE',
          payout: 'settled_to_balance',
          watch: false,
          bank: false);
      await tester.pump(const Duration(seconds: 10));

      expect(find.text('No se pudieron enviar los sats'), findsOneWidget);
      expect(paid(), 0, reason: 'the customer did not get the sats');
      await tester.pump(const Duration(seconds: 30));
      expect(calls(_detailRoute), 1);
      await tester.pumpWidget(const SizedBox());
    });

    /// Polls the funded order, which the backend now says was credited to the
    /// balance because the customer's invoice expired.
    Future<void> pollExpiredInvoice(WidgetTester tester) async {
      net.routes[_detailRoute] = expiredInvoiceReply();
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
    }

    testWidgets('an order credited after its invoice expired names the account',
        (tester) async {
      net.routes[_profileRoute] = profileReply('ShopUser');
      await toWaiting(tester);

      await pollExpiredInvoice(tester);

      expect(find.text('$_expiredInvoice la cuenta de Wapu ShopUser'),
          findsOneWidget);
      expect(find.textContaining('tu cuenta de Wapu'), findsNothing);
      expect(find.text('No se pudieron enviar los sats'), findsNothing);
      expect(find.byKey(const Key('wapu-receipt')), findsOneWidget);
      expect(find.text('Acreditada en saldo Wapu'), findsOneWidget);
      expect(calls(_profileRoute), 1);
      expect(net.keys.last, 'key-1', reason: 'asked with the key of the till');
      expect(paid(), 0, reason: 'the customer did not get the sats');

      await tester.pump(const Duration(seconds: 30));
      expect(calls(_profileRoute), 1, reason: 'once');
      expect(calls(_detailRoute), 1, reason: 'polling stopped');
      await tester.pumpWidget(const SizedBox());
    });

    for (final (what, setUpFailure) in <(String, void Function())>[
      ('a refusal', () => net.routes[_profileRoute] = (500, {'error': 'boom'})),
      (
        'no answer',
        () => net.failures[_profileRoute] = DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.connectionError)
      ),
      (
        'a reply that is not the profile',
        () => net.routes[_profileRoute] = (200, {'phone': '+5491100000000'})
      ),
    ]) {
      testWidgets('$what for the profile leaves the generic message, quietly',
          (tester) async {
        setUpFailure();
        await toWaiting(tester);

        await pollExpiredInvoice(tester);

        expect(
            find.text('$_expiredInvoice tu cuenta de Wapu.'), findsOneWidget);
        expect(find.textContaining('la cuenta de Wapu'), findsNothing);
        expect(find.byKey(const Key('wapu-receipt')), findsOneWidget);
        expect(find.text('No se pudo completar la operación'), findsNothing,
            reason: 'it only decorates: there is no error to show');
        expect(find.text('El servidor no respondió. Probá de nuevo.'),
            findsNothing);
        expect(errorDetail, findsNothing);
        expect(reconnecting, findsNothing);
        expect(calls(_profileRoute), 1);

        await tester.pump(const Duration(seconds: 30));
        expect(calls(_profileRoute), 1, reason: 'not asked again on its own');
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('the username is read once for a key, not once per sale',
        (tester) async {
      net.routes[_profileRoute] = profileReply('ShopUser');
      await toWaiting(tester);
      await pollExpiredInvoice(tester);
      expect(find.text('$_expiredInvoice la cuenta de Wapu ShopUser'),
          findsOneWidget);
      expect(calls(_profileRoute), 1);

      // The next sale with the same key.
      await tester.ensureVisible(find.byKey(const Key('wapu-new-sale-big')));
      await tester.tap(find.byKey(const Key('wapu-new-sale-big')));
      await settle(tester);
      expect(destination, findsOneWidget);
      await submit(tester, 'bob@example.com');
      await priceAndConfirm(tester);
      expect(find.text(_alias), findsOneWidget);
      await pollExpiredInvoice(tester);

      expect(find.text('$_expiredInvoice la cuenta de Wapu ShopUser'),
          findsOneWidget);
      expect(calls(_profileRoute), 1, reason: 'it is known for this key');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'an order that went to the balance for another reason is not '
        'followed by a profile read', (tester) async {
      net.routes[_profileRoute] = profileReply('ShopUser');
      await toWaiting(tester);
      net.routes[_detailRoute] = orderReply(
          status: 'SETTLED_TO_BALANCE',
          payout: 'settled_to_balance',
          watch: false,
          bank: false,
          errorCode: 'payout_failed');
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);

      expect(find.text('No se pudieron enviar los sats'), findsOneWidget);
      expect(find.text('El monto quedó en tu saldo de Wapu.'), findsOneWidget);
      expect(find.byKey(const Key('wapu-receipt')), findsOneWidget);
      expect(calls(_profileRoute), 0, reason: 'its message names no account');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('another key does not inherit the username', (tester) async {
      net.routes[_profileRoute] = profileReply('ShopUser');
      await toWaiting(tester);
      await pollExpiredInvoice(tester);
      expect(find.text('$_expiredInvoice la cuenta de Wapu ShopUser'),
          findsOneWidget);

      // Another account takes the till: its sale starts over, and what was
      // known of the account goes with it.
      await tester.tap(gear); // no PIN is set: straight in
      await settle(tester);
      await tester.enterText(find.byKey(const Key('wapu-key')), 'other-key');
      await tester.tap(find.byKey(const Key('wapu-save')));
      await settle(tester);
      expect(destination, findsOneWidget, reason: 'a new sale');
      expect(find.textContaining('ShopUser'), findsNothing);

      net.routes[_profileRoute] = profileReply('OtherUser');
      await submit(tester, 'bob@example.com');
      await priceAndConfirm(tester);
      expect(find.text(_alias), findsOneWidget);
      await pollExpiredInvoice(tester);

      expect(find.text('$_expiredInvoice la cuenta de Wapu OtherUser'),
          findsOneWidget);
      expect(find.textContaining('ShopUser'), findsNothing);
      expect(calls(_profileRoute), 2, reason: 'asked again for the new key');
      expect(net.keys.last, 'other-key');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'a username that lands after another key took the till is '
        'dropped', (tester) async {
      net.routes[_profileRoute] = profileReply('ShopUser');
      await toWaiting(tester);
      final held = holdOn('GET', '/users/profile');
      await pollExpiredInvoice(tester);
      expect(calls(_profileRoute), 1, reason: 'the read is on its way');
      expect(find.text('$_expiredInvoice tu cuenta de Wapu.'), findsOneWidget);

      await tester.tap(gear);
      await settle(tester);
      await tester.enterText(find.byKey(const Key('wapu-key')), 'other-key');
      await tester.tap(find.byKey(const Key('wapu-save')));
      await settle(tester);
      net.routes[_profileRoute] = profileReply('OtherUser');
      held.complete(); // the old key's name lands under the new key
      await settle(tester);
      expect(destination, findsOneWidget);

      net.hold = null;
      await submit(tester, 'bob@example.com');
      await priceAndConfirm(tester);
      await pollExpiredInvoice(tester);

      expect(find.text('$_expiredInvoice la cuenta de Wapu OtherUser'),
          findsOneWidget);
      expect(find.textContaining('ShopUser'), findsNothing);
      expect(calls(_profileRoute), 2);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a poll that is still out is not overlapped by the next tick',
        (tester) async {
      await toWaiting(tester);
      final held = holdOn('GET', '$_tentatives/t1');

      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1);
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1,
          reason: 'the read of the last tick is still out');

      held.complete();
      await settle(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 2);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the countdown moves while it waits for the transfer',
        (tester) async {
      await toWaiting(tester);
      String countdown() =>
          tester.widget<Text>(find.textContaining('Vence en')).data!;
      final before = countdown();

      // The countdown reads the device's clock, which a test cannot move: let a
      // real second go by, then the tick that repaints it.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1100)));
      expect(countdown(), before, reason: 'nothing repaints it by itself');
      await tester.pump(const Duration(seconds: 1));
      expect(countdown(), isNot(before));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a created order that was not funded expires on screen',
        (tester) async {
      net.routes[_fundRoute] = (503, {'error': 'payout provider unavailable'});
      await toAmount(tester);
      await price(tester);
      // The window is set when the create is answered, 2 s from now.
      net.routes[_createRoute] =
          createdReply(expiresIn: const Duration(seconds: 2));
      await tester.tap(confirm);
      await settle(tester);
      expect(find.text('Orden creada'), findsOneWidget);
      expect(fundButton, findsOneWidget, reason: 'its window is still open');
      expect(find.text('Orden vencida'), findsNothing);

      // The window reads the device's clock, which a test cannot move: let it
      // really close, then the tick that repaints the order.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2100)));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Orden vencida'), findsOneWidget);
      expect(find.text('No se recibieron ARS ni se enviaron sats.'),
          findsOneWidget);
      expect(find.byKey(const Key('wapu-receipt')), findsOneWidget);
      expect(find.text('Vencida'), findsOneWidget);
      expect(fundButton, findsNothing, reason: 'it cannot be funded any more');
      expect(find.byKey(const Key('wapu-new-sale-big')), findsOneWidget);
      // The clock stopped with the window: a repaint would hand the view a
      // later `now`, and there is none.
      final view = find.byType(WapuStatusView);
      final last = tester.widget<WapuStatusView>(view).now;
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(seconds: 5));
      expect(tester.widget<WapuStatusView>(view).now, last);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the countdown stops with the window, and the polls go on',
        (tester) async {
      await toAmount(tester);
      await price(tester);
      // The window is set when funding is answered, 2 s from now.
      net.routes[_fundRoute] =
          orderReply(code: 201, expiresIn: const Duration(seconds: 2));
      await tester.tap(confirm);
      await settle(tester);
      expect(find.text(_alias), findsOneWidget, reason: 'the order is funded');
      expect(find.textContaining('Vence en'), findsOneWidget);

      // The window reads the device's clock, which a test cannot move: let it
      // really close, then the tick that repaints the order.
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2100)));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Orden vencida'), findsOneWidget,
          reason: 'the backend has not said so yet');
      expect(find.textContaining('Vence en'), findsNothing,
          reason: 'no countdown stuck at 00:00');
      expect(find.text(_alias), findsNothing);
      expect(find.text('No se recibieron ARS ni se enviaron sats.'),
          findsOneWidget);
      expect(find.byKey(const Key('wapu-receipt')), findsOneWidget);
      expect(find.text('Vencida'), findsOneWidget);
      expect(find.byKey(const Key('wapu-new-sale-big')), findsNothing,
          reason: 'it is still watched: the app bar has Nueva venta');
      // The clock stopped with the window: a repaint would hand the view a
      // later `now`, and there is none.
      final view = find.byType(WapuStatusView);
      final last = tester.widget<WapuStatusView>(view).now;
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(seconds: 5));
      expect(tester.widget<WapuStatusView>(view).now, last);

      // The polls did not: a transfer that lands late still moves the order on.
      net.routes[_detailRoute] = completedReply();
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(calls(_detailRoute), 1);
      expect(
          find.text('¡Listo! El cliente recibió 12.500 sats'), findsOneWidget);
      expect(find.text('Orden vencida'), findsNothing);
      expect(find.byKey(const Key('wapu-receipt')), findsOneWidget);
      expect(find.text('Completada'), findsOneWidget);
      expect(find.text('Depósito del cliente'), findsOneWidget);
      expect(paid(), 1);

      await tester.pump(const Duration(seconds: 30));
      expect(calls(_detailRoute), 1, reason: 'and they stop with the order');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a stale poll does not resurrect the old order',
        (tester) async {
      await toWaiting(tester);
      final held = holdOn('GET', '$_tentatives/t1');
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1, reason: 'a read is on its way');

      await tester.tap(newSale);
      await settle(tester);
      await confirmDialog(tester);
      expect(destination, findsOneWidget);

      held.complete(); // the old order's answer lands in the new sale
      await settle(tester);

      expect(destination, findsOneWidget, reason: 'the new sale did not move');
      expect(find.text(_alias), findsNothing);
      await tester.pump(const Duration(seconds: 30));
      expect(calls(_detailRoute), 1, reason: 'nothing follows the old order');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("a stale poll does not overwrite the next sale's order",
        (tester) async {
      await toWaiting(tester);
      final held = holdOn('GET', '$_tentatives/t1');
      await tester.pump(const Duration(seconds: 10));

      await tester.tap(newSale);
      await settle(tester);
      await confirmDialog(tester);

      net.routes[_createRoute] = createdReply(id: 't2');
      net.routes['POST $_tentatives/t2/funding'] =
          orderReply(id: 't2', alias: 'otro.alias', code: 201);
      net.routes['GET $_tentatives/t2'] =
          orderReply(id: 't2', alias: 'otro.alias');
      await submit(tester, 'bob@example.com');
      await priceAndConfirm(tester);
      expect(find.text('otro.alias'), findsOneWidget);

      held.complete(); // t1's answer, with t1's bank details
      await settle(tester);

      expect(find.text('otro.alias'), findsOneWidget);
      expect(find.text(_alias), findsNothing);

      // And the new order is followed: the old read did not leave it waiting.
      await tester.pump(const Duration(seconds: 10));
      expect(calls('GET $_tentatives/t2'), 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Nueva venta stops the clocks of the old order',
        (tester) async {
      net.routes['POST $_tentatives/t2/funding'] =
          orderReply(id: 't2', alias: 'otro.alias', code: 201);
      await toWaiting(tester); // t1's clock reads it every 10 s
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(newSale);
      await settle(tester);
      await confirmDialog(tester);

      net.routes[_createRoute] = createdReply(id: 't2');
      await submit(tester, 'bob@example.com');
      await priceAndConfirm(tester);
      expect(find.text('otro.alias'), findsOneWidget);

      // t1's clock would tick inside these 8 s; t2's own is a full 10 s away.
      await tester.pump(const Duration(seconds: 8));
      expect(calls('GET $_tentatives/t2'), 0);
      expect(calls(_detailRoute), 0);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a create that lands after the till changed hands is dropped',
        (tester) async {
      seed({_me: 'key-1', _other: 'key-2'});
      final held = holdOn('POST', _tentatives);
      await toAmount(tester);
      await price(tester);
      await tester.tap(confirm);
      await settle(tester);
      expect(calls(_createRoute), 1);

      merchantAddress.value = _other; // the sale of the old user is let go
      await settle(tester);
      expect(destination, findsOneWidget);

      held.complete();
      await settle(tester);

      expect(destination, findsOneWidget);
      expect(find.text('Orden creada'), findsNothing);
      expect(calls(_fundRoute), 0, reason: 'the abandoned order is not funded');

      // The next sale is not left waiting for the create that was let go.
      await submit(tester, 'bob@example.com');
      await priceAndConfirm(tester);
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a funding that lands after the till changed hands is dropped',
        (tester) async {
      seed({_me: 'key-1', _other: 'key-2'});
      final held = holdOn('POST', '$_tentatives/t1/funding');
      await toAmount(tester);
      await priceAndConfirm(tester);
      expect(find.text('Orden creada'), findsOneWidget);

      merchantAddress.value = _other; // the sale of the old user is let go
      await settle(tester);
      expect(destination, findsOneWidget);

      held.complete();
      await settle(tester);

      expect(destination, findsOneWidget);
      expect(find.text(_alias), findsNothing);
      await tester.pump(const Duration(seconds: 30));
      expect(calls(_detailRoute), 0, reason: 'nothing follows the old order');

      // The next sale is not left waiting for the funding that was let go.
      await submit(tester, 'bob@example.com');
      await priceAndConfirm(tester);
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('401 while polling keeps the bank details', (tester) async {
      await toWaiting(tester);
      net.routes[_detailRoute] = (401, {'error': 'invalid api key'});
      await tester.pump(const Duration(seconds: 10));

      expect(tester.takeException(), isNull);
      expect(find.text('La API key no es válida'), findsOneWidget);
      expect(find.text('invalid api key'), findsOneWidget);
      expect(find.text(_alias), findsOneWidget);
      expect(find.text(r'$ 15.000,37'), findsOneWidget);
      expect(tester.getTopLeft(find.text('La API key no es válida')).dy,
          lessThan(tester.getTopLeft(find.text(_alias)).dy),
          reason: 'the reason is above the order');

      // The next tick asks again, and the reason goes once it is answered.
      net.routes[_detailRoute] = orderReply();
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 2);
      expect(find.text('La API key no es válida'), findsNothing);
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a poll that gets no answer says it is reconnecting',
        (tester) async {
      await toWaiting(tester);
      net.failures[_detailRoute] = DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.connectionError,
          message:
              'The connection errored: Failed host lookup: be-prod.wapu.app');
      await tester.pump(const Duration(seconds: 10));

      expect(tester.takeException(), isNull);
      expect(find.text(_reconnecting), findsOneWidget);
      expect(find.text('No se pudo completar la operación'), findsNothing,
          reason: 'it is not shown as an error');
      expect(errorDetail, findsNothing, reason: 'the details are closed');
      expect(find.text(_alias), findsOneWidget);
      expect(find.text(r'$ 15.000,37'), findsOneWidget);
      expect(tester.getTopLeft(find.text(_reconnecting)).dy,
          lessThan(tester.getTopLeft(find.text(_alias)).dy),
          reason: 'the line is above the order');

      // A tap opens the reason, and the repaint of the countdown leaves it so.
      await tester.tap(reconnecting);
      await tester.pump();
      expect(find.text('No se pudo completar la operación'), findsOneWidget);
      expect(
          find.text(
              'The connection errored: Failed host lookup: be-prod.wapu.app'),
          findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(errorDetail, findsOneWidget);

      // The next tick asks again, and the line goes once it is answered.
      net.failures.clear();
      await tester.pump(const Duration(seconds: 9));
      expect(calls(_detailRoute), 2);
      expect(reconnecting, findsNothing);
      expect(find.text(_reconnecting), findsNothing);
      expect(find.text(_alias), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('forgetting the key mid-sale stops the polling and the sale',
        (tester) async {
      await toWaiting(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1);

      await tester.tap(gear);
      await settle(tester);
      await tester.tap(find.byKey(const Key('wapu-forget')));
      await settle(tester);
      expect(find.text(_configure), findsOneWidget);

      await tester.pump(const Duration(seconds: 40));
      expect(calls(_detailRoute), 1, reason: 'nobody to read the order for');

      await tester.tap(setup); // a key again: a new sale, not the old order
      await settle(tester);
      await tester.enterText(find.byKey(const Key('wapu-key')), 'new-key');
      await tester.tap(find.byKey(const Key('wapu-save')));
      await settle(tester);
      expect(destination, findsOneWidget);
      expect(find.text(_alias), findsNothing);
      await tester.pump(const Duration(seconds: 40));
      expect(calls(_detailRoute), 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('another key from the config resets the sale and its poll',
        (tester) async {
      await toWaiting(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1, reason: 'the old key reads the order');

      await tester.tap(gear); // no PIN is set: straight in
      await settle(tester);
      await tester.enterText(find.byKey(const Key('wapu-key')), 'other-key');
      await tester.tap(find.byKey(const Key('wapu-save')));
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(destination, findsOneWidget,
          reason: "a new sale: the order was the old key's");
      expect(find.text(_alias), findsNothing);
      expect(fieldText(tester), isEmpty);

      await tester.pump(const Duration(seconds: 40));
      expect(calls(_detailRoute), 1, reason: 'the new key does not read it');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('one client serves the quote, the order and its polls',
        (tester) async {
      var built = 0;
      final make = wapuApiFor;
      wapuApiFor = (baseUrl, apiKey) {
        built++;
        return make(baseUrl, apiKey);
      };

      await toWaiting(tester); // the quote, the create and the funding
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 10));

      expect(calls(_quoteRoute), 1);
      expect(calls(_detailRoute), 2, reason: 'two polls');
      expect(built, 1, reason: 'one client for the key, not one per request');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a key the config swapped gets a client of its own',
        (tester) async {
      await toAmount(tester);
      await price(tester);
      expect(net.keys.last, 'key-1');

      await tester.tap(gear); // no PIN is set: straight in
      await settle(tester);
      await tester.enterText(find.byKey(const Key('wapu-key')), 'other-key');
      await tester.tap(find.byKey(const Key('wapu-save')));
      await settle(tester);
      await submit(tester, 'bob@example.com');
      await price(tester);

      expect(net.calls.last, _quoteRoute);
      expect(net.keys.last, 'other-key',
          reason: 'the price is asked with the new key, not a kept client');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a config closed with the same key keeps the order',
        (tester) async {
      await toWaiting(tester);

      await tester.tap(gear);
      await settle(tester);
      await tester.tap(find.byIcon(LucideIcons.arrowLeft)); // nothing changed
      await settle(tester);

      expect(find.byType(WapuSettingsScreen), findsNothing);
      expect(find.text(_alias), findsOneWidget);
      expect(destination, findsNothing);
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1, reason: 'and it is still followed');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('new sale asks before abandoning a waiting order',
        (tester) async {
      await toWaiting(tester);

      await tester.tap(newSale);
      await settle(tester);
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('Nueva venta')),
          findsNWidgets(2),
          reason: 'its title and its button');
      expect(
          find.text('La orden queda abierta hasta que venza. '
              'La podés retomar desde el Historial.'),
          findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await settle(tester);
      expect(dialog, findsNothing);
      expect(find.text(_alias), findsOneWidget, reason: 'it is still the sale');
      expect(destination, findsNothing);
      await tester.pump(const Duration(seconds: 10));
      expect(calls(_detailRoute), 1, reason: 'and it is still followed');

      await tester.tap(newSale);
      await settle(tester);
      await confirmDialog(tester);
      expect(dialog, findsNothing);
      expect(destination, findsOneWidget);
      expect(fieldText(tester), isEmpty);
      expect(find.text(_alias), findsNothing);

      await tester.pump(const Duration(seconds: 30));
      expect(calls(_detailRoute), 1, reason: 'the old order is not followed');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a sale that got paid while the question was up is not reset',
        (tester) async {
      await toWaiting(tester);
      await tester.tap(newSale);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);

      // The customer pays while the operator is still reading the question.
      net.routes[_detailRoute] =
          orderReply(status: 'EXECUTED', payout: 'sending', bank: false);
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Pago recibido'), findsOneWidget);

      await confirmDialog(tester);

      expect(find.byType(AlertDialog), findsNothing);
      expect(destination, findsNothing, reason: 'the paid sale is not reset');
      expect(find.text('Pago recibido'), findsOneWidget);

      // It is still followed to the end.
      net.routes[_detailRoute] = completedReply();
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(find.textContaining('¡Listo!'), findsOneWidget);
      expect(paid(), 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("the question of one user does not reset the next user's sale",
        (tester) async {
      seed({_me: 'key-1', _other: 'key-2'});
      await toWaiting(tester);
      await tester.tap(newSale);
      await settle(tester);

      merchantAddress.value =
          _other; // the till changes hands under the question
      await settle(tester);
      expect(destination, findsOneWidget);
      tester.widget<TextField>(destination).controller!.text =
          'carol@example.com';

      await confirmDialog(tester);

      expect(find.byType(AlertDialog), findsNothing);
      expect(fieldText(tester), 'carol@example.com',
          reason: 'their sale was not reset');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('two presses in one frame ask the question once',
        (tester) async {
      await toWaiting(tester);

      // Not two tap gestures: after the first one pushes the dialog, the
      // Navigator absorbs every pointer of that frame. This is the other ways
      // in (a key, an accessibility action) pressing the button twice.
      final press = tester.widget<IconButton>(newSale).onPressed!;
      press();
      press(); // the first question is not even built yet
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing,
          reason: 'there was no second one under the first');
      expect(find.text(_alias), findsOneWidget);

      await tester.tap(newSale); // it was answered: it can be asked again
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancelar'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('new sale starts over from the amount without asking',
        (tester) async {
      await toAmount(tester);
      await price(tester);
      expect(confirmAction(tester), isNotNull);

      await tester.tap(newSale);
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(destination, findsOneWidget);
      expect(fieldText(tester), isEmpty, reason: 'the address went with it');

      await submit(tester, 'bob@example.com');
      expect(find.text(r'$ 0'), findsOneWidget, reason: 'a new sale, in pesos');
      expect(find.textContaining('El cliente recibe'), findsNothing,
          reason: 'the old price is gone');
      expect(confirmAction(tester), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('new sale on the first step clears what was typed',
        (tester) async {
      await open(tester);
      await tester.enterText(destination, 'alice@example.com');

      await tester.tap(newSale);
      await settle(tester);

      expect(find.byType(AlertDialog), findsNothing);
      expect(fieldText(tester), isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (what, key) in [
      ('the app bar button', 'wapu-new-sale'),
      ('the big button', 'wapu-new-sale-big'),
    ]) {
      testWidgets('$what starts the next sale once the order is done',
          (tester) async {
        await toWaiting(tester);
        net.routes[_detailRoute] = completedReply();
        await tester.pump(const Duration(seconds: 10));
        expect(find.textContaining('¡Listo!'), findsOneWidget);

        await tester.ensureVisible(find.byKey(Key(key)));
        await tester.tap(find.byKey(Key(key)));
        await settle(tester);

        expect(find.byType(AlertDialog), findsNothing,
            reason: 'nothing waits for the customer any more');
        expect(destination, findsOneWidget);
        expect(find.textContaining('¡Listo!'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('Nueva venta stays within reach while the till is locked',
        (tester) async {
      lockedFlow.value = '/wapu';
      await open(tester);

      expect(gear, findsNothing);
      expect(newSale, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Nueva venta is not offered without a key to sell with',
        (tester) async {
      seed({});
      await open(tester);

      expect(find.text(_configure), findsOneWidget);
      expect(newSale, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the new sale dialog and button are translated',
        (tester) async {
      await toWaiting(tester, english: true);
      expect(find.byTooltip('NEW SALE'), findsOneWidget);

      await tester.tap(newSale);
      await settle(tester);
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text('New sale')),
          findsNWidgets(2));
      expect(
          find.text('The order stays open until it expires. '
              'You can resume it from the History.'),
          findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await settle(tester);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('the manifest lists Wapu', () {
    expect(
        miniapps
            .any((m) => m.route == '/wapu' && m.sublabel == 'Bitcoin sin KYC'),
        isTrue);
    final wapu = miniapps.singleWhere((m) => m.route == '/wapu');
    expect(wapu.name, 'Wapu');
    expect(wapu.icon, LucideIcons.bitcoin);
    expect(wapu.requires, isEmpty, reason: 'it needs no device or address');
    expect(miniapps.indexOf(wapu),
        miniapps.indexWhere((m) => m.route == '/cards') + 1,
        reason: 'right after Cards');
    expect(AppLocalizations(AppLanguage.en).tr(wapu.sublabel),
        'Bitcoin without KYC');
  });

  test('lock map covers the sale and its history, not the config', () {
    expect(lockableFlows['/wapu'], {'/wapu', '/wapu/historial'});
  });

  test('the router serves /wapu with its config and history', () {
    final wapu = appRouter.configuration.routes
        .whereType<GoRoute>()
        .singleWhere((r) => r.path == '/wapu');
    expect([for (final r in wapu.routes) (r as GoRoute).path],
        ['config', 'historial']);
  });
}
