-- 0.18.13: Servicios por sede (docs/plan-0.18.13.md).
--
-- Regla de siempre: branch_id vacío = Principal. Nada de lo que existe cambia: todo lo
-- de Servicios que ya hay queda en la Principal.
--
-- Apps viejas: desde la 0.18.0 la app manda «x-stockealo-branches: 1». La 0.18.13 manda
-- «2» (mismo nombre: los CORS de las funciones no cambian). Solo una app que manda «2»
-- ve y toca lo de Servicios de las sedes extra; una 0.18.12 sigue en la Principal sin
-- ver los trabajos de Norte mezclados en su tablero.

-- ---------------------------------------------------------------------------
-- La señal: «1» o «2» sabe de sedes; solo «2» sabe de Servicios por sede
create or replace function public.client_knows_branches()
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce((nullif(current_setting('request.headers', true), '')::json ->> 'x-stockealo-branches'), '') in ('1', '2');
$$;

create or replace function public.client_knows_service_branches()
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce((nullif(current_setting('request.headers', true), '')::json ->> 'x-stockealo-branches'), '') = '2';
$$;

-- ---------------------------------------------------------------------------
-- Sede en las tablas de Servicios (null = Principal)
alter table public.work_orders add column if not exists branch_id text references public.branches(id);
alter table public.staff_attendance add column if not exists branch_id text references public.branches(id);
alter table public.commissions add column if not exists branch_id text references public.branches(id);
alter table public.staff_payouts add column if not exists branch_id text references public.branches(id);
alter table public.appointments add column if not exists branch_id text references public.branches(id);
alter table public.staff add column if not exists branch_id text references public.branches(id) on delete set null;

create index if not exists idx_work_orders_branch on public.work_orders (branch_id) where branch_id is not null;
create index if not exists idx_staff_attendance_branch on public.staff_attendance (branch_id) where branch_id is not null;
create index if not exists idx_commissions_branch on public.commissions (branch_id) where branch_id is not null;
create index if not exists idx_staff_payouts_branch on public.staff_payouts (branch_id) where branch_id is not null;
create index if not exists idx_appointments_branch on public.appointments (branch_id) where branch_id is not null;
create index if not exists idx_staff_branch on public.staff (branch_id) where branch_id is not null;

