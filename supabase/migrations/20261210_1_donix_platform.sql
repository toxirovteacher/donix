-- Donix (oilaviy fast food): the whole ordering platform in one go: customer site, restaurant panel, courier app.
-- A copy of the Sushi Xan platform (toxirovteacher/sushi-xan: schema.sql + migrations 1-4) under its own names:
-- every object is prefixed dx_ (schema dx_private), so nothing is shared with Sushi Xan or with demo-law.
-- The Telegram bot server (Sushi Xan migrations 5-6 and the sx-bot function) is not part of Donix yet.
-- Restaurant and courier PINs are not in this file: set them in the SQL editor, e.g.
--   select dx_private.dx_set_person('kassa', 'Kassa', '<pin>', 0);
--   select dx_private.dx_set_person('courier', 'Name', '<pin>', 1);


-- ======================================================== base (from schema.sql)

-- Donix demo: lives inside the demo-law Supabase project.
-- Every object is prefixed dx_ and never touches demo-law's own tables.
-- This is the first version. Run the files in supabase/migrations/ after it, in order:
-- they replace the open-panel and dx_staff login below with restaurant and courier PINs, add the courier wallet
-- and the bot server (20261210_5_bot_server.sql, used by supabase/functions/dx-bot).

-- 1) Staff: which auth users may open restaurant.html
create table if not exists public.dx_staff (
  user_id uuid primary key references auth.users(id) on delete cascade,
  note text,
  created_at timestamptz not null default now()
);

-- 2) Menu and restaurant settings
create table if not exists public.dx_categories (
  id text primary key,
  uz text not null,
  ru text not null,
  sort int not null default 0
);

create table if not exists public.dx_items (
  id text primary key,
  cat text not null references public.dx_categories(id) on update cascade,
  uz text not null,
  ru text not null,
  comp_uz text not null default '',
  comp_ru text not null default '',
  price int check (price is null or price >= 0),
  pcs int,
  grams int,
  tag text,
  img text,
  sort int not null default 0,
  available boolean not null default true,
  soon boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.dx_settings (
  id int primary key default 1 check (id = 1),
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

-- Staff check. While settings.openPanel is true (demo period) the restaurant app works without a PIN.
-- Turn the PIN on: add the kassa user to dx_staff, then set openPanel to false.
create or replace function public.dx_is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select (data->>'openPanel')::boolean from public.dx_settings where id = 1), false)
      or (auth.uid() is not null and exists (select 1 from public.dx_staff s where s.user_id = auth.uid()));
$$;

-- 3) Orders (customers never read this table directly; they use dx_my_orders with their token)
create table if not exists public.dx_orders (
  id bigint generated always as identity (start with 1001) primary key,
  token uuid not null default gen_random_uuid() unique,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  status text not null default 'new'
    check (status in ('new','accepted','cooking','on_the_way','ready','done','cancelled')),
  type text not null check (type in ('delivery','pickup')),
  name text not null,
  phone text not null,
  tg_user text,
  tg_id bigint,
  zone text,
  address text not null default '',
  landmark text not null default '',
  lat double precision,
  lon double precision,
  when_slot text not null default 'asap',
  closed_at_order boolean not null default false,
  pay text not null check (pay in ('cash','card')),
  sticks int not null default 0,
  comment text not null default '',
  lines jsonb not null,
  sub int not null,
  fee int not null,
  total int not null,
  lang text not null default 'uz',
  src text not null default 'web',
  hist jsonb not null default '[]'::jsonb,
  rating int check (rating between 1 and 5),
  rating_comment text,
  rated_at timestamptz,
  tg_sent_at timestamptz
);
create index if not exists dx_orders_created_idx on public.dx_orders (created_at desc);
create index if not exists dx_orders_phone_idx on public.dx_orders (phone, created_at desc);

-- 4) Row level security: menu is public, orders are staff-only (see dx_is_staff)
alter table public.dx_staff enable row level security;
alter table public.dx_categories enable row level security;
alter table public.dx_items enable row level security;
alter table public.dx_settings enable row level security;
alter table public.dx_orders enable row level security;

drop policy if exists dx_categories_read on public.dx_categories;
create policy dx_categories_read on public.dx_categories for select to anon, authenticated using (true);
drop policy if exists dx_items_read on public.dx_items;
create policy dx_items_read on public.dx_items for select to anon, authenticated using (true);
drop policy if exists dx_items_staff_update on public.dx_items;
create policy dx_items_staff_update on public.dx_items for update to anon, authenticated
  using (public.dx_is_staff()) with check (public.dx_is_staff());
drop policy if exists dx_settings_read on public.dx_settings;
create policy dx_settings_read on public.dx_settings for select to anon, authenticated using (true);
drop policy if exists dx_orders_staff_read on public.dx_orders;
create policy dx_orders_staff_read on public.dx_orders for select to anon, authenticated using (public.dx_is_staff());
drop policy if exists dx_orders_staff_delete on public.dx_orders;
create policy dx_orders_staff_delete on public.dx_orders for delete to anon, authenticated using (public.dx_is_staff());

revoke all on public.dx_staff, public.dx_categories, public.dx_items, public.dx_settings, public.dx_orders from anon, authenticated;
grant select on public.dx_categories, public.dx_items, public.dx_settings to anon, authenticated;
grant update (price, available, soon, updated_at) on public.dx_items to anon, authenticated;
grant select, delete on public.dx_orders to anon, authenticated;

