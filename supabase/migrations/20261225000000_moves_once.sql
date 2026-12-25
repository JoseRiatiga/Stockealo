-- 0.18.25: cada movimiento de stock o de deuda se cuenta una sola vez
-- (docs/plan-0.18.25.md, fases 1 y 2).
--
-- La app le pone un número único a cada movimiento. Si llega repetido porque la
-- respuesta anterior se perdió, la nube lo reconoce y no lo suma otra vez. Una app
-- vieja no manda número y sigue funcionando igual que antes.

-- ---------------------------------------------------------------------------
-- Movimientos ya aplicados. Solo la usan las funciones de abajo.
create table if not exists public.applied_moves (
  business_id text not null references public.businesses(id) on delete cascade,
  move_id uuid not null,
  applied_at timestamptz not null default now(),
  primary key (business_id, move_id)
);
create index if not exists applied_moves_applied_at_idx on public.applied_moves(applied_at);
alter table public.applied_moves enable row level security;
revoke all on table public.applied_moves from public, anon, authenticated;

-- Anota el movimiento. Devuelve false si ya estaba. Queda en la misma transacción que
-- el cambio: si el cambio falla, el número tampoco queda anotado. Dos envíos a la vez
-- del mismo número: el segundo espera al primero y no suma.
create or replace function public._register_move(p_business_id text, p_move_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_move_id is null then
    return true;
  end if;
  insert into public.applied_moves (business_id, move_id)
  values (p_business_id, p_move_id)
  on conflict (business_id, move_id) do nothing;
  return found;
end;
$$;
revoke all on function public._register_move(text, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Las 4 funciones, con el número al final y opcional. Se borra la versión anterior de
-- cada una para que no haya dos con el mismo nombre (la llamada sería ambigua).
--
-- Orden: que la persona sea del negocio, después si el movimiento ya se aplicó, y solo
-- entonces permisos y topes. Al revés, un fiado que ya entró podría chocar con el tope.

drop function if exists public.adjust_product_stock(text, integer);
create or replace function public.adjust_product_stock(p_product_id text, p_delta integer, p_move_id uuid default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_business text;
begin
  select p.business_id into v_business from public.products p where p.id = p_product_id;
  if v_business is null then
    return;
  end if;
  if public.my_business_role(v_business) is null then
    raise exception 'perm_denied:stock';
  end if;
  if not public._register_move(v_business, p_move_id) then
    return;
  end if;
  if not public._can_move_stock(v_business, p_delta) then
    raise exception 'perm_denied:stock';
  end if;
  update public.products set current_stock = current_stock + p_delta where id = p_product_id;
end;
$$;

drop function if exists public.adjust_variant_stock(text, integer);
create or replace function public.adjust_variant_stock(p_variant_id text, p_delta integer, p_move_id uuid default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_business text;
begin
  select v.business_id into v_business from public.product_variants v where v.id = p_variant_id;
  if v_business is null then
    return;
  end if;
  if public.my_business_role(v_business) is null then
    raise exception 'perm_denied:stock';
  end if;
  if not public._register_move(v_business, p_move_id) then
    return;
  end if;
  if not public._can_move_stock(v_business, p_delta) then
    raise exception 'perm_denied:stock';
  end if;
  update public.product_variants set stock = greatest(0, stock + p_delta), updated_at = now() where id = p_variant_id;
end;
$$;

drop function if exists public.adjust_branch_stock(text, text, text, integer);
create or replace function public.adjust_branch_stock(
  p_branch_id text,
  p_product_id text,
  p_variant_key text,
  p_delta integer,
  p_move_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_business text;
begin
  select business_id into v_business from public.branches where id = p_branch_id;
  if v_business is null or public.my_business_role(v_business) is null then
    raise exception 'not_member';
  end if;
  if not public._register_move(v_business, p_move_id) then
    return;
  end if;
  -- La sede tiene que estar en uso y ser la de la persona
  perform public._check_branch_write(v_business, p_branch_id);
  insert into public.branch_stock (branch_id, business_id, product_id, variant_key, stock)
  values (p_branch_id, v_business, p_product_id, coalesce(p_variant_key, ''), p_delta)
  on conflict (branch_id, product_id, variant_key)
  do update set stock = public.branch_stock.stock + excluded.stock, updated_at = now();
end;
$$;

drop function if exists public.adjust_customer_debt(text, numeric, uuid, text);
create or replace function public.adjust_customer_debt(
  p_customer_id text,
  p_delta numeric,
  p_auth_request_id uuid default null,
  p_branch_id text default null,
  p_move_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_business text;
  v_balance numeric;
  v_limit numeric;
  v_authorized boolean;
begin
  -- Se bloquea el cliente: dos ventas o abonos a la vez no leen el mismo saldo
  select c.business_id, c.debt_balance into v_business, v_balance from public.customers c where c.id = p_customer_id for update;
  if v_business is null then
    return;
  end if;
  if public.my_business_role(v_business) is null then
    raise exception 'not_member';
  end if;
  if not public._register_move(v_business, p_move_id) then
    return;
  end if;
  if p_branch_id is not null
     and not exists (select 1 from public.branches b where b.id = p_branch_id and b.business_id = v_business) then
    raise exception 'branch_not_found';
  end if;
  if auth.uid() is not null then
    v_authorized := p_auth_request_id is not null and public._auth_ok(p_auth_request_id, v_business);
    if p_delta > 0 then
      if not public.has_permission(v_business, 'credit') and not v_authorized then
        raise exception 'needs_authorization';
      end if;
      v_limit := public.my_limit(v_business, 'creditMax');
      if v_limit is not null and coalesce(v_balance, 0) + p_delta > v_limit + 0.5 and not v_authorized then
        raise exception 'needs_authorization';
      end if;
      -- Fiar en una sede extra: la sede en uso y la de la persona (como vender)
      if p_branch_id is not null then
        perform public._check_branch_write(v_business, p_branch_id);
      end if;
    elsif p_delta < 0 then
      if not (public.has_permission(v_business, 'collectDebts') or public.has_permission(v_business, 'voidSale')
              or public.has_permission(v_business, 'refund')) then
        raise exception 'perm_denied:collectDebts';
      end if;
      -- Cobrar la deuda de otra sede se permite: el dueño y los administradores la
      -- cobran desde cualquier sede, y lo de una sede cerrada se cobra en la Principal
    end if;
  end if;
  update public.customers set debt_balance = greatest(0, debt_balance + p_delta) where id = p_customer_id;
  -- Si se baja más de lo que debe en esa sede, la sede queda en 0 y el resto sale de la
  -- Principal, que es el total menos las sedes extra: las sedes siempre suman el total
  if p_branch_id is not null and p_delta <> 0 then
    insert into public.customer_branch_debts (customer_id, branch_id, business_id, balance)
    values (p_customer_id, p_branch_id, v_business, greatest(0, p_delta))
    on conflict (customer_id, branch_id)
    do update set balance = greatest(0, public.customer_branch_debts.balance + p_delta), updated_at = now();
  end if;
end;
$$;

revoke all on function public.adjust_product_stock(text, integer, uuid) from public, anon;
revoke all on function public.adjust_variant_stock(text, integer, uuid) from public, anon;
revoke all on function public.adjust_branch_stock(text, text, text, integer, uuid) from public, anon;
revoke all on function public.adjust_customer_debt(text, numeric, uuid, text, uuid) from public, anon;
grant execute on function public.adjust_product_stock(text, integer, uuid) to authenticated;
grant execute on function public.adjust_variant_stock(text, integer, uuid) to authenticated;
grant execute on function public.adjust_branch_stock(text, text, text, integer, uuid) to authenticated;
grant execute on function public.adjust_customer_debt(text, numeric, uuid, text, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Limpieza diaria a las 9:20 UTC (4:20 a. m. en Colombia): un cambio no espera en un
-- equipo más de 180 días
select cron.unschedule('stockealo-purge-applied-moves')
 where exists (select 1 from cron.job where jobname = 'stockealo-purge-applied-moves');
select cron.schedule('stockealo-purge-applied-moves', '20 9 * * *',
  $$delete from public.applied_moves where applied_at < now() - interval '180 days'$$);

-- ---------------------------------------------------------------------------
-- Qué equipo apartó un pedido de la tienda para venderlo. Vacío en los de antes y en
-- los que vende una app vieja.
alter table public.store_orders add column if not exists claimed_by text;

notify pgrst, 'reload schema';
