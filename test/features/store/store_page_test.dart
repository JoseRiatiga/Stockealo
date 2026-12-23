import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/store/data/online_store_service.dart';
import 'package:stockealo/store_web/store_page.dart';

const _store = PublicStore(
  slug: 'dona-ana',
  whatsapp: '573001234567',
  welcome: 'Domicilios gratis en el barrio',
  businessName: 'Doña Ana',
  currency: 'COP',
  products: [
    StoreProduct(id: '1', name: 'Arroz', category: 'Granos', price: 5000),
    StoreProduct(id: '2', name: 'Café', category: 'Bebidas', price: 12000, stock: 1),
  ],
);

/// Plantilla Moda: ofertas, tallas y colores
const _moda = PublicStore(
  slug: 'nova-moda',
  whatsapp: '573001234567',
  welcome: 'Pide por WhatsApp y recoge en la tienda.',
  businessName: 'Nova Moda',
  currency: 'COP',
  color: '#E0672A',
  template: StoreTemplate.fashion,
  heroTitle: 'Chaquetas y abrigos para el frío',
  products: [
    StoreProduct(
      id: 'a',
      name: 'Abrigo largo camel',
      category: 'Chaquetas y abrigos',
      price: 189000,
      variants: [
        StoreVariant(id: 'a-s-c', size: 'S', color: 'Camel', hex: '#C19A6B'),
        StoreVariant(id: 'a-s-n', size: 'S', color: 'Negro', hex: '#111111', few: true),
        StoreVariant(id: 'a-m-c', size: 'M', color: 'Camel', hex: '#C19A6B', soldOut: true),
        StoreVariant(id: 'a-l-c', size: 'L', color: 'Camel', hex: '#C19A6B'),
      ],
    ),
    StoreProduct(
      id: 'b',
      name: 'Chaqueta acolchada verde',
      category: 'Chaquetas y abrigos',
      price: 129000,
      oldPrice: 159000,
      variants: [StoreVariant(id: 'b-l', size: 'L', hex: '#3F4A36')],
    ),
    StoreProduct(id: 'c', name: 'Buzo con capota', category: 'Buzos', price: 79000),
  ],
);

Future<void> _pump(WidgetTester tester, PublicStore? store, {Size size = const Size(1080, 2400), double ratio = 3, GlobalKey? key}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = ratio;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme,
    builder: key == null ? null : (context, child) => RepaintBoundary(key: key, child: child),
    home: StorePage(slug: 'dona-ana', loader: (_) async => store),
  ));
  await tester.pumpAndSettle();
}

/// La barra «N · Ver mi pedido · total» con [units] productos
Finder _bar(String units) => find.descendant(of: find.byKey(const ValueKey('cart-bar')), matching: find.text(units));