-- 5) Customer RPCs
create or replace function public.dx_place_order(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s jsonb; v_type text; v_zone text; v_fee int; v_sub int := 0; v_lines jsonb := '[]'::jsonb;
  l jsonb; it public.dx_items; q int; v_phone text; v_name text; v_when text; o public.dx_orders;
begin
  select data into s from public.dx_settings where id = 1;
  v_type := p->>'type';
  if v_type is null or v_type not in ('delivery','pickup') then raise exception 'bad_type'; end if;
  v_name := left(btrim(coalesce(p->>'name', '')), 60);
  if v_name = '' then raise exception 'bad_name'; end if;
  v_phone := regexp_replace(coalesce(p->>'phone', ''), '\D', '', 'g');
  if length(v_phone) = 12 and left(v_phone, 3) = '998' then v_phone := right(v_phone, 9); end if;
  if v_phone !~ '^\d{9}$' then raise exception 'bad_phone'; end if;
  if (select count(*) from public.dx_orders where phone = v_phone and created_at > now() - interval '10 minutes') >= 3 then
    raise exception 'too_many';
  end if;
  if jsonb_typeof(p->'lines') is distinct from 'array' or jsonb_array_length(p->'lines') = 0
     or jsonb_array_length(p->'lines') > 40 then
    raise exception 'bad_lines';
  end if;
  for l in select * from jsonb_array_elements(p->'lines') loop
    if coalesce(l->>'q', '') !~ '^\d{1,2}$' then raise exception 'bad_qty'; end if;
    q := (l->>'q')::int;
    if q < 1 or q > 50 then raise exception 'bad_qty'; end if;
    select * into it from public.dx_items where id = l->>'id';
    if not found then raise exception 'unknown_item'; end if;
    if not it.available or it.soon or it.price is null then raise exception 'unavailable:%', it.id; end if;
    v_sub := v_sub + q * it.price;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object('id', it.id, 'uz', it.uz, 'ru', it.ru, 'q', q, 'p', it.price));
  end loop;
  if v_type = 'delivery' then
    v_zone := p->>'zone';
    select (z->>'fee')::int into v_fee from jsonb_array_elements(s->'zones') z where z->>'id' = v_zone;
    if v_fee is null then raise exception 'bad_zone'; end if;
    if v_sub < coalesce((s->>'minOrder')::int, 0) then raise exception 'below_min'; end if;
    if v_sub >= coalesce((s->>'freeFrom')::int, 2147483647) then v_fee := 0; end if;
    if btrim(coalesce(p->>'address', '')) = '' and coalesce(p->>'lat', '') = '' then raise exception 'bad_address'; end if;
  else
    v_zone := null; v_fee := 0;
  end if;
  v_when := coalesce(p->>'when', 'asap');
  if v_when <> 'asap' and v_when !~ '^[01]\|\d{2}:\d{2}$' then raise exception 'bad_when'; end if;
  insert into public.dx_orders (type, name, phone, tg_user, tg_id, zone, address, landmark, lat, lon, when_slot,
    closed_at_order, pay, sticks, comment, lines, sub, fee, total, lang, src, hist)
  values (
    v_type, v_name, v_phone,
    left(nullif(btrim(coalesce(p->>'tgUser', '')), ''), 64),
    case when coalesce(p->>'tgId', '') ~ '^\d{1,15}$' then (p->>'tgId')::bigint end,
    v_zone,
    case when v_type = 'delivery' then left(btrim(coalesce(p->>'address', '')), 200) else '' end,
    case when v_type = 'delivery' then left(btrim(coalesce(p->>'landmark', '')), 200) else '' end,
    case when v_type = 'delivery' and coalesce(p->>'lat', '') ~ '^-?\d{1,2}(\.\d{1,8})?$' then (p->>'lat')::double precision end,
    case when v_type = 'delivery' and coalesce(p->>'lon', '') ~ '^-?\d{1,3}(\.\d{1,8})?$' then (p->>'lon')::double precision end,
    v_when,
    coalesce(p->>'closed', '') = 'true',
    case when p->>'pay' = 'card' then 'card' else 'cash' end,
    case when coalesce(p->>'sticks', '') ~ '^\d{1,2}$' then least((p->>'sticks')::int, 20) else 0 end,
    left(btrim(coalesce(p->>'comment', '')), 300),
    v_lines, v_sub, v_fee, v_sub + v_fee,
    case when p->>'lang' = 'ru' then 'ru' else 'uz' end,
    case when p->>'src' = 'telegram' then 'telegram' else 'web' end,
    jsonb_build_array(jsonb_build_object('s', 'new', 'ts', now()))
  )
  returning * into o;
  return jsonb_build_object('id', o.id, 'token', o.token, 'sub', o.sub, 'fee', o.fee, 'total', o.total, 'created_at', o.created_at);
end $$;

create or replace function public.dx_my_orders(tokens uuid[]) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', o.id, 'token', o.token, 'status', o.status, 'type', o.type, 'zone', o.zone,
    'address', o.address, 'landmark', o.landmark, 'when', o.when_slot, 'closed', o.closed_at_order,
    'pay', o.pay, 'sticks', o.sticks, 'lines', o.lines, 'sub', o.sub, 'fee', o.fee, 'total', o.total,
    'name', o.name, 'created_at', o.created_at, 'hist', o.hist, 'rating', o.rating
  ) order by o.created_at desc), '[]'::jsonb)
  from (select * from public.dx_orders where token = any (tokens[1:20]) order by created_at desc limit 20) o;
$$;

create or replace function public.dx_rate_order(t uuid, stars int, note text default '') returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if stars is null or stars < 1 or stars > 5 then raise exception 'bad_rating'; end if;
  update public.dx_orders
     set rating = stars, rating_comment = nullif(left(btrim(coalesce(note, '')), 300), ''), rated_at = now(), updated_at = now()
   where token = t and status = 'done' and rating is null;
  return found;
end $$;

-- 6) Staff RPCs
create or replace function public.dx_set_status(order_id bigint, st text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare o public.dx_orders; flow text[];
begin
  if not public.dx_is_staff() then raise exception 'not_staff'; end if;
  select * into o from public.dx_orders where id = order_id for update;
  if not found then raise exception 'not_found'; end if;
  if o.status in ('done', 'cancelled') then raise exception 'final'; end if;
  flow := case when o.type = 'delivery'
    then array['new','accepted','cooking','on_the_way','done']
    else array['new','accepted','cooking','ready','done'] end;
  if st is distinct from 'cancelled'
     and (array_position(flow, st) is null or array_position(flow, st) <= array_position(flow, o.status)) then
    raise exception 'bad_status';
  end if;
  update public.dx_orders
     set status = st, updated_at = now(), hist = hist || jsonb_build_array(jsonb_build_object('s', st, 'ts', now()))
   where id = order_id
  returning * into o;
  return to_jsonb(o);
end $$;

create or replace function public.dx_claim_tg(order_id bigint) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not public.dx_is_staff() then raise exception 'not_staff'; end if;
  update public.dx_orders set tg_sent_at = now() where id = order_id and tg_sent_at is null;
  return found;
end $$;

revoke all on function public.dx_is_staff(), public.dx_place_order(jsonb), public.dx_my_orders(uuid[]),
  public.dx_rate_order(uuid, int, text), public.dx_set_status(bigint, text), public.dx_claim_tg(bigint) from public, anon, authenticated;
grant execute on function public.dx_place_order(jsonb), public.dx_my_orders(uuid[]), public.dx_rate_order(uuid, int, text)
  to anon, authenticated;
grant execute on function public.dx_is_staff(), public.dx_set_status(bigint, text), public.dx_claim_tg(bigint) to anon, authenticated;

-- 7) Live updates: the restaurant app listens to orders, both apps listen to the menu
do $$ begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'dx_items') then
    alter publication supabase_realtime add table public.dx_items;
  end if;
