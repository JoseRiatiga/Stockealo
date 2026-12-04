-- 0.18.15: reglas de las reservas en línea (docs/plan-0.18.15.md, Fase 1).
--
-- • Ajustes del negocio en la tienda: anticipación mínima, días hacia adelante,
--   confirmar solo y el tiempo de la cita «Lo decido en el local».
-- • El horario de cada empleado (o el del negocio) manda en las horas que se ofrecen.
--   El horario puede traer un descanso: [inicio, fin, inicio_descanso, fin_descanso].
--   Las apps viejas leen solo los dos primeros números.
-- • Reserva sin servicio: el cliente aparta la hora y el servicio se acuerda en el local.
-- • «desde $X»: el precio más bajo de un servicio con precios por tipo.
--
-- Apps viejas: las firmas no cambian y lo nuevo es opcional. La anticipación, el límite
-- de días y el horario solo se exigen en las tiendas con booking_rules_on (se enciende al
-- guardar los ajustes desde la app 0.18.15). Las demás siguen como hasta hoy, para que la
-- tienda publicada no rechace horas que ella misma ofrece. Sin horario, no limita las horas.

alter table public.online_stores add column if not exists booking_lead_min integer not null default 60;
alter table public.online_stores add column if not exists booking_max_days integer not null default 30;
alter table public.online_stores add column if not exists booking_auto_confirm boolean not null default false;
alter table public.online_stores add column if not exists booking_open_min integer not null default 30;
alter table public.online_stores add column if not exists booking_rules_on boolean not null default false;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'online_stores_booking_rules_check') then
    alter table public.online_stores add constraint online_stores_booking_rules_check check (
      booking_lead_min between 0 and 10080
      and booking_max_days between 1 and 365
      and booking_open_min between 5 and 600);
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- ¿Una cita de [p_minutes] que empieza a [p_wall] (hora del negocio) cabe en el horario?
-- Sin horario (o ilegible) no limita.
create or replace function public._booking_fits(p_schedule text, p_wall timestamp, p_minutes integer)
returns boolean
language plpgsql
immutable
set search_path to ''
as $$
declare
  v jsonb;
  d jsonb;
  s integer;
  e integer;
begin
  if p_schedule is null or trim(p_schedule) = '' then
    return true;
  end if;
  v := p_schedule::jsonb;
  if jsonb_typeof(v) <> 'object' or v = '{}'::jsonb then
    return true;
  end if;
  d := v -> (extract(isodow from p_wall)::integer)::text;
  if d is null or jsonb_typeof(d) <> 'array' or jsonb_array_length(d) < 2 then
    return false;
  end if;
  s := extract(hour from p_wall)::integer * 60 + extract(minute from p_wall)::integer;
  e := s + p_minutes;
  if s < (d ->> 0)::integer or e > (d ->> 1)::integer then
    return false;
  end if;
  if jsonb_array_length(d) >= 4 and (d ->> 2)::integer < (d ->> 3)::integer
     and s < (d ->> 3)::integer and e > (d ->> 2)::integer then
    return false;
  end if;
  return true;
exception when others then
  return true;
