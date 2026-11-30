# Plan 0.18.11: precios en la venta y todo en el panel de la derecha

Estado: APROBADO por el dueño el 30 nov (plan y boceto). En el boceto, la pestaña marcada de la tarjeta abierta debe ser «Descuento». Todavía no se ha tocado código ni git.

La versión tiene dos partes. Se hace primero la Parte 2 (precios y descuentos en la venta), porque la pidió el dueño, y después la Parte 1 (el panel).

## Parte 1: todo se abre en el panel de la derecha (computador)

### Qué cambia

En el computador, las pantallas que hoy se abren aparte y tapan el menú pasarán a abrirse en el panel de la derecha, con el menú siempre a la vista. Es lo mismo que ya se hizo con Ajustes, Datos del negocio y Pro en la 0.18.9.

En el celular no cambia nada: allá no hay panel y todo se sigue abriendo como siempre.

No hay cambios en la base de datos ni en Supabase. Es solo de pantallas.

## Pantallas que pasan al panel

1. Enviar comentarios (Ajustes › Enviar comentarios). Hoy tapa todo el menú.

2. Metas de ventas, para quien no puede ver Reportes (por ejemplo un vendedor). Quien sí ve Reportes ya va a Reportes › Metas sin abrir nada aparte; eso sigue igual.

3. Reporte de ganancias, cuando se abre desde los accesos rápidos de Inicio.

4. Estadísticas de la tienda y Cupones, que se abren desde Tienda en línea.

5. Todo lo de Proveedores, que vive dentro de «Clientes y proveedores»:
   - Nuevo proveedor y Editar proveedor (también cuando se crea uno desde el buscador de proveedores).
   - Pedidos a proveedores.
   - Compras y el detalle de una compra.
   - Cuentas por pagar.
   - La pantalla completa de Proveedores cuando se abre desde el aviso «Hoy viene…» de Inicio.

6. Actividad del equipo («Ver todo» en Inicio y en Ajustes).

7. Términos y privacidad, cuando se abren desde Ajustes. En la pantalla de entrar a la cuenta no hay panel, así que ahí se sigue abriendo como hoy (eso lo hace el panel solo).

8. Dos pantallas que ya quedaban dentro del panel pero escritas a la antigua: Editar producto desde el detalle del producto y Producto nuevo desde Entrada de mercancía. Para el usuario no cambia nada; se ajustan para que la prueba de candado no tenga excepciones raras.

## Pantallas que se quedan como están, y por qué

1. Importar productos (paso a paso). Es un paso guiado: debe ocupar toda la pantalla para no perderse a mitad de camino. Así lo dijo el dueño.

2. El lector de códigos (la cámara). Es una herramienta corta para escanear y volver; se cierra sola al leer el código.

3. La tienda pública que ven los clientes (la página de la tienda en internet). No es parte del panel del negocio; allá no hay menú.

4. Las ventanas cortas de confirmar o elegir (por ejemplo «¿Seguro que quieres borrar?», elegir cliente, el recibo de venta, Stocky). Se siguen abriendo encima de todo, como ventana.

## Falsos positivos de la lista

- Nuevo traslado entre sedes ya se abre en el panel desde la 0.18.5. No hay nada que hacer.

- Reportes y Tienda en línea tienen una forma vieja de abrirse aparte que ya nadie usa: hoy los dos viven en el menú. Se borra ese código viejo para que nadie lo vuelva a usar por error.

## Prueba de candado (para que no vuelva a pasar)

Se agrega una prueba automática que revisa todo el código de la app y falla si alguna pantalla se abre con la forma antigua (abrir una pantalla completa directo, sin pasar por el panel).

La prueba tiene una lista corta y cerrada de excepciones permitidas, cada una con su razón escrita al lado:
- el propio panel (que es quien decide si abre adentro o aparte),
- Importar productos (paso guiado),
- el lector de códigos,
- la tienda pública.

Si mañana alguien agrega una pantalla nueva abierta aparte, la prueba falla y dice el archivo y la línea. Para pasarla hay que abrirla con el panel o, si de verdad es un paso guiado, agregarla a la lista de excepciones con su razón (y eso se ve en la revisión).

Además se agrega una prueba de pantalla: abrir Proveedores › Nuevo proveedor en tamaño computador y comprobar que el menú sigue visible.

## Parte 2: precios y descuentos en la venta (pedido del dueño, 30 nov, va primero)

### El problema

- Un producto sin precio de compra, con precio de venta de $100.000, que hoy se vende en $80.000: la única forma es un descuento del 20 %. No se puede poner otro precio solo para esa venta.
- El descuento ya puesto se puede cambiar, pero no lo dice: solo muestra «Descuento –$5.000».
- El descuento se abre en una ventana abajo a la izquierda, lejos de la cuenta.
- Los botones 5 %, 10 %, 15 % y 20 % no dicen cuánta plata es hasta tocarlos.
- «Máximo sin perder» sale aunque el producto no tenga precio de compra, y ahí ofrece regalarlo todo ($100.000), porque cree que el costo es $0.

### Cómo queda

En cada producto de la cuenta:
- Debajo del producto sale «Precio» en pequeño (donde hoy dice «Descuento»).
- Al tocarlo se abre una tarjeta ahí mismo, debajo de esa línea, dentro de la columna «Cuenta». No se abre nada aparte.
- La tarjeta tiene dos pestañas:
  - «Nuevo precio»: se escribe el precio para esta venta, por ejemplo $80.000. El precio del producto no cambia.
  - «Descuento»: en pesos o en %.
