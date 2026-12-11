"""Donix smoke test: the Donix pages against the e2e fake database (renamed dx_), one order end to end."""
import sys, json, os
sys.path.insert(0, os.environ.get('SX_TESTS', os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../sushi-xan/tests')))   # the Sushi Xan test harness
import e2e
from e2e import check, txt, wait_text, shot, overflow, watch
from playwright.sync_api import sync_playwright

e2e.REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
e2e.ORIGIN = ORIGIN = 'https://toxirovteacher.github.io/donix/'
e2e.SHOTS = SHOTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'shots')
os.makedirs(SHOTS, exist_ok=True)
e2e.FAKE_SRC = e2e.FAKE_SRC.replace('sx_', 'dx_')
import inspect
exec(inspect.getsource(e2e.Env).replace("'/sushi-xan/'", "'/donix/'").replace("len('/sushi-xan/')", "len('/donix/')"), e2e.__dict__)
menu = json.load(open(os.path.join(e2e.REPO, 'data/menu.json'), encoding='utf-8'))
sql = open(os.path.join(e2e.REPO, 'supabase/migrations/20261210_1_donix_platform.sql'), encoding='utf-8').read()
SET = json.loads(sql.split("insert into public.dx_settings (id, data) values (1, '", 1)[1].split("'::jsonb)", 1)[0].replace("''", "'"))
SET['cashoutMin'] = 50000
for z in SET['zones']: z['courierPay'] = z.get('courierPay', z['fee']); z['fee'] = 0   # delivery is free at Donix (11 Dec)
SET['minOrder'] = 20000; SET['sample'] = [k for k in SET['sample'] if k != 'minOrder']   # minimum order for delivery: 20 000 (11 Dec)

def seed():
    items = [dict({'comp_uz': '', 'comp_ru': '', 'pcs': None, 'tag': None, 'img': None, 'soon': False, 'grams': None}, **i,
                  available=True, updated_at='2026-12-09T05:00:00+00:00') for i in menu['items']]
    people = [dict(p, active=True, fails=0, locked_until=None) for p in e2e.PEOPLE]
    return {'cats': menu['cats'], 'items': items, 'settings': dict(SET), 'orders': [], 'seq': 1001,
            'people': people, 'sessions': {}, 'pulse': {}}

def ctx_for(browser):
    ctx = browser.new_context(viewport={'width': 390, 'height': 844}, locale='uz-UZ', timezone_id='Asia/Tashkent', device_scale_factor=2)
    ctx.clock.set_fixed_time(e2e.T_OPEN)
    ctx.add_init_script("try { localStorage.setItem('dx2_langOk', '1'); } catch (e) {}")
    return ctx

with sync_playwright() as pw:
    browser = pw.chromium.launch()
    ctx = ctx_for(browser)
    env = e2e.Env(ctx, seed())
    c = watch(ctx.new_page(), 'client')
    c.goto(ORIGIN)
    c.wait_for_function("document.querySelectorAll('#menu .card').length >= 45 && !!document.querySelector('#facts')", timeout=15000)
    c.wait_for_timeout(400)
    page = txt(c, 'body')
    check('customer: the hero says delivery is free, and the first banner is free delivery', 'Yetkazib berish bepul' in txt(c, '#facts') and txt(c, '#promos').strip().startswith('Bepul yetkazish'), txt(c, '#promos')[:120])
    check('customer: Donix name, its menu sections and no Sushi Xan anywhere',
          'Donix' in c.title() and all(x in page for x in ('Lavash va tvister', 'Burgerlar', 'Pizza', 'Hot-dog', 'Sneklar', 'Souslar', 'Bo‘mba set'))
          and 'Sushi' not in page and 'SUSHI' not in page, c.title())
    check('customer: prices as on the Donix menu', '85 000' in txt(c, '[data-ctl="pz-donix-l"]') or '85 000' in page, txt(c, '#menu')[:200])
    check('customer: phone page fits 390 px', overflow(c) <= 0, overflow(c))
    shot(c, 'c-390-top.png')
    c.evaluate("window.scrollTo(0, document.body.scrollHeight)"); c.wait_for_timeout(400)
    foot = txt(c, '#foot')
    check('customer: footer lists both branches with their phones', 'Hokimiyat filiali: +998 97 064 65 00' in foot and 'Eco bozor filiali: +998 50 175 14 14' in foot
          and 'Xaritada ochish' not in foot, foot[:400])
    shot(c, 'c-390-foot.png')
    c.evaluate("window.scrollTo(0, 0)")
    e2e.add_item(c, 'twister'); e2e.add_item(c, 'pz-pepperoni-s')
    e2e.open_cart(c)
    check('customer: the cart offers Donix add-ons (fries, sauces)', 'Fri' in txt(c, '.sheet.show') and 'sous' in txt(c, '.sheet.show').lower(), txt(c, '.sheet.show')[:300])
    e2e.to_checkout(c)
    co = txt(c, '.sheet.show:not(.under)')
    check('customer: checkout has no chopsticks', 'Tayoqcha' not in co and 'tayoqcha' not in co, co[:300])
    zones_txt = c.evaluate(r"""[...document.querySelectorAll(".sheet.show:not(.under) [data-k='zone']")].map(b => b.innerText.replace(/\s+/g, ' ').trim())""")
    check('customer: every delivery area says Bepul, none says 0 so‘m', len(zones_txt) == 3 and all(z.endswith('Bepul') for z in zones_txt), zones_txt)
    shot(c, 'c-390-checkout.png')
    e2e.fill_checkout(c, 'Test Donix', '901234567', address='Mustaqillik 5', landmark='Hokimiyat yonida')
    e2e.submit(c)
    title = e2e.wait_tracking(c)
    check('customer: order placed', title == 'Buyurtma #1001', title)
    trk = txt(c, '#overlay')
    check('customer: the receipt has free delivery and the total is just the food', 'Bepul' in trk and '74 000' in trk, trk[:400])
    shot(c, 'c-390-tracking.png')

    r = e2e.open_rest(ctx)
    ok = wait_text(r, '.ocard[data-order="1001"]', 'Tvister', 6000)
    card = txt(r, '.ocard[data-order="1001"]')
    check('restaurant: the ticket shows no delivery charge', '(Yetkazish' not in card and '74 000' in card, card[:300])
    check('restaurant: the order arrives with its lines, no chopsticks line', ok and 'Peperoni, kichik' in card and 'Tayoqcha' not in card and 'DONIX' in txt(r, '.bar'), card[:300])
    shot(r, 'r-1280-orders.png')
    for st in ('Qabul qilindi', 'Tayyorlanmoqda'):
        check(f'restaurant: status → {st}', e2e.advance(r, 1001, st), txt(r, '.ocard[data-order="1001"] .ost'))
    check('restaurant: handed to a courier', e2e.assign(r, 1001, 'Sardor'), txt(r, '.ocard[data-order="1001"] .ost'))
    r.click('[data-act="tab"][data-v="settings"]'); r.wait_for_timeout(500)
    check('restaurant: settings show no bot cards (no Donix bot server yet), the device box is there',
          r.query_selector('#botsPanel') is None and r.query_selector('#devicePanel') is not None, txt(r, '#view')[:200])
    shot(r, 'r-1280-settings.png', full=True)
    r.click('[data-act="tab"][data-v="menu"]'); r.wait_for_timeout(500)
    shot(r, 'r-1280-menu.png')

    k = e2e.open_courier(ctx, 'Sardor')
    ok = wait_text(k, '#view', '#1001', 6000)
    check('courier: Sardor sees order #1001 with the address and the cash to collect', ok and 'Mustaqillik 5' in txt(k, '#view'), txt(k, '#view')[:300])
    shot(k, 'k-390-order.png')
    check('blocked requests', not env.blocked, env.blocked[:5])
    browser.close()
ok_n = sum(1 for x in e2e.RESULTS if x[1]); print(f"\n{ok_n}/{len(e2e.RESULTS)} checks passed; page errors: {e2e.PAGE_ERRORS[:5]}")
