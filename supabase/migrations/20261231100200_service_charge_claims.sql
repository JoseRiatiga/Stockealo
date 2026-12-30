-- 0.18.34: antes de cobrar un trabajo, el equipo lo aparta un momento. Si otro equipo ya lo
-- cobró o lo está cobrando, la app lo dice. No rechaza ventas ya hechas ni cambia las guardadas.
create table if not exists public.service_charge_claims (
  work_order_id text primary key,
  business_id text not null references public.businesses(id) on delete cascade,
  claim text not null,
  at timestamptz not null default now()
);
create index if not exists service_charge_claims_business_idx on public.service_charge_claims (business_id);
alter table public.service_charge_claims enable row level security;
revoke all on public.service_charge_claims from public, anon, authenticated;

create index if not exists sales_work_order_idx on public.sales (work_order_id) where work_order_id is not null;

-- 'ok': lo puede cobrar. 'busy': otro equipo lo está cobrando. 'charged': ya se cobró, con sus ventas
create or replace function public.claim_service_charge(p_business_id text, p_order_id text, p_claim text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_sales jsonb;
  v_claim text;
begin
  if not public.has_permission(p_business_id, 'servicesCharge') then raise exception 'perm_denied:servicesCharge'; end if;
  if coalesce(p_order_id, '') = '' or coalesce(p_claim, '') = '' or length(p_claim) > 64 or length(p_order_id) > 64 then
    raise exception 'invalid_claim';
  end if;
  if exists (select 1 from public.work_orders w where w.id = p_order_id and w.business_id <> p_business_id) then
    raise exception 'order_not_found';
  end if;
  perform pg_advisory_xact_lock(hashtext('charge:' || p_order_id));
  select jsonb_agg(s.id) into v_sales from public.sales s
   where s.work_order_id = p_order_id and s.business_id = p_business_id
     and coalesce(s.product_id, '') = '' and s.return_of is null and s.voided_at is null;
  if v_sales is not null then return jsonb_build_object('state', 'charged', 'sales', v_sales); end if;
  if random() < 0.05 then delete from public.service_charge_claims where at < now() - interval '1 day'; end if;
  insert into public.service_charge_claims as c (work_order_id, business_id, claim, at)
  values (p_order_id, p_business_id, p_claim, now())
  on conflict (work_order_id) do update set claim = excluded.claim, at = now()
    where c.business_id = excluded.business_id and (c.claim = excluded.claim or c.at < now() - interval '3 minutes')
  returning claim into v_claim;
  return jsonb_build_object('state', case when v_claim is null then 'busy' else 'ok' end);
end;
$$;
revoke execute on function public.claim_service_charge(text, text, text) from public, anon;
grant execute on function public.claim_service_charge(text, text, text) to authenticated;

-- El cobro no se guardó: el trabajo queda libre de una vez
create or replace function public.release_service_charge(p_business_id text, p_order_id text, p_claim text)
returns void
language plpgsql
security definer
set search_path to ''
as $$
begin
  if public.my_business_role(p_business_id) is null then raise exception 'not_member'; end if;
  delete from public.service_charge_claims where work_order_id = p_order_id and business_id = p_business_id and claim = p_claim;
end;
$$;
revoke execute on function public.release_service_charge(text, text, text) from public, anon;
grant execute on function public.release_service_charge(text, text, text) to authenticated;
