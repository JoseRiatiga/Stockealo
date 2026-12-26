
-- 0.18.27: quién tiene apartado un pedido de la tienda y desde cuándo, y soltarlo
-- desde otro equipo (docs/plan-0.18.27.md, fase 2).
--
-- La app aparta el pedido antes de venderlo y deja su marca en claimed_by. Aquí la nube
-- anota la hora y la persona, con su propio reloj. Sirve también para las versiones de
-- la app que ya ponían la marca: no tienen que cambiar nada.

alter table public.store_orders add column if not exists claimed_at timestamptz;
alter table public.store_orders add column if not exists claimed_email text;

-- Los que ya están apartados cuentan desde hoy: no se sabe desde cuándo lo están
update public.store_orders set claimed_at = now()
where claimed_by is not null and claimed_at is null;

-- ---------------------------------------------------------------------------
-- La hora y la persona cambian solo cuando cambia la marca
create or replace function public._stamp_order_claim()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.claimed_by is null then
    new.claimed_at := null;
    new.claimed_email := null;
  elsif new.claimed_by is distinct from old.claimed_by then
    new.claimed_at := now();
    new.claimed_email := auth.email();
  else
    new.claimed_at := old.claimed_at;
    new.claimed_email := old.claimed_email;
  end if;
  return new;
end;
$$;
revoke all on function public._stamp_order_claim() from public, anon, authenticated;

drop trigger if exists stamp_order_claim on public.store_orders;
create trigger stamp_order_claim
before update on public.store_orders
for each row execute function public._stamp_order_claim();

-- ---------------------------------------------------------------------------
-- Suelta un pedido apartado para que vuelva a quedar por vender. Lo hacen el dueño y el
-- administrador, después de una hora, y solo si sigue con la marca que vieron.
-- Responde RELEASED, TOO_SOON, SOLD (ya es una venta) o CHANGED.
create or replace function public.release_held_order(p_id text, p_mark text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.store_orders;
begin
  select o.* into v_order from public.store_orders o where o.id = p_id for update;
  if not found or coalesce(public.my_business_role(v_order.business_id), '') not in ('OWNER', 'ADMIN') then
    raise exception 'perm_denied:store';
  end if;
  if v_order.status = 'CONFIRMADO' and v_order.claimed_by is null then
    return 'SOLD';
  end if;
  if v_order.status <> 'CONFIRMADO' or v_order.claimed_by is distinct from p_mark then
    return 'CHANGED';
  end if;
  if v_order.claimed_at is null or v_order.claimed_at > now() - interval '1 hour' then
    return 'TOO_SOON';
  end if;
  update public.store_orders set status = 'PENDIENTE', claimed_by = null where id = p_id;
  return 'RELEASED';
end;
$$;
revoke all on function public.release_held_order(text, text) from public, anon;
grant execute on function public.release_held_order(text, text) to authenticated;

notify pgrst, 'reload schema';