end $$;

-- 8) Restaurant settings. Values marked in "sample" are placeholders until the owner confirms them.


-- Donix settings. Values listed in "sample" are placeholders until the owner confirms them.
insert into public.dx_settings (id, data) values (1, '{"brand": "Donix", "phone": "+998 97 064 65 00", "branches": [{"uz": "Hokimiyat filiali", "ru": "Филиал у хокимията", "phone": "+998 97 064 65 00"}, {"uz": "Eco bozor filiali", "ru": "Филиал у Эко базара", "phone": "+998 50 175 14 14"}], "hours": {"open": "09:00", "close": "02:00"}, "eta": {"min": 30, "max": 45}, "minOrder": 30000, "center": {"lat": 40.73361, "lon": 72.75833}, "zones": [{"id": "city", "uz": "Qo‘rg‘ontepa shahri", "ru": "г. Кургантепа", "fee": 10000, "radiusKm": 3}, {"id": "near", "uz": "Shahar atrofi (6 km gacha)", "ru": "Пригород (до 6 км)", "fee": 15000, "radiusKm": 6}, {"id": "qorasuv", "uz": "Qorasuv", "ru": "Карасу", "fee": 20000, "lat": 40.7183, "lon": 72.8858, "radiusKm": 4}], "pickup": {"uz": "Hokimiyat yoki Eco bozor filiali", "ru": "Филиал у хокимията или у Эко базара"}, "included": {"uz": "", "ru": ""}, "afterOrder": {"uz": "", "ru": ""}, "instagram": "https://www.instagram.com/donixuz/", "bot": "", "sample": ["hours", "eta", "minOrder", "zones", "center"]}'::jsonb)
on conflict (id) do update set data = excluded.data, updated_at = now();

-- Donix menu, read from their Instagram menu posts (20 Sep and 21 Oct).
insert into public.dx_categories (id, uz, ru, sort) values
  ('lavash', 'Lavash va tvister', 'Лаваш и твистер', 0),
  ('burger', 'Burgerlar', 'Бургеры', 10),
  ('pizza', 'Pizza', 'Пицца', 20),
  ('sets', 'Setlar', 'Сеты', 30),
  ('haggi', 'Haggi, longer, sendvich', 'Хагги, лонгер, сэндвич', 40),
  ('hotdog', 'Hot-dog', 'Хот-доги', 50),
  ('snack', 'Sneklar', 'Снеки', 60),
  ('sauce', 'Souslar', 'Соусы', 70)
on conflict (id) do update set uz = excluded.uz, ru = excluded.ru, sort = excluded.sort;
insert into public.dx_items (id, cat, uz, ru, comp_uz, comp_ru, price, pcs, tag, img, sort) values
  ('twister', 'lavash', 'Tvister', 'Твистер', '', '', 36000, null, 'new', 'img/m/twister.webp', 0),
  ('lv-tandir', 'lavash', 'Tandir lavash, katta', 'Тандыр-лаваш, большой', '', '', 38000, null, null, 'img/m/lavash.webp', 1),
  ('lv-beef', 'lavash', 'Lavash mol go‘shti, katta', 'Лаваш с говядиной, большой', '', '', 35000, null, null, 'img/m/lavash.webp', 2),
  ('lv-beef-cheese', 'lavash', 'Lavash mol go‘shti, sirli', 'Лаваш с говядиной и сыром', '', '', 38000, null, null, 'img/m/lavash.webp', 3),
  ('lv-beef-mini', 'lavash', 'Lavash mol go‘shti, mini', 'Лаваш с говядиной, мини', '', '', 23000, null, null, 'img/m/lavash.webp', 4),
  ('lv-chicken', 'lavash', 'Lavash tovuqli, katta', 'Лаваш с курицей, большой', '', '', 31000, null, null, 'img/m/lavash.webp', 5),
  ('lv-chicken-cheese', 'lavash', 'Lavash tovuqli, sirli', 'Лаваш с курицей и сыром', '', '', 34000, null, null, 'img/m/lavash.webp', 6),
  ('lv-chicken-mini', 'lavash', 'Lavash tovuqli, mini', 'Лаваш с курицей, мини', '', '', 21000, null, null, 'img/m/lavash.webp', 7),
  ('bg-hamburger', 'burger', 'Gamburger', 'Гамбургер', '', '', 34000, null, null, 'img/m/burger.webp', 0),
  ('bg-cheese', 'burger', 'Chizburger', 'Чизбургер', '', '', 37000, null, null, 'img/m/burger.webp', 1),
  ('bg-double', 'burger', 'Dabl-burger', 'Дабл-бургер', '', '', 47000, null, null, 'img/m/burger.webp', 2),
  ('bg-double-cheese', 'burger', 'Dabl-chizburger', 'Дабл-чизбургер', '', '', 50000, null, null, 'img/m/burger.webp', 3),
  ('bg-mega', 'burger', 'Mega burger', 'Мега-бургер', '', '', 50000, null, null, 'img/m/burger.webp', 4),
  ('bg-zinger', 'burger', 'Chicken zenger', 'Чикен зингер', '', '', 33000, null, null, 'img/m/burger.webp', 5),
  ('nb-beef', 'burger', 'Nonburger mol go‘shti, katta', 'Нонбургер с говядиной, большой', '', '', 33000, null, null, 'img/m/nonburger.webp', 6),
  ('nb-chicken', 'burger', 'Nonburger tovuqli, katta', 'Нонбургер с курицей, большой', '', '', 32000, null, null, 'img/m/nonburger.webp', 7),
  ('pz-donix-l', 'pizza', 'Donix pizza, katta', 'Пицца Donix, большая', '', '', 85000, null, null, 'img/m/pz-donix.webp', 0),
  ('pz-donix-s', 'pizza', 'Donix pizza, kichik', 'Пицца Donix, маленькая', '', '', 55000, null, null, 'img/m/pz-donix.webp', 1),
  ('pz-mix-l', 'pizza', 'Mix pizza, katta', 'Пицца Микс, большая', '', '', 79000, null, null, 'img/m/pz-mix.webp', 2),
  ('pz-mix-s', 'pizza', 'Mix pizza, kichik', 'Пицца Микс, маленькая', '', '', 49000, null, null, 'img/m/pz-mix.webp', 3),
  ('pz-pepperoni-l', 'pizza', 'Peperoni, katta', 'Пепперони, большая', '', '', 65000, null, null, 'img/m/pz-pepperoni.webp', 4),
  ('pz-pepperoni-s', 'pizza', 'Peperoni, kichik', 'Пепперони, маленькая', '', '', 38000, null, null, 'img/m/pz-pepperoni.webp', 5),
  ('pz-margherita-l', 'pizza', 'Margaritta, katta', 'Маргарита, большая', '', '', 58000, null, null, 'img/m/pz-margherita.webp', 6),
  ('pz-margherita-s', 'pizza', 'Margaritta, kichik', 'Маргарита, маленькая', '', '', 35000, null, null, 'img/m/pz-margherita.webp', 7),
  ('pz-cheese-l', 'pizza', 'Pishloqli pizza, katta', 'Сырная пицца, большая', '', '', 52000, null, null, 'img/m/pz-cheese.webp', 8),
  ('pz-cheese-s', 'pizza', 'Pishloqli pizza, kichik', 'Сырная пицца, маленькая', '', '', 35000, null, null, 'img/m/pz-cheese.webp', 9),
  ('set-bomba', 'sets', 'Bo‘mba set', 'Сет «Бомба»', '6 tasi 1 narxda', '6 позиций по цене одной', 107000, null, null, 'img/m/set-bomba.webp', 0),
  ('hg-big', 'haggi', 'Haggi, katta', 'Хагги, большой', '', '', 40000, null, null, 'img/m/haggi.webp', 0),
  ('hg-std', 'haggi', 'Haggi, standart', 'Хагги, стандарт', '', '', 26000, null, null, 'img/m/haggi.webp', 1),
  ('lg-big', 'haggi', 'Longer, katta', 'Лонгер, большой', '', '', 35000, null, null, 'img/m/longer.webp', 2),
  ('lg-std', 'haggi', 'Longer, standart', 'Лонгер, стандарт', '', '', 25000, null, null, 'img/m/longer.webp', 3),
  ('club', 'haggi', 'Klab-sendvich', 'Клаб-сэндвич', '', '', 38000, null, null, 'img/m/club.webp', 4),
  ('hd-plain', 'hotdog', 'Hot-dog oddiy', 'Хот-дог обычный', '', '', 12000, null, null, 'img/m/hotdog.webp', 0),
  ('hd-2x', 'hotdog', 'Hot-dog 2x', 'Хот-дог 2x', '', '', 15000, null, null, 'img/m/hotdog.webp', 1),
  ('hd-cheese', 'hotdog', 'Hot-dog pishloqli', 'Хот-дог с сыром', '', '', 21000, null, null, 'img/m/hotdog.webp', 2),
  ('hd-5x', 'hotdog', 'Hot-dog 5x', 'Хот-дог 5x', '', '', 28000, null, null, 'img/m/hotdog.webp', 3),
  ('sn-fries', 'snack', 'Fri', 'Картофель фри', '', '', 14000, null, null, null, 0),
  ('sn-country', 'snack', 'Jaydari kartoshka', 'Картофель по-деревенски', '', '', 15000, null, null, null, 1),
  ('sn-nuggets', 'snack', 'Naggets', 'Наггетсы', '', '', 20000, null, null, null, 2),
  ('sn-legs', 'snack', 'Oyoqcha', 'Куриные ножки', '', '', 25000, null, null, null, 3),
  ('sn-bites', 'snack', 'Bayts', 'Байтс', '', '', 25000, null, null, null, 4),
  ('sc-ketchup', 'sauce', 'Ketchup', 'Кетчуп', '', '', 3000, null, null, 'img/m/sc-ketchup.webp', 0),
  ('sc-cheese', 'sauce', 'Pishloqli sous', 'Сырный соус', '', '', 3000, null, null, 'img/m/sc-cheese.webp', 1),
  ('sc-garlic', 'sauce', 'Sarimsoqli sous', 'Чесночный соус', '', '', 3000, null, null, 'img/m/sc-garlic.webp', 2),
  ('sc-jalapeno', 'sauce', 'Xalapeno', 'Халапеньо', '', '', 3000, null, null, 'img/m/sc-jalapeno.webp', 3)
