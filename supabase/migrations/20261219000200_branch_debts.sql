-- 0.18.12: fiados por sede (docs/plan-0.18.12.md, parte 3A).
--
-- customers.debt_balance sigue siendo el TOTAL de todas las sedes. Esta tabla guarda
-- lo que se debe en cada sede EXTRA; lo de la Principal es el total menos esto.
-- Así una app vieja, que solo toca el total, fía y cobra en la Principal. Lo que ya
-- se debía antes de esta versión queda en la Principal (no se mueve nada).
create table if not exists public.customer_branch_debts (
  customer_id text not null references public.customers(id) on delete cascade,
  branch_id text not null references public.branches(id) on delete cascade,
  business_id text not null,
  balance numeric not null default 0 check (balance >= 0),
  updated_at timestamptz not null default now(),
  primary key (customer_id, branch_id)
);
create index if not exists customer_branch_debts_business_idx on public.customer_branch_debts(business_id);

alter table public.customer_branch_debts enable row level security;
-- Se lee como el resto del negocio; se escribe SOLO con adjust_customer_debt
drop policy if exists customer_branch_debts_select on public.customer_branch_debts;
create policy customer_branch_debts_select on public.customer_branch_debts
  for select using (public.my_business_role(business_id) is not null);

-- La función de siempre, con la sede de la deuda. Sin p_branch_id funciona igual que
-- antes (Principal), así una app vieja no cambia. Se borra la versión de 3 parámetros
-- para que no haya dos funciones con el mismo nombre (la llamada sería ambigua).
drop function if exists public.adjust_customer_debt(text, numeric, uuid);
create or replace function public.adjust_customer_debt(
  p_customer_id text,
  p_delta numeric,
  p_auth_request_id uuid default null,
  p_branch_id text default null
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
  -- (revisión de Codex)
  select c.business_id, c.debt_balance into v_business, v_balance from public.customers c where c.id = p_customer_id for update;
  if v_business is null then
    return;
  end if;
  if public.my_business_role(v_business) is null then
    raise exception 'not_member';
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
  -- Si se baja más de lo que debe en esa sede (por ejemplo, un abono de antes que
  -- ya pagó parte), la sede queda en 0 y el resto sale de la Principal, que es el
  -- total menos las sedes extra: las sedes siempre suman el total
  if p_branch_id is not null and p_delta <> 0 then
    insert into public.customer_branch_debts (customer_id, branch_id, business_id, balance)
    values (p_customer_id, p_branch_id, v_business, greatest(0, p_delta))
    on conflict (customer_id, branch_id)
    do update set balance = greatest(0, public.customer_branch_debts.balance + p_delta), updated_at = now();
  end if;
end;
$$;

revoke all on function public.adjust_customer_debt(text, numeric, uuid, text) from public, anon;
grant execute on function public.adjust_customer_debt(text, numeric, uuid, text) to authenticated;
grant select on public.customer_branch_debts to authenticated;

notify pgrst, 'reload schema';
