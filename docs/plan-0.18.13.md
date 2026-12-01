# Plan 0.18.13: Servicios por sede

Base: lo aprobado en `docs/plan-sedes.md` (sección Servicios) y en `docs/plan-0.18.12.md` (3C). Se sigue la regla de siempre: **lo que no tiene sede es de la Principal**. Un negocio sin sedes funciona exactamente igual que hoy.

## Antes de empezar: 2 preguntas (con mi recomendación)

1. **«Fiados por cobrar» en Inicio.** Hoy suma todas las sedes, mientras Clientes y fiados muestra solo la sede elegida. **Recomiendo** que Inicio muestre la sede elegida, y todo el negocio cuando el dueño marca «Todas las sedes». Así las dos pantallas dicen lo mismo y el cajero de Norte no ve deudas que no puede cobrar.
2. **Comisiones de alguien que se trasladó.** **Recomiendo** que cada comisión se quede en la sede donde se ganó y que cada sede pague lo suyo. Al trasladar a alguien con comisiones sin pagar, la app avisa: «Tiene $85.000 sin pagar en Norte. Se le pagan allá». El alquiler de silla se descuenta una sola vez, en la sede donde trabaja ahora. La otra opción es pagarle todo desde la sede nueva, pero así las cuentas de cada sede no cuadran.

## Cómo funciona

### Tablero, cola, citas y asistencia
- Cada sede tiene su propio tablero, cola, agenda y asistencia. Al cambiar de sede con el selector, Servicios muestra la sede elegida.
- **Número del trabajo:** cada sede cuenta sus trabajos del día (el primer carro de Norte es el 1, aunque la Principal vaya en el 12).
- La agenda usa el horario de Servicios del negocio en todas las sedes. Un horario propio por sede queda para después.
- El historial de un cliente o una placa sigue siendo del negocio: en Norte se ve que el carro ya vino a la Principal.

### Personas de Servicios
- Cada persona tiene una sede. En Servicios › Empleados aparecen las de la sede elegida, y con «Todas las sedes» aparecen todas con su sede.
- **Trasladar:** en la ficha de la persona, «Sede» → elegir otra. Solo el dueño y los administradores pueden hacerlo.
  - Si la persona también tiene cuenta en la app (cajero o empleado del negocio), su cuenta se traslada con ella. Es un solo traslado, no dos.
  - Si tiene un servicio **en proceso**, primero hay que terminarlo o pasárselo a otra persona.
  - Si tiene **citas futuras** en la sede vieja, la app avisa y esas citas quedan para «cualquiera».
  - **Asistencia:** si se traslada el mismo día, su asistencia de hoy se va con ella a la sede nueva. Así aparece disponible allá y sigue habiendo una sola asistencia por persona y por día.
- **Cerrar una sede:** no se puede mientras tenga trabajos sin entregar. Sus personas pasan a la Principal y la app avisa si quedan citas pendientes.

### Catálogo y precios
- El catálogo de servicios sigue siendo del negocio.
- En la ficha del servicio, el dueño o un administrador abre **«Precio en cada sede»** (la misma ventana de los productos) y puede, para cada sede extra:
  - ponerle un precio propio. Si el servicio tiene precio por tipo de vehículo (moto, carro, camioneta), cada tipo puede tener el suyo;
  - **apagarlo**: «No se ofrece en esta sede». Ese servicio no sale en el tablero de esa sede ni en sus reservas.
- La Principal siempre usa el precio del negocio, como con los productos.

### Cobrar
- El cobro de un trabajo queda en la sede del trabajo: la venta, el abono del fiado, la propina y la caja.
- Hoy el abono de un fiado en Servicios va siempre a la Principal, y las propinas en efectivo solo cuentan en la caja de la Principal. **Las dos cosas pasan a ser de la sede del trabajo.**
- Los productos o repuestos que se cobran con el trabajo ya salen del stock de la sede (eso no cambia).