on conflict (id) do update set cat = excluded.cat, uz = excluded.uz, ru = excluded.ru, comp_uz = excluded.comp_uz, comp_ru = excluded.comp_ru,
  price = excluded.price, pcs = excluded.pcs, tag = excluded.tag, img = excluded.img, sort = excluded.sort, updated_at = now();

-- ======================================================== from 20261209_1_couriers_and_pins.sql

-- Donix: separate logins for the restaurant and for couriers, the courier delivery step,
-- and "pulse" signals that tell the apps when to fetch.
-- Purely additive: nothing existing is dropped, revoked or replaced. Everything is an dx_ object of the demo-law project.
--   dx_private  = logins, sessions and helper functions. The browser API (PostgREST) does not expose this schema
--                 and the browser roles have no access to it at all.
--   public      = the functions the three pages call, each checking its own session and role.

create schema if not exists dx_private;
comment on schema dx_private is 'Donix logins and helpers. Not exposed to the browser API.';

-- 1) Who can sign in. role 'kassa' opens restaurant.html, role 'courier' opens courier.html.
--    PINs are stored only as bcrypt hashes. Add a person or change a PIN in the SQL editor:
--      select dx_private.dx_set_person('courier', 'Sardor', '<pin>', 1);
create table if not exists dx_private.dx_people (
  id uuid primary key default gen_random_uuid(),
  role text not null check (role in ('kassa', 'courier')),
  name text not null check (length(btrim(name)) between 1 and 40),
  pin_hash text not null,
  active boolean not null default true,
  sort int not null default 0,
  fails int not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  unique (role, name)
);

create table if not exists dx_private.dx_sessions (
  token_hash text primary key,                 -- sha256 of the token the browser keeps
  person_id uuid not null references dx_private.dx_people(id) on delete cascade,
  role text not null check (role in ('kassa', 'courier')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
create index if not exists dx_sessions_person_idx on dx_private.dx_sessions (person_id);
alter table dx_private.dx_people enable row level security;
alter table dx_private.dx_sessions enable row level security;

-- 2) "Something changed" signals. They carry no order data, so the browser may read them;
--    the pages then fetch through the session functions below.
create table if not exists public.dx_pulse (
  topic text primary key,                      -- 'board' for the restaurant, 'c_<courier id>' for one courier
  n bigint not null default 0,
  at timestamptz not null default now()
);
alter table public.dx_pulse enable row level security;
create policy dx_pulse_read on public.dx_pulse for select to anon, authenticated using (true);

-- 3) Orders remember their courier
alter table public.dx_orders
  add column if not exists courier_id uuid references dx_private.dx_people(id) on delete set null,
  add column if not exists courier_name text,
  add column if not exists handed_at timestamptz,
  add column if not exists done_at timestamptz,
  add column if not exists tg_done_at timestamptz;