end;
$$;
revoke all on function public._booking_fits(text, timestamp, integer) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Ajustes de reservas del negocio (dueño o administrador)
create or replace function public.get_my_store_booking(p_business_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_store public.online_stores;
begin
  if public.my_business_role(p_business_id) is null then
    raise exception 'not_member';
  end if;
  select * into v_store from public.online_stores where business_id = p_business_id;
  if not found then
    return null;
  end if;
  return jsonb_build_object(
    'lead_min', v_store.booking_lead_min, 'max_days', v_store.booking_max_days,
    'auto_confirm', v_store.booking_auto_confirm, 'open_min', v_store.booking_open_min);
end;
$$;
revoke all on function public.get_my_store_booking(text) from public, anon;
grant execute on function public.get_my_store_booking(text) to authenticated;

create or replace function public.save_my_store_booking(
  p_business_id text, p_lead_min integer, p_max_days integer, p_auto_confirm boolean, p_open_min integer)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
begin
  if coalesce(public.my_business_role(p_business_id), '') not in ('OWNER', 'ADMIN') then
    raise exception 'not_allowed';
  end if;
  update public.online_stores set
    booking_lead_min = least(greatest(coalesce(p_lead_min, booking_lead_min), 0), 10080),
    booking_max_days = least(greatest(coalesce(p_max_days, booking_max_days), 1), 365),
    booking_auto_confirm = coalesce(p_auto_confirm, booking_auto_confirm),
    booking_open_min = least(greatest(coalesce(p_open_min, booking_open_min), 5), 600),
    booking_rules_on = true,
    updated_at = now()
  where business_id = p_business_id;
  if not found then
    raise exception 'store_not_found';
  end if;
  return public.get_my_store_booking(p_business_id);
end;
$$;
revoke all on function public.save_my_store_booking(text, integer, integer, boolean, integer) from public, anon;
grant execute on function public.save_my_store_booking(text, integer, integer, boolean, integer) to authenticated;

-- ---------------------------------------------------------------------------
-- Lo que ve quien reserva: ahora con el horario de cada empleado, los ajustes y «desde»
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
    'rules', jsonb_build_object('on', v_store.booking_rules_on,
      'lead_min', v_store.booking_lead_min, 'max_days', v_store.booking_max_days,
      'auto_confirm', v_store.booking_auto_confirm, 'open_min', v_store.booking_open_min),
    'services', coalesce((
      select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'price', coalesce(bp.price, s.price),
          'from_price', (select min((t.value #>> '{}')::numeric)
                           from jsonb_each(case
                             when jsonb_typeof(bp.prices) = 'object' and bp.prices <> '{}'::jsonb then bp.prices
                             when jsonb_typeof(s.prices) = 'object' then s.prices
                             else '{}'::jsonb end) t
                          where jsonb_typeof(t.value) = 'number'),
          'duration_min', coalesce(s.duration_min, 30))
        order by s.name)
      from public.services s
      left join public.branch_prices bp on v_branch is not null and bp.branch_id = v_branch and bp.item_id = s.id
      where s.business_id = v_store.business_id and s.is_active and coalesce(bp.is_offered, true)
    ), '[]'::jsonb),
    'staff', coalesce((
      select jsonb_agg(jsonb_build_object('id', st.id, 'name', st.name, 'schedule', nullif(trim(coalesce(st.schedule, '')), ''))
        order by st.name)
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

-- ---------------------------------------------------------------------------
-- Pedir una cita. Misma firma que la 0.18.14.
create or replace function public.create_booking(
  p_slug text, p_customer_name text, p_customer_phone text, p_service_ids jsonb,
  p_staff_id text, p_starts_at timestamp with time zone, p_note text, p_branch_id text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_store public.online_stores;
  v_name text := left(trim(coalesce(p_customer_name, '')), 80);
  v_branch text := nullif(trim(coalesce(p_branch_id, '')), '');
  v_staff text := nullif(trim(coalesce(p_staff_id, '')), '');
  v_names text;
  v_minutes integer;
  v_wanted integer;
  v_id text := gen_random_uuid()::text;
  v_end timestamptz;
  v_free text[];
  v_staff_count integer;
  v_fit_count integer;
  v_loose integer;
  v_wall timestamp;
  v_bsched text;
  v_status text;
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
  if v_store.booking_rules_on then
    if p_starts_at < now() + make_interval(mins => v_store.booking_lead_min) then raise exception 'too_soon'; end if;
    -- El límite es por día del negocio (como lo muestra la tienda): se puede todo el último día
    if (p_starts_at at time zone public.business_time_zone(v_store.business_id))::date
       > (now() at time zone public.business_time_zone(v_store.business_id))::date + v_store.booking_max_days then
      raise exception 'too_far';
    end if;
  end if;
  if p_service_ids is null or jsonb_typeof(p_service_ids) <> 'array' then
    raise exception 'services_required';
  end if;

  if jsonb_array_length(p_service_ids) = 0 then
    -- «Lo decido en el local»: el tiempo lo pone el negocio
    v_names := null;
    v_minutes := v_store.booking_open_min;
  else
    select count(distinct x) into v_wanted from jsonb_array_elements_text(p_service_ids) x;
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
  end if;
  if v_staff is not null and not exists (
    select 1 from public.staff where id = v_staff and business_id = v_store.business_id and is_active
      and branch_id is not distinct from v_branch) then
    raise exception 'staff_not_found';
  end if;

  perform public._store_rate_check('booking', v_store.business_id, p_customer_phone);

  -- Una reserva a la vez por negocio: la primera gana
  perform pg_advisory_xact_lock(hashtext('booking:' || v_store.business_id));
  v_minutes := least(greatest(v_minutes, 5), 600);
  v_end := p_starts_at + make_interval(mins => v_minutes);
  v_wall := p_starts_at at time zone public.business_time_zone(v_store.business_id);
  -- Sin las reglas encendidas, el horario no limita (como hasta hoy)
  if v_store.booking_rules_on then
    select services_schedule into v_bsched from public.businesses where id = v_store.business_id;
  end if;

  -- Empleados de la sede; los que trabajan a esa hora (su horario o el del negocio)
  select count(*),
         count(*) filter (where public._booking_fits(case when v_store.booking_rules_on then coalesce(nullif(trim(coalesce(st.schedule, '')), ''), v_bsched) end, v_wall, v_minutes)
                            and (v_staff is null or st.id = v_staff))
    into v_staff_count, v_fit_count
    from public.staff st
   where st.business_id = v_store.business_id and st.is_active and st.branch_id is not distinct from v_branch;
  if v_staff_count = 0 then
    if not public._booking_fits(v_bsched, v_wall, v_minutes) then raise exception 'outside_hours'; end if;
  elsif v_fit_count = 0 then
    raise exception 'outside_hours';
  end if;

  -- Los que trabajan a esa hora y no tienen cita (los que menos citas tienen ese día, primero)
  select coalesce(array_agg(st.id order by (
           select count(*) from public.appointments d
            where d.business_id = v_store.business_id and d.staff_id = st.id and d.status in ('PENDIENTE', 'CONFIRMADA')
              and d.starts_at >= date_trunc('day', p_starts_at) and d.starts_at < date_trunc('day', p_starts_at) + interval '1 day'),
         st.name), '{}')
    into v_free
    from public.staff st
   where st.business_id = v_store.business_id and st.is_active and st.branch_id is not distinct from v_branch
     and public._booking_fits(case when v_store.booking_rules_on then coalesce(nullif(trim(coalesce(st.schedule, '')), ''), v_bsched) end, v_wall, v_minutes)
     and not exists (
       select 1 from public.appointments a
        where a.business_id = v_store.business_id and a.staff_id = st.id and a.status in ('PENDIENTE', 'CONFIRMADA')
          and a.starts_at < v_end and a.starts_at + make_interval(mins => a.duration_min) > p_starts_at);
  -- Citas sin empleado a esa hora: cada una ocupa a alguien de los libres
  select count(*) into v_loose from public.appointments a
   where a.business_id = v_store.business_id and a.staff_id is null and a.branch_id is not distinct from v_branch
     and a.status in ('PENDIENTE', 'CONFIRMADA')
     and a.starts_at < v_end and a.starts_at + make_interval(mins => a.duration_min) > p_starts_at;

  if v_staff is not null then
    if not (v_staff = any(v_free)) or cardinality(v_free) - 1 < v_loose then
      raise exception 'slot_taken';
    end if;
  elsif v_staff_count = 0 then
    -- Sin empleados: una cita a la vez
    if v_loose > 0 then raise exception 'slot_taken'; end if;
  else
    if cardinality(v_free) <= v_loose then raise exception 'slot_taken'; end if;
    v_staff := v_free[1];
  end if;

  v_status := case when v_store.booking_auto_confirm then 'CONFIRMADA' else 'PENDIENTE' end;
  insert into public.appointments (id, business_id, customer_name, customer_phone, service_ids, service_names,
    staff_id, starts_at, duration_min, status, source, notes, branch_id)
  values (v_id, v_store.business_id, v_name, left(trim(p_customer_phone), 30), p_service_ids::text, v_names,
    v_staff, p_starts_at, v_minutes, v_status, 'TIENDA',
    nullif(left(trim(coalesce(p_note, '')), 300), ''), v_branch);
  return jsonb_build_object('id', v_id, 'services', v_names, 'minutes', v_minutes, 'staff_id', v_staff,
    'status', v_status);
end;
$$;
grant execute on function public.create_booking(text, text, text, jsonb, text, timestamp with time zone, text, text) to anon, authenticated;

notify pgrst, 'reload schema';
