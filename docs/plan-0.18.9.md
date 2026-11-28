# Plan 0.18.9 (28 nov)

Todo lo que el dueño aprobó después de la 0.18.8, de lo más urgente a lo menos urgente. Es mucho, así que sale en **dos partes** para que cada una sea corta y fácil de revisar:

- **0.18.9:** lo rápido y lo que más se nota en el día a día (puntos 1 a 5).
- **0.18.10:** las dos pantallas grandes con boceto, Pro y Tienda en línea (puntos 6 y 7).

La web de escritorio (las otras ~15 pantallas que se abren aparte) pasa a la 0.18.11, y fiados y sedes a la 0.18.12.

---

## 0.18.9

### 1. Ajustes y Pro se abren en el panel (computador)
Hoy todas las secciones de Ajustes y la pantalla Pro se abren como pantalla aparte y tapan el menú.
- `SettingsSubpage.open` (la función que usan todas las secciones de Ajustes) abre en el panel con `AppPane.push`. Con eso queda todo Ajustes.
- También «Datos del negocio» y la pantalla Pro (`ProScreen.open`).
- En el celular no cambia nada.
- Prueba de candado: Ajustes y Pro no vuelven a abrir con `Navigator.push` directo.

### 2. Botones de tallas según el tipo de negocio
Hoy salen todos para todos, también «Nicotina · sabor».
- **Ropa, sastrería, bebés, marroquinería:** Ropa, Pantalón y Calzado.
- **Vapers:** Nicotina · sabor.
- **Licores, vinos, cerveza, bebidas, bar:** Presentación.
- **Sin tipo elegido** (como ISAP BOUTIQUE) **u otro tipo:** todos menos Nicotina.

### 3. Novedades sin ventana (boceto aprobado: https://claude.ai/artifact/Cv9TUv1b6w8md9rSz8e3kq)
- Cada versión dice si trae algo para usar (**novedad**) o solo arreglos.
- **Con novedad:** un aviso de una línea arriba del Inicio, con «Ver» y una ×. Se va solo a los 3 días.
- **«Ver»** abre una hoja corta con una sola novedad, en palabras simples, y «Probarlo ahora», que lleva a esa pantalla.
- **Solo arreglos:** no se avisa; queda en Ajustes › Acerca de › Novedades, marcada «Sin aviso».
- Se quita la ventana de hoy.

### 4. Papelera de negocios en todos los equipos
- La papelera muestra los negocios borrados en los últimos 7 días, **los hayas borrado en este equipo o en otro** (se bajan de la nube).
- Recuperar desde cualquier equipo.
- **A los 7 días el negocio se borra también de la nube.** Lo hace una tarea en la nube una vez al día, así no depende de que alguien abra la app. Necesita una migración, que se pide aparte.
- Se limpian los 3 negocios vencidos que ya están en la nube (pruebas viejas, sin productos).

### 5. Estado de los errores en el panel
- Cada error (por su huella) tiene un estado: **Nuevo**, **Pendiente de revisar**, **En proceso** o **Corregido** (con la versión).
- Filtro por estado; los corregidos se esconden si no se piden.
- Si uno «Corregido» vuelve a llegar desde esa versión o una más nueva, sale como **«Volvió a pasar»**.
- Los dos del 24 nov quedan «Corregido en 0.18.8».
- Necesita una migración (tabla de estados, solo para administradores), que se pide aparte.

---

## 0.18.10

### 6. Pantalla Pro rediseñada (boceto aprobado: https://claude.ai/artifact/9G2niMrmH6zw16HvBJVrfC)
- Franja corta con el plan actual, «Elige tu plan» con Mensual o Anual, los 3 planes lado a lado en el computador y en carrusel en el celular, y la corona dorada.
- El pago aparece al tocar «Elegir»: debajo en el computador, en una hoja en el celular.
- «¿No sabes cuál elegir?» y «¿Ya tienes un código?» pasan a ser enlaces.
- No cambian ni los precios ni la forma de pagar.

### 7. Tienda en línea ordenada (boceto aprobado: https://claude.ai/artifact/5uXxEWtdVAdY9qpRtD3UzB)
- Cinco secciones que se abren y se cierran: Lo básico, Cómo se ve, Productos, Horario y pedidos, Instagram. Cada una con su resumen de una línea.
- Barra fija con «Vista previa» y «Guardar cambios». En el computador, la vista previa al lado.
- Plantillas con su dibujo y su descripción: una columna en el celular, dos en el computador.
- **Dirección:** si está vacía, se escribe ahí mismo. Es la misma de «Datos del recibo».
- **Mapa con OpenStreetMap**, gratis, sin clave ni facturación, con la atribución «© OpenStreetMap».
  - En la app: pin que se puede mover y «Usar mi ubicación».
  - En la tienda: tarjeta «Visítanos» con el mapa y «Cómo llegar», que abre Google Maps por enlace.
- La ubicación (latitud y longitud) se guarda con la configuración de la tienda. Antes de hacerlo reviso si cabe sin migración; si no, se pide aparte.
- Paquete nuevo para el mapa en la app (`flutter_map`). En la tienda web, lo mismo.

---

## Anotado para después (no entra aquí)
- **Cuentas conectadas:** ver, conectar y quitar formas de entrar (Google ahora; Apple al subir a la App Store; Facebook no). Con código o contraseña antes de conectar o quitar, y correo de aviso.
- Revisión de seguridad a fondo: permisos, tienda pública, pagos, Stocky.

## Orden de trabajo (0.18.9)
1. Rama `release/0.18.9` desde `main`.
2. Puntos 1, 2 y 3 (sin nube).
3. Puntos 4 y 5: migraciones ensayadas con rollback, que se aplican con permiso.
4. Pruebas, revisión de Codex y, con permiso, commit, PR, unir y etiqueta.