create index if not exists dx_orders_courier_idx on public.dx_orders (courier_id, status);

-- 4) Helpers (private)
create function dx_private.dx_who(tok text, need text) returns dx_private.dx_people
language plpgsql stable security definer set search_path = public as $$
declare p dx_private.dx_people;
begin
  select pe.* into p
    from dx_private.dx_sessions s join dx_private.dx_people pe on pe.id = s.person_id
   where s.token_hash = encode(extensions.digest(coalesce(tok, ''), 'sha256'), 'hex')
     and s.expires_at > now() and s.role = need and pe.role = need and pe.active;
  if not found then raise exception 'no_session'; end if;
  return p;
end $$;

create function dx_private.dx_bump(t text) returns void
language sql security definer set search_path = public as $$
  insert into public.dx_pulse (topic, n, at) values (t, 1, now())
  on conflict (topic) do update set n = public.dx_pulse.n + 1, at = now();
$$;

create function dx_private.dx_orders_pulse() returns trigger
language plpgsql security definer set search_path = public as $$
declare c uuid;
begin
  perform dx_private.dx_bump('board');
  if tg_op = 'INSERT' then
    for c in select distinct courier_id from nt where courier_id is not null loop perform dx_private.dx_bump('c_' || c); end loop;
  elsif tg_op = 'UPDATE' then
    for c in select courier_id from nt where courier_id is not null union select courier_id from ot where courier_id is not null loop
      perform dx_private.dx_bump('c_' || c);
    end loop;
  else
    for c in select distinct courier_id from ot where courier_id is not null loop perform dx_private.dx_bump('c_' || c); end loop;
  end if;
  return null;
end $$;
create trigger dx_orders_pulse_ins after insert on public.dx_orders referencing new table as nt
  for each statement execute function dx_private.dx_orders_pulse();
create trigger dx_orders_pulse_upd after update on public.dx_orders referencing old table as ot new table as nt
  for each statement execute function dx_private.dx_orders_pulse();
create trigger dx_orders_pulse_del after delete on public.dx_orders referencing old table as ot
  for each statement execute function dx_private.dx_orders_pulse();

-- what a courier sees of an order: enough to deliver it, nothing else
create function dx_private.dx_courier_json(o public.dx_orders) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('id', o.id, 'status', o.status, 'type', o.type, 'name', o.name, 'phone', o.phone, 'zone', o.zone,
    'address', o.address, 'landmark', o.landmark, 'lat', o.lat, 'lon', o.lon, 'when_slot', o.when_slot, 'pay', o.pay,
    'sticks', o.sticks, 'comment', o.comment, 'lines', o.lines, 'sub', o.sub, 'fee', o.fee, 'total', o.total,
    'lang', o.lang, 'created_at', o.created_at, 'handed_at', o.handed_at, 'done_at', o.done_at);
$$;

-- add a person or change a PIN; a new PIN signs that person out everywhere
create function dx_private.dx_set_person(p_role text, p_name text, p_pin text, p_sort int default 0) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid; v_pin text := upper(btrim(coalesce(p_pin, '')));
begin
  if p_role not in ('kassa', 'courier') then raise exception 'role must be kassa or courier'; end if;
  if p_role = 'courier' and v_pin !~ '^\d{4,8}$' then raise exception 'courier PIN: 4 to 8 digits'; end if;
  if v_pin !~ '^[A-Z0-9]{4,32}$' then raise exception 'PIN: 4 to 32 letters or digits'; end if;
  insert into dx_private.dx_people (role, name, pin_hash, sort)
  values (p_role, btrim(p_name), extensions.crypt(v_pin, extensions.gen_salt('bf', 8)), coalesce(p_sort, 0))
  on conflict (role, name) do update
    set pin_hash = excluded.pin_hash, sort = excluded.sort, active = true, fails = 0, locked_until = null
  returning id into v;
  update dx_private.dx_sessions set expires_at = now() where person_id = v and expires_at > now();
  return v;
end $$;

-- 5) Sign in / out. Wrong PINs are answered as data (not errors) so the failure counter is kept:
--    5 wrong PINs lock that login for 3 minutes. PINs are not case-sensitive.
create function public.dx_login(who text, pin text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_pin text := upper(btrim(coalesce(pin, '')));
  p dx_private.dx_people; hit dx_private.dx_people; tok text; wait_s int;
begin
  if v_pin !~ '^[A-Z0-9]{4,32}$' then return jsonb_build_object('error', 'wrong_pin'); end if;
  if who = 'kassa' then
    select ceil(extract(epoch from max(locked_until) - now()))::int into wait_s
      from dx_private.dx_people where role = 'kassa' and active and locked_until > now();
    if wait_s is not null then return jsonb_build_object('error', 'locked', 'wait', wait_s); end if;
    select * into hit from dx_private.dx_people
     where role = 'kassa' and active and pin_hash = extensions.crypt(v_pin, pin_hash) order by sort limit 1;
    if not found then
      update dx_private.dx_people
         set fails = case when fails + 1 >= 5 then 0 else fails + 1 end,
             locked_until = case when fails + 1 >= 5 then now() + interval '3 minutes' else locked_until end
       where role = 'kassa' and active;
      return jsonb_build_object('error', 'wrong_pin');
    end if;
    update dx_private.dx_people set fails = 0, locked_until = null where role = 'kassa';
  else
    select * into p from dx_private.dx_people where id::text = who and role = 'courier' and active;
    if not found then return jsonb_build_object('error', 'wrong_pin'); end if;
    if p.locked_until > now() then
      return jsonb_build_object('error', 'locked', 'wait', ceil(extract(epoch from p.locked_until - now()))::int);
    end if;
    if p.pin_hash <> extensions.crypt(v_pin, p.pin_hash) then
      update dx_private.dx_people
         set fails = case when fails + 1 >= 5 then 0 else fails + 1 end,
             locked_until = case when fails + 1 >= 5 then now() + interval '3 minutes' else locked_until end
       where id = p.id;
      return jsonb_build_object('error', 'wrong_pin');
    end if;
    update dx_private.dx_people set fails = 0, locked_until = null where id = p.id;
    hit := p;
  end if;
  tok := encode(extensions.gen_random_bytes(24), 'hex');
  insert into dx_private.dx_sessions (token_hash, person_id, role, expires_at)
  values (encode(extensions.digest(tok, 'sha256'), 'hex'), hit.id, hit.role, now() + interval '30 days');
  return jsonb_build_object('token', tok, 'role', hit.role, 'id', hit.id, 'name', hit.name);
end $$;

create function public.dx_logout(tok text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  update dx_private.dx_sessions set expires_at = now()
   where token_hash = encode(extensions.digest(coalesce(tok, ''), 'sha256'), 'hex') and expires_at > now();
  return found;
end $$;

-- names for the courier login screen
create function public.dx_courier_list() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) order by sort, name), '[]'::jsonb)
    from dx_private.dx_people where role = 'courier' and active;
