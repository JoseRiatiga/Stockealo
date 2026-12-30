-- 0.18.34: el cliente del lavadero mira cómo va su vehículo con su propio enlace.
-- La página solo recibe la placa, los servicios y su estado: ni nombre, ni teléfono, ni valores.

-- Las horas aproximadas las calcula la app (la misma cuenta de Servicios › Hoy) y las deja
-- aquí, una fila por sede. No cambia los trabajos ni avisa a los otros equipos.
create table if not exists public.service_live_times (
  business_id text not null references public.businesses(id) on delete cascade,
  branch_key text not null default '',
  times jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (business_id, branch_key)
);
alter table public.service_live_times enable row level security;
revoke all on public.service_live_times from public, anon, authenticated;

-- Una hora del reloj del negocio guardada como texto; null si no se entiende
create or replace function public._wall_ts(p text)
returns timestamp
language plpgsql
immutable
set search_path to ''
as $$
begin
  return left(p, 19)::timestamp;
exception when others then
  return null;
end;
$$;
revoke execute on function public._wall_ts(text) from public, anon, authenticated;

-- El negocio puede mostrar sus trabajos a los clientes: lavadero con Pro Servicios
create or replace function public._service_public_ok(p_business_id text)
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select exists (
    select 1 from public.businesses b
    where b.id = p_business_id and coalesce(b.is_deleted, 0) = 0
      and coalesce(b.services_enabled, false) and b.service_type = 'LAVADERO'
  ) and coalesce((public.business_pro_until(p_business_id) ->> 'services')::boolean, false);
$$;
revoke execute on function public._service_public_ok(text) from public, anon, authenticated;

create or replace function public.publish_service_times(p_business_id text, p_branch_id text, p_times jsonb)
returns void
language plpgsql
security definer
set search_path to ''
as $$
begin
  if public.my_business_role(p_business_id) is null then raise exception 'not_member'; end if;
  if not public._service_public_ok(p_business_id) then return; end if;
  if p_branch_id is not null and not exists (
    select 1 from public.branches b where b.id = p_branch_id and b.business_id = p_business_id) then
    raise exception 'branch_not_found';
  end if;
  if jsonb_typeof(p_times) is distinct from 'object' or length(p_times::text) > 60000 then
    raise exception 'invalid_times';
  end if;
  insert into public.service_live_times (business_id, branch_key, times, updated_at)
  values (p_business_id, coalesce(p_branch_id, ''), p_times, now())
  on conflict (business_id, branch_key) do update set times = excluded.times, updated_at = now();
end;
$$;
revoke execute on function public.publish_service_times(text, text, jsonb) from public, anon;
grant execute on function public.publish_service_times(text, text, jsonb) to authenticated;

-- Lo que se puede mostrar de un trabajo. Todas las horas son del reloj del negocio.
create or replace function public._service_public_row(o public.work_orders, p_times jsonb, p_now timestamp)
returns jsonb
language sql
stable
security definer
set search_path to ''
as $$
  select jsonb_build_object(
    'plate', nullif(o.plate, ''),
    'number', o.number,
    'kind', o.vehicle_kind,
    'status', o.status,
    'received', to_char(o.created_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS'),
    'started', to_char(public._wall_ts(o.status_times ->> 'PROCESO'), 'YYYY-MM-DD"T"HH24:MI:SS'),
    'ready', to_char(public._wall_ts(o.status_times ->> 'LISTA'), 'YYYY-MM-DD"T"HH24:MI:SS'),
    'start_at', to_char(public._wall_ts(p_times -> o.id ->> 's'), 'YYYY-MM-DD"T"HH24:MI:SS'),
    'from', to_char(public._wall_ts(p_times -> o.id ->> 'f'), 'YYYY-MM-DD"T"HH24:MI:SS'),
    'to', to_char(public._wall_ts(p_times -> o.id ->> 't'), 'YYYY-MM-DD"T"HH24:MI:SS'),
    -- Se pasó de su hora: la página lo dice en vez de mostrar una hora vencida
    'late', o.status = 'PROCESO' and (p_times -> o.id ->> 'l' = '1' or public._wall_ts(p_times -> o.id ->> 't') + interval '5 minutes' < p_now) is true,
    -- El mismo turno que ve el negocio: los que llegaron antes y todavía tienen algo por empezar
    'turn', case when o.status = 'ESPERA' then 1 + (
      select count(*) from public.work_orders w
       where w.business_id = o.business_id and w.branch_id is not distinct from o.branch_id
         and w.status in ('ESPERA', 'PROCESO') and w.id <> o.id and w.created_at < o.created_at
         and exists (select 1 from jsonb_array_elements(w.lines) l where coalesce(l ->> 'status', 'PENDIENTE') = 'PENDIENTE')) end
  );
$$;
revoke execute on function public._service_public_row(public.work_orders, jsonb, timestamp) from public, anon, authenticated;

create or replace function public.get_service_tracking(p_order_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  o public.work_orders;
  v_gone constant jsonb := jsonb_build_object('found', false);
  v_now timestamp;
  v_closed timestamp;
  v_times jsonb;
begin
  select * into o from public.work_orders w where w.id = p_order_id;
  if not found or o.status = 'CANCELADA' or not public._service_public_ok(o.business_id) then return v_gone; end if;
  v_now := public.business_wall_now(o.business_id) at time zone 'UTC';
  if o.status = 'ENTREGADA' then
    -- Se vence 5 minutos después de entregar
    v_closed := coalesce(public._wall_ts(o.status_times ->> 'ENTREGADA'), o.updated_at at time zone 'UTC');
    if v_closed + interval '5 minutes' < v_now then return v_gone; end if;
  elsif (o.created_at at time zone 'UTC')::date < v_now::date and (o.created_at at time zone 'UTC') + interval '12 hours' < v_now then
    -- Lo que quedó olvidado se vence al otro día
    return v_gone;
  end if;
  select t.times into v_times from public.service_live_times t
   where t.business_id = o.business_id and t.branch_key = coalesce(o.branch_id, '');
  return public._service_public_row(o, coalesce(v_times, '{}'::jsonb), v_now) || jsonb_build_object(
    'found', true,
    'now', to_char(v_now, 'YYYY-MM-DD"T"HH24:MI:SS'),
    'business', (select b.name from public.businesses b where b.id = o.business_id),
    'country', (select b.country from public.businesses b where b.id = o.business_id),
    'whatsapp', (select nullif(s.whatsapp, '') from public.online_stores s where s.business_id = o.business_id and s.enabled limit 1),
    'services', (select coalesce(jsonb_agg(jsonb_build_object('name', l ->> 'name', 'status', coalesce(l ->> 'status', 'PENDIENTE')) order by n), '[]'::jsonb)
                   from jsonb_array_elements(o.lines) with ordinality x(l, n)));
end;
$$;
revoke execute on function public.get_service_tracking(text) from public;
grant execute on function public.get_service_tracking(text) to anon, authenticated;
