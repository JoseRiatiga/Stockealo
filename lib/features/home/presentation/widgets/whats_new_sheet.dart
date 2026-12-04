import 'package:flutter/material.dart';

import '../../../../core/app_version.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../data/app_functions.dart';
import 'where_things_moved_sheet.dart';

/// Una versión publicada y lo más importante que trajo
typedef WhatsNewEntry = ({String version, String title, List<String> items});

/// Lo que se le cuenta a la persona de una versión con algo nuevo para usar (0.18.9).
/// [headline] va en el aviso de una línea del Inicio; [title] y [body] en la hoja de
/// «Ver»; [functionId] (de `kAppFunctions`) es a dónde lleva «Probarlo ahora».
typedef WhatsNewHighlight = ({String version, String headline, String title, String body, String? functionId});

/// Novedades (0.16.0, fase 7; 0.18.9 sin ventana). Antes salía una ventana en cada
/// versión, y con casi dos versiones por día se volvió una molestia. Ahora:
/// - una versión con algo para usar está en [highlights]: sale un aviso de una línea
///   arriba del Inicio ([WhatsNewBanner]), que se cierra con la × o se va solo a los
///   [bannerDays] días;
/// - una versión de solo arreglos no avisa: queda en Ajustes › Acerca de › Novedades.
/// Va dentro de la app para que se vea también sin conexión y en la web.
class WhatsNewSheet {
  WhatsNewSheet._();

  /// Última versión con la que se abrió la app en este equipo
  static const seenKey = 'whats_new_version';

  /// Última novedad que la persona ya vio o cerró (versión)
  static const dismissedKey = 'whats_new_dismissed';

  /// «versión|fecha» del primer día que se mostró el aviso, para que se vaya solo
  static const bannerSinceKey = 'whats_new_banner_since';

  static const bannerDays = 3;

  /// Versiones con algo nuevo para usar, la más nueva primero. Al publicar una
  /// versión así, se agrega aquí (además de en [entries]).
  static const highlights = <WhatsNewHighlight>[
    (
      version: '0.18.12',
      headline: 'Ya puedes anotar de qué banco llegó una transferencia',
      title: 'Banco y referencia en la transferencia',
      body: 'Al cobrar por transferencia, toca el banco y escribe la referencia si quieres (los dos son opcionales). '
          'El cierre de caja te muestra cuánto llegó por cada banco.',
      functionId: 'new_sale',
    ),
    (
      version: '0.18.11',
      headline: 'Ya puedes cobrar otro precio solo en una venta',
      title: 'Otro precio en esta venta',
      body: 'En Vender, toca «Precio» debajo del producto: pon el precio de esta venta o un descuento, sin cambiar el producto. '
          'Para cobrar otro valor por todo, toca «Cambiar total».',
      functionId: 'new_sale',
    ),
    (
      version: '0.18.10',
      headline: 'Tu tienda ya puede mostrar un mapa con tu local',
      title: 'Mapa y «Cómo llegar» en tu tienda',
      body: 'En Tienda en línea › Lo básico, ubica tu local en el mapa: tus clientes lo ven con un botón «Cómo llegar». '
          'Además, las opciones de la tienda quedaron ordenadas en 5 secciones.',
      functionId: 'online_store',
    ),
    (
      version: '0.18.7',
      headline: 'Ya puedes ordenar las tallas arrastrándolas',
      title: 'Ordena las tallas',
      body: 'Al crear o editar un producto, mantén presionada una talla en «Existencias» y muévela. '
          'También hay botón «Pantalón» y botones − y + para la cantidad.',
      functionId: 'new_product',
    ),
    (
      version: '0.18.5',
      headline: 'Ya puedes enviar mercancía de una sede a otra',
      title: 'Traslados entre sedes',
      body: 'En Stock › Traslados envías productos a otra sede; quedan «En camino» hasta que los reciban contando lo que llegó.',
      functionId: 'transfers',
    ),
  ];

