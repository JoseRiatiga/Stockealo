-- 0.18.12: Transferencia con banco y referencia (docs/plan-0.18.12.md, parte 1).
-- Los dos son opcionales. Cada venta guarda una fila por producto, así que se
-- repiten en todas las filas de la misma venta. Una app vieja no los manda y
-- sus ventas quedan «Sin banco».
alter table public.sales
  add column if not exists transfer_bank text,
  add column if not exists transfer_ref text;

alter table public.sales drop constraint if exists sales_transfer_bank_len;
alter table public.sales
  add constraint sales_transfer_bank_len check (transfer_bank is null or char_length(transfer_bank) <= 60);
alter table public.sales drop constraint if exists sales_transfer_ref_len;
alter table public.sales
  add constraint sales_transfer_ref_len check (transfer_ref is null or char_length(transfer_ref) <= 60);

notify pgrst, 'reload schema';