### Comisiones y liquidaciones
- Cada comisión queda en la sede del trabajo y cada liquidación en la sede donde se paga.
- Comisiones muestra la sede elegida. Con «Todas las sedes» el dueño ve todo, pero **solo para mirar**: se paga dentro de cada sede (ver pregunta 2).

### Reservas en línea
- Si el negocio tiene sedes, la página de reservas usa **la sede elegida en la tienda** (el mismo selector de sede que ya existe). Al cambiarla, se muestran los servicios, precios y personas de esa sede.
- La nube revisa que el servicio y la persona elegidos sean de esa sede y estén ofrecidos allí.
- La cita llega a la agenda de esa sede.
- Sin sedes, la reserva se ve igual que hoy.

### Lo que suma por sede
- Inicio: citas de hoy, trabajos y «Fiados por cobrar» (si apruebas la pregunta 1).
- Reportes y Excel de Servicios: la sede elegida, o todas con «Todas las sedes».

## Datos

- Columna `branch_id` (vacío = Principal) en `work_orders`, `staff_attendance`, `commissions`, `staff_payouts`, `appointments` y `staff`. Lo que ya existe queda en la Principal; no se cambia ningún dato.
- Asistencia: se deja la regla de una asistencia por persona y por día (`UNIQUE (business_id, staff_id, day)`). Al trasladar a alguien el mismo día, se le cambia la sede a esa fila.
- `branch_prices` gana dos columnas:
  - `prices`: el precio por tipo de vehículo;
  - `is_offered`: apagado = «no se ofrece en esta sede».

  La columna `price` se sigue llenando siempre (también en un servicio apagado), porque la app 0.18.12 la lee como número y se caería si viniera vacía.
- **Apps viejas:** hoy toda app desde la 0.18.0 avisa a la nube «sé de sedes» con la misma señal. Una app 0.18.12 vería los trabajos de Norte mezclados en el tablero de la Principal. Por eso la 0.18.13 manda la señal con un número nuevo (2), y la nube solo le muestra lo de Servicios de las sedes extra a una app que mande el 2. Se cambia el número y no el nombre de la señal, para no volver a tocar las funciones de pagos (el arreglo de CORS del 24 nov). Las apps viejas siguen viendo y trabajando Servicios en la Principal.
- Reservas: las funciones `get_public_booking` y `create_booking` reciben la sede (opcional; sin sede = Principal). Se cambian en su lugar, sin dejar dos versiones.
- Base del celular: versión 36 → **37**.

## Para que no se escape ningún lugar

Lugares que leen o escriben estas tablas y que se revisan uno por uno:
- Servicios: tablero y cola, agenda, asistencia, empleados, comisiones, historial, cobro y catálogo.
- `recordServiceSale` (venta del trabajo con su sede) y el abono en `checkout_sheet.dart`.
- Caja: propinas cobradas y entregadas por sede (`cash_register_repository.dart` y la pantalla de caja).
- Inicio (`home_data.dart`, avisos de citas), avisos del celular de las citas y el menú.
- Reportes y Excel (`report_export_service.dart`), «Descargar mis datos» y la sincronización con la nube.
- Tienda en línea: reservas (`booking_panel.dart`, `booking_service.dart`).
- Equipo: traslado de una cuenta que también es persona de Servicios.

## Migración (para aprobar)

Una sola, ensayada primero en la nube con «deshacer» y aplicada solo con tu permiso: `services_branches`.
- `branch_id` en las 6 tablas, con su índice.
- Las dos columnas nuevas de `branch_prices`.
- La señal 2 y la regla de las apps viejas para las tablas de Servicios.
- Reservas con sede, revisando que la tienda vieja siga funcionando sin mandar la sede.

No borra ni cambia datos que ya existen.

## Pruebas

**Automáticas (nuevas)**
- Trabajo en Norte: sale en el tablero de Norte y no en el de la Principal. Su número empieza en 1.
- Cobrar en Norte: la venta, la propina en efectivo y el abono del fiado quedan en Norte y en su caja.
- Comisión ganada en Norte: se paga en Norte, y el alquiler de silla se descuenta una sola vez.
- Trasladar: la cuenta también se traslada; no deja si tiene un servicio en proceso; la asistencia de hoy se va con la persona.
- Precio propio por tipo de vehículo en Norte y servicio apagado en Norte; la Principal sigue igual.
- Reserva con sede: rechaza a una persona de otra sede o un servicio apagado.
- Candado: ninguna consulta de las 6 tablas se queda sin el filtro de sede.
- Las 832 pruebas de hoy siguen pasando y `flutter analyze` no da avisos.