  /// La más nueva primero. Al publicar, se agrega aquí la versión nueva.
  static const entries = <WhatsNewEntry>[
    (
      version: '0.18.16',
      title: 'Caja renovada y caja semanal',
      items: [
        'Caja renovada: pestañas Turno, Movimientos y Cierres, y los botones principales a la mano (arriba en el computador, abajo en el celular).',
        'Turno: lo que debería haber en efectivo con su total, lo cobrado por otros medios aparte y el fiado separado, porque no es plata cobrada.',
        'Puedes elegir si cierras la caja cada día o cada semana (en Módulos). Con caja semanal, el aviso de caja abierta y el recordatorio llegan al séptimo día.',
        'Movimientos: cada entrada o salida dice quién la hizo y se anula desde «⋮ › Anular».',
        'Cerrar caja ahora abre un panel a la derecha en el computador y su propia página en el celular, con el resumen del turno arriba.',
        'En Cierres, toca un cierre anterior para ver su tiquete otra vez, imprimirlo o compartirlo.',
        'En la web, el aviso de nueva versión sale en azul, con los botones en la misma línea.',
      ],
    ),
    (
      version: '0.18.15',
      title: 'Servicios renovado y reservas en línea',
      items: [
        'Servicios con nueva cara: Tablero, Agenda y Equipo, y lo demás en «Más» (Historial, Comisiones, Catálogo y precios, Mensajes).',
        'La Agenda va por horas: ves las citas y los huecos libres, y tocas uno para agendar. En el computador, una columna por persona.',
        'El tablero ordena el trabajo en En espera, Atendiendo y Por cobrar, y sugiere con quién empezar.',
        'Nueva página para reservar en la tienda en línea: el cliente elige servicio, persona, día y hora, o «Lo decido en el local».',
        'Reservas en línea: puedes confirmarlas solas o a mano, y poner la anticipación y hasta cuántos días se puede reservar.',
        'Cada persona del equipo puede tener su hora de almuerzo: en esas horas no se ofrecen citas.',
        'Antes de que llegue el cliente puedes cambiar los servicios de su cita.',
        'Con «Todas las sedes», Productos avisa que los precios son los del negocio y que cada sede puede tener los suyos.',
        'Caja: al pagarle a un proveedor puedes decir que la plata salió de la caja, y el arqueo cuadra.',
        'Caja: al anular una venta en efectivo de un turno ya cerrado, te avisa que la caja de hoy no cambia.',
      ],
    ),
    (
      version: '0.18.14',
      title: 'Tienda en línea, sedes y barbería',
      items: [
        'La tienda en línea ya se configura bien en el celular y en el computador: antes la pantalla salía en blanco.',
        'La vista previa de la tienda muestra «Reservar cita» como la ven tus clientes.',
        'Con sedes, el encabezado dice en qué sede estás trabajando.',
        'Con «Todas las sedes»: Inicio y Caja muestran la caja de cada sede, Productos suma el stock de todas y cada venta dice su sede. Para vender, atender o abrir caja se elige una sede.',
        'Reportes se actualiza al cambiar de sede y dice de cuál es.',
        'El aviso de stock de Inicio usa el stock de la sede elegida.',
        'Barbería: un precio por servicio. Nuevo tipo «Salón de belleza o peluquería» con precio según corto, medio y largo.',
        'En el tablero de Servicios, el tiempo de espera sale bien aunque el equipo tenga otra zona horaria.',
        'Reservas en línea más seguras: con «Cualquiera» no quedan dos citas a la misma hora con una sola persona libre.',
        'Mejoras de seguridad en la tienda en línea.',
      ],
    ),
    (
      version: '0.18.13',
      title: 'Servicios por sede',
      items: [
        'Con sedes: cada sede tiene su propio tablero, cola, citas y asistencia en Servicios.',
        'Cada persona de Servicios tiene una sede y se puede trasladar; si tiene cuenta en la app, pasa con ella.',
        'Cada sede puede tener su propio precio en un servicio (también por tipo de vehículo) o no ofrecerlo.',
        'El cobro, la propina en efectivo y el abono de un trabajo quedan en la caja de su sede.',
        'Las comisiones se pagan en la sede donde se ganaron.',
        'Las reservas en línea son de la sede que el cliente elige en la tienda.',
        'Inicio muestra los fiados de la sede elegida; con «Todas las sedes», los de todo el negocio.',
      ],
    ),
    (
      version: '0.18.12',
      title: 'Banco en la transferencia, avisos de stock y sedes',
      items: [
        'En Vender, al cobrar por transferencia puedes decir desde qué banco llegó y la referencia (los dos son opcionales).',
        'El recibo y Ventas muestran el banco, y el cierre de caja suma las transferencias por banco.',
        'Los productos nuevos traen stock mínimo 0: te avisan solo cuando se agotan. Los que ya tenías no cambian.',
        'Nuevo «Avisar cuando quede poco» en cada producto y en cada categoría.',
        'Cuando algo se agota, Inicio pregunta «¿Lo vas a volver a pedir?»: si no, deja de avisarte de ese producto.',
        'Con sedes: cada fiado y cada abono quedan en su sede, y al vender se avisa si el cliente debe en otra.',
        'Con sedes: cada sede puede tener su propio precio, también en la tienda en línea.',
      ],
    ),
    (
      version: '0.18.11',
      title: 'Precios en la venta, más claros',
      items: [
        'En Vender, «Precio» debajo de cada producto: otro precio solo para esa venta o un descuento.',
        '«Cambiar total»: escribes cuánto cobras por todo y la app reparte la rebaja.',
        'Los botones de % dicen cuánta plata es y ves en cuánto queda antes de aplicar.',
        'El recibo muestra el precio de siempre tachado y el que se cobró.',
        'En el computador, Proveedores, Compras, Actividad y otras pantallas se abren al lado, con el menú a la vista.',
      ],
    ),
    (
      version: '0.18.10',
      title: 'Tu tienda, más ordenada y con mapa',
      items: [
        'Tienda en línea en 5 secciones que se abren y se cierran, con «Guardar» siempre a la vista.',
        'Tus clientes ven un mapa con tu local y «Cómo llegar» (OpenStreetMap, gratis).',
        'Si no tenías dirección, ahora se escribe ahí mismo.',
        'La pantalla de Stockealo Pro, más clara: los planes lado a lado y el pago al elegir.',
      ],
    ),
    (
      version: '0.18.9',
      title: 'Más orden y menos ventanas',
      items: [
        'En el computador, Ajustes y Stockealo Pro se abren al lado, con el menú a la vista.',
        'Las novedades ya no salen en una ventana: un aviso pequeño en Inicio, solo cuando hay algo nuevo.',
        'La papelera de negocios se ve en todos tus equipos; a los 7 días el negocio se borra del todo.',
        'Los botones de tallas cambian según tu tipo de negocio.',
      ],
    ),
    (
      version: '0.18.8',
      title: 'Tus cambios se respetan en todos tus equipos',
      items: [
        'Si cambias un permiso, una venta o los datos del negocio en un equipo, otro equipo con datos viejos ya no lo devuelve a como estaba.',
        '«Sincronizar ahora» sube lo que falta y trae lo último de la nube.',
        'Si el navegador no deja copiar, la app te avisa para que lo copies a mano.',
      ],
    ),
    (
      version: '0.18.7',
      title: 'Tallas más fáciles',
      items: [
        'Ordena las tallas: mantén presionada una en «Existencias» y muévela; las de arriba siguen el mismo orden.',
        'La talla que se te olvidó entra sola en su lugar: la S antes de la M, el 30 entre el 28 y el 32.',
        'Botón «Pantalón» con las tallas por número de hombre, dama o niños.',
        'Botones − y + en la cantidad de cada talla; el número también se puede escribir.',
        'En el computador, el scroll funciona en toda la pantalla, no solo en el centro.',
      ],
    ),
    (
      version: '0.18.6',
      title: 'Arreglos y avisos',
      items: [
        'En el computador, los avisos ya no tapan la pantalla: salen centrados y más angostos.',
        'Si tu sesión se cierra, la app te avisa para que vuelvas a entrar sin perder nada.',
        'La caja muestra el nombre de quien cerró, no su correo.',
        'Arreglos de textos en los traslados y en el menú: tu plan se ve completo.',
      ],
    ),
    (
      version: '0.18.5',
      title: 'Traslados entre sedes',
      items: [
        'Envía mercancía de una sede a otra: queda «En camino» hasta que la reciban.',
        'Al recibir, cuenta lo que llegó; si falta algo, queda anotado con quién envió y quién recibió.',
        'Deja a un cajero a cargo de la sede por unas horas para recibir traslados y cerrar cajas.',
        'Si a una sede le falta un producto que otra tiene de sobra, la app te lo sugiere.',
      ],
    ),
    (
      version: '0.18.4',
      title: 'Registro sin código',
      items: [
        'Crea tu cuenta y entra de una vez, sin esperar un código.',
        'Verifica tu correo cuando quieras desde el aviso en Inicio o en Ajustes.',
        'Para entrar a un negocio por invitación hay que verificar el correo primero.',
      ],
    ),
    (
      version: '0.18.3',
      title: 'Sedes y un solo pago',
      items: [
        'Tus sedes están en el menú lateral, debajo del negocio: cambia de sede con un toque.',
        'La corona junto a tu nombre dice tu plan, por ejemplo «Dueño · Pro Servicios».',
        'Tu tienda en línea deja elegir la sede y muestra el stock de cada una.',
        'Paga tu plan y tus sedes extra en un solo pago, o agrega sedes pagando solo los días que faltan.',
        'Si pasas de Pro a Pro Servicios, se descuenta lo que te queda de Pro.',
      ],
    ),
    (
      version: '0.18.2',
      title: 'Arreglos de cuentas y planes',
      items: [
        '«Sincronizar ahora» ya no falla cuando tienes un negocio con servicios y otro sin ellos.',
        'Si tienes Pro y Pro Servicios, ves la fecha de cada uno y el aviso llega a tiempo.',
        'Cada venta dice de qué día es, no solo la hora.',
        'Con sedes cerradas puedes ver su historial en «Todas las sedes».',
        'Antes de mandar un negocio con Pro a la papelera, te avisamos lo que pierdes.',
      ],
    ),
    (
      version: '0.18.1',
      title: 'Sedes más claras',
      items: [
        'El recibo y el cierre de caja dicen en qué sede se hicieron.',
        'En Stock ves cuánto hay de cada producto en tus otras sedes.',
        'Abrir una sede es más fácil, con su dirección y su teléfono.',
        'El valor del inventario se calcula a precio de costo.',
      ],
    ),
    (
      version: '0.18.0',
      title: 'Sedes: varios locales en un negocio',
      items: [
        'Abre sedes en Módulos: cada una con su stock, sus ventas y su caja.',
        'Cambia de sede desde el botón de tu negocio en el menú.',
        'Mira los reportes de una sede o de todas juntas.',
        'Asigna a cada persona de tu equipo la sede donde trabaja.',
      ],
    ),
    (
      version: '0.17.1',
      title: 'Planes más claros',
      items: [
        'La pantalla de Stockealo Pro compara Gratis, Pro y Pro Servicios lado a lado.',
        'Puedes armar tus precios por cantidad aunque no tengas Pro; se activan con Pro.',
        'Prueba los diseños de catálogo de Pro y mira cómo quedan antes de tenerlo.',
      ],
    ),
    (
      version: '0.17.0',
      title: 'Precios por mayor, conteo de inventario y pedido sugerido',
      items: [
        'Precio por cantidad (Pro): «desde 12 unidades: \$1.800». Vender lo aplica solo y tu tienda lo muestra.',
        'Contar inventario en Stock: cuenta por categoría, guarda a medias y al terminar ve lo que sobró y faltó.',
        'El pedido al proveedor sugiere según lo que vendes y cuándo vuelve el proveedor, y te dice por qué.',
        'Haz tu primera venta desde Inicio, o una venta de práctica que no guarda nada.',
      ],
    ),
    (
      version: '0.16.9',
      title: 'Tu dirección y las citas a la hora correcta',
      items: [
        'Tu tienda y las reservas muestran la dirección de tu local con «Cómo llegar» (la de Datos del recibo).',
        'El recordatorio de la cita por WhatsApp lleva la dirección.',
        'Las citas se ven con la hora de tu negocio, aunque te reserven desde otro país.',
        'Los precios en Editar producto se ven con puntos de mil mientras escribes.',
        'Si cierras Google sin entrar, el botón se libera solo y puedes cancelar.',
      ],
    ),
    (
      version: '0.16.8',
      title: 'Íconos, fiado en el pago mixto y más',
      items: [
        'Cada categoría tiene su ícono en la tienda, Vender y Productos; tócalo en Categorías para cambiarlo.',
        'En el pago mixto puedes dejar una parte fiada: se suma a lo que debe el cliente.',
        'Reportes resta los gastos que registras en Caja de la ganancia neta.',
        'Los valores se ven con puntos de mil mientras escribes.',
        'Las fechas de Promociones y Ventas se eligen con atajos como «Esta semana» o «Este mes».',
        'Ventas y Reportes muestran el nombre actual de cada producto; el recibo, el del día de la venta.',
      ],
    ),
    (
      version: '0.16.7',
      title: 'Todo más ordenado',
      items: [
        'En el computador, el detalle y la edición de productos, la entrada de mercancía, Promociones y Equipo se abren a la derecha con el menú a la vista.',
        'Stock es una lista con lo agotado y lo bajo arriba, y «Ajustar» en cada producto.',
        'El stock ya no se cambia en Editar producto: se ajusta y queda en el historial.',
        'Registrar un abono usa los mismos medios de pago que Vender, con atajos de valor.',
        'Equipo tiene un solo botón «Invitar» y los permisos del Dueño muestran un candado.',
        'Los textos ya no se cortan al achicar la ventana y Escape cierra el menú.',
      ],
    ),
    (
      version: '0.16.6',
      title: 'Vender más fácil y la hora de tu negocio',
      items: [
        'En Vender tienes a mano las ventas en espera y las cotizaciones, también en el celular.',
        '«Cobrar» queda siempre a la vista y los descuentos avisan si pasan el valor o dejan pérdida.',
        '«Nueva venta» guarda la cuenta que tenías en espera y abre una vacía.',
        'El buscador encuentra clientes y más funciones, y Ctrl K funciona en toda la app.',
        'La hora de recibos, caja y reportes es la del país de tu negocio; en EE. UU. y México eliges la zona.',
        'El comprobante, el vendedor y el descuento de cada venta se ven en todos tus equipos.',
        'En el computador puedes hacer scroll en toda la pantalla.',
      ],
    ),
    (
      version: '0.16.5',
      title: 'Devoluciones en orden',
      items: [
        'Las devoluciones siguen en su propia tarjeta en Ventas después de recargar la app.',
        'Ya no se puede devolver más de lo que se vendió.',
      ],
    ),
    (
      version: '0.16.4',
      title: 'La caja y las cuentas, al día',
      items: [
        'La caja muestra bien la hora en que se abrió y no deja sacar más plata de la que hay.',
        'Si te equivocas en una entrada o salida de caja, tócala para anularla.',
        'Al devolver algo de un pago mixto, eliges si devuelves en efectivo o por otro medio.',
        'Ventas muestra una tarjeta por venta, y Reportes, Caja y Stocky dan las mismas cifras.',
        'Lo que cambias en una pantalla (productos, abonos, mercancía) se ve al instante en las demás.',
      ],
    ),
    (
      version: '0.16.3',
      title: 'Arreglos y detalles',
      items: [
        'Reportes cuenta bien las ventas: una venta con varios productos es una sola.',
        'En el celular, Stocky ya no tapa el botón de cobrar ni «Publicar mi tienda».',
        'Contar la caja por billetes es más claro y no dice «Faltan» antes de contar.',
        'El nombre del negocio y los textos ya no se cortan, y la hora sale igual en toda la app.',
      ],
    ),
    (
      version: '0.16.2',
      title: 'Detalles de la tienda',
      items: [
        'En la plantilla Moda, las ofertas se filtran desde el lateral.',
        'Las opciones elegidas se leen bien, como los días del horario.',
        'El aviso de mayores de 18 aparece sobre la tienda difuminada.',
      ],
    ),
    (
      version: '0.16.1',
      title: 'Inicio más ordenado',
      items: [
        'Los accesos rápidos ahora están arriba, en una sola fila.',
        'La actividad del equipo se lee más clara: qué pasó, cuánto y quién.',
        '«Salir» en rojo y con confirmación, para no cerrar sesión por accidente.',
        'El botón de Google lleva su «G» de colores.',
      ],
    ),
    (
      version: '0.16.0',
      title: 'Tienda a tu estilo, metas y más seguridad',
      items: [
        'Metas de ventas del negocio y por empleado, con su gráfica.',
        'Cinco estilos para la tienda en línea, horario, destacados y estadísticas de visitas.',
        'Cupones para tu tienda: crea «BIENVENIDA10» y compártelo.',
        'Comparte en Instagram, código QR de la tienda y catálogo con promociones.',
        'Lotes con fecha de vencimiento y cambio al distribuidor.',
        'Plantillas de producto por tipo de negocio y marca en el producto.',
        'Bloquea la app con PIN o huella y entra con Google.',
        'En un agotado: «Recordarme si no llega» y «Ocultarlo en Vender».',
        'En el computador, arrastra o pega la foto del código en el lector.',
      ],
    ),
    (
      version: '0.15.1',
      title: 'Arreglo de roles',
      items: ['Los roles propios ahora suben a la nube.'],
    ),
    (
      version: '0.15.0',
      title: 'Equipo, planes y devoluciones',
      items: [
        'Devolución parcial: al inventario o como dañado, con caja y fiado al día.',
        'Permisos y límites de cada rol, también en la nube.',
        'Horario de acceso por persona (Pro Servicios).',
        'Descuento por línea en Vender y precio sugerido por margen.',
        'Las ventas en espera ya no se pierden al cerrar la app.',
        'Recordatorio para cerrar la caja y cierre del día por WhatsApp.',
        'Tiquete con NIT, dirección, teléfono y despedida propia.',
      ],
    ),
    (
      version: '0.14.0',
      title: 'Servicios para tu equipo',
      items: [
        'Servicios gratis hasta 3 empleados: catálogo, tablero, agenda y cobro.',
        'Comisiones, horarios, alquiler de silla y mensajes con Pro Servicios.',
        'Agenda de citas y reservas en línea desde la tienda.',
        'Taller, servicio técnico y lavandería con sus propios estados.',
        'Pago mixto, abono y productos que se cobran con el servicio.',
        'Historial del cliente: visitas, gasto y qué pide.',
      ],
    ),
    (
      version: '0.13.5',
      title: 'Avisos de pedidos',
      items: ['Te avisa al llegar un pedido de la tienda y muestra cuántos no has visto.'],
    ),
    (
      version: '0.13.4',
      title: 'Promociones y pedidos',
      items: [
        'Promociones (% y «lleva X, paga Y») en Vender, tiquete, tienda y reportes.',
        'Pedidos de la tienda con código T-0001 y «Por entregar».',
        'Funciona mejor sin conexión.',
      ],
    ),
    (
      version: '0.13.0',
      title: 'Stockealo con diseño nuevo',
      items: [
        'Menú que sigue el día de tu negocio y el color de tu negocio en toda la app.',
        'Caja con su propio lugar y su estado siempre a la vista.',
      ],
    ),
  ];

