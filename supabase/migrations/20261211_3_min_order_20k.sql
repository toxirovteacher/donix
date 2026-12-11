-- Donix: the minimum order for delivery is 20 000 so'm from now on, not 30 000 (A'zamjon, 11 Dec 2026).
-- It is his own value now, so minOrder leaves the "sample" (namuna) list.
-- dx_place_order reads minOrder from these settings, so the site and the server both use 20 000 at once.
-- Pickup orders still have no minimum.
update public.dx_settings
   set data = jsonb_set(jsonb_set(data, '{minOrder}', '20000'::jsonb),
                        '{sample}', coalesce(data->'sample', '[]'::jsonb) - 'minOrder'),
       updated_at = now()
 where id = 1;
