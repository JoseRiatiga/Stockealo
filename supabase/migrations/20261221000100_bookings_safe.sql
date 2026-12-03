-- 0.18.14: reservas en línea
-- «Con quien esté libre»: la nube asigna en ese momento a alguien libre a esa hora.
-- Si no queda nadie, responde 'slot_taken'.
-- Misma firma: la app 0.18.13 publicada sigue funcionando.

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
  v_loose integer;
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

  -- Empleados de la sede que no tienen cita a esa hora (los que menos citas tienen ese día, primero)
  select count(*) into v_staff_count from public.staff st
   where st.business_id = v_store.business_id and st.is_active and st.branch_id is not distinct from v_branch;
  select coalesce(array_agg(st.id order by (
           select count(*) from public.appointments d
            where d.business_id = v_store.business_id and d.staff_id = st.id and d.status in ('PENDIENTE', 'CONFIRMADA')
              and d.starts_at >= date_trunc('day', p_starts_at) and d.starts_at < date_trunc('day', p_starts_at) + interval '1 day'),
         st.name), '{}')
    into v_free
    from public.staff st
   where st.business_id = v_store.business_id and st.is_active and st.branch_id is not distinct from v_branch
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

  insert into public.appointments (id, business_id, customer_name, customer_phone, service_ids, service_names,
    staff_id, starts_at, duration_min, status, source, notes, branch_id)
  values (v_id, v_store.business_id, v_name, left(trim(p_customer_phone), 30), p_service_ids::text, v_names,
    v_staff, p_starts_at, v_minutes, 'PENDIENTE', 'TIENDA',
    nullif(left(trim(coalesce(p_note, '')), 300), ''), v_branch);
  return jsonb_build_object('id', v_id, 'services', v_names, 'minutes', v_minutes, 'staff_id', v_staff);
end;
$$;
grant execute on function public.create_booking(text, text, text, jsonb, text, timestamp with time zone, text, text) to anon, authenticated;
