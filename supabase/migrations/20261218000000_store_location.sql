-- 0.18.10: ubicación del local en el mapa de la tienda (docs/plan-0.18.9.md, punto 7).
-- save_my_store_look solo guarda los campos que conoce. Aquí aprende 'lat' y 'lng'
-- (el punto del pin, OpenStreetMap), solo si son números con sentido. Lo demás no
-- cambia. get_public_store ya devuelve el look completo, así que la tienda los ve sola.
--
-- La app 0.18.10 siempre manda 'lat' y 'lng' (null = quitar el mapa). Una app vieja
-- no los manda: entonces se conserva la ubicación que ya había (revisión de Codex),
-- para que guardar desde un celular sin actualizar no borre el mapa.
--
-- Se cambia solo el pedazo del jsonb_build_object (la función ya cambió en varias
-- migraciones; así no se copia entera).

do $$
declare
  v_def text := pg_get_functiondef('public.save_my_store_look(text, jsonb)'::regprocedure);
  v_old text := '''address'', coalesce((p_look ->> ''address'')::boolean, true),';
  v_ok text := '(p_look ->> ''lat'') ~ ''^-?\d{1,2}(\.\d+)?$'' and (p_look ->> ''lng'') ~ ''^-?\d{1,3}(\.\d+)?$'' '
    || 'and abs((p_look ->> ''lat'')::numeric) <= 90 and abs((p_look ->> ''lng'')::numeric) <= 180';
  v_keep text := '(select os.look -> ''%s'' from public.online_stores os where os.business_id = p_business_id)';
  v_new text;
begin
  if position('''lat''' in v_def) > 0 then
    return; -- ya aplicada
  end if;
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'save_my_store_look: no se encontró una sola vez el campo address';
  end if;
  v_new := v_old
    || ' ''lat'', case when p_look ? ''lat'' then (case when ' || v_ok
    || ' then to_jsonb(round((p_look ->> ''lat'')::numeric, 6)) end) else ' || format(v_keep, 'lat') || ' end,'
    || ' ''lng'', case when p_look ? ''lat'' then (case when ' || v_ok
    || ' then to_jsonb(round((p_look ->> ''lng'')::numeric, 6)) end) else ' || format(v_keep, 'lng') || ' end,';
  execute replace(v_def, v_old, v_new);
end
$$;
