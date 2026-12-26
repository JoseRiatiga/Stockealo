-- 0.18.29: pagos de Stockealo Pro recibidos por fuera (Nequi, efectivo o transferencia).
--
-- • Se guardan en pro_payments, junto a los de Wompi, con source = 'manual'.
-- • «Dar Pro» guarda el plan y su pago en la misma operación, o lo marca como regalo.
-- • Los totales de Pagos salen de la nube, separados en Wompi y por fuera.
-- Las funciones que ya usa el panel conservan sus nombres y parámetros.

alter table public.pro_payments add column if not exists source text not null default 'gateway';
alter table public.pro_payments drop constraint if exists pro_payments_source_check;
alter table public.pro_payments add constraint pro_payments_source_check check (source in ('gateway', 'manual'));
-- Día en que se recibió, quién lo registró y quién lo anuló (solo pagos por fuera)
alter table public.pro_payments add column if not exists paid_on date;
alter table public.pro_payments add column if not exists note text;
alter table public.pro_payments add column if not exists recorded_by text;
alter table public.pro_payments add column if not exists voided_by text;
alter table public.pro_payments add column if not exists voided_at timestamptz;
-- 'quarter': 3 meses. 'other': un plan de otra duración
alter table public.pro_payments drop constraint if exists pro_payments_period_check;
alter table public.pro_payments add constraint pro_payments_period_check
  check (period in ('week', 'month', 'quarter', 'year', 'lifetime', 'other'));

