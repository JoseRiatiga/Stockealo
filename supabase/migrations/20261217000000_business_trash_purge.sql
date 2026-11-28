-- 0.18.9: papelera de negocios (docs/plan-0.18.9.md, punto 4).
-- Un negocio borrado queda 7 días en la papelera (is_deleted = 1). Hasta ahora la
-- purga de los 7 días solo borraba la copia del equipo: en la nube quedaba para
-- siempre. Esta tarea, una vez al día, borra de verdad los que ya pasaron los 7 días.
--
-- - Lo que cuelga del negocio se borra en cascada (productos, ventas, equipo…).
-- - Los que tienen pagos de Pro (pro_payments) NO se borran: esos registros se
--   guardan por contabilidad. Quedan en la papelera, ocultos como hasta hoy.
-- - Comentarios (app_feedback) y canjes de códigos (code_redemptions) se conservan
--   sin el negocio, como el historial de lo que pasó.

create or replace function public.purge_deleted_businesses()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids text[];
begin
  -- FOR UPDATE: si alguien recupera uno de estos negocios en este mismo momento,
  -- su cambio espera a que esto termine (y ya no encuentra la fila). Sin el bloqueo,
  -- un negocio recuperado entre la lista y el borrado se borraba igual.
  select coalesce(array_agg(s.id), '{}') into v_ids
    from (
      select b.id
        from public.businesses b
       where b.is_deleted = 1
         and b.deleted_at is not null
         and b.deleted_at < now() - interval '7 days'
         and not exists (select 1 from public.pro_payments p where p.business_id = b.id)
         for update of b
    ) s;

  if array_length(v_ids, 1) is null then
    return 0;
  end if;

  update public.code_redemptions set business_id = null where business_id = any(v_ids);
  update public.app_feedback set business_id = null where business_id = any(v_ids);
  delete from public.businesses where id = any(v_ids) and is_deleted = 1;
  return array_length(v_ids, 1);
end;
$$;

-- Solo la tarea programada la usa: nadie la llama desde la app ni desde afuera
revoke all on function public.purge_deleted_businesses() from public, anon, authenticated;

-- Todos los días a las 9:00 UTC (4:00 a. m. en Colombia), después de la copia diaria
select cron.unschedule('stockealo-purge-deleted-businesses')
 where exists (select 1 from cron.job where jobname = 'stockealo-purge-deleted-businesses');
select cron.schedule('stockealo-purge-deleted-businesses', '0 9 * * *', 'select public.purge_deleted_businesses()');

-- Los que ya vencieron (3 pruebas viejas sin productos, 16 nov)
select public.purge_deleted_businesses();