Future<void> _save(WidgetTester tester, GlobalKey key, String name) async {
  final out = Platform.environment['PREVIEW_OUT'];
  if (out == null) return;
  await tester.runAsync(() async {
    final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    for (final family in ['Inter', 'monospace']) {
      final loader = FontLoader(family);
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
      }
      await loader.load();
    }
  });

  testWidgets('Clásica: muestra la tienda, filtra por categoría y arma el pedido', (tester) async {
    await _pump(tester, _store);
    expect(find.text('Doña Ana'), findsOneWidget);
    expect(find.text('Domicilios gratis en el barrio'), findsOneWidget);
    expect(find.text('Arroz'), findsOneWidget);
    expect(find.text('Café'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Bebidas'));
    await tester.pumpAndSettle();
    expect(find.text('Arroz'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Todas'));
    await tester.pumpAndSettle();
    final add = find.byTooltip('Agregar al pedido');
    await tester.tap(add.first); // arroz
    await tester.pumpAndSettle();
    await tester.tap(add.first);
    await tester.pumpAndSettle();
    expect(_bar('2'), findsOneWidget);

    // El café solo tiene 1 unidad: después de agregarlo, no deja más
    await tester.tap(add.last);
    await tester.pumpAndSettle();
    final cafeAdd = tester.widget<IconButton>(find.ancestor(of: find.byTooltip('Agregar al pedido').last, matching: find.byType(IconButton)).first);
    expect(cafeAdd.onPressed, isNull);

    await tester.tap(find.text('Ver mi pedido'));
    await tester.pumpAndSettle();
    expect(find.text('Tu pedido'), findsOneWidget);
    // 0.15.0: paso 1, el pedido; los datos van en el paso 2
    expect(find.text('Paso 1 de 2 · revisa lo que pides'), findsOneWidget);
    expect(find.text('3 productos'), findsOneWidget);
    expect(find.text('\$5.000 c/u'), findsOneWidget, reason: '2 arroces');
    expect(find.widgetWithText(TextField, 'Tu nombre'), findsNothing);
    await tester.tap(find.text('Continuar'));
    await tester.pumpAndSettle();
    expect(find.text('Tus datos'), findsOneWidget);
    // Sin nombre no deja pedir
    await tester.tap(find.textContaining('Hacer el pedido ·'));
    await tester.pumpAndSettle();
    expect(find.text('Escribe tu nombre para que la tienda sepa quién pide'), findsOneWidget);
    expect(find.text('POR CONFIRMAR'), findsNothing);
    // «Editar» vuelve al pedido sin perder nada
    await tester.tap(find.text('Editar'));
    await tester.pumpAndSettle();
    expect(find.text('Paso 1 de 2 · revisa lo que pides'), findsOneWidget);
    await tester.tap(find.text('Continuar'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Tu nombre'), 'Ana');
    await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '300 123 4567');
    await tester.tap(find.textContaining('Hacer el pedido ·'));
    await tester.pumpAndSettle();
    // Sale el tiquete «Por confirmar» con el botón de WhatsApp
    expect(find.text('POR CONFIRMAR'), findsOneWidget);
    expect(find.text('Enviar pedido por WhatsApp'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('una tienda que no existe o está apagada lo dice', (tester) async {
    await _pump(tester, null);
    expect(find.text('Esta tienda no está disponible en este momento.'), findsOneWidget);
  });

  // 0.18.22 (63): en el computador el pedido queda en una columna fija
  testWidgets('a 1200 px el pedido sale en una columna con el total y «Hacer el pedido»', (tester) async {
    await _pump(tester, _store, size: const Size(1200, 900), ratio: 1);
    expect(find.byKey(const ValueKey('cart-column')), findsNothing, reason: 'vacío no hay columna');
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    final column = find.byKey(const ValueKey('cart-column'));
    expect(column, findsOneWidget);
    expect(find.byKey(const ValueKey('cart-bar')), findsNothing);
    expect(find.descendant(of: column, matching: find.text('Tu pedido')), findsOneWidget);
    await tester.tap(find.descendant(of: column, matching: find.byTooltip('Agregar uno')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: column, matching: find.text('\$10.000')), findsWidgets);
    // «Hacer el pedido» va directo a los datos: lo que lleva ya está a la vista
    await tester.tap(find.descendant(of: column, matching: find.text('Hacer el pedido')));
    await tester.pumpAndSettle();
    expect(find.text('Tus datos'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a 360 px la barra dice cuántos, «Ver mi pedido» y el total, y avisa lo agregado', (tester) async {
    await _pump(tester, _store, size: const Size(360, 800), ratio: 1);
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    expect(_bar('1'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('cart-bar')), matching: find.text('\$5.000')), findsOneWidget);
    expect(find.text('Agregado: Arroz'), findsOneWidget);
    expect(find.byKey(const ValueKey('cart-column')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // 0.18.22 (64): la combinación que no existe se dice y no se puede agregar
  testWidgets('«No hay L en Negro» se lee claro y el carrito queda apagado', (tester) async {
    await _pump(tester, _moda, size: const Size(390, 1600), ratio: 1);
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Talla L\b')).first);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Color Negro\b')).first);
    await tester.pumpAndSettle();
    expect(find.text('No hay L en Negro'), findsOneWidget);
    final add = find.ancestor(of: find.byTooltip('Elige talla o color').first, matching: find.byType(IconButton)).first;
    expect(tester.widget<IconButton>(add).onPressed, isNull);
    // La talla S sí tiene negro
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Talla S\b')).first);
    await tester.pumpAndSettle();
    expect(find.text('Talla S · Negro · quedan pocas'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 0.18.22 (62, 66, 78): domicilios
  group('Domicilios', () {
    PublicStore shop({double? fee = 5000}) => PublicStore(
          slug: 'dona-ana',
          whatsapp: '573001234567',
          businessName: 'Doña Ana',
          currency: 'COP',
          products: _store.products,
          look: StoreLook(delivery: true, deliveryFee: fee, deliveryNote: 'Solo en el barrio'),
        );

    Future<void> toData(WidgetTester tester, PublicStore store) async {
      await _pump(tester, store, size: const Size(360, 1500), ratio: 1);
      await tester.tap(find.byTooltip('Agregar al pedido').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ver mi pedido'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Tu nombre'), 'Ana');
    }

    testWidgets('sin domicilios no se pregunta, y el celular es obligatorio con 10 números', (tester) async {
      await toData(tester, _store);
      expect(find.text('¿Cómo lo quieres?'), findsNothing);
      await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '300 12');
      await tester.tap(find.textContaining('Hacer el pedido ·'));
      await tester.pumpAndSettle();
      expect(find.text('Escribe tu celular con sus 10 números'), findsOneWidget);
      expect(find.text('POR CONFIRMAR'), findsNothing);
    });

    testWidgets('elige domicilio: pide la dirección y suma el costo', (tester) async {
      await toData(tester, shop());
      await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '+57 300 123 4567');
      await tester.tap(find.textContaining('Hacer el pedido ·'));
      await tester.pumpAndSettle();
      expect(find.text('Elige si lo recoges o te lo llevan'), findsOneWidget);
      await tester.tap(find.text('Domicilio').first);
      await tester.pumpAndSettle();
      expect(find.text('Solo en el barrio'), findsOneWidget);
      expect(find.text('Productos (1)'), findsOneWidget);
      expect(find.text('Hacer el pedido · \$10.000'), findsOneWidget);
      await tester.tap(find.textContaining('Hacer el pedido ·'));
      await tester.pumpAndSettle();
      expect(find.text('Escribe la dirección para llevarte el pedido'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('cart-address')), 'Calle 10 # 5-20');
      await tester.tap(find.textContaining('Hacer el pedido ·'));
      await tester.pumpAndSettle();
      expect(find.text('POR CONFIRMAR'), findsOneWidget);
      expect(find.text('ENVÍO A'), findsOneWidget);
      expect(find.text('Calle 10 # 5-20'), findsOneWidget);
      expect(find.text('TOTAL A PAGAR'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('para recoger: sin dirección y sin costo', (tester) async {
      await toData(tester, shop(fee: null));
      await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '3001234567');
      expect(find.text('Se acuerda por WhatsApp'), findsOneWidget);
      await tester.tap(find.text('Recoger'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cart-address')), findsNothing);
      expect(find.text('Hacer el pedido · \$5.000'), findsOneWidget);
      await tester.tap(find.textContaining('Hacer el pedido ·'));
      await tester.pumpAndSettle();
      expect(find.text('Para recoger'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('el mensaje de WhatsApp y los datos de la tienda', () {
      String msg({bool? shipping, double? fee}) => OnlineStoreService.orderMessage(
            businessName: 'Doña Ana',
            lines: [CartLine(_store.products.first, 2)],
            currency: 'COP',
            shipping: shipping,
            address: 'Calle 10',
            deliveryFee: fee,
          );
      expect(msg(shipping: true, fee: 5000), allOf(contains('Domicilio: \$5.000'), contains('Total: \$15.000'), contains('Envío a: Calle 10')));
      expect(msg(shipping: true), contains('lo acordamos por aquí'));
      expect(msg(shipping: false), allOf(contains('Lo recojo en el local'), contains('Total: \$10.000'), isNot(contains('Domicilio'))));
      expect(msg(), isNot(contains('Lo recojo')));
      final look = StoreLook.fromJson(shop().look.toJson());
      expect((look.delivery, look.deliveryFee, look.deliveryNote), (true, 5000, 'Solo en el barrio'));
      expect(StoreLook.fromJson(null).delivery, isFalse);
      expect(OnlineStoreService.deliveryError('phone_required'), isNotNull);
      expect(OnlineStoreService.deliveryError('otra cosa'), isNull);
    });
  });

  testWidgets('Moda: portada, ofertas, filtro por talla y elegir la talla al agregar', (tester) async {
    final key = GlobalKey();
    await _pump(tester, _moda, size: const Size(1440, 1400), ratio: 1, key: key);
    expect(tester.takeException(), isNull);
    expect(find.text('NOVA MODA'), findsOneWidget);
    expect(find.text('Chaquetas y abrigos para el frío'), findsOneWidget);
    expect(find.text('OFERTA'), findsOneWidget);
    expect(find.textContaining('159.000'), findsOneWidget, reason: 'el precio de antes, tachado');
    await _save(tester, key, 'tienda_moda');

    // Filtro por talla S: solo el abrigo (las tallas agotadas no salen en el filtro)
    await tester.tap(find.widgetWithText(ChoiceChip, 'S'));
    await tester.pumpAndSettle();
    expect(find.text('Abrigo largo camel'), findsOneWidget);
    expect(find.text('Buzo con capota'), findsNothing);

    // 0.15.0: la talla y el color se eligen en la misma tarjeta
    expect(find.text('Elige talla y color'), findsOneWidget);
    // La M está agotada: se ve tachada y no se puede elegir
    expect(find.bySemanticsLabel(RegExp(r'^Talla M agotada\b')), findsOneWidget);
    // Agregar sin elegir no agrega: lo pide
    await tester.tap(find.byTooltip('Elige talla o color').first);
    await tester.pumpAndSettle();
    expect(find.text('Elige la talla y el color'), findsOneWidget);
    expect(find.text('1 en tu pedido'), findsNothing);
    // Talla L: el negro no existe en L, se ve tachado
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Talla L\b')));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp(r'^Color Negro agotado\b')), findsOneWidget);
    // Talla S y negro (quedan pocas): se agrega directo, sin abrir nada
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Talla S\b')));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Color Negro\b')));
    await tester.pumpAndSettle();
    expect(find.text('Talla S · Negro · quedan pocas'), findsOneWidget);
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    expect(find.text('1 en tu pedido'), findsOneWidget);
    expect(find.text('Elige talla y color'), findsOneWidget, reason: 'la tarjeta queda lista para otra');
    // Con una sola talla y un solo color disponibles, quedan elegidos solos
    await tester.tap(find.widgetWithText(ChoiceChip, 'S'));
    await tester.pumpAndSettle();
    expect(find.text('Talla L'), findsOneWidget, reason: 'la chaqueta solo tiene la L');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Moda en el celular', (tester) async {
    final key = GlobalKey();
    await _pump(tester, _moda, size: const Size(390, 1600), ratio: 1, key: key);
    expect(tester.takeException(), isNull);
    expect(find.text('Filtros'), findsOneWidget);
    await _save(tester, key, 'tienda_moda_celular');

    // El carrito es una página completa con el total y «Hacer el pedido» fijos abajo
    // Talla y color en la tarjeta (0.15.0), también en el celular
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Talla S\b')).first);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Color Camel\b')).first);
    await tester.pumpAndSettle();
    await _save(tester, key, 'tienda_talla_celular');
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ver mi pedido'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Tu pedido'), findsOneWidget);
    expect(find.text('Continuar'), findsOneWidget);
    expect(find.text('Talla S'), findsOneWidget, reason: 'la talla se ve en el pedido');
    await _save(tester, key, 'tienda_carrito_paso1_celular');
    await tester.tap(find.text('Continuar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Hacer el pedido ·'), findsOneWidget);
    await _save(tester, key, 'tienda_carrito_paso2_celular');
    expect(tester.takeException(), isNull);
    await _save(tester, key, 'tienda_carrito_celular');
  });

  // 0.15.0: portada propia del negocio
  for (final template in [StoreTemplate.classic, StoreTemplate.fashion]) {
    for (final size in const [Size(1080, 2400), Size(3600, 2400)]) {
      testWidgets('portada propia en $template a ${size.width ~/ 3} px', (tester) async {
        final base = template == StoreTemplate.fashion ? _moda : _store;
        final store = PublicStore(
          slug: base.slug,
          whatsapp: base.whatsapp,
          welcome: base.welcome,
          businessName: base.businessName,
          currency: base.currency,
          template: template,
          heroTitle: base.heroTitle,
          heroImageUrl: 'https://x.supabase.co/storage/v1/object/public/product-images/b/store-cover.jpg',
          products: base.products,
        );
        await _pump(tester, store, size: size);
        expect(
          find.byWidgetPredicate((w) => w is Image && w.semanticLabel == 'Portada de ${base.businessName}'),
          findsOneWidget,
        );
        expect(find.text(base.products.first.name), findsWidgets, reason: 'los productos siguen a la vista');
        expect(tester.takeException(), isNull);
      });
    }
  }

  test('la portada propia solo se acepta si es https', () {
    Map<String, dynamic> json(String? url) => {
          'slug': 's',
          'business': {'name': 'N'},
          'products': const [],
          'hero_image_url': url,
        };
    expect(PublicStore.fromJson(json('https://a.co/p.jpg')).heroImageUrl, 'https://a.co/p.jpg');
    expect(PublicStore.fromJson(json('javascript:alert(1)')).heroImageUrl, isNull);
    expect(PublicStore.fromJson(json(null)).heroImageUrl, isNull);
  });

  // 0.15.0: tallas y colores en la tarjeta también en la Clásica, en celular y computador
  for (final size in const [Size(360, 1600), Size(1200, 1400)]) {
    testWidgets('Clásica con tallas y colores a ${size.width.toInt()} px', (tester) async {
      final key = GlobalKey();
      final store = PublicStore(
        slug: _moda.slug,
        whatsapp: _moda.whatsapp,
        businessName: _moda.businessName,
        currency: _moda.currency,
        products: _moda.products,
      );
      await _pump(tester, store, size: size, ratio: 1, key: key);
      // La M agotada: tachada, con el aviso «Agotada»
      expect(find.byTooltip('Agotada'), findsOneWidget);
      await tester.tap(find.text('S').first);
      await tester.pumpAndSettle();
      expect(find.text('Talla S · elige el color'), findsOneWidget);
      await _save(tester, key, 'tienda_clasica_tallas_${size.width.toInt()}');
      expect(tester.takeException(), isNull);
    });
  }

  // 0.15.0: una foto por color
  testWidgets('al elegir un color con foto, la tarjeta y el carrito la muestran', (tester) async {
    bool showsPhoto(String url) => find
        .byWidgetPredicate((w) => w is Image && w.image is NetworkImage && (w.image as NetworkImage).url == url)
        .evaluate()
        .isNotEmpty;
    const main = 'https://x.co/blanca.jpg';
    const black = 'https://x.co/negra.jpg';
    const store = PublicStore(
      slug: 's',
      whatsapp: '573001234567',
      businessName: 'Nova',
      currency: 'COP',
      template: StoreTemplate.fashion,
      products: [
        StoreProduct(
          id: 'c',
          name: 'Camiseta',
          category: 'Camisetas',
          price: 25000,
          imageUrl: main,
          variants: [
            StoreVariant(id: 'm-b', size: 'M', color: 'Blanco', hex: '#FFFFFF'),
            StoreVariant(id: 'm-n', size: 'M', color: 'Negro', hex: '#111111', imageUrl: black),
          ],
        ),
      ],
    );
    await _pump(tester, store, size: const Size(390, 1600), ratio: 1);
    expect(showsPhoto(main), isTrue);
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Color Negro\b')));
    await tester.pumpAndSettle();
    expect(showsPhoto(black), isTrue, reason: 'la foto del color negro');
    expect(showsPhoto(main), isFalse);
    // El blanco no tiene foto propia: vuelve la principal
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Color Blanco\b')));
    await tester.pumpAndSettle();
    expect(showsPhoto(main), isTrue);
    // Agregar el negro: en el carrito sale con su foto
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Color Negro\b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ver mi pedido'));
    await tester.pumpAndSettle();
    expect(find.text('Talla M'), findsOneWidget);
    expect(showsPhoto(black), isTrue, reason: 'el carrito muestra la foto del color elegido');
    expect(tester.takeException(), isNull);
  });

  // 0.18.21 (65): solo la talla M tiene color; S, L y XL se venden sin color
  testWidgets('una talla sin color se agrega aunque otra talla tenga color', (tester) async {
    const store = PublicStore(
      slug: 's',
      whatsapp: '573001234567',
      businessName: 'Prueba Ropa',
      currency: 'COP',
      template: StoreTemplate.fashion,
      products: [
        StoreProduct(
          id: 'c',
          name: 'Camiseta básica',
          category: 'Camisetas',
          price: 35000,
          variants: [
            StoreVariant(id: 's', size: 'S'),
            StoreVariant(id: 'm-n', size: 'M', color: 'Negro', hex: '#111111'),
            StoreVariant(id: 'l', size: 'L'),
            StoreVariant(id: 'xl', size: 'XL'),
          ],
        ),
      ],
    );
    await _pump(tester, store, size: const Size(390, 1600), ratio: 1);
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Talla S\b')));
    await tester.pumpAndSettle();
    expect(find.textContaining('elige el color'), findsNothing);
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    expect(_bar('1'), findsOneWidget);
    // La talla M sí pide su color
    await tester.tap(find.bySemanticsLabel(RegExp(r'^Talla M\b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    expect(_bar('2'), findsOneWidget, reason: 'M tiene un solo color y queda elegido');
    expect(tester.takeException(), isNull);
  });

  // 0.18.21 (54): después de hacer el pedido el carrito queda vacío
  testWidgets('al hacer el pedido el carrito se vacía', (tester) async {
    await _pump(tester, _store);
    await tester.tap(find.byTooltip('Agregar al pedido').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ver mi pedido'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continuar'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Tu nombre'), 'Ana');
    await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '300 123 4567');
    await tester.tap(find.textContaining('Hacer el pedido ·'));
    await tester.pumpAndSettle();
    expect(find.text('POR CONFIRMAR'), findsOneWidget);
    // Se cierra el comprobante: ya no hay nada en el pedido
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(StorePage))).popUntil((r) => r.isFirst);
    await tester.pumpAndSettle();
    expect(find.text('Ver mi pedido'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('la foto de un color solo se acepta si es https', () {
    StoreVariant v(Object? image) => StoreVariant.fromJson({'id': '1', 'image': image});
    expect(v('https://x.co/a.jpg').imageUrl, 'https://x.co/a.jpg');
    expect(v('javascript:alert(1)').imageUrl, isNull);
    expect(v(null).imageUrl, isNull);
  });
}