  /// Lo de una versión, si está en la lista
  static WhatsNewEntry? entryFor(String version) {
    for (final e in entries) {
      if (e.version == version) return e;
    }
    return null;
  }

  /// La novedad de una versión, si trajo algo para usar
  static WhatsNewHighlight? highlightFor(String version) {
    for (final h in highlights) {
      if (h.version == version) return h;
    }
    return null;
  }

  /// -1, 0 o 1 al comparar «0.18.7» con «0.18.10» por números
  static int compareVersions(String a, String b) {
    List<int> parts(String v) => [for (final p in v.split('.')) int.tryParse(p) ?? 0];
    final x = parts(a), y = parts(b);
    for (var i = 0; i < 3; i++) {
      final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
      if (d != 0) return d.sign;
    }
    return 0;
  }

  /// Al abrir la app (0.18.9: ya no muestra nada; solo anota la versión). A quien
  /// recién se registra no se le muestran novedades viejas. A quien venía del aviso
  /// en ventana (hasta la 0.18.8) se le dan por vistas las de su versión anterior.
  static Future<void> prepare({String version = kAppVersion}) async {
    final db = AppDatabase.instance;
    final seen = await db.getSetting(seenKey);
    if (seen == version) return;
    await db.setSetting(seenKey, version);
    if (await db.getSetting(dismissedKey) != null) return;
    final usedBefore = await WhereThingsMovedSheet.usedBefore(db);
    await db.setSetting(dismissedKey, !usedBefore ? version : (seen ?? version));
  }

