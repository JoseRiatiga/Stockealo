# Plan 0.18.12: banco en la transferencia, avisos de stock y sedes (fiados, precios y Servicios)

Estado: APROBADO por el dueño el 30 nov, con las 4 recomendaciones (Servicios por sede va en la 0.18.13).

Orden de trabajo: 1) Transferencia, 2) avisos de stock, 3) fiados, precios y Servicios por sede.

## Antes de empezar: 4 preguntas (con mi recomendación)

1. **¿Todo junto en la 0.18.12, o Servicios por sede en la 0.18.13?**
   Recomiendo: **0.18.12 = Transferencia + avisos de stock + fiados por sede + precios por sede.** Servicios por sede pasa a la **0.18.13**.
   Por qué: Servicios por sede toca seis tablas (trabajos, asistencia, comisiones, liquidaciones, citas y personas), el tablero, la cola y las reservas en línea. Es casi del tamaño de todo lo demás junto. Separado se prueba mejor y no frena lo que ya está listo. El diseño de Servicios por sede igual queda escrito abajo, para aprobarlo de una vez.

2. **¿Dónde más salen «¿Desde dónde?» y «Referencia»?**
   Recomiendo: en Vender con Transferencia, **también en el pago mixto** cuando tiene una parte por transferencia, **en los abonos de fiados** por transferencia y **en Cobrar un trabajo de Servicios**. Es el mismo bloque en los cuatro lugares (un solo código). Si prefieres, se deja solo en Vender.

3. **«No lo voy a reponer»: ¿cómo se vuelve a encender?**
   Recomiendo: ese botón **apaga «Avisar cuando quede poco» de ese producto**, el mismo interruptor de la ficha. Se vuelve a encender ahí cuando quieras. Al meterle mercancía nueva a un producto con el aviso apagado, la entrada lo dice en una línea pequeña con «Encender aviso».

4. **Fiados que ya existen: ¿de qué sede son?**
   Hoy cada cliente tiene un solo saldo y los abonos no guardan sede, así que no se puede saber con certeza. Recomiendo: **todo lo que ya se debe queda en la Principal**. Desde la 0.18.12 cada fiado y cada abono nuevo queda en su sede. (Hoy solo LAVADERO usa sedes extra, y es de prueba.)

## Parte 1. Transferencia: banco y referencia

### Cómo se ve (Vender › Cobrar › Transferencia)

```
Forma de pago:  [Efectivo] [Nequi] [■ Transferencia] [Tarjeta] [Fiado] [Mixto]

¿Desde dónde? (opcional)
 [Bancolombia] [Davivienda] [Daviplata] [Banco de Bogotá] [BBVA] [Nu]
 [Más bancos ▾]  [Otro]

Referencia (opcional)
 [ ej. últimos números del comprobante ]
```

- Los dos campos son opcionales: se puede cobrar sin tocarlos. La fila no se frena.
- Los seis botones son los bancos más usados. Nequi no va, porque ya es su propia forma de pago.
- «Más bancos» abre una lista corta: Banco de Occidente, Scotiabank Colpatria, AV Villas, Banco Popular, Banco Caja Social, Banco Agrario, Banco Falabella, Itaú, Banco Pichincha, Lulo Bank, Movii, Dale!, Banco Finandina y Banco W.
- «Otro» abre un campo libre para escribir el nombre, también opcional.
- Tocar otra vez el banco elegido lo quita.
- En el celular el bloque cabe en la hoja «Cuenta» sin tapar el botón Cobrar (se prueba a 360 px).

### Dónde se ve después

- **Recibo** (pantalla, PDF y WhatsApp): «Transferencia · Bancolombia · Ref. 4821». Si no se llenó nada, queda como hoy: «Transferencia».
- **Ventas**: en el detalle de la venta, la misma línea. En la lista, el banco va pequeño junto a la forma de pago.
- **Cierre de caja**: debajo del total de transferencias, el desglose por banco: «Bancolombia $120.000 · Nu $45.000 · Sin banco $30.000». Cuenta cada venta una sola vez (aunque tenga varios productos) y, en el pago mixto, solo la parte que fue por transferencia.
- **Actividad**: el registro de la venta dice el banco si lo hay.

### Datos

- Ventas: dos columnas nuevas, `transfer_bank` y `transfer_ref`. Cada venta guarda una fila por producto, así que las dos columnas se repiten en cada fila de la misma venta (igual que hoy el descuento).
- Si se aprueba la pregunta 2: las mismas dos columnas en abonos (`customer_payments`) y en trabajos de Servicios (`work_orders`).
- La lista de bancos y el bloque de botones viven en **un solo lugar** (junto a las formas de pago) y lo usan todas las pantallas.
- Sincronización: se agregan a la subida y a la bajada, como se hizo con `line_discount` en la 0.18.11, para que una bajada no las borre.
- **App vieja:** no manda banco ni referencia; sus ventas quedan «Sin banco». Nada se rompe.

