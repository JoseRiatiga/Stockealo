-- 0.18.33: el descuento máximo del rol vale también al cobrar en Servicios, igual que en
-- Vender. Cambia una sola línea de la función que ya está; el resto queda como está.
-- Las versiones anteriores de la app siguen cobrando igual.
do $$
declare
  v_def text := pg_get_functiondef('public._check_sale()'::regprocedure);
  v_old constant text := 'if new.service_id is null and v_disc > 0.5 then';
  v_new constant text := 'if v_disc > 0.5 then';
begin
  if position(v_old in v_def) = 0 then
    if position(v_new in v_def) > 0 then
      return; -- ya estaba aplicada
    end if;
    raise exception 'La función no es la esperada: revisar antes de cambiarla';
  end if;
  execute replace(v_def, v_old, v_new);
end;
$$;
