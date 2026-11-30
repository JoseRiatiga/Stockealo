-- 0.18.12: avisos de stock (docs/plan-0.18.12.md, parte 2).
-- 1) «Avisar cuando quede poco» en productos y en categorías, encendido por defecto.
--    Un producto avisa si los dos están encendidos. Una app vieja no manda la
--    columna y la nube conserva lo que tenía.
-- 2) Stock mínimo 0 para productos NUEVOS (antes 5). Solo cambia el valor por
--    defecto: NO se toca ningún producto que ya existe.
alter table public.products
  add column if not exists stock_alert boolean not null default true;

alter table public.categories
  add column if not exists stock_alert boolean not null default true;

alter table public.products
  alter column min_stock_alert set default 0;

notify pgrst, 'reload schema';