## Parte 2. Avisos de stock

### Qué cambia

1. **Stock mínimo 0 para productos nuevos** (hoy viene en 5). **Los productos que ya existen no se tocan**: siguen con el mínimo que tienen.
   Con mínimo 0, el producto solo avisa cuando se agota.
   El 5 está escrito en varios lugares y se cambian todos: la ficha del producto, el modelo, la tabla del celular, la tabla de la nube (solo el valor por defecto), el importador de Excel, el Excel de reportes y la sincronización. No se ejecuta ningún cambio sobre filas que ya existen.

2. **Interruptor «Avisar cuando quede poco»**:
   - **En el producto** (ficha, junto al stock mínimo). Encendido por defecto.
   - **En la categoría** (al crear o editar la categoría). Encendido por defecto.
   - **Cuál gana:** el aviso suena solo si **los dos** están encendidos. Si la categoría está apagada, la ficha del producto lo dice: «Avisos apagados en la categoría Bebidas».
   - **Apagado quiere decir:** fuera de los avisos de Inicio, de los avisos del celular, de «Por reponer», del pedido sugerido a proveedores y de los conteos de «stock bajo» de Productos y Stocky. La etiqueta «Agotado» en la tarjeta del producto sí se sigue viendo, porque es un dato, no un aviso.
   - **Con sedes:** el interruptor es del producto en todas las sedes. El stock mínimo ya es de cada sede (desde la 0.18.0) y así sigue.

3. **Cuando un producto se agota**, el aviso de Inicio pregunta:

```
 ⚠ Se agotó Shampoo 500 ml
   ¿Lo vas a volver a pedir?
   [Sí, avísame]   [No lo voy a reponer]
```

   - «Sí, avísame»: el aviso queda como hoy (en Por reponer y en el pedido sugerido).
   - «No lo voy a reponer»: apaga el aviso de ese producto (pregunta 3) y muestra «Listo, no te avisaremos más de Shampoo 500 ml. Puedes encenderlo en el producto».
   - No se usa la frase «era de temporada».
   - En el aviso del celular (notificación) no hay botones: al tocarlo abre Inicio, donde está la pregunta.

### Para que no se escape ningún lugar

Hoy la regla «tiene poco stock» está repetida en unos ocho lugares (Inicio, tablero, Stocky, avisos del celular, la ficha, Por reponer, pedido sugerido y el Excel). Se deja **en un solo lugar** y todos lo usan. Una prueba de candado revisa que nadie vuelva a escribir la regla por su cuenta.

### Datos

- Productos: columna `stock_alert` (sí/no, encendido por defecto).
- Categorías: columna `stock_alert` (sí/no, encendido por defecto).
- El valor por defecto del mínimo pasa de 5 a 0 solo para filas nuevas.
- **App vieja:** no conoce el interruptor; sigue avisando como siempre. Al guardar un producto no borra el interruptor (la nube lo conserva si no viene).

## Parte 3. Sedes: fiados, precios y Servicios

Base: lo aprobado en `docs/plan-sedes.md`. Se sigue la misma regla de la 0.18.0: **lo de la Principal se queda donde está** y lo de las sedes extra va aparte. Así un negocio sin sedes funciona exactamente igual y una app vieja escribe en la Principal.

### 3A. Fiados por sede (0.18.12)

**Cómo funciona**
- Cada fiado nuevo queda en la sede donde se fió, y cada abono en la sede donde se recibió.
- **Abonar:** la hoja de abono muestra cuánto debe en esta sede y, si debe en otras, «También debe $15.000 en Principal». El abono paga la deuda de esta sede.
  - Quien tiene el permiso «Ver deudas de todos» (dueño y administradores) puede elegir pagar la deuda de otra sede desde aquí. La plata entra a la caja de la sede donde está.
  - Las deudas de una sede **cerrada** se cobran desde la Principal (ya aprobado).
- **Caja por sede:** el cierre de una sede extra suma sus propios abonos. Hoy no los cuenta (solo la Principal los cuenta): se corrige.
- **Aviso al vender:** al elegir un cliente que debe en otra sede: «Carlos debe $45.000 en Norte». No bloquea. Si se va a fiar de nuevo, pide confirmar: «Ya debe en otra sede. ¿Fiar de todas formas?».
- **Clientes y fiados:** cada quien ve las deudas de su sede. Con el permiso «Ver deudas de todos», el filtro «Todas las sedes» muestra cada deuda con su sede y el total por cliente.
- **Devoluciones y anulaciones** de una venta fiada bajan la deuda de la sede de esa venta.