$$;

-- 6) Restaurant functions (role 'kassa' only)
create function public.dx_staff_board(tok text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people;
begin
  me := dx_private.dx_who(tok, 'kassa');
  return jsonb_build_object(
    'me', jsonb_build_object('name', me.name),
    'orders', coalesce((select jsonb_agg(to_jsonb(o) - 'token' order by o.created_at desc)
                          from (select * from public.dx_orders
                                 where created_at >= now() - interval '3 days' or status not in ('done', 'cancelled')
                                 order by created_at desc limit 300) o), '[]'::jsonb),
    'couriers', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name,
                              'busy', (select count(*) from public.dx_orders x where x.courier_id = p.id and x.status = 'on_the_way'))
                            order by p.sort, p.name)
                          from dx_private.dx_people p where p.role = 'courier' and p.active), '[]'::jsonb));
end $$;

-- delivery: new -> accepted -> cooking -> on_the_way (a courier is chosen); only that courier marks it done.
-- pickup:   new -> accepted -> cooking -> ready -> done (the restaurant hands it over).
-- on_the_way again with another courier = hand the order to someone else.
create function public.dx_staff_set_status(tok text, order_id bigint, st text, courier uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; o public.dx_orders; c dx_private.dx_people; flow text[];
begin
  me := dx_private.dx_who(tok, 'kassa');
  select * into o from public.dx_orders where id = order_id for update;
  if not found then raise exception 'not_found'; end if;
  if o.status in ('done', 'cancelled') then raise exception 'final'; end if;
  if st = 'done' and o.type = 'delivery' then raise exception 'courier_only'; end if;
  if st is distinct from 'cancelled' then
    flow := case when o.type = 'delivery' then array['new', 'accepted', 'cooking', 'on_the_way']
                 else array['new', 'accepted', 'cooking', 'ready', 'done'] end;
    if array_position(flow, st) is null then raise exception 'bad_status'; end if;
    if array_position(flow, st) < array_position(flow, o.status)
       or (array_position(flow, st) = array_position(flow, o.status) and st <> 'on_the_way') then
      raise exception 'bad_status';
    end if;
  end if;
  if st = 'on_the_way' then
    select * into c from dx_private.dx_people where id = courier and role = 'courier' and active;
    if not found then raise exception 'need_courier'; end if;
    if o.status = 'on_the_way' and o.courier_id = c.id then return to_jsonb(o) - 'token'; end if;
  end if;
  update public.dx_orders
     set status = st, updated_at = now(),
         courier_id = case when st = 'on_the_way' then c.id else courier_id end,
         courier_name = case when st = 'on_the_way' then c.name else courier_name end,
         handed_at = case when st = 'on_the_way' then now() else handed_at end,
         done_at = case when st = 'done' then now() else done_at end,
         hist = hist || jsonb_build_array(jsonb_build_object('s', st, 'ts', now())
                || case when st = 'on_the_way' then jsonb_build_object('c', c.name) else '{}'::jsonb end)
   where id = order_id
  returning * into o;
  return to_jsonb(o) - 'token';
end $$;

-- stock switches, price edits and price resets: [{"id": "...", "price": 57000}, {"id": "...", "available": false}]
create function public.dx_staff_items(tok text, changes jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; ch jsonb; n int := 0;
begin
  me := dx_private.dx_who(tok, 'kassa');
  if jsonb_typeof(changes) is distinct from 'array' or jsonb_array_length(changes) > 200 then raise exception 'bad_changes'; end if;
  for ch in select * from jsonb_array_elements(changes) loop
    if ch ? 'price' then
      if coalesce(ch->>'price', '') !~ '^\d{1,9}$' then raise exception 'bad_price'; end if;
      if (ch->>'price')::int <= 0 then raise exception 'bad_price'; end if;
    end if;
    if ch ? 'available' and jsonb_typeof(ch->'available') <> 'boolean' then raise exception 'bad_changes'; end if;
    update public.dx_items
       set price = case when ch ? 'price' then (ch->>'price')::int else price end,
           available = case when ch ? 'available' then (ch->>'available')::boolean else available end,
           updated_at = now()
     where id = ch->>'id';
    if found then n := n + 1; end if;
  end loop;
  return n;
end $$;

-- "delete all test orders" (Settings tab)
create function public.dx_staff_wipe(tok text) returns int
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; n int;
begin
  me := dx_private.dx_who(tok, 'kassa');
  delete from public.dx_orders where true;
  get diagnostics n = row_count;
  return n;
end $$;

-- with two restaurant screens open, only one of them sends each Telegram message
create function public.dx_staff_claim_tg(tok text, order_id bigint, kind text default 'new') returns boolean
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people;
begin
  me := dx_private.dx_who(tok, 'kassa');
  if kind = 'done' then
    update public.dx_orders set tg_done_at = now() where id = order_id and status = 'done' and tg_done_at is null;
  else
    update public.dx_orders set tg_sent_at = now() where id = order_id and tg_sent_at is null;
  end if;
  return found;
end $$;

-- 7) Courier functions (role 'courier' only, and only that courier's orders)
create function public.dx_courier_board(tok text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me dx_private.dx_people;
  day0 timestamptz := date_trunc('day', now() at time zone 'Asia/Tashkent') at time zone 'Asia/Tashkent';
begin
  me := dx_private.dx_who(tok, 'courier');
  return jsonb_build_object(
    'me', jsonb_build_object('id', me.id, 'name', me.name),
    'active', coalesce((select jsonb_agg(dx_private.dx_courier_json(o) order by o.handed_at, o.id) from public.dx_orders o
                         where o.courier_id = me.id and o.status = 'on_the_way'), '[]'::jsonb),
    'done', coalesce((select jsonb_agg(dx_private.dx_courier_json(o) order by o.done_at desc) from public.dx_orders o
                       where o.courier_id = me.id and o.status = 'done' and o.done_at >= day0), '[]'::jsonb),
    'cancelled', coalesce((select jsonb_agg(o.id order by o.updated_at desc) from public.dx_orders o
                            where o.courier_id = me.id and o.status = 'cancelled' and o.updated_at >= day0), '[]'::jsonb));
end $$;

create function public.dx_courier_done(tok text, order_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; o public.dx_orders;
begin
  me := dx_private.dx_who(tok, 'courier');
  select * into o from public.dx_orders where id = order_id for update;
  if not found or o.courier_id is distinct from me.id then raise exception 'not_yours'; end if;
  if o.status = 'cancelled' then raise exception 'cancelled'; end if;
  if o.status = 'on_the_way' then
    update public.dx_orders
       set status = 'done', done_at = now(), updated_at = now(),
           hist = hist || jsonb_build_array(jsonb_build_object('s', 'done', 'ts', now(), 'c', me.name))
     where id = order_id
    returning * into o;
  elsif o.status <> 'done' then
    raise exception 'bad_status';
  end if;
  return dx_private.dx_courier_json(o);
end $$;

-- 8) Customer tracking, now with the courier's name while the order is on its way (replaces dx_my_orders)
create function public.dx_track_orders(tokens uuid[]) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', o.id, 'token', o.token, 'status', o.status, 'type', o.type, 'zone', o.zone,
    'address', o.address, 'landmark', o.landmark, 'when', o.when_slot, 'closed', o.closed_at_order,
    'pay', o.pay, 'sticks', o.sticks, 'lines', o.lines, 'sub', o.sub, 'fee', o.fee, 'total', o.total,
    'name', o.name, 'created_at', o.created_at, 'hist', o.hist, 'rating', o.rating,
    'courier', case when o.status in ('on_the_way', 'done') then o.courier_name end
  ) order by o.created_at desc), '[]'::jsonb)
  from (select * from public.dx_orders where token = any (tokens[1:20]) order by created_at desc limit 20) o;