-- La app vieja no ve ni toca lo de Servicios de otras sedes, y nadie pone una sede de
-- otro negocio (restrictiva: se suma a las de hoy)
do $$
declare t text;
begin
  foreach t in array array['work_orders', 'staff_attendance', 'commissions', 'staff_payouts', 'appointments', 'staff'] loop
    execute format('drop policy if exists %I on public.%I', t || '_branch_visible', t);
    execute format(
      'create policy %I on public.%I as restrictive for all using (branch_id is null or public.client_knows_service_branches()) '
      'with check (branch_id is null or (public.client_knows_service_branches() and exists ('
      'select 1 from public.branches b where b.id = %I.branch_id and b.business_id = %I.business_id)))',
      t || '_branch_visible', t, t, t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Precios por sede de los servicios: precio por tipo de vehículo y «no se ofrece».
-- price se sigue llenando siempre (la 0.18.12 lo lee como número).
alter table public.branch_prices add column if not exists prices jsonb;
alter table public.branch_prices add column if not exists is_offered boolean not null default true;

-- ---------------------------------------------------------------------------
-- Reservas en línea con sede (opcional; sin sede = Principal). Una sola versión de cada
-- función: la tienda que no manda la sede sigue funcionando.
drop function if exists public.get_public_booking(text, timestamptz, timestamptz);
create or replace function public.get_public_booking(p_slug text, p_from timestamptz, p_to timestamptz, p_branch_id text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_store public.online_stores;
  v_business public.businesses;
  v_branch text := nullif(trim(coalesce(p_branch_id, '')), '');
begin
  select * into v_store from public.online_stores where slug = lower(trim(coalesce(p_slug, '')));
  if not found or not v_store.enabled then
    return null;
  end if;
  select * into v_business from public.businesses where id = v_store.business_id;
  if not found or coalesce(v_business.is_deleted, 0) = 1
     or not coalesce((public.business_pro_until(v_store.business_id) ->> 'services')::boolean, false) then
    return null;
  end if;
  if v_branch is not null and not exists (
    select 1 from public.branches b where b.id = v_branch and b.business_id = v_store.business_id and b.status = 'ACTIVE') then
    return null;
  end if;
  return jsonb_build_object(
    'schedule', v_business.services_schedule, 'time_zone', public.business_time_zone(v_store.business_id),
    'branch_id', v_branch,
    'services', coalesce((
      select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'price', coalesce(bp.price, s.price),
          'duration_min', coalesce(s.duration_min, 30))
        order by s.name)
      from public.services s
      left join public.branch_prices bp on v_branch is not null and bp.branch_id = v_branch and bp.item_id = s.id
      where s.business_id = v_store.business_id and s.is_active and coalesce(bp.is_offered, true)
    ), '[]'::jsonb),
    'staff', coalesce((
      select jsonb_agg(jsonb_build_object('id', st.id, 'name', st.name) order by st.name)
      from public.staff st
      where st.business_id = v_store.business_id and st.is_active and st.branch_id is not distinct from v_branch
    ), '[]'::jsonb),
    -- Solo las horas ocupadas de la sede (sin nombres de clientes)
    'busy', coalesce((
      select jsonb_agg(jsonb_build_object(
        'staff_id', a.staff_id, 'starts_at', a.starts_at,
        'ends_at', a.starts_at + make_interval(mins => a.duration_min)))
      from public.appointments a
      where a.business_id = v_store.business_id and a.status in ('PENDIENTE', 'CONFIRMADA')
        and a.branch_id is not distinct from v_branch
        and a.starts_at < p_to and a.starts_at + make_interval(mins => a.duration_min) > p_from
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.get_public_booking(text, timestamptz, timestamptz, text) from public;
grant execute on function public.get_public_booking(text, timestamptz, timestamptz, text) to anon, authenticated;

drop function if exists public.create_booking(text, text, text, jsonb, text, timestamptz, text);
create or replace function public.create_booking(
  p_slug text, p_customer_name text, p_customer_phone text, p_service_ids jsonb,
  p_staff_id text, p_starts_at timestamptz, p_note text, p_branch_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_store public.online_stores;
  v_name text := left(trim(coalesce(p_customer_name, '')), 80);
  v_branch text := nullif(trim(coalesce(p_branch_id, '')), '');
  v_names text;
  v_minutes integer;
  v_wanted integer;
  v_id text := gen_random_uuid()::text;
begin
  select * into v_store from public.online_stores where slug = lower(trim(coalesce(p_slug, '')));
  if not found or not v_store.enabled
     or not coalesce((public.business_pro_until(v_store.business_id) ->> 'services')::boolean, false) then
    raise exception 'store_not_found';
  end if;
  if v_branch is not null and not exists (
    select 1 from public.branches b where b.id = v_branch and b.business_id = v_store.business_id and b.status = 'ACTIVE') then
    raise exception 'branch_not_found';
  end if;
  if v_name = '' then raise exception 'name_required'; end if;
  if coalesce(trim(p_customer_phone), '') = '' then raise exception 'phone_required'; end if;
  if p_starts_at < now() then raise exception 'past_time'; end if;
  if jsonb_typeof(p_service_ids) <> 'array' or jsonb_array_length(p_service_ids) = 0 then
    raise exception 'services_required';
  end if;
  select count(distinct x) into v_wanted from jsonb_array_elements_text(p_service_ids) x;
  -- Solo servicios activos que la sede ofrece; si alguno no, la reserva no sigue
  select string_agg(s.name, ', ' order by s.name), sum(coalesce(s.duration_min, 30))
    into v_names, v_minutes
  from public.services s
  left join public.branch_prices bp on v_branch is not null and bp.branch_id = v_branch and bp.item_id = s.id
  where s.business_id = v_store.business_id and s.is_active and coalesce(bp.is_offered, true)
    and s.id in (select jsonb_array_elements_text(p_service_ids));
  if v_names is null or (select count(*) from public.services s
      left join public.branch_prices bp on v_branch is not null and bp.branch_id = v_branch and bp.item_id = s.id
      where s.business_id = v_store.business_id and s.is_active and coalesce(bp.is_offered, true)
        and s.id in (select jsonb_array_elements_text(p_service_ids))) <> v_wanted then
    raise exception 'services_required';
  end if;
  if p_staff_id is not null and not exists (
    select 1 from public.staff where id = p_staff_id and business_id = v_store.business_id and is_active
      and branch_id is not distinct from v_branch) then
    raise exception 'staff_not_found';
  end if;
  -- Dos personas no pueden pedir la misma hora con el mismo empleado
  perform pg_advisory_xact_lock(hashtext('booking:' || v_store.business_id));
  if p_staff_id is not null and exists (
    select 1 from public.appointments a
    where a.business_id = v_store.business_id and a.staff_id = p_staff_id and a.status in ('PENDIENTE', 'CONFIRMADA')
      and a.starts_at < p_starts_at + make_interval(mins => v_minutes)
      and a.starts_at + make_interval(mins => a.duration_min) > p_starts_at) then
    raise exception 'slot_taken';
  end if;
  insert into public.appointments (id, business_id, customer_name, customer_phone, service_ids, service_names,
    staff_id, starts_at, duration_min, status, source, notes, branch_id)
  values (v_id, v_store.business_id, v_name, left(trim(p_customer_phone), 30), p_service_ids::text, v_names,
    p_staff_id, p_starts_at, least(greatest(v_minutes, 5), 600), 'PENDIENTE', 'TIENDA',
    nullif(left(trim(coalesce(p_note, '')), 300), ''), v_branch);
  return jsonb_build_object('id', v_id, 'services', v_names, 'minutes', v_minutes);
end;
$$;

revoke all on function public.create_booking(text, text, text, jsonb, text, timestamptz, text, text) from public;
grant execute on function public.create_booking(text, text, text, jsonb, text, timestamptz, text, text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Cerrar una sede: no con trabajos sin entregar; sus personas de Servicios pasan a la
-- sede de destino, como las cuentas del equipo. (Se cambia la función de hoy en su lugar.)
do $$
declare d text;
begin
  d := pg_get_functiondef('public.close_branch(text,text)'::regprocedure);
  if position('raise exception ''cash_open'';' in d) = 0
     or position('update public.business_members set branch_id = p_target_branch_id where branch_id = p_branch_id;' in d) = 0 then
    raise exception 'close_branch cambió';
  end if;
  if position('orders_open' in d) = 0 then
    d := replace(d, 'raise exception ''cash_open'';
  end if;',
      'raise exception ''cash_open'';
  end if;
  if exists (select 1 from public.work_orders where branch_id = p_branch_id and status not in (''ENTREGADA'', ''CANCELADA'')) then
    raise exception ''orders_open'';
  end if;');
    d := replace(d, 'update public.business_members set branch_id = p_target_branch_id where branch_id = p_branch_id;',
      'update public.business_members set branch_id = p_target_branch_id where branch_id = p_branch_id;
  update public.staff set branch_id = p_target_branch_id, updated_at = now() where branch_id = p_branch_id;');
    execute d;
  end if;
end $$;
