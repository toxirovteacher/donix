-- Donix: delivery is free (A'zamjon, 11 Dec 2026). Every zone's customer fee becomes 0.
-- Couriers are still paid per delivery: each zone keeps its old fee as courierPay
-- (the courier wallet pays courierPay, else the zone fee), so courier earnings do not drop to 0.
-- Orders placed before this change keep the fee they were placed with.
update public.dx_settings
   set data = jsonb_set(data, '{zones}', (
         select jsonb_agg(z || jsonb_build_object('fee', 0, 'courierPay', coalesce((z->>'courierPay')::int, (z->>'fee')::int)) order by n)
           from jsonb_array_elements(data->'zones') with ordinality as x(z, n))),
       updated_at = now()
 where id = 1;