-- Planes dados como regalo
create table if not exists public.pro_gifts (
  subscription_id uuid primary key references public.subscriptions (id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.pro_gifts enable row level security;
revoke all on public.pro_gifts from public, anon, authenticated;

-- Desde qué día cubre un plan: los que se suman empiezan donde termina el anterior
create or replace function public._sub_covers_from(p_sub public.subscriptions)
returns timestamptz
language sql
stable
security definer
set search_path to ''
as $$
  select greatest(p_sub.starts_at, coalesce((
    select max(o.ends_at) from public.subscriptions o
     where o.business_id = p_sub.business_id and o.kind = p_sub.kind and o.id <> p_sub.id
       and o.created_at < p_sub.created_at and o.ends_at < p_sub.ends_at), p_sub.starts_at));
$$;
revoke all on function public._sub_covers_from(public.subscriptions) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Guardar un pago por fuera. La usan las funciones del panel de abajo.
-- ---------------------------------------------------------------------------
create or replace function public._add_manual_payment(
  p_request_id uuid, p_business_id text, p_subscription_id uuid, p_kind text, p_period text,
  p_amount numeric, p_method text, p_paid_on date, p_note text
)
returns text
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_reference text := 'EXT-' || upper(left(replace(p_request_id::text, '-', ''), 12));
  v_email text;
  v_today date := (now() at time zone 'America/Bogota')::date;
begin
  if p_request_id is null then raise exception 'invalid_request'; end if;
  if p_amount is null or p_amount < 1 or p_amount > 100000000 then raise exception 'invalid_amount'; end if;
  if p_method is null or p_method not in ('NEQUI', 'EFECTIVO', 'TRANSFERENCIA') then raise exception 'invalid_method'; end if;
  if p_paid_on is null or p_paid_on > v_today or p_paid_on < v_today - 730 then raise exception 'invalid_paid_on'; end if;
  select m.user_email into v_email from public.business_members m
   where m.business_id = p_business_id and m.role = 'OWNER' limit 1;
  insert into public.pro_payments (reference, business_id, kind, plan_id, period, amount_in_cents, currency, user_email,
                                   status, payment_method, subscription_id, source, paid_on, note, recorded_by)
  values (v_reference, p_business_id, p_kind, p_kind || '_' || p_period || '_cop', p_period, round(p_amount * 100)::bigint, 'COP',
          coalesce(v_email, ''), 'APPROVED', p_method, p_subscription_id, 'manual', p_paid_on,
          left(nullif(trim(coalesce(p_note, '')), ''), 300), lower(auth.email()))
  on conflict (reference) do nothing;
  return v_reference;
end;
$$;
revoke all on function public._add_manual_payment(uuid, text, uuid, text, text, numeric, text, date, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Dar Pro o Pro Servicios: con su pago, de regalo o (como antes) sin decirlo.
-- p_request_id identifica la petición: repetirla no vuelve a dar los días.
-- ---------------------------------------------------------------------------
create or replace function public.admin_give_pro(
  p_business_id text, p_days integer, p_kind text, p_request_id uuid,
  p_gift boolean default false,
  p_amount numeric default null, p_method text default null, p_paid_on date default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_owner text;
  v_from timestamptz;
begin
  perform public.admin_require('OWNER');
  if p_request_id is null then raise exception 'invalid_request'; end if;
  if p_kind is null or p_kind not in ('business', 'services') then raise exception 'invalid_kind'; end if;
  if p_days is null or p_days < 1 or p_days > 366 then raise exception 'invalid_days'; end if;
  if coalesce(p_gift, false) and p_amount is not null then raise exception 'invalid_amount'; end if;
  -- Bloquea el negocio: dos entregas a la vez suman sus días una después de la otra
  perform 1 from public.businesses where id = p_business_id and coalesce(is_deleted, 0) = 0 for update;
  if not found then raise exception 'business_not_found'; end if;
  if exists (select 1 from public.subscriptions where id = p_request_id) then
    if not exists (select 1 from public.subscriptions where id = p_request_id and business_id = p_business_id) then
      raise exception 'invalid_request';
    end if;
    return public.business_pro_until(p_business_id);
  end if;

  select m.user_email into v_owner from public.business_members m
   where m.business_id = p_business_id and m.role = 'OWNER' limit 1;
  -- Se suma después de lo que ya tenga de ese mismo plan
  select greatest(now(), coalesce(max(s.ends_at), now())) into v_from
    from public.subscriptions s
   where s.business_id = p_business_id and s.kind = p_kind and s.ends_at > now();
  insert into public.subscriptions (id, kind, business_id, owner_email, source, starts_at, ends_at)
  values (p_request_id, p_kind, p_business_id, coalesce(v_owner, auth.email()), 'manual', now(), v_from + make_interval(days => p_days));

  if p_amount is not null then
    perform public._add_manual_payment(p_request_id, p_business_id, p_request_id, p_kind,
      case p_days when 7 then 'week' when 30 then 'month' when 90 then 'quarter' when 365 then 'year' else 'other' end,
      p_amount, p_method, p_paid_on, null);
  elsif coalesce(p_gift, false) then
    insert into public.pro_gifts (subscription_id) values (p_request_id);
  end if;

  perform public.admin_require('OWNER', 'grant_pro', jsonb_strip_nulls(jsonb_build_object(
    'business_id', p_business_id, 'days', p_days, 'kind', p_kind,
    'amount', p_amount, 'gift', case when p_gift then true end)));
  return public.business_pro_until(p_business_id);
end;
$$;
revoke all on function public.admin_give_pro(text, integer, text, uuid, boolean, numeric, text, date) from public, anon;
grant execute on function public.admin_give_pro(text, integer, text, uuid, boolean, numeric, text, date) to authenticated;

-- La de siempre, para un panel que quedó abierto con la versión anterior
create or replace function public.admin_grant_pro(p_business_id text, p_days integer, p_kind text default 'business')
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
begin
  return public.admin_give_pro(p_business_id, p_days, p_kind, gen_random_uuid());
end;
$$;
revoke all on function public.admin_grant_pro(text, integer, text) from public, anon;
grant execute on function public.admin_grant_pro(text, integer, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Registrar un pago ya recibido de un plan que ya se dio (no da más días)
-- ---------------------------------------------------------------------------
create or replace function public.admin_record_payment(
  p_request_id uuid, p_subscription_id uuid, p_amount numeric, p_method text, p_paid_on date, p_note text default null
)
returns text
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_sub public.subscriptions;
  v_reference text;
  v_days integer;
begin
  perform public.admin_require('OWNER');
  select * into v_sub from public.subscriptions where id = p_subscription_id;
  -- Los pagos en línea ya tienen el suyo
  if not found or v_sub.business_id is null or v_sub.source = 'gateway' then raise exception 'subscription_not_found'; end if;
  if p_request_id is not null then
    select reference into v_reference from public.pro_payments
     where reference = 'EXT-' || upper(left(replace(p_request_id::text, '-', ''), 12));
    if found then return v_reference; end if;
  end if;
  v_days := round(extract(epoch from (v_sub.ends_at - public._sub_covers_from(v_sub))) / 86400);
  v_reference := public._add_manual_payment(p_request_id, v_sub.business_id, v_sub.id, v_sub.kind,
    case v_days when 7 then 'week' when 30 then 'month' when 90 then 'quarter' when 365 then 'year' else 'other' end, p_amount, p_method, p_paid_on, p_note);
  perform public.admin_require('OWNER', 'record_payment',
    jsonb_build_object('business_id', v_sub.business_id, 'amount', p_amount, 'reference', v_reference));
  return v_reference;
end;
$$;
revoke all on function public.admin_record_payment(uuid, uuid, numeric, text, date, text) from public, anon;
grant execute on function public.admin_record_payment(uuid, uuid, numeric, text, date, text) to authenticated;

-- Anular un pago por fuera: deja de sumar, no se borra y el plan sigue igual
create or replace function public.admin_void_payment(p_reference text)
returns void
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_pay public.pro_payments;
begin
  perform public.admin_require('OWNER');
  select * into v_pay from public.pro_payments where reference = p_reference and source = 'manual' for update;
  if not found then raise exception 'payment_not_found'; end if;
  if v_pay.status = 'VOIDED' then return; end if;
  update public.pro_payments
     set status = 'VOIDED', subscription_id = null, voided_by = lower(auth.email()), voided_at = now(), updated_at = now()
   where reference = p_reference;
  perform public.admin_require('OWNER', 'void_payment',
    jsonb_build_object('business_id', v_pay.business_id, 'amount', v_pay.amount_in_cents / 100, 'reference', p_reference));
end;
$$;
revoke all on function public.admin_void_payment(text) from public, anon;
grant execute on function public.admin_void_payment(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Listas del panel, con lo nuevo
-- ---------------------------------------------------------------------------
drop function if exists public.admin_list_payments(integer);
create function public.admin_list_payments(p_limit integer default 100)
returns table (
  reference text, business_name text, user_email text, kind text, period text, amount_in_cents bigint, currency text,
  status text, payment_method text, wompi_transaction_id text, created_at timestamptz,
  source text, paid_on date, note text, recorded_by text, mine boolean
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
           coalesce(p.recorded_by = lower(auth.email()), false)
      from public.pro_payments p
      left join public.businesses b on b.id = p.business_id
     order by coalesce(p.paid_on, (p.created_at at time zone 'America/Bogota')::date) desc, p.created_at desc
     limit least(greatest(coalesce(p_limit, 100), 1), 500);
end;
$$;
revoke all on function public.admin_list_payments(integer) from public, anon;
grant execute on function public.admin_list_payments(integer) to authenticated;

-- Lo recibido este mes y en total. Sin los pagos del equipo del panel, que son de prueba
create or replace function public.admin_payment_totals(p_include_team boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  perform public.admin_guard();
  return (
    with ok as (
      select p.source, p.amount_in_cents,
             date_trunc('month', coalesce(p.paid_on, (p.created_at at time zone 'America/Bogota')::date))
               = date_trunc('month', (now() at time zone 'America/Bogota')::date) as this_month
        from public.pro_payments p
       where p.status = 'APPROVED' and p.currency = 'COP'
         and (coalesce(p_include_team, false)
              or not exists (select 1 from public.app_admins a where lower(a.email) = lower(p.user_email)))
    )
    select jsonb_build_object(
      'month_gateway', coalesce(sum(amount_in_cents) filter (where this_month and source = 'gateway'), 0),
      'month_manual', coalesce(sum(amount_in_cents) filter (where this_month and source = 'manual'), 0),
      'total_gateway', coalesce(sum(amount_in_cents) filter (where source = 'gateway'), 0),
      'total_manual', coalesce(sum(amount_in_cents) filter (where source = 'manual'), 0))
      from ok
  );
end;
$$;
revoke all on function public.admin_payment_totals(boolean) from public, anon;
grant execute on function public.admin_payment_totals(boolean) to authenticated;

drop function if exists public.admin_list_subscriptions(boolean);
create function public.admin_list_subscriptions(p_only_active boolean default true, p_business_id text default null)
returns table (
  id uuid, kind text, business_id text, business_name text, owner_email text, source text,
  starts_at timestamptz, ends_at timestamptz, active boolean,
  gift boolean, manual_paid_in_cents bigint, manual_paid_on date, covers_from timestamptz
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
           pay.amount, pay.paid_on, public._sub_covers_from(s)
      from public.subscriptions s
      left join public.businesses b on b.id = s.business_id
      left join lateral (
        select sum(p.amount_in_cents)::bigint as amount, max(p.paid_on) as paid_on
          from public.pro_payments p
         where p.subscription_id = s.id and p.source = 'manual' and p.status = 'APPROVED'
      ) pay on true
     where (p_business_id is null or s.business_id = p_business_id)
       and (not coalesce(p_only_active, true)
            or (s.starts_at <= now() and (s.ends_at is null or s.ends_at > now())))
     order by (s.ends_at is null), s.ends_at, s.created_at desc
     limit 500;
end;
$$;
revoke all on function public.admin_list_subscriptions(boolean, text) from public, anon;
grant execute on function public.admin_list_subscriptions(boolean, text) to authenticated;

-- La ficha del cliente: cómo se pagó cada plan y el día de los pagos por fuera
do $$
declare
  d text := pg_get_functiondef('public.admin_user_detail(text)'::regprocedure);
  v_pay text := '''status'', pp.status, ''payment_method'', pp.payment_method,';
  v_sub text := '''kind'', sub.kind, ''source'', sub.source,';
begin
  if position(v_pay in d) = 0 or position(v_sub in d) = 0 then raise exception 'admin_user_detail cambió'; end if;
  d := replace(d, v_pay, v_pay || ' ''source'', pp.source, ''paid_on'', pp.paid_on,');
  d := replace(d, v_sub, v_sub || ' ''gift'', exists (select 1 from public.pro_gifts g where g.subscription_id = sub.id),
        ''manual_paid'', exists (select 1 from public.pro_payments mp
                              where mp.subscription_id = sub.id and mp.source = ''manual'' and mp.status = ''APPROVED''),');
  execute d;
end $$;

-- Salud: un pago por fuera que se anuló no es un pago fallido
do $$
declare
  d text := pg_get_functiondef('public.admin_health()'::regprocedure);
  v_old text := 'and pp.status in (''DECLINED'', ''ERROR'', ''VOIDED'')';
begin
  if position(v_old in d) = 0 then raise exception 'admin_health cambió'; end if;
  execute replace(d, v_old, v_old || ' and pp.source = ''gateway''');
end $$;

-- El precio de las sedes extra sigue mirando solo los planes pagados en línea
do $$
declare
  d text := pg_get_functiondef('public.branch_slot_quote(text, text, integer)'::regprocedure);
  v_old text := 'join public.pro_payments pp on pp.subscription_id = s.id';
begin
  if position(v_old in d) = 0 then raise exception 'branch_slot_quote cambió'; end if;
  execute replace(d, v_old, v_old || ' and pp.source = ''gateway''');
end $$;
