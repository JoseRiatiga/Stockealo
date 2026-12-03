-- 0.18.14: pedidos de la tienda
-- La nube calcula cada renglón con la misma regla que la tienda: precio de la sede,
-- promoción con %, «lleva X, paga Y», precio por mayor y el valor de la talla o color.
-- Misma firma: la app 0.18.13 publicada sigue funcionando.

create table if not exists public.store_attempts (
  id bigint generated always as identity primary key,
  kind text not null,
  key text not null,
  at timestamptz not null default now()
);
create index if not exists store_attempts_key_at on public.store_attempts (kind, key, at);
alter table public.store_attempts enable row level security;
revoke all on public.store_attempts from anon, authenticated;

create or replace function public._store_rate_check(p_kind text, p_business text, p_phone text)
returns void
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_phone text := public.store_phone_key(p_phone);
  v_ip text;
begin
  begin
    v_ip := nullif(trim(split_part(coalesce(current_setting('request.headers', true)::json ->> 'x-forwarded-for', ''), ',', 1)), '');
  exception when others then
    v_ip := null;
  end;
  -- Limpieza
  if random() < 0.02 then
    delete from public.store_attempts where at < now() - interval '1 day';
  end if;
  if v_phone is not null and (
    select count(*) from public.store_attempts
     where kind = p_kind and key = 'p:' || p_business || ':' || v_phone and at > now() - interval '1 hour') >= 5 then
    raise exception 'too_many_attempts';
  end if;
  if v_ip is not null and (
    select count(*) from public.store_attempts
     where kind = p_kind and key = 'i:' || p_business || ':' || md5(v_ip) and at > now() - interval '1 hour') >= 20 then
    raise exception 'too_many_attempts';
  end if;
  if v_phone is not null then
    insert into public.store_attempts (kind, key) values (p_kind, 'p:' || p_business || ':' || v_phone);
  end if;
  if v_ip is not null then
    insert into public.store_attempts (kind, key) values (p_kind, 'i:' || p_business || ':' || md5(v_ip));
  end if;
end;
$$;
revoke all on function public._store_rate_check(text, text, text) from public, anon, authenticated;

