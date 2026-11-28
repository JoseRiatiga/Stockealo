-- 0.18.9: estado de los errores del panel (docs/plan-0.18.9.md, punto 5).
-- Pedido del dueño (28 nov): un error ya corregido seguía en Panel › Errores y
-- parecía que todavía existía. Cada error (por su huella) tiene ahora un estado:
-- NUEVO, REVISAR (pendiente de revisar), EN_PROCESO o CORREGIDO (con la versión).
-- Si uno CORREGIDO vuelve a llegar desde esa versión o una más nueva, el panel lo
-- muestra como «Volvió a pasar».

create table if not exists public.app_error_status (
  fingerprint text primary key,
  status text not null check (status in ('NUEVO', 'REVISAR', 'EN_PROCESO', 'CORREGIDO')),
  fixed_in text check (fixed_in is null or fixed_in ~ '^\d+\.\d+\.\d+$'),
  updated_at timestamptz not null default now(),
  updated_by text
);

-- Solo por las funciones del panel (con su permiso de administrador)
alter table public.app_error_status enable row level security;
revoke all on public.app_error_status from anon, authenticated;

-- «0.18.2+62» → {0,18,2}; null si no tiene esa forma
create or replace function public._version_parts(p_version text)
returns int[]
language sql
immutable
set search_path = ''
as $$
  select case when split_part(coalesce(p_version, ''), '+', 1) ~ '^\d+\.\d+\.\d+$'
              then string_to_array(split_part(p_version, '+', 1), '.')::int[] end;
$$;

-- La misma lista de antes, con el estado de cada error
create or replace function public.admin_error_groups(p_days integer default 7)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
begin
  perform public.admin_require('VIEWER');
  return coalesce((
    select jsonb_agg(g order by (g ->> 'count')::int desc, g ->> 'last_at' desc)
    from (
      select jsonb_build_object(
        'fingerprint', e.fingerprint,
        'message', (array_agg(e.message order by e.created_at desc))[1],
        'count', count(*),
        'last_at', max(e.created_at),
        'versions', (select jsonb_agg(distinct x.version) from public.app_errors x where x.fingerprint = e.fingerprint and x.created_at > now() - make_interval(days => greatest(p_days, 1))),
        'platforms', (select jsonb_agg(distinct x.platform) from public.app_errors x where x.fingerprint = e.fingerprint and x.created_at > now() - make_interval(days => greatest(p_days, 1))),
        'apps', (select jsonb_agg(distinct x.app) from public.app_errors x where x.fingerprint = e.fingerprint and x.created_at > now() - make_interval(days => greatest(p_days, 1))),
        'stack', (array_agg(e.stack order by e.created_at desc))[1],
        'status', coalesce(s.status, 'NUEVO'),
        'fixed_in', s.fixed_in,
        'status_at', s.updated_at,
        -- Corregido, pero volvió a llegar desde esa versión o una más nueva
        'reopened', s.status = 'CORREGIDO' and exists (
          select 1 from public.app_errors x
           where x.fingerprint = e.fingerprint
             and x.created_at > s.updated_at
             and public._version_parts(x.version) is not null
             and (s.fixed_in is null or public._version_parts(x.version) >= public._version_parts(s.fixed_in)))
      ) g
      from public.app_errors e
      left join public.app_error_status s on s.fingerprint = e.fingerprint
      where e.created_at > now() - make_interval(days => greatest(least(p_days, 90), 1))
      group by e.fingerprint, s.status, s.fixed_in, s.updated_at
      order by count(*) desc limit 100
    ) t
  ), '[]'::jsonb);
end; $function$;

-- Cambiar el estado de un error (Soporte o Dueño del panel); queda en admin_actions
create or replace function public.admin_set_error_status(p_fingerprint text, p_status text, p_fixed_in text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.admin_require('SUPPORT', 'error_status',
    jsonb_build_object('fingerprint', p_fingerprint, 'status', p_status, 'fixed_in', p_fixed_in));
  if p_status not in ('NUEVO', 'REVISAR', 'EN_PROCESO', 'CORREGIDO') then
    raise exception 'invalid_status';
  end if;
  insert into public.app_error_status (fingerprint, status, fixed_in, updated_at, updated_by)
  values (p_fingerprint, p_status, case when p_status = 'CORREGIDO' then nullif(trim(p_fixed_in), '') end,
          now(), lower(auth.jwt() ->> 'email'))
  on conflict (fingerprint) do update
    set status = excluded.status, fixed_in = excluded.fixed_in,
        updated_at = excluded.updated_at, updated_by = excluded.updated_by;
end;
$$;

revoke all on function public.admin_set_error_status(text, text, text) from public, anon;
grant execute on function public.admin_set_error_status(text, text, text) to authenticated;

-- Los dos errores del 24 nov quedaron arreglados en la 0.18.8
insert into public.app_error_status (fingerprint, status, fixed_in, updated_by)
values ('4331ee2c', 'CORREGIDO', '0.18.8', 'migración 0.18.9'),
       ('617112b1', 'CORREGIDO', '0.18.8', 'migración 0.18.9')
on conflict (fingerprint) do nothing;
