alter table public.ps_snacks add column if not exists category text;
alter table public.ps_sales add column if not exists snack_category text;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='ps_snacks_category_check' AND conrelid='public.ps_snacks'::regclass) THEN
    ALTER TABLE public.ps_snacks ADD CONSTRAINT ps_snacks_category_check CHECK (category IS NULL OR category IN ('Teteh','Anto'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='ps_sales_snack_category_check' AND conrelid='public.ps_sales'::regclass) THEN
    ALTER TABLE public.ps_sales ADD CONSTRAINT ps_sales_snack_category_check CHECK (snack_category IS NULL OR snack_category IN ('Teteh','Anto'));
  END IF;
END $$;

UPDATE public.ps_snacks SET category='Anto' WHERE category IS NULL;
UPDATE public.ps_sales s SET snack_category=p.category FROM public.ps_snacks p WHERE s.snack_category IS NULL AND s.snack_id=p.id;
UPDATE public.ps_sales SET snack_category='Anto' WHERE snack_category IS NULL;
ALTER TABLE public.ps_snacks ALTER COLUMN category SET NOT NULL;
ALTER TABLE public.ps_sales ALTER COLUMN snack_category SET NOT NULL;

CREATE OR REPLACE FUNCTION public.ps_record_sale(p_session_id uuid,p_buyer text,p_snack_id uuid,p_qty integer)
RETURNS public.ps_sales
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
declare product public.ps_snacks; sess public.ps_sessions; result public.ps_sales;
begin
  if p_qty is null or p_qty<1 then raise exception 'Jumlah minimal satu'; end if;
  select * into product from public.ps_snacks where id=p_snack_id and active;
  if not found then raise exception 'Jajanan tidak tersedia'; end if;
  if p_session_id is not null then
    select * into sess from public.ps_sessions where id=p_session_id and end_at is null;
    if not found then raise exception 'Sesi tidak aktif'; end if;
  end if;
  insert into public.ps_sales(session_id,customer,unit_name,snack_id,snack_name,snack_category,qty,unit_price,created_by)
  values(p_session_id,case when p_session_id is null then null else sess.customer end,case when p_session_id is null then null else sess.unit_name end,product.id,product.name,product.category,p_qty,product.price,auth.uid()) returning * into result;
  if p_session_id is null and nullif(trim(coalesce(p_buyer,'')),'') is not null then
    update public.ps_sales set customer=trim(p_buyer) where id=result.id returning * into result;
  end if;
  return result;
end $function$;