- Solo cambia ese producto. Los demás de la venta quedan igual.
- Ya puesto, la línea se ve así:
  - con precio nuevo: «~~$100.000~~ $80.000 c/u» y debajo «Precio de esta venta · Cambiar»;
  - con descuento: «Descuento –$5.000 · Cambiar» (como hoy, pero diciendo «Cambiar»).

Para toda la venta:
- «Descuento a toda la venta» pasa a ser «Cambiar total». Se abre ahí mismo, debajo del Subtotal.
- Se escribe cuánto se va a cobrar (por ejemplo $80.000) y la app calcula la diferencia. También están los botones de %.
- Solo puede bajar el total, no subirlo (lo de cobrar un domicilio es otra cosa y va aparte).
- Por dentro, la rebaja se reparte entre los productos según su precio, para que los reportes por producto queden bien.
- Ya puesto, se ve «Ajuste –$20.000 · Cambiar» y una ✕ para quitarlo.
- Si se usan los dos, primero cuenta el precio cambiado del producto y después el ajuste del total.

La tarjeta (de producto o de total):
- Botones con el valor en pesos, en dos filas: «5 % · $5.000», «10 % · $10.000», «15 % · $15.000», «20 % · $20.000».
- Mientras se escribe o se toca un botón, debajo sale «Queda en $95.000».
- Un selector pequeño «$ / %» al lado del campo.
- «Máximo sin perder» solo sale si el producto tiene precio de compra, y muestra cuánto es y en cuánto queda.
- Botones «Cancelar» y «Aplicar». «Quitar» sale solo si ya hay algo puesto.
- Sin atajos: Enter no aplica y Esc no cierra. Mientras la tarjeta está abierta, Esc no hace nada, para no vaciar la cuenta sin querer. Al cerrarla, Esc vuelve a ser «Vaciar».
- Solo una tarjeta abierta a la vez. Si se toca otro producto, la que estaba abierta se cierra sin aplicar.

En el celular queda igual que en el computador: la tarjeta se abre dentro de la cuenta, ya no en la ventana de abajo.

### Decisiones del dueño (30 nov)

1. Permiso nuevo por rol: «Cambiar precio en la venta». Lo tienen el dueño y el Administrador. El Cajero no lo trae; el dueño se lo puede dar a quien quiera. Bajar el total con «Cambiar total» usa el permiso de descuento que ya existe, con su «Descuento máximo».
2. En el recibo se ve el precio original tachado y el nuevo.
3. Promoción: si se cambia el precio a mano, la promoción de ese producto se quita en esa venta, para no descontar dos veces. Un descuento a mano sí se suma a la promoción, como hoy. (Opinión mía, aceptada por el dueño si no dice otra cosa.)
4. «Cambiar total» solo baja el total. (Opinión mía, igual.)
5. Va en esta versión, la 0.18.11, antes que lo del panel.
6. El celular queda igual que el computador.

### Otras reglas

- Cambiar un precio en la venta queda anotado en Actividad: quién, qué producto, de cuánto a cuánto.
- Si el precio nuevo deja pérdida (solo se sabe si hay precio de compra), pide el permiso «Vender por debajo del costo», como ya pasa con los descuentos.
- Bajar el precio también cuenta para el «Descuento máximo» del rol. Si un Cajero tiene máximo 10 % y le dieron el permiso de cambiar precio, bajar de $100.000 a $80.000 (20 %) pide autorización.

### Posible cambio en la base de datos

Hoy la venta guarda solo el precio final de cada producto. Para mostrar el precio original tachado en el recibo, puede hacer falta una columna nueva en las ventas («precio de lista»). Si hace falta, pido permiso antes de crear la migración. El permiso nuevo no necesita migración, porque el Cajero de fábrica no lo trae.

### Pruebas de esta parte

- Cambiar el precio de un producto: el total, el recibo y los reportes salen con el precio nuevo, y el producto sigue con su precio de siempre.
- «Cambiar total» con varios productos: la rebaja se reparte y la suma da exacto, sin pesos de más ni de menos.
- Sin precio de compra no sale «Máximo sin perder».
- Un Cajero sin el permiso no ve «Nuevo precio».
- Con la tarjeta abierta, Esc no vacía la cuenta.

### Boceto

Antes de tocar código hago un boceto de la columna «Cuenta» con la tarjeta abierta y te lo paso para aprobar.

## Cómo se prueba antes de publicar

1. Las pruebas automáticas completas y el análisis del código, sin errores.
2. Revisión de Codex de solo lectura, y comprobar lo que encuentre.
3. Prueba a mano en la web local, en Chrome normal y en el negocio de prueba LAVADERO: abrir cada pantalla de la lista y ver que el menú queda a la vista, que «atrás» cierra el panel y que cambiar de lugar en el menú lo cierra (y pregunta si hay cambios sin guardar).
4. Prueba en tamaño celular: todo se abre igual que antes.

## Pasos (con permiso del dueño en cada uno)

1. Crear la rama `release/0.18.11` desde `main`.
2. Hacer los cambios y las pruebas de arriba.
3. Pedir permiso para commit, PR, unir, etiqueta y publicar en la web.

El APK no se toca en esta versión (sigue en la 0.18.7).
