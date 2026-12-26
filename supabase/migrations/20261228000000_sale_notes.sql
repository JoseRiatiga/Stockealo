-- 0.18.27: de qué pedido de la tienda salió la venta (docs/plan-0.18.27.md, fase 3).
--
-- La app sube aquí la nota «Pedido T-0008 de la tienda», y con ella los demás equipos ven
-- si un mismo pedido quedó con dos ventas. Es opcional: las ventas que ya existen y las de
-- versiones anteriores de la app quedan sin nota.
alter table public.sales add column if not exists notes text;

alter table public.sales drop constraint if exists sales_notes_len;
alter table public.sales
  add constraint sales_notes_len check (notes is null or char_length(notes) <= 200);

notify pgrst, 'reload schema';
