-- 0.18.37: productos que vienen en paquete, insumos y el interruptor general de los
-- avisos de stock. Solo agrega columnas: no cambia ningún producto, venta ni negocio
-- guardado, y las versiones anteriores de la app siguen funcionando igual.

-- Paquete: cuántas unidades trae, su precio y su código. El stock sigue en unidades.
alter table public.products add column if not exists pack_units integer;
alter table public.products add column if not exists pack_price numeric;
alter table public.products add column if not exists pack_code text;
alter table public.products add column if not exists alert_in_packs boolean not null default false;

-- Insumo: se usa en el negocio y no se vende.
alter table public.products add column if not exists is_supply boolean not null default false;

-- Una línea vendida por paquete recuerda cuántas unidades traía.
alter table public.sales add column if not exists pack_units integer;

-- Avisos de stock de todo el negocio. Los que ya existen quedan encendidos.
alter table public.businesses add column if not exists stock_alerts boolean not null default true;

alter table public.products drop constraint if exists products_pack_units_check;
alter table public.products add constraint products_pack_units_check check (pack_units is null or pack_units >= 2);
alter table public.products drop constraint if exists products_pack_price_check;
alter table public.products add constraint products_pack_price_check check (pack_price is null or pack_price >= 0);
alter table public.sales drop constraint if exists sales_pack_units_check;
alter table public.sales add constraint sales_pack_units_check check (pack_units is null or pack_units >= 2);

notify pgrst, 'reload schema';