  /// La novedad que falta por ver, o null. Se va sola a los [bannerDays] días.
  static Future<WhatsNewHighlight?> pending({String version = kAppVersion, DateTime? now}) async {
    final db = AppDatabase.instance;
    final dismissed = await db.getSetting(dismissedKey);
    if (dismissed == null) return null;
    WhatsNewHighlight? next;
    for (final h in highlights) {
      if (compareVersions(h.version, version) <= 0 && compareVersions(h.version, dismissed) > 0) {
        next = h;
        break;
      }
    }
    if (next == null) return null;
    final today = now ?? DateTime.now();
    final since = (await db.getSetting(bannerSinceKey))?.split('|');
    if (since == null || since.length != 2 || since.first != next.version) {
      await db.setSetting(bannerSinceKey, '${next.version}|${today.toIso8601String()}');
    } else {
      final first = DateTime.tryParse(since.last);
      if (first != null && today.difference(first).inDays >= bannerDays) {
        await dismiss(next.version);
        return null;
      }
    }
    return next;
  }

  /// La persona cerró o vio la novedad: no vuelve a salir
  static Future<void> dismiss(String version) => AppDatabase.instance.setSetting(dismissedKey, version);

  /// La hoja de «Ver»: una sola novedad, en palabras simples. Devuelve true si tocó
  /// «Probarlo ahora».
  static Future<bool> showHighlight(BuildContext context, WhatsNewHighlight h) async {
    final tried = await AppSheet.show<bool>(
      context: context,
      title: h.title,
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(h.body, style: AppText.body(ctx)),
          const SizedBox(height: AppSpace.lg),
          if (h.functionId != null) ...[
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Probarlo ahora')),
            const SizedBox(height: AppSpace.sm),
          ],
          TextButton(
            onPressed: () {
              Navigator.pop(ctx, false);
              show(context);
            },
            child: const Text('Ver todas las novedades'),
          ),
        ],
      ),
    );
    await dismiss(h.version);
    return tried == true;
  }

  /// Todas las novedades, o solo las de una versión
  static Future<void> show(BuildContext context, {WhatsNewEntry? only}) => AppSheet.show<void>(
        context: context,
        title: only != null ? 'Lo nuevo en Stockealo ${only.version}' : 'Novedades',
        subtitle: only?.title,
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (only != null)
              _Items(only)
            else
              for (final e in entries) ...[
                Row(
                  children: [
                    Expanded(child: Text('${e.version} · ${e.title}', style: AppText.body(ctx, weight: FontWeight.w600))),
                    // 0.18.9: lo que traía algo para usar, distinto de los arreglos
                    _Tag(highlightFor(e.version) != null),
                  ],
                ),
                const SizedBox(height: AppSpace.xs),
                _Items(e),
                const SizedBox(height: AppSpace.md),
              ],
            const SizedBox(height: AppSpace.md),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido')),
          ],
        ),
      );
}