$$;

-- 9) Live updates: the pages listen to dx_pulse
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'dx_pulse') then
    alter publication supabase_realtime add table public.dx_pulse;
  end if;
end $$;


-- ======================================================== from 20261209_2_remove_open_panel.sql

-- Donix, step 2: switch the PIN on (no more PIN-less "open panel").
-- After this, the old open-mode policies and functions match nobody, so orders and menu changes go
-- only through the session functions of step 1.
update public.dx_settings set data = data - 'openPanel', updated_at = now() where id = 1;


-- ======================================================== from 20261209_3_optional_tidy_up.sql

-- Donix, step 3 (optional tidy-up, run in the SQL editor whenever convenient).
-- Removes the old open-mode objects. They already do nothing after step 2; this only clears them away.
drop policy if exists dx_orders_staff_read on public.dx_orders;
drop policy if exists dx_orders_staff_delete on public.dx_orders;
drop policy if exists dx_items_staff_update on public.dx_items;
revoke select, delete on public.dx_orders from anon, authenticated;
revoke update (price, available, soon, updated_at) on public.dx_items from anon, authenticated;
revoke all on public.dx_pulse from anon, authenticated;
grant select on public.dx_pulse to anon, authenticated;
drop function if exists public.dx_set_status(bigint, text);
drop function if exists public.dx_claim_tg(bigint);
drop function if exists public.dx_is_staff();
drop function if exists public.dx_my_orders(uuid[]);   -- replaced by dx_track_orders
drop table if exists public.dx_staff;
do $$ begin
  if exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'dx_orders') then
    alter publication supabase_realtime drop table public.dx_orders;   -- the pages listen to dx_pulse now
  end if;
end $$;


-- ======================================================== from 20261210_4_courier_wallet.sql

-- Donix: courier wallet.
-- Couriers hand in all the cash they collect. Each delivered order credits the courier's wallet with the
-- zone's delivery amount (zone.courierPay if set, otherwise zone.fee), also when delivery was free for the customer.
-- From settings.cashoutMin (50 000) a courier can ask to cash out the whole balance; the restaurant approves,
-- then marks it paid when the money is handed over (or rejects it, which puts the money back in the wallet).

alter table public.dx_orders add column if not exists courier_pay int;

create table if not exists dx_private.dx_payouts (
  id bigint generated always as identity primary key,
  courier_id uuid not null references dx_private.dx_people(id) on delete cascade,
  amount int not null check (amount > 0),
  status text not null default 'pending' check (status in ('pending', 'approved', 'paid', 'rejected', 'cancelled')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  paid_at timestamptz
);
create index if not exists dx_payouts_courier_idx on dx_private.dx_payouts (courier_id, status);
alter table dx_private.dx_payouts enable row level security;

update public.dx_settings set data = data || '{"cashoutMin": 50000}'::jsonb, updated_at = now()
 where id = 1 and not (data ? 'cashoutMin');

-- what a delivered order pays the courier
create function dx_private.dx_pay_for(o public.dx_orders) returns int
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select coalesce((z->>'courierPay')::int, (z->>'fee')::int)
       from public.dx_settings s, jsonb_array_elements(s.data->'zones') z
      where s.id = 1 and z->>'id' = o.zone limit 1),
    o.fee, 0);
$$;