**Datos**
- `customers.debt_balance` sigue siendo **el total** de todas las sedes, como hoy (Inicio, tablero y Excel no cambian).
- Tabla nueva `customer_branch_debts`: lo que el cliente debe en cada **sede extra**. Lo de la Principal es el total menos lo de las sedes extra.
- Abonos (`customer_payments`): columna `branch_id`.
- La función de la nube que ajusta la deuda (`adjust_customer_debt`) recibe la sede y cambia el total y la sede en el mismo paso.
- **App vieja:** ve y cobra el total; lo que cobre se descuenta de la Principal. La regla de la 0.18.0 sigue: antes de abrir una segunda sede, todos actualizan la app.

### 3B. Precios por sede (0.18.12)

**Cómo funciona**
- En la ficha del producto, el dueño o un administrador abre «Precio en cada sede»: por defecto todas cobran el precio del negocio y se puede poner uno propio a una sede. Queda marcado «Precio propio» y hay «Volver al precio del negocio».
- Cambiar el precio del negocio no toca las sedes con precio propio.
- **Vender** en una sede cobra su precio. Las tallas y colores suman su valor extra sobre ese precio, como hoy. El «Precio en esta venta» de la 0.18.11 sigue funcionando encima.
- **Precio por mayor (escalones) y promociones:** siguen siendo del negocio en esta versión.
- **Tienda en línea:** muestra el precio de la sede elegida para recoger; antes de elegir, «desde $8.000» si hay precios distintos. El pedido se cobra al precio que el cliente vio.
- **Seguridad:** la nube ya revisa que el total cuadre con el precio de la línea y el «Descuento máximo» del rol. Un precio de sede no cuenta como descuento, porque es el precio de lista de esa sede.

**Datos**
- Tabla nueva `branch_prices`: sede, producto (o servicio) y precio. Solo para sedes extra y solo cuando hay precio propio. La Principal usa el precio de hoy.
- Si el dueño quiere un precio distinto en la Principal, se cambia el precio del negocio y se ponen precios propios a las otras.
- La tienda pública (`get_public_store`) devuelve los precios por sede.
- **App vieja:** cobra el precio del negocio; solo vende en la Principal, así que cobra bien.

### 3C. Servicios por sede (recomiendo 0.18.13)

**Cómo funciona**
- Cada sede tiene su tablero, su cola, su agenda de citas y su asistencia.
- Cada persona del equipo de Servicios tiene una sede. Se puede trasladar, igual que un cajero.
- El catálogo de servicios es del negocio. Cada sede puede tener precio propio (con la misma tabla `branch_prices`) o **apagar** un servicio que no ofrece.
- Comisiones y liquidaciones van por sede. El dueño las ve todas con «Todas las sedes».
- Reservas en línea: el cliente elige la sede.

**Datos**
- Columna `branch_id` en trabajos, asistencia, comisiones, liquidaciones, citas y personas del equipo de Servicios.
- `branch_prices` gana la marca «no se ofrece en esta sede».
- **App vieja:** ve y trabaja en la Principal, como pasa con ventas y caja.

## Migraciones (para aprobar en una sola tanda)

Base del celular: versión 35 → **36** (una sola subida con todo lo de la 0.18.12).

En la nube, cada una ensayada primero con «deshacer» y aplicada solo con tu permiso:

1. `sale_transfer_bank`: banco y referencia en ventas (y en abonos y trabajos si apruebas la pregunta 2).
2. `stock_alerts`: interruptor en productos y categorías; mínimo por defecto 0 solo para filas nuevas.
3. `branch_debts`: tabla de deudas por sede, sede en abonos y la función que ajusta la deuda con sede.
4. `branch_prices`: tabla de precios por sede, sus reglas de acceso (el cajero solo lee la de su sede) y la tienda con precios por sede.
5. (0.18.13) `services_branches`: sede en las tablas de Servicios.

Ninguna borra ni cambia datos que ya existen.

## Pruebas

**Automáticas (nuevas)**
- Venta por transferencia con banco y referencia; venta sin nada; pago mixto con parte por transferencia; el cierre agrupa por banco y cuenta cada venta una sola vez.
- Producto nuevo con mínimo 0; producto viejo conserva su mínimo; interruptor apagado en producto o en categoría lo saca de Inicio, Por reponer y pedido sugerido; «No lo voy a reponer» lo apaga.
- Candado: la regla de «poco stock» está en un solo lugar.
- Fiado en sede extra: sube su deuda y el total; abono en esa sede la baja y entra a su caja; devolución baja la deuda de su sede; «Todas las sedes» suma lo mismo que cada sede por separado.
- Precio propio en una sede: la venta cobra ese precio; cambiar el del negocio no lo toca; la Principal sigue con el del negocio.
- Las 816 pruebas de hoy siguen pasando y `flutter analyze` sin avisos.

