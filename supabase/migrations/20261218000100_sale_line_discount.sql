-- 0.18.11: «Precio en esta venta». Lo que se bajó a mano en cada línea (precio
-- puesto para esa venta o descuento de la línea), aparte de la promoción y del
-- ajuste del total. Solo sirve para que el recibo muestre el precio de lista
-- tachado y el que se cobró. unit_price sigue siendo el precio de lista, así la
-- regla de descuentos de la nube (enforce_sale_permissions) sigue igual.
alter table public.sales
  add column if not exists line_discount numeric not null default 0;

alter table public.sales
  drop constraint if exists sales_line_discount_not_negative;
alter table public.sales
  add constraint sales_line_discount_not_negative check (line_discount >= 0);

notify pgrst, 'reload schema';
