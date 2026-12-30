-- 0.18.34: el televisor del lavadero. El televisor muestra un código corto y un encargado lo
-- escribe en la app; desde ahí muestra los trabajos de esa sede hasta que lo desconecten.
create table if not exists public.service_screens (
  id uuid primary key default gen_random_uuid(),
  screen_key text not null unique,
  code text,
  code_at timestamptz,
  business_id text references public.businesses(id) on delete cascade,
  branch_id text,
  linked_at timestamptz,
  seen_at timestamptz not null default now()
);
create unique index if not exists service_screens_code_idx on public.service_screens (code) where code is not null;
create index if not exists service_screens_business_idx on public.service_screens (business_id);
alter table public.service_screens enable row level security;
revoke all on public.service_screens from public, anon, authenticated;

-- Lo que muestra un televisor, o el código para conectarlo
create or replace function public.get_service_screen(p_key text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  s public.service_screens;
  v_code text;
  v_now timestamp;
  v_times jsonb;
begin
  if p_key is null or p_key !~ '^[A-Za-z0-9_-]{32,64}$' then raise exception 'invalid_screen'; end if;
  select * into s from public.service_screens where screen_key = p_key;

  if s.business_id is null then
    if s.code is not null and s.code_at > now() - interval '30 minutes' then
      return jsonb_build_object('linked', false, 'code', s.code);
    end if;
    delete from public.service_screens where business_id is null and code_at < now() - interval '1 day';
    if (select count(*) from public.service_screens where business_id is null) > 5000 then raise exception 'try_later'; end if;
    for i in 1..8 loop
      v_code := lpad(floor(random() * 1000000)::int::text, 6, '0');
      begin
        insert into public.service_screens (screen_key, code, code_at) values (p_key, v_code, now())
        on conflict (screen_key) do update set code = excluded.code, code_at = now()
          where public.service_screens.business_id is null;
        return jsonb_build_object('linked', false, 'code', v_code);
      exception when unique_violation then
        null; -- ese código ya lo tiene otro televisor: se prueba con otro
      end;
    end loop;
    raise exception 'try_later';
  end if;

  if s.seen_at < now() - interval '5 minutes' then
    update public.service_screens set seen_at = now() where id = s.id;
  end if;
  if not public._service_public_ok(s.business_id) then
    return jsonb_build_object('linked', true, 'active', false);
  end if;
  v_now := public.business_wall_now(s.business_id) at time zone 'UTC';
  select t.times into v_times from public.service_live_times t
   where t.business_id = s.business_id and t.branch_key = coalesce(s.branch_id, '');
  v_times := coalesce(v_times, '{}'::jsonb);
  return jsonb_build_object(
    'linked', true, 'active', true,
    'now', to_char(v_now, 'YYYY-MM-DD"T"HH24:MI:SS'),
    'business', (select b.name from public.businesses b where b.id = s.business_id),
    'orders', (
      select coalesce(jsonb_agg(public._service_public_row(w, v_times, v_now) || jsonb_build_object('key', md5(w.id)) order by w.created_at), '[]'::jsonb)
      from (
        select * from public.work_orders o
        where o.business_id = s.business_id and o.branch_id is not distinct from s.branch_id
          and o.status in ('ESPERA', 'PROCESO', 'LISTA')
          and ((o.created_at at time zone 'UTC')::date = v_now::date or (o.created_at at time zone 'UTC') + interval '12 hours' > v_now)
        order by o.created_at limit 80
      ) w));
end;
$$;
revoke execute on function public.get_service_screen(text) from public;
grant execute on function public.get_service_screen(text) to anon, authenticated;

create or replace function public.link_service_screen(p_business_id text, p_branch_id text, p_code text)
returns void
language plpgsql
security definer
set search_path to ''
as $$
begin
  if not public.has_permission(p_business_id, 'servicesSetup') then raise exception 'perm_denied:servicesSetup'; end if;
  if not public._service_public_ok(p_business_id) then raise exception 'pro_required'; end if;
  if p_branch_id is not null and not exists (
    select 1 from public.branches b where b.id = p_branch_id and b.business_id = p_business_id and b.status = 'ACTIVE') then
    raise exception 'branch_not_found';
  end if;
  if (select count(*) from public.service_screens where business_id = p_business_id) >= 10 then raise exception 'too_many_screens'; end if;
  update public.service_screens
     set business_id = p_business_id, branch_id = p_branch_id, linked_at = now(), seen_at = now(), code = null, code_at = null
   where business_id is null and code = trim(coalesce(p_code, '')) and code_at > now() - interval '30 minutes';
  if not found then raise exception 'code_not_found'; end if;
end;
$$;
revoke execute on function public.link_service_screen(text, text, text) from public, anon;
grant execute on function public.link_service_screen(text, text, text) to authenticated;

create or replace function public.list_service_screens(p_business_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  if not public.has_permission(p_business_id, 'servicesSetup') then raise exception 'perm_denied:servicesSetup'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'branch_id', s.branch_id, 'linked_at', s.linked_at,
            'on', s.seen_at > now() - interval '11 minutes') order by s.linked_at), '[]'::jsonb)
          from public.service_screens s where s.business_id = p_business_id);
end;
$$;
revoke execute on function public.list_service_screens(text) from public, anon;
grant execute on function public.list_service_screens(text) to authenticated;

create or replace function public.unlink_service_screen(p_business_id text, p_id uuid)
returns void
language plpgsql
security definer
set search_path to ''
as $$
begin
  if not public.has_permission(p_business_id, 'servicesSetup') then raise exception 'perm_denied:servicesSetup'; end if;
  delete from public.service_screens where id = p_id and business_id = p_business_id;
end;
$$;
revoke execute on function public.unlink_service_screen(text, uuid) from public, anon;
grant execute on function public.unlink_service_screen(text, uuid) to authenticated;
