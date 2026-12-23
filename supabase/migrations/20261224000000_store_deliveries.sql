-- 0.18.22: domicilios de la tienda y «Paga al recibir»
--   • La tienda guarda si hace domicilios, cuánto cuestan (vacío = se acuerda) y una nota.
--   • El pedido guarda cómo se entrega, la dirección y el costo del domicilio.
--   • La venta guarda el costo del domicilio y cuándo se cobró.
-- Las versiones publicadas siguen funcionando: lo nuevo es opcional y lo que no mandan
-- se conserva. Las funciones se cambian por pedazos, sin copiarlas enteras.

alter table public.sales add column if not exists delivery_fee numeric
  check (delivery_fee is null or delivery_fee >= 0);
alter table public.sales add column if not exists paid_at timestamptz;

alter table public.store_orders add column if not exists delivery_method text
  check (delivery_method is null or delivery_method in ('RECOGE', 'ENVIO'));
alter table public.store_orders add column if not exists delivery_address text
  check (delivery_address is null or char_length(delivery_address) <= 200);
alter table public.store_orders add column if not exists delivery_fee numeric
  check (delivery_fee is null or delivery_fee >= 0);

-- 1. Personalizar tienda: domicilios
do $$
declare
  v_def text := pg_get_functiondef('public.save_my_store_look(text, jsonb)'::regprocedure);
  v_old text := '''address'', coalesce((p_look ->> ''address'')::boolean, true),';
  v_keep text := 'else (select os.look -> ''%s'' from public.online_stores os where os.business_id = p_business_id) end,';
  v_new text;
begin
  if position('''delivery_fee''' in v_def) > 0 then
    return; -- ya aplicada
  end if;
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'save_my_store_look: no se encontró una sola vez el campo address';
  end if;
  v_new := v_old
    || ' ''delivery'', case when p_look ? ''delivery'' then to_jsonb(coalesce((p_look ->> ''delivery'')::boolean, false)) '
    || format(v_keep, 'delivery')
    || ' ''delivery_fee'', case when p_look ? ''delivery'' then (case when (p_look ->> ''delivery_fee'') ~ ''^\d{1,9}(\.\d{1,2})?$'''
    || ' then to_jsonb((p_look ->> ''delivery_fee'')::numeric) end) '
    || format(v_keep, 'delivery_fee')
    || ' ''delivery_note'', case when p_look ? ''delivery'' then to_jsonb(nullif(left(trim(coalesce(p_look ->> ''delivery_note'', '''')), 120), '''')) '
    || format(v_keep, 'delivery_note');
  execute replace(v_def, v_old, v_new);
end
$$;

-- 2. El pedido, con la entrega
do $$
declare
  v_sig constant text := 'public.create_store_order(text, text, text, text, jsonb, numeric, text, text)';
  v_def text;
  v_step text[];
  v_steps text[][] := array[
    ['p_branch_id text DEFAULT NULL::text)',
     'p_branch_id text DEFAULT NULL::text, p_delivery_method text DEFAULT NULL::text, p_delivery_address text DEFAULT NULL::text)'],
    ['  v_variant_name text;
begin
',
     '  v_variant_name text;
  v_method text := upper(nullif(trim(coalesce(p_delivery_method, '''')), ''''));
  v_address text;
  v_fee numeric;
  v_note text := trim(coalesce(p_note, ''''));
begin
'],
    ['    raise exception ''name_required'';
  end if;
',
     '    raise exception ''name_required'';
  end if;
  -- La tienda dice cómo se entrega desde la 0.18.22; antes no llega y todo sigue igual
  if v_method is not null then
    if v_method not in (''RECOGE'', ''ENVIO'') then
      raise exception ''invalid_delivery'';
    end if;
    if v_phone is null or char_length(v_phone) not between 7 and 15
       or (char_length(v_phone) <> 10
           and exists (select 1 from public.businesses b where b.id = v_store.business_id and coalesce(b.country, ''CO'') = ''CO'')) then
      raise exception ''phone_required'';
    end if;
    if v_method = ''ENVIO'' then
      if not coalesce((v_store.look ->> ''delivery'')::boolean, false) then
        raise exception ''delivery_off'';
      end if;
      v_address := left(trim(coalesce(p_delivery_address, '''')), 200);
      if char_length(v_address) < 5 then
        raise exception ''address_required'';
      end if;
      v_fee := (v_store.look ->> ''delivery_fee'')::numeric;
      -- También en la nota: así la dirección se ve en cualquier versión de la app
      v_note := concat_ws('' · '', ''Envío: '' || v_address, nullif(v_note, ''''));
    end if;
  end if;
'],
    ['lines, total, coupon_code, discount, branch_id)',
     'lines, total, coupon_code, discount, branch_id, delivery_method, delivery_address, delivery_fee)'],
    ['nullif(left(trim(coalesce(p_note, '''')), 500), '''')', 'nullif(left(v_note, 500), '''')'],
    ['v_coupon ->> ''code'', v_discount, v_branch
  )', 'v_coupon ->> ''code'', v_discount, v_branch, v_method, v_address, v_fee
  )'],
    ['''total'', v_total - v_discount);', '''total'', v_total - v_discount, ''delivery_fee'', v_fee);']
  ];
begin
  if to_regprocedure(v_sig) is null then
    return; -- ya aplicada
  end if;
  v_def := pg_get_functiondef(v_sig::regprocedure);
  foreach v_step slice 1 in array v_steps loop
    if (length(v_def) - length(replace(v_def, v_step[1], ''))) / length(v_step[1]) <> 1 then
      raise exception 'create_store_order: no se encontró una sola vez: %', v_step[1];
    end if;
    v_def := replace(v_def, v_step[1], v_step[2]);
  end loop;
  -- Una sola versión de la función: primero se quita la anterior
  execute 'drop function ' || v_sig;
  execute v_def;
end
$$;
grant execute on function public.create_store_order(text, text, text, text, jsonb, numeric, text, text, text, text) to anon, authenticated;

-- 3. «Paga al recibir»: quien vende puede anotar una vez cómo pagó el cliente al recibir.
-- La fecha de cobro se cuida igual que el valor y la forma de pago
do $$
declare
  v_def text := pg_get_functiondef('public._check_sale()'::regprocedure);
  v_new text := '(new.total_amount, new.unit_price, new.quantity, new.payment_method)';
  v_old text := 'is distinct from (old.total_amount, old.unit_price, old.quantity, old.payment_method)';
begin
  if position('PAGA AL RECIBIR' in v_def) > 0 then
    return; -- ya aplicada
  end if;
  if (length(v_def) - length(replace(v_def, v_new, ''))) / length(v_new) <> 1
     or (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception '_check_sale: no se encontró una sola vez la comparación de lo cobrado';
  end if;
  v_def := replace(v_def, v_new, '(new.total_amount, new.unit_price, new.quantity, new.payment_method, new.paid_at)');
  v_def := replace(v_def, v_old, 'is distinct from (old.total_amount, old.unit_price, old.quantity, old.payment_method, old.paid_at)
     and not (
       old.payment_method = ''PAGA AL RECIBIR'' and old.paid_at is null and old.voided_at is null
       and new.paid_at is not null
       and new.payment_method in (''EFECTIVO'', ''NEQUI'', ''TRANSFERENCIA'', ''TARJETA'')
       and (new.total_amount, new.unit_price, new.quantity) is not distinct from (old.total_amount, old.unit_price, old.quantity)
       and public.has_permission(new.business_id, ''sell'')
     )');
  execute v_def;
end
$$;

notify pgrst, 'reload schema';
