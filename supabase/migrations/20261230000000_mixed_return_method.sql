-- 0.18.30: la devolución de una venta de pago mixto conserva el medio por el que se
-- devolvió la plata, si fue uno de los medios de esa venta. Así la caja da lo mismo en
-- todos los equipos. En las demás ventas, la devolución sigue con el medio de la venta.
do $$
declare
  v_def text := pg_get_functiondef('public._check_sale()'::regprocedure);
  v_old text := 'new.payment_method := v_orig.payment_method;';
begin
  if position('v_orig.payment_split' in v_def) > 0 then
    return; -- ya aplicada
  end if;
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception '_check_sale: no se encontró una sola vez el medio de la devolución';
  end if;
  v_def := replace(v_def, v_old,
    'if upper(coalesce(v_orig.payment_method, '''')) <> ''MIXTO''
         or position(''"'' || upper(coalesce(new.payment_method, '''')) || ''"'' in coalesce(v_orig.payment_split, '''')) = 0 then
        new.payment_method := v_orig.payment_method;
      end if;');
  execute v_def;
end
$$;

notify pgrst, 'reload schema';