**En Chrome normal, con LAVADERO** (Norte (prueba) ya está abierta)
- Pasar una persona a Norte, marcar su llegada, recibir un carro en Norte y cobrarlo con propina y abono. Ver la caja de Norte y la de la Principal.
- Precio propio del lavado de carro en Norte y un servicio apagado allá.
- Pagarle las comisiones en Norte.
- Reservar desde la tienda eligiendo Norte (con una tienda temporal, como en la 0.18.12).
- Inicio con «Todas las sedes» y con una sola sede; tamaño celular; modo claro y oscuro.

**Revisión de Codex** de solo lectura antes de publicar, comprobando cada hallazgo.

## Al cerrar

- Versión 0.18.13+73 en `app_version.dart`, `pubspec.yaml`, Novedades y notas del APK.
- Commit, PR, unir y etiqueta, solo con tu permiso (se puede pedir todo junto).

## Cómo quedó (1 dic, al programar)

Hecho en la rama `release/0.18.13`. Diferencias y detalles:

- **Migración** `20261220000000_services_branches` ensayada con «deshacer» y **aplicada** con permiso del dueño. La app 0.18.13 manda la señal «2».
- **Cerrar una sede** tampoco deja si tiene trabajos sin entregar (lo revisa también la nube), y sus personas de Servicios pasan a la sede de destino.
- **Una sola ventana** para elegir la sede de una persona, en Equipo y en Servicios › Empleados. Ya no dice «Principal (Principal)».
- **Apps viejas:** una app 0.18.12 no puede bajar las tablas de Servicios mientras no se actualice, porque la nube tiene una columna que ella no conoce. Desde la 0.18.13, una columna nueva ya no impide bajar la tabla: se guarda lo demás.
- **Codex:** 1 hallazgo, corregido. El traslado no era atómico: ahora se hace en una sola transacción en el celular.
- **Arreglo de paso:** la espera de 10 s de Pro fallaba en la web cuando había cambios por subir.

## Prueba en Chrome (1 dic, LAVADERO, web local)

- JUAN marcó llegada en la Principal y se trasladó a Norte. Desapareció de la Principal, y en Norte quedó «Disponible» con su asistencia de hoy.
- Se recibió el carro NOR123 en Norte: es el n.º 1 de Norte, y en la nube quedó en Norte.
- «Precio en cada sede» de Lavado sencillo: Carro a $18.000 en Norte, y Recibir en Norte lo cobra a $18.000.
- Con un servicio en proceso, «Trasladar» no deja.
- Cobro en efectivo con $2.000 de propina: la venta, la comisión, la propina y el trabajo quedaron en Norte. La caja de Norte cuenta la propina.
- Comisiones en Norte: JUAN con $8.000, pagado en Norte.
- Inicio, «Fiados por cobrar»: $0 en la Principal y $22.000 en Norte (Cliente Prueba Sedes).
- Reservas en línea, en la nube con una tienda temporal que se deshizo: en Norte sale solo JUAN, y Sebastián (Principal) no se puede reservar en Norte. La cita queda en Norte y lo ocupado solo cuenta allá.
- **Arreglos de la prueba:**
  - Guardar el precio de una sede tumbaba la pantalla: los campos se borraban mientras la ventana se cerraba.
  - El aviso «está haciendo un servicio» quedaba tapado por la hoja; ahora sale en una ventana.
- **No probado:** tamaño celular (Chrome no dejó achicar la ventana) y modo claro.
- **Quedó en LAVADERO:** JUAN en Norte; NOR123 cobrado en Norte y su liquidación pagada; Lavado sencillo con Carro a $18.000 en Norte.