**En Chrome normal, con LAVADERO**
- Cobrar por transferencia con y sin banco; ver recibo, Ventas y cierre.
- Producto nuevo con mínimo 0; agotar un producto y contestar las dos opciones.
- Fiar en Norte, abonar en Norte y desde Principal; aviso al vender a quien debe en otra sede.
- Precio propio en Norte; vender en Norte y en Principal; verlo en la tienda.
- Tamaño celular (360 px), con la hoja «Cuenta» (pendiente de la 0.18.11) y el bloque nuevo de Transferencia.
- Modo claro y oscuro.

**Revisión de Codex** de solo lectura antes de publicar, comprobando cada hallazgo.

## Al cerrar

- Versión 0.18.12+72 en `app_version.dart`, `pubspec.yaml`, Novedades y notas del APK.
- Commit, PR, unir y etiqueta, solo con tu permiso (se puede pedir todo junto).

## Cómo quedó (30 nov, al programar)

Hecho en la rama `release/0.18.12`, sin commit. Diferencias con lo de arriba:

- **Abonos por transferencia:** el banco y la referencia del abono se guardan en el celular (los abonos todavía no viajan a la nube; la deuda sí). En Cobrar un trabajo de Servicios, el banco va en las líneas de la venta, no en el trabajo.
- **Categorías:** el interruptor es una campana en Gestionar categorías (toca para apagar o encender) y la línea dice «sin avisos de stock».
- **Tienda en línea:** siempre hay una sede elegida, así que muestra el precio de esa sede; no se hizo el «desde $X».
- **Inicio y Reportes** siguen sumando los abonos de todas las sedes, como antes. Solo el cierre de caja es por sede (arreglado: ahora la caja de una sede extra cuenta sus abonos).
- **«Agotados»** en Productos y Stocky es un dato y se cuenta siempre; lo que se apaga son los avisos: Inicio, avisos del celular, «Por reponer», pedido sugerido, resumen del día y «stock bajo».
- **«Sí, avísame»** enciende «Recordarme si no llega» y la pregunta ya no vuelve a salir.
- **Migraciones:** son 4, no 5 (Servicios por sede va en la 0.18.13): `20261219000000_sale_transfer_bank`, `…0100_stock_alerts`, `…0200_branch_debts`, `…0300_branch_prices`. Ensayadas en la nube con «deshacer» y **sin aplicar**.
- **Codex:** 2 hallazgos. Corregidos: la función de deudas bloquea al cliente mientras cambia el saldo, y en Stocky las tres cifras del inventario suman el total. El primero estaba a medias: las sedes no se descuadran, porque la Principal sale del total; lo que pasaba de lo que se debía en la sede se descuenta de la Principal.

## Prueba en Chrome (30 nov, LAVADERO, web local)

Migraciones aplicadas en la nube con permiso del dueño (las 4).

- Vender por transferencia con Bancolombia y referencia 4821: llega a la nube, sale en el recibo, en Actividad («desde Bancolombia») y en la caja («Transferencias por banco»).
- El Shampoo se agotó: Inicio preguntó «¿Lo vas a volver a pedir?»; «No lo voy a reponer» lo quitó de los avisos y de «Por reponer», y en la nube quedó apagado. «Agotados» lo sigue contando.
- Se reabrió Norte (prueba). Precio propio de $32.000 al Aceite en Norte: Vender en Norte cobra $32.000 y la Principal $35.000. La tienda en línea devuelve ese precio (revisado en la nube con una tienda temporal que se deshizo; LAVADERO no tiene tienda publicada).
- Fiado de $32.000 en Norte a un cliente nuevo: en la nube quedó el total y la deuda en Norte. En la Principal, Vender avisa «debe $32.000 en Norte (prueba)» y fiar pide confirmar. Abono de $10.000 desde la Principal por transferencia (Nu) a la deuda de Norte: quedan $22.000 en Norte.
- Tamaño celular (390 px): la hoja «Cuenta» con Transferencia se desplaza y «Cobrar» queda a la vista.
- **Arreglos de la prueba:** en el recibo la etiqueta «PAGO» se apretaba en vertical con un texto largo; y «Guardar» en «Precio en cada sede» cerraba la ficha del producto en vez de la ventana.
- **Ojo:** Inicio muestra «Fiados por cobrar» del negocio entero (todas las sedes), mientras Clientes y fiados muestra la sede elegida.
- **Quedó en LAVADERO:** Norte (prueba) abierta con su caja abierta, el Aceite a $32.000 en Norte y 2 unidades allá, «Cliente Prueba Sedes» debiendo $22.000 en Norte y el Shampoo con los avisos apagados.
