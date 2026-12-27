-- 0.18.30: panel de administración en 5 secciones.
--
-- • Marca «De prueba» de un negocio, solo para el panel: va en su propia tabla.
-- • Las sumas del panel no cuentan los negocios de prueba.
-- • Ficha de un negocio: plan, sedes, tienda, dueño y pagos en una sola consulta.
-- • El registro dice de qué negocio fue cada acción.
-- Solo cambian funciones del panel; el panel anterior sigue funcionando.

create table if not exists public.admin_test_businesses (
  business_id text primary key references public.businesses (id) on delete cascade,
  marked_by text,
  created_at timestamptz not null default now()
);
alter table public.admin_test_businesses enable row level security;
revoke all on public.admin_test_businesses from public, anon, authenticated;

create or replace function public._is_test_business(p_business_id text)
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select exists (select 1 from public.admin_test_businesses t where t.business_id = p_business_id);
$$;
revoke all on function public._is_test_business(text) from public, anon, authenticated;

-- Marcar o desmarcar. Repetirlo no hace nada ni se registra dos veces
create or replace function public.admin_set_test_business(p_business_id text, p_test boolean)
returns void
language plpgsql
security definer
set search_path to ''
as $$
begin
  perform public.admin_require('OWNER');
  if not exists (select 1 from public.businesses b where b.id = p_business_id and coalesce(b.is_deleted, 0) = 0) then
    raise exception 'business_not_found';
  end if;
  if coalesce(p_test, false) then
    insert into public.admin_test_businesses (business_id, marked_by)
    values (p_business_id, lower(auth.jwt() ->> 'email'))
    on conflict (business_id) do nothing;
  else
    delete from public.admin_test_businesses where business_id = p_business_id;
  end if;
  if found then
    perform public.admin_require('OWNER', 'set_test_business',
      jsonb_build_object('business_id', p_business_id, 'test', coalesce(p_test, false)));
  end if;