/// «Novedad» o «Arreglos» junto a cada versión en la lista completa
class _Tag extends StatelessWidget {
  final bool isNew;
  const _Tag(this.isNew);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isNew ? c.accent.withValues(alpha: .12) : c.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        isNew ? 'Novedad' : 'Arreglos',
        style: AppText.caption(context, color: isNew ? c.accent : c.inkMuted).copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Aviso de una línea arriba del Inicio cuando hay una novedad sin ver (0.18.9).
/// «Ver» abre la hoja; la × lo cierra. No sale para versiones de solo arreglos.
class WhatsNewBanner extends StatefulWidget {
  /// Lleva al lugar de la función de «Probarlo ahora» (número de `AppFunction.tab`)
  final ValueChanged<int> onNavigateToTab;

  const WhatsNewBanner({super.key, required this.onNavigateToTab});

  @override
  State<WhatsNewBanner> createState() => _WhatsNewBannerState();
}

class _WhatsNewBannerState extends State<WhatsNewBanner> {
  WhatsNewHighlight? _item;

  @override
  void initState() {
    super.initState();
    // Prepara primero (anota la versión): si el Inicio abre antes que el resto de
    // la app, el aviso no se pierde (revisión de Codex, 0.18.9)
    WhatsNewSheet.prepare().then((_) => WhatsNewSheet.pending()).then((h) {
      if (mounted) setState(() => _item = h);
    }).catchError((_) {});
  }

