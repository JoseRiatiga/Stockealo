-- 0.18.33: Servicios al día entre equipos. Los trabajos y la asistencia avisan sus cambios
-- a los equipos del mismo negocio. Cada cuenta recibe solo lo que ya puede leer.
do $$
declare
  t text;
begin
  foreach t in array array['work_orders', 'staff_attendance'] loop
    if not exists (
      select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end;
$$;