-- one courier's wallet: earned in total and today, what is still available, the open request and the last payouts
create function dx_private.dx_wallet(cid uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  day0 timestamptz := date_trunc('day', now() at time zone 'Asia/Tashkent') at time zone 'Asia/Tashkent';
  earned bigint; today bigint; held bigint; mn int;
begin
  select coalesce(sum(courier_pay), 0), coalesce(sum(courier_pay) filter (where done_at >= day0), 0)
    into earned, today from public.dx_orders where courier_id = cid and status = 'done';
  select coalesce(sum(amount), 0) into held
    from dx_private.dx_payouts where courier_id = cid and status in ('pending', 'approved', 'paid');
  select coalesce((data->>'cashoutMin')::int, 50000) into mn from public.dx_settings where id = 1;
  return jsonb_build_object(
    'earned', earned, 'today', today, 'available', earned - held, 'min', coalesce(mn, 50000),
    'open', (select to_jsonb(p) - 'courier_id' from dx_private.dx_payouts p
              where p.courier_id = cid and p.status in ('pending', 'approved') order by p.id desc limit 1),
    'history', coalesce((select jsonb_agg(to_jsonb(p) - 'courier_id' order by p.id desc)
                           from (select * from dx_private.dx_payouts where courier_id = cid order by id desc limit 10) p), '[]'::jsonb));
end $$;

create or replace function dx_private.dx_courier_json(o public.dx_orders) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('id', o.id, 'status', o.status, 'type', o.type, 'name', o.name, 'phone', o.phone, 'zone', o.zone,
    'address', o.address, 'landmark', o.landmark, 'lat', o.lat, 'lon', o.lon, 'when_slot', o.when_slot, 'pay', o.pay,
    'sticks', o.sticks, 'comment', o.comment, 'lines', o.lines, 'sub', o.sub, 'fee', o.fee, 'total', o.total,
    'lang', o.lang, 'created_at', o.created_at, 'handed_at', o.handed_at, 'done_at', o.done_at, 'courier_pay', o.courier_pay);
$$;

-- delivered: the courier's pay is fixed at this moment, so later rate changes do not rewrite past days
create or replace function public.dx_courier_done(tok text, order_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; o public.dx_orders;
begin
  me := dx_private.dx_who(tok, 'courier');
  select * into o from public.dx_orders where id = order_id for update;
  if not found or o.courier_id is distinct from me.id then raise exception 'not_yours'; end if;
  if o.status = 'cancelled' then raise exception 'cancelled'; end if;
  if o.status = 'on_the_way' then
    update public.dx_orders
       set status = 'done', done_at = now(), updated_at = now(), courier_pay = dx_private.dx_pay_for(o),
           hist = hist || jsonb_build_array(jsonb_build_object('s', 'done', 'ts', now(), 'c', me.name))
     where id = order_id
    returning * into o;
  elsif o.status <> 'done' then
    raise exception 'bad_status';
  end if;
  return dx_private.dx_courier_json(o);
end $$;

create or replace function public.dx_courier_board(tok text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  me dx_private.dx_people;
  day0 timestamptz := date_trunc('day', now() at time zone 'Asia/Tashkent') at time zone 'Asia/Tashkent';
begin
  me := dx_private.dx_who(tok, 'courier');
  return jsonb_build_object(
    'me', jsonb_build_object('id', me.id, 'name', me.name),
    'active', coalesce((select jsonb_agg(dx_private.dx_courier_json(o) order by o.handed_at, o.id) from public.dx_orders o
                         where o.courier_id = me.id and o.status = 'on_the_way'), '[]'::jsonb),
    'done', coalesce((select jsonb_agg(dx_private.dx_courier_json(o) order by o.done_at desc) from public.dx_orders o
                       where o.courier_id = me.id and o.status = 'done' and o.done_at >= day0), '[]'::jsonb),
    'cancelled', coalesce((select jsonb_agg(o.id order by o.updated_at desc) from public.dx_orders o
                            where o.courier_id = me.id and o.status = 'cancelled' and o.updated_at >= day0), '[]'::jsonb),
    'wallet', dx_private.dx_wallet(me.id));
end $$;

-- the courier asks to cash out the whole available balance (one open request at a time)
create function public.dx_courier_cashout(tok text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; w jsonb;
begin
  me := dx_private.dx_who(tok, 'courier');
  perform 1 from dx_private.dx_people where id = me.id for update;   -- two quick taps still make one request
  w := dx_private.dx_wallet(me.id);
  if jsonb_typeof(w->'open') = 'object' then raise exception 'open_request'; end if;
  if (w->>'available')::bigint < (w->>'min')::int then raise exception 'below_min'; end if;
  insert into dx_private.dx_payouts (courier_id, amount) values (me.id, (w->>'available')::int);
  perform dx_private.dx_bump('board');
  perform dx_private.dx_bump('c_' || me.id);
  return dx_private.dx_wallet(me.id);
end $$;

-- the courier takes back a request the restaurant has not answered yet
create function public.dx_courier_cashout_cancel(tok text, payout_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people;
begin
  me := dx_private.dx_who(tok, 'courier');
  update dx_private.dx_payouts set status = 'cancelled', decided_at = now()
   where id = payout_id and courier_id = me.id and status = 'pending';
  if not found then raise exception 'not_pending'; end if;
  perform dx_private.dx_bump('board');
  perform dx_private.dx_bump('c_' || me.id);
  return dx_private.dx_wallet(me.id);
end $$;

-- the restaurant: approve -> paid, or reject (pending or approved)
create function public.dx_staff_payout(tok text, payout_id bigint, act text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; p dx_private.dx_payouts;
begin
  me := dx_private.dx_who(tok, 'kassa');
  select * into p from dx_private.dx_payouts where id = payout_id for update;
  if not found then raise exception 'not_found'; end if;
  if act = 'approve' and p.status = 'pending' then
    update dx_private.dx_payouts set status = 'approved', decided_at = now() where id = p.id returning * into p;
  elsif act = 'paid' and p.status = 'approved' then
    update dx_private.dx_payouts set status = 'paid', paid_at = now() where id = p.id returning * into p;
  elsif act = 'reject' and p.status in ('pending', 'approved') then
    update dx_private.dx_payouts set status = 'rejected', decided_at = now() where id = p.id returning * into p;
  else
    raise exception 'bad_payout_step';
  end if;
  perform dx_private.dx_bump('board');
  perform dx_private.dx_bump('c_' || p.courier_id);
  return to_jsonb(p) - 'courier_id';
end $$;

create or replace function public.dx_staff_board(tok text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people;
begin
  me := dx_private.dx_who(tok, 'kassa');
  return jsonb_build_object(
    'me', jsonb_build_object('name', me.name),
    'orders', coalesce((select jsonb_agg(to_jsonb(o) - 'token' order by o.created_at desc)
                          from (select * from public.dx_orders
                                 where created_at >= now() - interval '3 days' or status not in ('done', 'cancelled')
                                 order by created_at desc limit 300) o), '[]'::jsonb),
    'couriers', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name,
                              'busy', (select count(*) from public.dx_orders x where x.courier_id = p.id and x.status = 'on_the_way'),
                              'wallet', dx_private.dx_wallet(p.id) - 'history' - 'open')
                            order by p.sort, p.name)
                          from dx_private.dx_people p where p.role = 'courier' and p.active), '[]'::jsonb),
    'payouts', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'courier_id', x.courier_id, 'courier', pe.name,
                              'amount', x.amount, 'status', x.status, 'created_at', x.created_at,
                              'decided_at', x.decided_at, 'paid_at', x.paid_at) order by x.id desc)
                          from (select * from dx_private.dx_payouts
                                 where status in ('pending', 'approved') or created_at >= now() - interval '7 days'
                                 order by id desc limit 50) x
                          join dx_private.dx_people pe on pe.id = x.courier_id), '[]'::jsonb));
end $$;

-- "delete all test orders" also clears the test wallets
create or replace function public.dx_staff_wipe(tok text) returns int
language plpgsql security definer set search_path = public as $$
declare me dx_private.dx_people; n int;
begin
  me := dx_private.dx_who(tok, 'kassa');
  delete from dx_private.dx_payouts where true;
  delete from public.dx_orders where true;
  get diagnostics n = row_count;
  return n;
end $$;

