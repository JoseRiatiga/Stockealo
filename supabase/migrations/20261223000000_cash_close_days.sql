-- 0.18.16: cada cuántos días cierra la caja el negocio. 1 = cada día (como siempre),
-- 7 = cada semana. La app usa el valor para el aviso de caja abierta y el recordatorio.
-- Las versiones anteriores de la app no mandan esta columna: queda en 1.

alter table public.businesses add column if not exists cash_close_days smallint not null default 1;

alter table public.businesses drop constraint if exists businesses_cash_close_days_check;
alter table public.businesses add constraint businesses_cash_close_days_check check (cash_close_days in (1, 7));