create or replace function public.create_store_order(
  p_slug text, p_customer_name text, p_customer_phone text, p_note text, p_lines jsonb,
  p_total numeric, p_coupon text default null, p_branch_id text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_store public.online_stores;
  v_number integer;
  v_id text;
  v_code text;
  v_name text := left(trim(coalesce(p_customer_name, '')), 80);
  v_total numeric := 0;
  v_coupon jsonb;
  v_discount numeric := 0;
  v_phone text := public.store_phone_key(p_customer_phone);
  v_branch text := nullif(trim(coalesce(p_branch_id, '')), '');
  v_lines jsonb := '[]'::jsonb;
  l jsonb;
  v_p public.products;
  v_v public.product_variants;
  v_has_variant boolean;
  v_q integer;
  v_own numeric;
  v_list numeric;
  v_extra numeric;
  v_kind text;
  v_pct numeric;
  v_buy integer;
  v_pay integer;
  v_unit numeric;
  v_promo_sub numeric;
  v_tier numeric;
  v_sub numeric;
  v_variant_name text;
begin
  select * into v_store from public.online_stores where slug = lower(trim(coalesce(p_slug, '')));
  if not found or not v_store.enabled then
    raise exception 'store_not_found';
  end if;
  if not coalesce((public.business_pro_until(v_store.business_id) ->> 'active')::boolean, false) then
    raise exception 'store_not_found';
  end if;
  if v_name = '' then
    raise exception 'name_required';
  end if;
  if v_branch is not null and not exists (
    select 1 from public.branches b
     where b.id = v_branch and b.business_id = v_store.business_id and b.status = 'ACTIVE'
  ) then
    v_branch := null;
  end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 or jsonb_array_length(p_lines) > 100 then
    raise exception 'invalid_lines';
  end if;

  perform public._store_rate_check('order', v_store.business_id, p_customer_phone);

  for l in select * from jsonb_array_elements(p_lines) loop
    if jsonb_typeof(l -> 'quantity') <> 'number'
       or (l ->> 'quantity')::numeric < 1 or (l ->> 'quantity')::numeric > 10000
       or (l ->> 'quantity')::numeric <> trunc((l ->> 'quantity')::numeric) then
      raise exception 'invalid_lines';
    end if;
    v_q := (l ->> 'quantity')::numeric::integer;

    select * into v_p from public.products
     where id = l ->> 'product_id' and business_id = v_store.business_id and sale_price > 0;
    if not found then
      raise exception 'product_not_found';
    end if;

    v_extra := 0;
    v_has_variant := nullif(trim(coalesce(l ->> 'variant_id', '')), '') is not null;
    v_variant_name := null;
    if v_has_variant then
      select * into v_v from public.product_variants where id = l ->> 'variant_id' and product_id = v_p.id;
      if not found then
        raise exception 'product_not_found';
      end if;
      v_extra := coalesce(v_v.additional_price, 0);
      v_variant_name := left(coalesce(nullif(trim(coalesce(l ->> 'variant_name', '')), ''),
        concat_ws(' · ', nullif(trim(v_v.attribute_value), ''), nullif(trim(coalesce(v_v.attribute2_value, '')), ''))), 80);
    end if;

    -- Precio de lista: el de la sede, si tiene uno propio
    v_own := null;
    if v_branch is not null then
      select bp.price into v_own from public.branch_prices bp
       where bp.branch_id = v_branch and bp.item_id = v_p.id;
    end if;
    v_list := coalesce(v_own, v_p.sale_price);

    -- La misma promoción que muestra la tienda
    v_kind := null;
    select pr.kind, pr.percent_off, pr.buy_qty, pr.pay_qty into v_kind, v_pct, v_buy, v_pay
      from public.promotions pr
     where pr.business_id = v_store.business_id and pr.is_active
       and now() >= pr.starts_at and now() < pr.ends_at
       and (pr.scope = 'ALL'
         or (pr.scope = 'CATEGORY' and lower(trim(coalesce(pr.category, ''))) = lower(trim(coalesce(v_p.category, ''))))
         or (pr.scope = 'PRODUCTS' and coalesce(pr.product_ids, '') like '%"' || v_p.id || '"%'))
     order by case when pr.kind = 'PERCENT' then pr.percent_off else 100.0 * (pr.buy_qty - pr.pay_qty) / greatest(pr.buy_qty, 1) end desc
     limit 1;

    v_unit := v_list;
    if v_kind = 'PERCENT' and coalesce(v_pct, 0) > 0 then
      v_unit := round(v_list * (100 - v_pct) / 100);
    end if;
    v_unit := v_unit + v_extra;

    if v_kind is not null and v_kind <> 'PERCENT' and v_buy > 0 and v_buy > v_pay then
      v_promo_sub := v_unit * (v_q - (v_q / v_buy) * (v_buy - v_pay));
    else
      v_promo_sub := v_unit * v_q;
    end if;

    -- Precio por mayor: el escalón más barato que alcanza la cantidad
    select min((t ->> 'price')::numeric) into v_tier
      from jsonb_array_elements(case when jsonb_typeof(v_p.price_tiers) = 'array' then v_p.price_tiers else '[]'::jsonb end) t
     where jsonb_typeof(t -> 'min') = 'number' and jsonb_typeof(t -> 'price') = 'number'
       and (t ->> 'min')::numeric >= 2 and (t ->> 'min')::numeric <= v_q
       and (t ->> 'price')::numeric > 0
       -- Como la tienda: con precio propio de la sede, solo los escalones más baratos que ese
       and (v_own is null or (t ->> 'price')::numeric < v_own);

    if v_tier is not null and (v_tier + v_extra) * v_q < v_promo_sub then
      v_unit := v_tier + v_extra;
      v_sub := v_unit * v_q;
    else
      v_sub := v_promo_sub;
    end if;

    v_total := v_total + v_sub;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_p.id,
      'variant_id', case when v_has_variant then v_v.id end,
      'variant_name', v_variant_name,
      'name', left(v_p.name || case when v_variant_name is not null then ' (' || v_variant_name || ')' else '' end, 200),
      'quantity', v_q,
      'unit_price', v_unit,
      'subtotal', v_sub));
  end loop;

  if nullif(trim(coalesce(p_coupon, '')), '') is not null then
    if v_phone is null then raise exception 'coupon_phone_required'; end if;
    perform 1 from public.store_coupons
     where business_id = v_store.business_id and code = upper(trim(p_coupon)) for update;
    v_coupon := public.store_coupon_discount(v_store.business_id, p_coupon, v_total, v_phone);
    v_discount := least((v_coupon ->> 'discount')::numeric, v_total);
  end if;
  perform pg_advisory_xact_lock(hashtext('store_orders:' || v_store.business_id));
  select coalesce(max(number), 0) + 1 into v_number from public.store_orders where business_id = v_store.business_id;
  v_code := 'T-' || lpad(v_number::text, 4, '0');
  insert into public.store_orders (business_id, number, code, customer_name, customer_phone, note, lines, total, coupon_code, discount, branch_id)
  values (
    v_store.business_id, v_number, v_code, v_name,
    nullif(left(trim(coalesce(p_customer_phone, '')), 30), ''),
    nullif(left(trim(coalesce(p_note, '')), 500), ''),
    v_lines, v_total - v_discount, v_coupon ->> 'code', v_discount, v_branch
  )
  returning id into v_id;
  if v_coupon is not null then
    begin
      insert into public.store_coupon_uses (coupon_id, phone, order_id) values ((v_coupon ->> 'id')::uuid, v_phone, v_id);
    exception when unique_violation then
      raise exception 'coupon_already_used';
    end;
    update public.store_coupons set uses = uses + 1 where id = (v_coupon ->> 'id')::uuid;
  end if;
  return jsonb_build_object('id', v_id, 'code', v_code, 'discount', v_discount, 'total', v_total - v_discount);
end;
$$;
grant execute on function public.create_store_order(text, text, text, text, jsonb, numeric, text, text) to anon, authenticated;