end;
$$;
revoke all on function public.admin_set_test_business(text, boolean) from public, anon;
grant execute on function public.admin_set_test_business(text, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- Clientes: la lista de negocios y la ficha de cada uno
-- ---------------------------------------------------------------------------
drop function if exists public.admin_find_businesses(text);
create function public.admin_find_businesses(p_search text default null, p_limit integer default 50)
returns table (
  id text, name text, owner_email text, country text, pro boolean,
  owner_name text, kind text, pro_until timestamptz, branches_open integer,
  store_slug text, store_enabled boolean, test boolean, created_at timestamptz
)
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_q text := lower(trim(coalesce(p_search, '')));
begin
  perform public.admin_guard();
  return query
    select b.id, b.name, o.user_email, b.country,
           coalesce((pu.j ->> 'active')::boolean, false),
           (select u.name from public.users u where lower(u.email) = lower(o.user_email) limit 1),
           pu.j ->> 'kind', (pu.j ->> 'ends_at')::timestamptz,
           (select count(*)::integer from public.branches r where r.business_id = b.id and r.status = 'ACTIVE'),
           s.slug, coalesce(s.enabled, false),
           public._is_test_business(b.id), b.created_at
      from public.businesses b
      left join lateral (select m.user_email from public.business_members m
                          where m.business_id = b.id and m.role = 'OWNER' limit 1) o on true
      cross join lateral (select public.business_pro_until(b.id) as j) pu
      left join public.online_stores s on s.business_id = b.id
     where coalesce(b.is_deleted, 0) = 0
       and (v_q = ''
            or lower(b.name) like '%' || v_q || '%'
            or exists (select 1 from public.business_members m
                        where m.business_id = b.id and lower(m.user_email) like '%' || v_q || '%'))
     order by b.created_at desc
     limit least(greatest(coalesce(p_limit, 50), 1), 1000);
end;
$$;
revoke all on function public.admin_find_businesses(text, integer) from public, anon;
grant execute on function public.admin_find_businesses(text, integer) to authenticated;

create or replace function public.admin_business_detail(p_business_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_b public.businesses;
  v_owner text;
begin
  perform public.admin_guard();
  select * into v_b from public.businesses b where b.id = p_business_id and coalesce(b.is_deleted, 0) = 0;
  if not found then raise exception 'business_not_found'; end if;
  select m.user_email into v_owner from public.business_members m
   where m.business_id = v_b.id and m.role = 'OWNER' limit 1;
  return jsonb_build_object(
    'id', v_b.id, 'name', v_b.name, 'country', v_b.country, 'created_at', v_b.created_at,
    'test', public._is_test_business(v_b.id),
    'owner_email', v_owner,
    'owner_name', (select u.name from public.users u where lower(u.email) = lower(v_owner) limit 1),
    'pro', public.business_pro_until(v_b.id),
    'store', (select jsonb_build_object(
                'slug', s.slug, 'enabled', s.enabled, 'updated_at', s.updated_at,
                'products', (select count(*) from public.products p
                              where p.business_id = v_b.id and p.current_stock > 0 and p.sale_price > 0))
                from public.online_stores s where s.business_id = v_b.id limit 1),
    'branches', jsonb_build_object(
      'allowance', public.branch_allowance(v_b.id),
      'open', (select count(*) from public.branches r where r.business_id = v_b.id and r.status = 'ACTIVE'),
      'slots', coalesce((select jsonb_agg(jsonb_build_object('slots', bs.slots, 'ends_at', bs.ends_at) order by bs.ends_at)
                           from public.branch_slots bs where bs.business_id = v_b.id and bs.ends_at > now()), '[]'::jsonb)),
    'payments', coalesce((
      select jsonb_agg(x.j order by x.d desc, x.created_at desc) from (
        select jsonb_build_object(
                 'reference', p.reference, 'user_email', p.user_email, 'kind', p.kind, 'period', p.period,
                 'amount_in_cents', p.amount_in_cents, 'currency', p.currency, 'status', p.status,
                 'payment_method', p.payment_method, 'created_at', p.created_at, 'source', p.source,
                 'paid_on', p.paid_on) as j,
               coalesce(p.paid_on, (p.created_at at time zone 'America/Bogota')::date) as d, p.created_at
          from public.pro_payments p
         where p.business_id = v_b.id
         order by d desc, p.created_at desc
         limit 50) x), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.admin_business_detail(text) from public, anon;
grant execute on function public.admin_business_detail(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Inicio: los números, sin los negocios de prueba
-- ---------------------------------------------------------------------------
create or replace function public.admin_summary()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  perform public.admin_guard();
  return jsonb_build_object(
    'users_total', (select count(*) from auth.users),
    'users_7d', (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'users_30d', (select count(*) from auth.users where created_at > now() - interval '30 days'),
    'businesses_total', (select count(*) from public.businesses b
                          where coalesce(b.is_deleted, 0) = 0 and not public._is_test_business(b.id)),
    'businesses_pro', (select count(*) from public.businesses b
                         where coalesce(b.is_deleted, 0) = 0 and not public._is_test_business(b.id)
                           and public.admin_business_pro(b.id)),
    'businesses_test', (select count(*) from public.businesses b
                          where coalesce(b.is_deleted, 0) = 0 and public._is_test_business(b.id)),
    'subscriptions_active', (select count(*) from public.subscriptions s
                               where s.starts_at <= now() and (s.ends_at is null or s.ends_at > now())
                                 and not public._is_test_business(s.business_id)),
    'subscriptions_ending_7d', (select count(*) from public.subscriptions s
                                  where s.ends_at > now() and s.ends_at < now() + interval '7 days'
                                    and not public._is_test_business(s.business_id)),
    'redemptions_30d', (select count(*) from public.code_redemptions r
                          where r.redeemed_at > now() - interval '30 days'
                            and not public._is_test_business(r.business_id)),
    'codes_unused', (select count(*) from public.pro_codes
                       where uses < max_uses and (expires_at is null or expires_at > now())),
    'stores_total', (select count(*) from public.online_stores s where not public._is_test_business(s.business_id)),
    'stores_live', (select count(*) from public.online_stores s
                      where s.enabled and not public._is_test_business(s.business_id)
                        and public.admin_business_pro(s.business_id))
  );
end;
$$;

create or replace function public.admin_funnel()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  perform public.admin_guard();
  return jsonb_build_object(
    'accounts', (select count(*) from auth.users),
    'with_business', (
      select count(distinct lower(m.user_email)) from public.business_members m
       join public.businesses b on b.id = m.business_id and coalesce(b.is_deleted, 0) = 0
       where m.role = 'OWNER' and not public._is_test_business(b.id)
         and exists (select 1 from auth.users u where lower(u.email) = lower(m.user_email))
    ),
    'businesses', (select count(*) from public.businesses b
                    where coalesce(b.is_deleted, 0) = 0 and not public._is_test_business(b.id)),
    'with_products', (
      select count(*) from public.businesses b
       where coalesce(b.is_deleted, 0) = 0 and not public._is_test_business(b.id)
         and exists (select 1 from public.products p where p.business_id = b.id)
    ),
    'with_sales', (
      select count(*) from public.businesses b
       where coalesce(b.is_deleted, 0) = 0 and not public._is_test_business(b.id)
         and exists (select 1 from public.sales s where s.business_id = b.id)
    ),
    'with_pro', (
      select count(distinct s.business_id) from public.subscriptions s
       where s.business_id is not null and not public._is_test_business(s.business_id)
    )
  );
end;
$$;

-- A quién escribirle: tampoco los de prueba
do $$
declare
  d text := pg_get_functiondef('public.admin_health()'::regprocedure);
  v_exp text := 'and sub.ends_at <= now() + interval ''7 days''';
  v_pay text := 'and pp.source = ''gateway''';
begin
  if position('_is_test_business' in d) > 0 then return; end if;
  if position(v_exp in d) = 0 or position(v_pay in d) = 0 then raise exception 'admin_health cambió'; end if;
  d := replace(d, v_exp, v_exp || ' and not public._is_test_business(sub.business_id)');
  d := replace(d, v_pay, v_pay || ' and not public._is_test_business(pp.business_id)');
  execute d;
end $$;

do $$
declare
  d text := pg_get_functiondef('public.admin_first_sale_pending()'::regprocedure);
  v_old text := 'where coalesce(b.is_deleted, 0) = 0';
begin
  if position('_is_test_business' in d) > 0 then return; end if;
  if position(v_old in d) = 0 then raise exception 'admin_first_sale_pending cambió'; end if;
  execute replace(d, v_old, v_old || ' and not public._is_test_business(b.id)');
end $$;

-- ---------------------------------------------------------------------------
-- Ingresos
-- ---------------------------------------------------------------------------
-- De prueba: los del equipo del panel y los de un negocio marcado
create or replace function public.admin_payment_totals(p_include_team boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_month date := date_trunc('month', (now() at time zone 'America/Bogota')::date)::date;
begin
  perform public.admin_guard();
  return (
    with ok as (
      select p.source, p.amount_in_cents,
             date_trunc('month', coalesce(p.paid_on, (p.created_at at time zone 'America/Bogota')::date))::date as month
        from public.pro_payments p
       where p.status = 'APPROVED' and p.currency = 'COP'
         and (coalesce(p_include_team, false)
              or (not public._is_test_business(p.business_id)
                  and not exists (select 1 from public.app_admins a where lower(a.email) = lower(p.user_email))))
    )
    select jsonb_build_object(
      'month_gateway', coalesce(sum(amount_in_cents) filter (where month = v_month and source = 'gateway'), 0),
      'month_manual', coalesce(sum(amount_in_cents) filter (where month = v_month and source = 'manual'), 0),
      'month_gateway_count', count(*) filter (where month = v_month and source = 'gateway'),
      'month_manual_count', count(*) filter (where month = v_month and source = 'manual'),
      'prev_month', coalesce(sum(amount_in_cents) filter (where month = (v_month - interval '1 month')::date), 0),
      'total_gateway', coalesce(sum(amount_in_cents) filter (where source = 'gateway'), 0),
      'total_manual', coalesce(sum(amount_in_cents) filter (where source = 'manual'), 0))
      from ok
  );
end;
$$;

drop function if exists public.admin_list_payments(integer);
create function public.admin_list_payments(p_limit integer default 100)
returns table (
  reference text, business_name text, user_email text, kind text, period text, amount_in_cents bigint, currency text,
  status text, payment_method text, wompi_transaction_id text, created_at timestamptz,
  source text, paid_on date, note text, recorded_by text, mine boolean, business_id text, test boolean
)
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  perform public.admin_guard();
  return query
    select p.reference, b.name, p.user_email, p.kind, p.period, p.amount_in_cents, p.currency, p.status,
           p.payment_method, p.wompi_transaction_id, p.created_at, p.source, p.paid_on, p.note, p.recorded_by,
           coalesce(p.recorded_by = lower(auth.email()), false), p.business_id, public._is_test_business(p.business_id)
      from public.pro_payments p
      left join public.businesses b on b.id = p.business_id
     order by coalesce(p.paid_on, (p.created_at at time zone 'America/Bogota')::date) desc, p.created_at desc
     limit least(greatest(coalesce(p_limit, 100), 1), 500);
end;
$$;
revoke all on function public.admin_list_payments(integer) from public, anon;
grant execute on function public.admin_list_payments(integer) to authenticated;

-- La más nueva arriba, con lo pagado en línea de cada periodo
drop function if exists public.admin_list_subscriptions(boolean, text);
create function public.admin_list_subscriptions(p_only_active boolean default true, p_business_id text default null)
returns table (
  id uuid, kind text, business_id text, business_name text, owner_email text, source text,
  starts_at timestamptz, ends_at timestamptz, active boolean,
  gift boolean, manual_paid_in_cents bigint, manual_paid_on date, covers_from timestamptz,
  gateway_paid_in_cents bigint, payment_method text, test boolean
)
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  perform public.admin_guard();
  return query
    select s.id, s.kind, s.business_id, b.name, s.owner_email, s.source, s.starts_at, s.ends_at,
           (s.starts_at <= now() and (s.ends_at is null or s.ends_at > now())),
           exists (select 1 from public.pro_gifts g where g.subscription_id = s.id),
           pay.manual, pay.paid_on, public._sub_covers_from(s),
           pay.gateway, pay.method, public._is_test_business(s.business_id)
      from public.subscriptions s
      left join public.businesses b on b.id = s.business_id
      left join lateral (
        select sum(p.amount_in_cents) filter (where p.source = 'manual')::bigint as manual,
               max(p.paid_on) filter (where p.source = 'manual') as paid_on,
               sum(p.amount_in_cents) filter (where p.source = 'gateway')::bigint as gateway,
               (array_agg(p.payment_method order by p.created_at desc))[1] as method
          from public.pro_payments p
         where p.subscription_id = s.id and p.status = 'APPROVED'
      ) pay on true
     where (p_business_id is null or s.business_id = p_business_id)
       and (not coalesce(p_only_active, true)
            or (s.starts_at <= now() and (s.ends_at is null or s.ends_at > now())))
     order by s.created_at desc
     limit 2000;
end;
$$;
revoke all on function public.admin_list_subscriptions(boolean, text) from public, anon;
grant execute on function public.admin_list_subscriptions(boolean, text) to authenticated;

-- Terminar Pro de un negocio: todos sus periodos vigentes juntos, o ninguno
create or replace function public.admin_end_subscriptions(p_ids uuid[])
returns integer
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_business text;
  v_email text;
  v_count integer;
begin
  perform public.admin_require('OWNER');
  if (select count(distinct (s.business_id, case when s.business_id is null then lower(s.owner_email) end))
        from public.subscriptions s where s.id = any(p_ids)) <> 1 then
    raise exception 'subscription_not_found';
  end if;
  select s.business_id, s.owner_email into v_business, v_email from public.subscriptions s where s.id = any(p_ids) limit 1;
  update public.subscriptions set ends_at = now()
   where id = any(p_ids) and (ends_at is null or ends_at > now());
  get diagnostics v_count = row_count;
  if v_count > 0 then
    perform public.admin_require('OWNER', 'end_subscription',
      jsonb_strip_nulls(jsonb_build_object('business_id', v_business, 'email', v_email, 'count', v_count)));
  end if;
  return v_count;
end;
$$;
revoke all on function public.admin_end_subscriptions(uuid[]) from public, anon;
grant execute on function public.admin_end_subscriptions(uuid[]) to authenticated;

-- El registro guarda también el precio de antes
create or replace function public.admin_set_plan(p_id text, p_price numeric, p_regular_price numeric, p_label text, p_active boolean)
returns void
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_before public.pro_plans;
begin
  perform public.admin_require('OWNER');
  if p_price is null or p_price < 0 or (p_regular_price is not null and p_regular_price < 0) then
    raise exception 'invalid_price';
  end if;
  select * into v_before from public.pro_plans where id = p_id for update;
  if not found then
    raise exception 'plan_not_found';
  end if;
  update public.pro_plans
     set price = p_price, regular_price = p_regular_price,
         label = nullif(trim(coalesce(p_label, '')), ''), active = coalesce(p_active, true)
   where id = p_id;
  perform public.admin_require('OWNER', 'set_plan',
    jsonb_build_object('id', p_id, 'price', p_price, 'before', v_before.price, 'regular_price', p_regular_price,
                       'active', coalesce(p_active, true), 'active_before', v_before.active));
end;
$$;

-- ---------------------------------------------------------------------------
-- Sistema: el registro dice de qué negocio o de quién fue
-- ---------------------------------------------------------------------------
create or replace function public.admin_list_actions(p_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  perform public.admin_guard();
  return coalesce((
    select jsonb_agg(x)
    from (
      select jsonb_build_object(
        'admin_email', a.admin_email, 'action', a.action, 'detail', a.detail, 'created_at', a.created_at,
        'mine', coalesce(a.admin_email = lower(auth.jwt() ->> 'email'), false),
        'business', coalesce(
          (select b.name from public.businesses b where b.id = a.detail ->> 'business_id'),
          case when a.action = 'end_subscription' then
            (select b.name from public.subscriptions s join public.businesses b on b.id = s.business_id
              where s.id::text = a.detail ->> 'id') end,
          case when a.action = 'feedback_update' then
            (select coalesce(f.business_name, f.user_email) from public.app_feedback f
              where f.id::text = a.detail ->> 'id') end)
      ) x
      from public.admin_actions a
      order by a.created_at desc
      limit least(greatest(coalesce(p_limit, 100), 1), 500)
    ) t
  ), '[]'::jsonb);
end;
$$;
