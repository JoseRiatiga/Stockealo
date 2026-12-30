-- 0.18.35: con qué se le pagó a cada empleado (efectivo, Nequi, otro banco…) y cuánto
-- salió por ese medio, para que la caja lo descuente de donde es en todos los equipos.
-- Solo agrega dos columnas vacías: no cambia ningún pago guardado, y las versiones
-- anteriores de la app siguen funcionando igual.
alter table public.staff_payouts add column if not exists payment_method text;
alter table public.staff_payouts add column if not exists paid_amount numeric;

notify pgrst, 'reload schema';
