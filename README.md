# Donix: ordering demo

A pitch demo for Donix (oilaviy fast food): a customer site (`index.html`), a restaurant panel (`restaurant.html`)
and a courier app (`courier.html`). All three share one Supabase database, so an order placed on one phone appears
on the restaurant screen straight away, the restaurant hands it to a courier, and the courier marks it delivered
from their own phone. It is the Sushi Xan platform (toxirovteacher/sushi-xan) with Donix's name, colours and menu.

- Customer site: https://toxirovteacher.github.io/donix/
- Restaurant panel (restaurant PIN): https://toxirovteacher.github.io/donix/restaurant.html
- Courier app (each courier: their name + PIN): https://toxirovteacher.github.io/donix/courier.html

- `data/menu.json`: the menu as read from Donix's Instagram menu posts (pizza menu of 20 Sep, main menu of 21 Oct).
- `supabase/migrations/20261210_1_donix_platform.sql`: the whole database. Every object is prefixed `dx_`
  (schema `dx_private`), so nothing is shared with Sushi Xan. PINs are stored only as hashes. Add a courier or
  change a PIN in the Supabase SQL editor: `select dx_private.dx_set_person('courier', 'Name', '<pin>', 4);`

Status: demo. Delivery is free, and the minimum order for delivery is 20 000 so'm (both set by A'zamjon on 11 Dec;
pickup has no minimum). Opening hours, delivery time and delivery zones are sample values (marked "namuna" on the
site) until the owner confirms them. Telegram bots are not connected yet; the panel can still forward new orders
to a Telegram chat from its own device (Sozlamalar).