  Future<void> _close() async {
    final h = _item;
    if (h == null) return;
    setState(() => _item = null);
    await WhatsNewSheet.dismiss(h.version);
  }

  Future<void> _open() async {
    final h = _item;
    if (h == null) return;
    setState(() => _item = null);
    final tried = await WhatsNewSheet.showHighlight(context, h);
    if (!tried) return;
    final f = kAppFunctions.where((f) => f.id == h.functionId).firstOrNull;
    if (f != null) widget.onNavigateToTab(f.tab);
  }

  @override
  Widget build(BuildContext context) {
    final h = _item;
    if (h == null) return const SizedBox.shrink();
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: BorderSide(color: c.accent.withValues(alpha: .35)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.card),
          onTap: _open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.sm, AppSpace.xs, AppSpace.sm),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(color: c.accent.withValues(alpha: .12), borderRadius: BorderRadius.circular(AppRadius.control)),
                  child: Icon(Icons.auto_awesome_outlined, size: 18, color: c.accent),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('NUEVO', style: AppText.caption(context, color: c.accent).copyWith(fontWeight: FontWeight.w700)),
                      Text(h.headline, style: AppText.body(context, weight: FontWeight.w600)),
                    ],
                  ),
                ),
                TextButton(onPressed: _open, child: const Text('Ver')),
                IconButton(
                  tooltip: 'Cerrar aviso',
                  onPressed: _close,
                  icon: Icon(Icons.close_outlined, size: 18, color: c.inkMuted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Items extends StatelessWidget {
  final WhatsNewEntry entry;
  const _Items(this.entry);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in entry.items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.check_circle_outline, size: 16, color: c.accent),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: Text(item, style: AppText.small(context, color: c.ink))),
              ],
            ),
          ),
      ],
    );
  }
}
