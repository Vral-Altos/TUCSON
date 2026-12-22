"""TUCSON end to end, on the emulators (README, "End-to-end test").

Drives a release build in headless Chromium with the mouse and keyboard only
(Flutter semantics stay off, as for a real user) and checks what lands in
Firestore: quick entry with tokens, Tab / ⌘↵ chains, branches with conditions
and a taken scenario, status keys, undo / redo, delete and restore, moving,
linking by the handle, the Timescale (create, move, resize, draw a range),
calendar events (their colour; dragging writes Google Calendar, a local
stand-in; undo puts them back), the vertical timescale, the palette, the
read-only phone layout, both themes, and no errors.

    python3 e2e/tucson_e2e.py <screenshot dir>
"""
import datetime as dt
import json
import os
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from playwright.sync_api import sync_playwright
# The shared VA browser (meshes/agent_mesh/python/va_browser.py): watchable live in Genie.
from pathlib import Path as _Path
sys.path.insert(0, next(str(p / 'meshes/agent_mesh/python') for p in _Path(__file__).resolve().parents
                        if (p / 'meshes/agent_mesh/python').is_dir()))
from va_browser import launch as va_launch  # noqa: E402

URL = os.environ.get('TUCSON_E2E_URL', 'http://localhost:5056/')
CAL_PORT = int(os.environ.get('TUCSON_E2E_CALENDAR_PORT', '5057'))
DB = 'http://127.0.0.1:8087/v1/projects/vral-altos/databases/platform/documents'
OUT = sys.argv[1]
W, H = 1440, 900
SGT = dt.timezone(dt.timedelta(hours=8))
failures = []
# The phone's Event sheet (390×844): where its fields and buttons are.
SHEET = {'title': (195, 632), 'start': (318, 668), 'save': (345, 820), 'delete': (40, 820)}
SHEET_TOP_BAR = None

# Google Calendar for the app's writes (built with CALENDAR_API_BASE pointing
# here and CALENDAR_TEST_TOKEN=e2e, emulator builds only).
CAL = {}
CAL_WRITES = []


class _Calendar(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, body=None):
        self.send_response(code)
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Headers', 'Authorization, Content-Type')
        self.send_header('Access-Control-Allow-Methods', 'GET, PATCH, POST, DELETE')
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        if body is not None:
            self.wfile.write(json.dumps(body).encode())

    def do_OPTIONS(self):
        self._send(204)

    def _event(self):
        if self.headers.get('Authorization') != 'Bearer e2e':
            self._send(401, {'error': {'message': 'bad token'}})
            return None
        return self.path.split('?')[0].rsplit('/', 1)[1]

    def do_GET(self):
        eid = self._event()
        if eid is not None:
            self._send(200, CAL[eid]) if eid in CAL else self._send(404, {})

    def do_PATCH(self):
        eid = self._event()
        if eid is None:
            return
        CAL_WRITES.append(f'PATCH {eid}')
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        CAL[eid].update(body)
        self._send(200, CAL[eid])

    def do_POST(self):  # insert (with the app's own id), or move
        if self._event() is None:
            return
        n = int(self.headers.get('Content-Length') or 0)
        body = json.loads(self.rfile.read(n)) if n else {}
        path = self.path.split('?')[0]
        if path.endswith('/move'):
            eid = path.rsplit('/', 2)[1]
            CAL_WRITES.append(f'MOVE {eid}')
            self._send(200, CAL[eid])
            return
        if body.get('id') in CAL:
            self._send(409, {'error': {'message': 'The requested identifier already exists.'}})
            return
        CAL_WRITES.append(f"INSERT {body.get('id')}")
        CAL[body['id']] = {**body, 'status': 'confirmed'}
        self._send(200, CAL[body['id']])

    def do_DELETE(self):
        eid = self._event()
        if eid is None:
            return
        CAL_WRITES.append(f'DELETE {eid}')
        CAL[eid]['status'] = 'cancelled'
        self._send(204)


threading.Thread(target=ThreadingHTTPServer(('127.0.0.1', CAL_PORT), _Calendar).serve_forever, daemon=True).start()


def png_rgb(data):
    """(width, height, pixel(x, y) -> (r, g, b)) of an 8-bit RGB/RGBA PNG."""
    import struct
    import zlib
    pos, idat, w, h, ch = 8, b'', 0, 0, 3
    while pos < len(data):
        n, kind = struct.unpack('>I4s', data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if kind == b'IHDR':
            w, h, _, color = struct.unpack('>IIBB', body[:10])
            ch = 4 if color == 6 else 3
        elif kind == b'IDAT':
            idat += body
        pos += 12 + n
    raw, stride, rows, prev = zlib.decompress(idat), w * ch, [], bytearray(w * ch)
    for y in range(h):
        f, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - ch] if i >= ch else 0
            b, c = prev[i], (prev[i - ch] if i >= ch else 0)
            if f == 1:
                line[i] = (line[i] + a) & 255
            elif f == 2:
                line[i] = (line[i] + b) & 255
            elif f == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        prev = line
    return w, h, lambda x, y: tuple(rows[y][x * ch:x * ch + 3])


def page_has_dialog(page):
    """A Material picker dialog would dim the page: the top bar's colour changes."""
    w, h, px = png_rgb(page.screenshot())
    return px(w // 2, 26) != SHEET_TOP_BAR


def check(cond, what):
    print(('ok   ' if cond else 'FAIL ') + what)
    if not cond:
        failures.append(what)


def clear():
    req = urllib.request.Request(
        'http://127.0.0.1:8087/emulator/v1/projects/vral-altos/databases/platform/documents', method='DELETE')
    urllib.request.urlopen(req).read()


def plain(v):
    (k, x), = v.items()
    if k == 'integerValue': return int(x)
    if k == 'doubleValue': return float(x)
    if k == 'timestampValue': return dt.datetime.fromisoformat(x.replace('Z', '+00:00')).astimezone(SGT)
    if k == 'nullValue': return None
    return x


def docs(collection):
    req = urllib.request.Request(f'{DB}/{collection}?pageSize=300', headers={'Authorization': 'Bearer owner'})
    out = {}
    for d in json.load(urllib.request.urlopen(req)).get('documents', []):
        out[d['name'].rsplit('/', 1)[1]] = {k: plain(v) for k, v in d.get('fields', {}).items()}
    return out


def by_title(title):
    return next(((i, n) for i, n in docs('tucson_plan_nodes').items() if n['title'] == title), (None, None))


def links_between(a, b):
    return [l for l in docs('tucson_plan_links').values() if l['from'] == a and l['to'] == b]


def encode(v):
    if v is None: return {'nullValue': None}
    if isinstance(v, bool): return {'booleanValue': v}
    if isinstance(v, int): return {'integerValue': str(v)}
    if isinstance(v, float): return {'doubleValue': v}
    if isinstance(v, dt.datetime): return {'timestampValue': v.astimezone(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}
    if isinstance(v, dict): return {'mapValue': {'fields': {k: encode(x) for k, x in v.items()}}}
    if isinstance(v, list): return {'arrayValue': {'values': [encode(x) for x in v]}}
    return {'stringValue': v}


def put(path, fields):
    """Writes a document as TUCSON's server would (IAM: rules bypassed)."""
    req = urllib.request.Request(f'{DB}/{path}', data=json.dumps({'fields': {k: encode(v) for k, v in fields.items()}}).encode(),
                                 method='PATCH', headers={'Authorization': 'Bearer owner', 'Content-Type': 'application/json'})
    urllib.request.urlopen(req).read()


def sign_in(page):
    page.goto(URL)
    page.wait_for_selector('flt-glass-pane', state='attached', timeout=60000)
    page.wait_for_timeout(2500)
    vp = page.viewport_size
    page.screenshot(path=f'{OUT}/00_sign_in_{vp["width"]}.png')
    with page.expect_popup() as pop:
        page.mouse.click(vp['width'] / 2, vp['height'] / 2 + 73)  # "Sign in with Google"
    p = pop.value
    p.wait_for_load_state()
    p.get_by_text('Add new account').click()
    p.locator('#email-input').fill('siddharth.chitikela@gmail.com')
    p.locator('#display-name-input').fill('Operator')
    p.locator('#sign-in').click()
    page.wait_for_timeout(3500)
    page.evaluate("document.querySelectorAll('.firebase-emulator-warning').forEach(e => e.remove())")


def entry(page, text, then='Enter'):
    page.keyboard.type(text, delay=30)
    page.keyboard.press(then)
    page.wait_for_timeout(250)


def until(page, read, timeout=8000):
    """[read]'s first truthy value, asked every 200 ms: a write lands when it lands."""
    for _ in range(timeout // 200):
        if value := read():
            return value
        page.wait_for_timeout(200)
    return read()


def settle(page, ms=700):
    page.wait_for_timeout(ms)


def find(page, query):
    """⌘K, type, ↵: the node is flown to the centre (or placed there) and selected."""
    page.keyboard.press('Meta+k')
    page.wait_for_timeout(300)
    page.keyboard.type(query, delay=20)
    page.wait_for_timeout(200)
    page.keyboard.press('Enter')
    page.wait_for_timeout(700)


clear()
with sync_playwright() as pw:
    browser = va_launch(pw, title='TUCSON E2E')
    page = browser.new_page(viewport={'width': W, 'height': H}, color_scheme='dark')
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))
    page.on('console', lambda m: errors.append(m.text) if m.type == 'error' else None)
    sign_in(page)
    for _ in range(60):  # until the plan has opened, however busy the machine
        if len(docs('tucson_plan_canvases')) == 2:
            break
        settle(page, 500)
    settle(page, 1500)
    canvases = docs('tucson_plan_canvases')
    check(sorted((c['name'], c['kind']) for c in canvases.values()) == [('Plan', 'flow'), ('Schedule', 'timescale')],
          'a new plan gets a Flow and a Timescale canvas')
    page.screenshot(path=f'{OUT}/01_empty.png')

    # ── Flow: one chain of thought, typed ───────────────────────────────
    today = dt.datetime.now(SGT).replace(hour=0, minute=0, second=0, microsecond=0)
    page.mouse.dblclick(200, 260)
    settle(page, 400)
    entry(page, 'Launch TUCSON #goal !!', 'Tab')
    entry(page, 'Build the app', 'Tab')
    entry(page, 'Timescale canvas #ms ^fri', 'Tab')
    entry(page, 'Lane packing #task @tmr @9-11', 'Meta+Enter')
    entry(page, 'Ruler labels ~2h', 'Enter')
    page.keyboard.press('Escape')
    settle(page)
    page.screenshot(path=f'{OUT}/02_chain.png')
    g, goal = by_title('Launch TUCSON')
    p, proj = by_title('Build the app')
    m, ms = by_title('Timescale canvas')
    lp, lane = by_title('Lane packing')
    rl, ruler = by_title('Ruler labels')
    check(goal and goal['kind'] == 'goal' and goal['priority'] == 2, 'goal with !! priority')
    check(proj and proj['kind'] == 'project', 'Tab from a goal makes a project')
    friday = today + dt.timedelta(days=(4 - today.weekday()) % 7)
    check(ms and ms['kind'] == 'milestone' and ms['dueAt'] == friday.replace(hour=23, minute=59), '#ms ^fri: milestone due Friday')
    tmr = today + dt.timedelta(days=1)
    check(lane and lane['startAt'] == tmr.replace(hour=9) and lane['endAt'] == tmr.replace(hour=11), '@tmr @9-11 schedules it')
    check(ruler and ruler['kind'] == 'task' and ruler['startAt'] is None, '⌘↵ sibling keeps the kind; a duration alone schedules nothing')
    check(all(links_between(a, b) and links_between(a, b)[0]['kind'] == 'breakdown'
              for a, b in [(g, p), (p, m), (m, lp), (m, rl)]), 'each step is a breakdown link from its parent')

    # ── Scenarios: a decision with two branches ─────────────────────────
    page.mouse.dblclick(200, 640)
    settle(page, 400)
    entry(page, 'Visa outcome #decision', 'Tab')
    entry(page, 'Book flights', 'Meta+Enter')
    entry(page, 'File an appeal', 'Enter')
    page.keyboard.press('Escape')
    settle(page)
    d, _ = by_title('Visa outcome')
    bf, _ = by_title('Book flights')
    fa, _ = by_title('File an appeal')
    b1, b2 = links_between(d, bf), links_between(d, fa)
    check(b1 and b2 and b1[0]['kind'] == b2[0]['kind'] == 'branch' and b1[0]['outcome'] == 'pending',
          "a decision's children are pending branches")
    # Centre the decision; its first branch's label sits midway to the first child.
    find(page, 'Visa')
    page.screenshot(path=f'{OUT}/03_decision.png')
    page.mouse.click(W / 2, H / 2 + 200)  # empty canvas: clear the selection, keep the focus
    settle(page, 300)
    page.mouse.click(W / 2 + 114 + 85, H / 2)  # the first branch's condition pill
    settle(page, 300)
    page.keyboard.press('Enter')  # edit the condition
    settle(page, 300)
    entry(page, 'Approved')
    page.keyboard.press('y')  # take this branch
    settle(page)
    links = docs('tucson_plan_links')
    taken = [l for l in links.values() if l['from'] == d and l['to'] == bf]
    other = [l for l in links.values() if l['from'] == d and l['to'] == fa]
    check(taken and taken[0]['condition'] == 'Approved', 'condition typed on the branch')
    check(taken and taken[0]['outcome'] == 'taken' and other and other[0]['outcome'] == 'rejected',
          'Y takes the branch and rejects the alternative')
    page.keyboard.press('Escape')
    page.screenshot(path=f'{OUT}/04_branch_taken.png')

    # ── Status keys, undo and redo ──────────────────────────────────────
    find(page, 'Lane packing')
    page.keyboard.press('d')
    settle(page)
    check(docs('tucson_plan_nodes')[lp]['status'] == 'done', 'D marks the selection done')
    page.keyboard.press('Meta+z')
    settle(page)
    check(docs('tucson_plan_nodes')[lp]['status'] == 'planned', '⌘Z undoes it')
    page.keyboard.press('Meta+Shift+z')
    settle(page)
    check(docs('tucson_plan_nodes')[lp]['status'] == 'done', '⌘⇧Z redoes it')

    # ── Delete and restore (with its link) ──────────────────────────────
    find(page, 'Ruler labels')
    page.keyboard.press('Backspace')
    settle(page)
    check(rl not in docs('tucson_plan_nodes') and not links_between(m, rl), 'Backspace deletes the node and its link')
    page.keyboard.press('Meta+z')
    settle(page)
    check(rl in docs('tucson_plan_nodes') and links_between(m, rl), '⌘Z restores both')

    # ── Move by dragging ────────────────────────────────────────────────
    find(page, 'Build the app')
    pid = f"{next(i for i, c in docs('tucson_plan_canvases').items() if c['name'] == 'Plan')}__{p}"
    before = docs('tucson_plan_placements')[pid]
    page.mouse.move(W / 2, H / 2)
    page.mouse.down()
    page.mouse.move(W / 2 + 100, H / 2 + 60, steps=12)
    page.mouse.up()
    settle(page)
    after = docs('tucson_plan_placements')[pid]
    check(abs((after['x'] - before['x']) - 100) < 3 and abs((after['y'] - before['y']) - 60) < 3, 'dragging moves the card')

    # ── The Standing Order: P pins, O shows it ──────────────────────────
    page.keyboard.press('p')
    settle(page)
    check(docs('tucson_plan_nodes')[p].get('pin') == 1, 'P pins the selection to the Standing Order (rules accept it)')
    page.keyboard.press('o')
    settle(page)
    page.screenshot(path=f'{OUT}/04b_standing_order.png')
    # Its header drags it anywhere (the canvas underneath stays put); kept per browser.
    settle(page, 900)
    plan_view = lambda: {k: v for k, v in next(c for c in docs('tucson_plan_canvases').values() if c['name'] == 'Plan').items() if k in ('viewX', 'viewY', 'viewScale')}
    view_before = plan_view()
    page.mouse.move(110, 40)
    page.mouse.down()
    page.mouse.move(410, 240, steps=12)
    page.mouse.up()
    settle(page, 1200)
    page.screenshot(path=f'{OUT}/04c_standing_order_moved.png')
    check(page.evaluate("localStorage.getItem('tucson.panel.uso')") == '312.0,212.0' and plan_view() == view_before,
          f"dragging a panel's header moves it (kept: {page.evaluate("localStorage.getItem('tucson.panel.uso')")}), not the canvas")
    page.mouse.click(330, 238)  # its grip, twice (as a person: Flutter ignores taps < 40 ms apart)
    page.wait_for_timeout(120)
    page.mouse.click(330, 238)
    settle(page, 900)
    check(page.evaluate("localStorage.getItem('tucson.panel.uso')") == '', 'double-clicking the grip docks it again')
    page.keyboard.press('o')
    page.keyboard.press('Meta+z')
    settle(page)
    check('pin' not in docs('tucson_plan_nodes')[p], '⌘Z unpins it')

    # ── Link by the handle ──────────────────────────────────────────────
    page.mouse.click(W / 2, H - 120)
    page.keyboard.press('Escape')
    page.mouse.dblclick(180, H - 120)
    settle(page, 300)
    entry(page, 'Write release notes')
    page.mouse.dblclick(760, H - 120)
    settle(page, 300)
    entry(page, 'Publish')
    page.keyboard.press('Escape')
    settle(page)
    page.mouse.move(180 + 200, H - 120)  # over the card's right end: the handle shows
    settle(page, 200)
    page.mouse.move(180 + 228 + 16, H - 120)  # onto the handle
    page.mouse.down()
    page.mouse.move(760 + 100, H - 120, steps=15)
    page.screenshot(path=f'{OUT}/05_linking.png')
    page.mouse.up()
    settle(page)
    wr, _ = by_title('Write release notes')
    pu, _ = by_title('Publish')
    made = links_between(wr, pu)
    check(made and made[0]['kind'] == 'dependency', 'dragging the handle onto a node links them (task → task: dependency)')

    # ── Palette ─────────────────────────────────────────────────────────
    page.keyboard.press('Meta+j')
    settle(page, 400)
    page.screenshot(path=f'{OUT}/06_next_actions.png')
    page.keyboard.press('Escape')
    page.mouse.click(W - 40, 40)
    page.keyboard.press('f')
    settle(page)
    page.screenshot(path=f'{OUT}/07_flow.png')

    # ── Timescale ───────────────────────────────────────────────────────
    page.keyboard.press('Meta+2')
    settle(page, 1200)
    page.mouse.click(W - 40, H - 60)
    page.keyboard.press('t')
    settle(page, 600)
    t0 = time.time()
    now = dt.datetime.now(SGT)

    def x_of(t):  # 60 px an hour, now at 30% of the width
        return W * 0.3 + (t - now).total_seconds() / 60

    slot = (now + dt.timedelta(hours=2)).replace(minute=0, second=0, microsecond=0)
    page.mouse.dblclick(x_of(slot) + 2, 140)  # lane 1 (y 120–160 on screen)
    settle(page, 300)
    entry(page, 'Deep work ~2h')
    page.keyboard.press('Escape')
    settle(page)
    dw, deep = by_title('Deep work')
    check(deep and deep['startAt'] == slot and deep['endAt'] == slot + dt.timedelta(hours=2),
          'double-click on the timescale: starts at the snapped time; ~2h sets the length')
    page.mouse.move(x_of(slot) + 40, 140)
    page.mouse.down()
    page.mouse.move(x_of(slot) + 40 + 120, 140, steps=12)
    page.mouse.up()
    settle(page)
    deep = docs('tucson_plan_nodes')[dw]
    check(deep['startAt'] == slot + dt.timedelta(hours=2) and deep['endAt'] == slot + dt.timedelta(hours=4),
          'dragging a bar moves it in time, snapped, keeping its length')
    right = x_of(slot + dt.timedelta(hours=4))
    page.mouse.move(right - 2, 140)
    settle(page, 150)
    page.mouse.down()
    page.mouse.move(right + 60, 140, steps=10)
    page.mouse.up()
    settle(page)
    deep = docs('tucson_plan_nodes')[dw]
    check(deep['endAt'] == slot + dt.timedelta(hours=5) and deep['startAt'] == slot + dt.timedelta(hours=2),
          'dragging the right edge changes only the end')
    a = slot + dt.timedelta(hours=1)
    page.keyboard.down('Meta')
    page.mouse.move(x_of(a) + 1, 240)
    page.mouse.down()
    page.mouse.move(x_of(a + dt.timedelta(minutes=90)) + 1, 242, steps=10)
    page.screenshot(path=f'{OUT}/08_range.png')
    page.mouse.up()
    page.keyboard.up('Meta')
    settle(page, 300)
    entry(page, 'Gym')
    page.keyboard.press('Escape')
    settle(page)
    _, gym = by_title('Gym')
    check(gym and gym['kind'] == 'task' and gym['startAt'] == a and gym['endAt'] == a + dt.timedelta(minutes=90),
          '⌘-drag draws a time block')
    b = slot + dt.timedelta(hours=9)
    n_click = len(docs('tucson_plan_nodes'))
    page.mouse.click(x_of(b) + 30, 320)  # a click on empty time
    settle(page, 500)
    check(len(docs('tucson_plan_nodes')) == n_click, 'a click on empty time creates nothing')
    page.mouse.move(x_of(b) + 1, 320)
    page.mouse.down()
    page.mouse.move(x_of(b + dt.timedelta(minutes=45)) + 1, 322, steps=10)
    page.screenshot(path=f'{OUT}/08a_event_range.png')
    page.mouse.up()
    settle(page, 300)
    entry(page, 'Dentist')
    page.keyboard.press('Escape')
    settle(page)
    _, dentist = by_title('Dentist')
    check(dentist and dentist['kind'] == 'event' and dentist['startAt'] == b and dentist['endAt'] == b + dt.timedelta(minutes=45),
          'a plain drag on empty time sweeps a new Event over that time (like Google Calendar)')
    made = CAL.get((dentist or {}).get('eventId') or '-', {})
    check(dentist and dentist.get('calendarId') == 'primary' and made.get('summary') == 'Dentist',
          f"…made in Google Calendar too (the primary calendar; writes {CAL_WRITES[-1:]})")
    page.mouse.click(x_of(b) + 12, 335)
    settle(page, 300)
    page.keyboard.press('Backspace')
    settle(page, 1200)
    check(by_title('Dentist')[1] is None and made.get('status') == 'cancelled',
          'deleting the event deletes it in Google Calendar')
    page.keyboard.press('Meta+z')
    settle(page, 1200)
    check(by_title('Dentist')[1] is not None and made.get('status') == 'confirmed', '⌘Z restores it in both')
    n_before = len(docs('tucson_plan_nodes'))
    page.mouse.move(x_of(b) + 1, 400)
    page.mouse.down()
    page.mouse.move(x_of(b + dt.timedelta(minutes=30)) + 1, 400, steps=6)
    page.mouse.up()
    settle(page, 300)
    page.keyboard.press('Escape')
    settle(page)
    check(len(docs('tucson_plan_nodes')) == n_before, 'a drag then Esc creates nothing')
    # ⇧-drag around the Dentist bar selects it (the marquee), making nothing.
    page.keyboard.down('Shift')
    page.mouse.move(x_of(b) - 20, 290)
    page.mouse.down()
    page.mouse.move(x_of(b + dt.timedelta(minutes=60)), 460, steps=8)
    page.mouse.up()
    page.keyboard.up('Shift')
    settle(page, 300)
    page.keyboard.press('d')  # marks the selection done
    settle(page)
    _, dentist = by_title('Dentist')
    check(len(docs('tucson_plan_nodes')) == n_before and dentist and dentist['status'] == 'done', '⇧-drag selects (the marquee) and makes nothing')
    page.keyboard.press('Meta+z')
    settle(page)

    # ── Zoomed out to three years: short items are culled, long ones stay ─
    for _ in range(40):
        page.keyboard.press('Meta+-')
    settle(page, 1200)
    page.screenshot(path=f'{OUT}/08b_three_years.png')
    sched = next(c for c in docs('tucson_plan_canvases').values() if c['name'] == 'Schedule')
    check(abs(sched['pxPerHour'] - 0.05) < 1e-6, f"⌘− zooms out to the 3-year limit (0.05 px/h; saved {sched['pxPerHour']})")
    page.keyboard.press('Meta+0')
    settle(page, 900)

    # ── A Session that holds its own Google event: its colour; dragging it
    #    writes Google Calendar, and it stays a Session ──────────────────────
    CAL_WRITES.clear()
    ev_start = slot + dt.timedelta(hours=6)
    CAL['e2e1'] = {'id': 'e2e1', 'status': 'confirmed', 'summary': 'Standup (calendar)',
                   'start': {'dateTime': ev_start.astimezone(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'), 'timeZone': 'Asia/Singapore'},
                   'end': {'dateTime': (ev_start + dt.timedelta(hours=1)).astimezone(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'), 'timeZone': 'Asia/Singapore'}}
    put('tucson_plan_nodes/gcal_e2e_1', {
        'kind': 'session', 'title': 'Standup (calendar)', 'notes': '', 'status': 'planned', 'priority': 0,
        'startAt': ev_start, 'endAt': ev_start + dt.timedelta(hours=1), 'dueAt': None,
        'source': 'calendar', 'calendarId': 'primary', 'eventId': 'e2e1', 'link': 'https://calendar.google.com/',
        'color': '#16a765', 'createdAt': now, 'updatedAt': now,
    })
    settle(page, 900)
    page.keyboard.press('t')
    settle(page, 600)
    ex = x_of(ev_start)
    page.screenshot(path=f'{OUT}/09b_calendar_event.png')
    # Where the lanes put it: try each lane until Calendar gets the write.
    for lane_y in (100, 148, 196, 244, 292, 340):
        page.mouse.move(ex + 20, lane_y)
        page.mouse.down()
        page.mouse.move(ex + 20 + 60, lane_y, steps=8)
        page.screenshot(path=f'{OUT}/09b2_moving_{lane_y}.png')  # the new times in the ruler
        page.mouse.up()
        settle(page, 900)
        if CAL_WRITES:
            break
        page.keyboard.press('Escape')  # missed: an empty-time drag opened a new Event; discard it
        settle(page, 300)
    ev = docs('tucson_plan_nodes')['gcal_e2e_1']
    moved = ev_start + dt.timedelta(hours=1)
    cal_start = CAL['e2e1']['start']['dateTime']
    check(CAL_WRITES == ['PATCH e2e1'] and cal_start == moved.astimezone(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z')
          and ev['kind'] == 'session' and ev['startAt'] == moved and ev['endAt'] == moved + dt.timedelta(hours=1),
          f'dragging a scheduled Session moves it in Google Calendar and in the plan (writes {CAL_WRITES}, {cal_start})')
    page.keyboard.press('Meta+z')
    settle(page, 900)
    check(CAL_WRITES == ['PATCH e2e1', 'PATCH e2e1'] and docs('tucson_plan_nodes')['gcal_e2e_1']['startAt'] == ev_start,
          '⌘Z puts the event back in Google Calendar too')

    # U takes it off the schedule: gone from Google, waiting in Processing.
    CAL_WRITES.clear()
    page.keyboard.press('u')
    settle(page, 1000)
    ev, item = docs('tucson_plan_nodes')['gcal_e2e_1'], docs('tucson_plan_processing').get('gcal_e2e_1')
    check(CAL_WRITES == ['DELETE e2e1'] and ev['startAt'] is None and ev.get('eventId') is None and item and item['reason'] == 'unscheduled',
          f'U unschedules a calendar event: gone from Google, kept in Processing (writes {CAL_WRITES}, {item})')
    page.keyboard.press('Escape')
    page.keyboard.press('q')
    settle(page, 500)
    page.screenshot(path=f'{OUT}/09b3_processing.png')
    page.keyboard.press('q')
    page.keyboard.press('Meta+z')
    settle(page, 1000)
    check(CAL['e2e1']['status'] == 'confirmed' and docs('tucson_plan_nodes')['gcal_e2e_1']['startAt'] == ev_start
          and not docs('tucson_plan_processing'), '⌘Z puts it back on the schedule and in Google Calendar')

    # ── Rollouts: possible events are dashed with their precondition and stay
    #    out of Google; "It happened" writes them ───────────────────────────
    put('tucson_plan_rollouts/rain', {'name': 'Rain', 'conditions': ['it rains'], 'status': 'possible', 'order': 1.0, 'set': 'w', 'notes': '', 'by': 'operator'})
    put('tucson_plan_rollouts/dry', {'name': 'Dry', 'conditions': ['it stays dry'], 'status': 'possible', 'order': 2.0, 'set': 'w', 'notes': '', 'by': 'operator'})
    for i, (rid, title, rollout) in enumerate([('e2e_gym', 'Gym indoors', 'rain'), ('e2e_run', 'Run outside', 'dry')]):
        put(f'tucson_plan_nodes/{rid}', {
            'kind': 'event', 'title': title, 'notes': '', 'status': 'planned', 'priority': 0, 'dueAt': None, 'calendarId': 'primary',
            'startAt': slot + dt.timedelta(hours=1), 'endAt': slot + dt.timedelta(hours=3), 'rollouts': [rollout], 'model': 4})
    CAL_WRITES.clear()
    page.keyboard.press('Escape')
    page.keyboard.press('w')
    settle(page, 900)
    page.screenshot(path=f'{OUT}/09b4_rollouts.png')
    page.mouse.click(120, 200)  # "Rain" in the panel: in focus, alone with the Default
    settle(page, 900)
    check(page.evaluate("localStorage.getItem('tucson.rollout.focus')") == 'rain', 'a Rollout can be looked at alone')
    page.screenshot(path=f'{OUT}/09b5_rollout_focus.png')
    page.mouse.click(120, 200)
    settle(page, 600)
    page.mouse.click(92, 270)  # "It happened"
    settle(page, 1500)
    gym, sts = docs('tucson_plan_nodes')['e2e_gym'], {k: r['status'] for k, r in docs('tucson_plan_rollouts').items()}
    check(len(CAL_WRITES) == 1 and CAL_WRITES[0].startswith('INSERT') and gym.get('eventId') and sts == {'rain': 'taken', 'dry': 'rejected'},
          f'taking a Rollout writes its event to Google and rejects its alternative ({CAL_WRITES}, {sts})')
    page.screenshot(path=f'{OUT}/09b6_rollout_taken.png')
    page.keyboard.press('Escape')
    page.keyboard.press('Meta+z')
    settle(page, 1500)
    check(CAL_WRITES[-1].startswith('DELETE') and docs('tucson_plan_nodes')['e2e_gym'].get('eventId') is None,
          f'⌘Z takes it back, out of Google too ({CAL_WRITES})')
    page.keyboard.press('w')
    for path in ['tucson_plan_rollouts/rain', 'tucson_plan_rollouts/dry', 'tucson_plan_nodes/e2e_gym', 'tucson_plan_nodes/e2e_run']:
        urllib.request.urlopen(urllib.request.Request(f'{DB}/{path}', method='DELETE', headers={'Authorization': 'Bearer owner'})).read()
    settle(page, 600)

    # ── Contexts: the timescale's background; live as the coffee is moved ──
    put('tucson_contexts/usual', {'name': 'usual hours', 'color': '#4C8DD6', 'priority': 10, 'tier': 3, 'enabled': True, 'notes': '', 'by': 'operator', 'reason': '',
                                  'rules': [{'type': 'window', 'start': '00:00', 'end': '24:00'}]})
    put('tucson_contexts/coffee', {'name': 'after coffee', 'color': '#F2B84B', 'priority': 0, 'tierDelta': -1, 'enabled': True, 'notes': '', 'by': 'tucson', 'reason': 'e2e',
                                   'rules': [{'type': 'event', 'match': 'coffee', 'fromMinutes': 0, 'toMinutes': 120}]})
    put('tucson_plan_nodes/e2e_cup', {'kind': 'event', 'title': 'Coffee', 'notes': '', 'status': 'planned', 'priority': 0, 'dueAt': None,
                                      'startAt': slot + dt.timedelta(hours=1), 'endAt': slot + dt.timedelta(hours=2), 'model': 4})
    settle(page, 1200)
    page.keyboard.press('e')
    settle(page, 700)
    page.screenshot(path=f'{OUT}/09b7_contexts.png')
    page.keyboard.press('e')
    # Wherever the canvas is panned to: the line over the two hours after the cup.
    _, _, edge = png_rgb(page.screenshot(clip={'x': 0, 'y': 1, 'width': W, 'height': 1}))
    line = [x for x in range(W) if edge(x, 0)[0] > edge(x, 0)[2]]
    check(len(line) == 120, f'after a coffee the timescale has its line along the edge, two hours long (got {len(line)} px)')
    cup = line[len(line) // 2] if line else W / 2
    page.mouse.move(cup, 20)
    settle(page, 400)
    page.screenshot(path=f'{OUT}/09b8_context_tip.png')
    page.mouse.move(W / 2, 500)
    # ── The vertical timescale ──────────────────────────────────────────
    page.mouse.click(W / 2, 600)  # nothing selected; canvas focused
    page.keyboard.press('Escape')
    page.keyboard.press('v')
    settle(page, 900)
    page.keyboard.press('t')
    settle(page, 900)
    page.screenshot(path=f'{OUT}/09c_vertical.png')
    for path in ['tucson_contexts/coffee', 'tucson_contexts/usual', 'tucson_plan_nodes/e2e_cup']:
        urllib.request.urlopen(urllib.request.Request(f'{DB}/{path}', method='DELETE', headers={'Authorization': 'Bearer owner'})).read()
    settle(page, 600)

    # ── Proposals: drawn on the canvas, answered there; done while away ──
    def changes(why):
        return [{'action': 'create', 'title': 'Draft the memo', 'calendarId': 'primary', 'event': '{}', 'why': why, 'start': slot + dt.timedelta(hours=4), 'end': slot + dt.timedelta(hours=7)},
                {'action': 'delete', 'title': 'Standup', 'calendarId': 'primary', 'eventId': 'e2e1', 'why': 'cancelled', 'wasStart': slot, 'wasEnd': slot + dt.timedelta(hours=1)}]
    def proposal(pid, **more):
        put(f'tucson_proposals/{pid}', {'status': 'pending', 'onCanvas': True, 'summary': 'Make room for the memo', 'reason': 'It is due tomorrow.', 'diff': ['+', '-'],
                                       'createdAt': dt.datetime.now(dt.timezone.utc), 'changes': changes('peak hours'), **more})
    get = lambda path: json.load(urllib.request.urlopen(urllib.request.Request(f'{DB}/{path}', headers={'Authorization': 'Bearer owner'})))['fields']
    check('at' in get('tucson_presence/app'), 'TUCSON says it is on screen (rules accept the heartbeat)')
    proposal('e2e_p')
    settle(page, 1200)
    page.screenshot(path=f'{OUT}/09b9_proposal.png')
    page.mouse.click(1040, 864)  # Allow, on the card at the bottom right
    settle(page, 900)
    check(get('tucson_proposals/e2e_p')['status']['stringValue'] == 'accepted', 'Allow answers the proposal (rules accept it)')
    proposal('e2e_p', status='committed', auto=True, appliedAt=dt.datetime.now(dt.timezone.utc))
    settle(page, 1000)
    page.screenshot(path=f'{OUT}/09b9_away.png')
    urllib.request.urlopen(urllib.request.Request(f'{DB}/tucson_proposals/e2e_p', method='DELETE', headers={'Authorization': 'Bearer owner'})).read()
    settle(page, 600)
    sched = next(c for c in docs('tucson_plan_canvases').values() if c['name'] == 'Schedule')
    check(sched.get('vertical') is True, 'V turns the timescale vertical (saved with the canvas)')
    def y_of(t):
        return H * 0.3 + (t - dt.datetime.now(SGT)).total_seconds() / 3600 * 60
    vy = y_of(ev_start + dt.timedelta(minutes=30))
    page.mouse.move(300, vy)
    page.mouse.down()
    page.mouse.move(300, vy + 60, steps=10)
    page.screenshot(path=f'{OUT}/09c2_vertical_moving.png')
    page.mouse.up()
    settle(page, 1200)
    check(docs('tucson_plan_nodes')['gcal_e2e_1']['startAt'] == ev_start + dt.timedelta(hours=1),
          'vertical: dragging an event down moves it later')
    page.keyboard.press('f')  # the moved event (selected) to the middle of the screen
    settle(page, 900)
    bottom = H / 2 + 30  # a 1 h bar at 60 px an hour, centred
    page.mouse.move(300, bottom - 2)
    settle(page, 150)
    page.mouse.down()
    page.mouse.move(300, bottom + 58, steps=10)
    page.mouse.up()
    settle(page, 1200)
    ev = docs('tucson_plan_nodes')['gcal_e2e_1']
    check(ev['startAt'] == ev_start + dt.timedelta(hours=1) and ev['endAt'] == ev_start + dt.timedelta(hours=3),
          'vertical: the bottom grip changes only the end (in Calendar too)')
    page.screenshot(path=f'{OUT}/09c2_vertical_after.png')
    page.keyboard.press('v')
    settle(page, 900)
    page.keyboard.press('t')
    settle(page, 600)
    page.keyboard.press('Escape')
    page.mouse.move(W / 2, H / 2)
    page.keyboard.down('Meta')
    for _ in range(5):
        page.mouse.wheel(0, 120)
        page.wait_for_timeout(50)
    page.keyboard.up('Meta')
    settle(page, 1500)  # the view is saved 0.7 s after it stops changing
    page.screenshot(path=f'{OUT}/09_timescale_zoomed_out.png')
    check(docs('tucson_plan_canvases')  # the zoom is saved with the canvas
          and next(c for c in docs('tucson_plan_canvases').values() if c['name'] == 'Schedule')['pxPerHour'] < 60,
          'the time scale is saved with the canvas')

    # ── Reverting one of TUCSON's changes ───────────────────────────────
    plan_id = next(i for i, c in docs('tucson_plan_canvases').items() if c['name'] == 'Plan')
    agent_node = {'kind': 'task', 'title': 'Added by TUCSON', 'notes': '', 'status': 'planned', 'priority': 0,
                  'startAt': None, 'endAt': None, 'dueAt': None, 'createdAt': now, 'updatedAt': now}
    agent_place = {'canvasId': plan_id, 'nodeId': 'agent1', 'x': 0.0, 'y': 900.0}
    put('tucson_plan_nodes/agent1', agent_node)
    put(f'tucson_plan_placements/{plan_id}__agent1', agent_place)
    put('tucson_plan_changes/chg1', {
        'summary': 'Added task "Added by TUCSON"', 'reason': 'e2e', 'at': dt.datetime.now(SGT), 'by': 'tucson', 'revertedAt': None,
        'writes': [
            {'collection': 'tucson_plan_nodes', 'id': 'agent1', 'before': None, 'after': agent_node},
            {'collection': 'tucson_plan_placements', 'id': f'{plan_id}__agent1', 'before': None, 'after': agent_place},
        ],
    })
    page.keyboard.press('Meta+1')
    settle(page, 1200)
    page.screenshot(path=f'{OUT}/09c_status_tucson.png')
    page.keyboard.press('Meta+k')
    settle(page, 300)
    for _ in range(3):  # Search → Next actions → Decisions → TUCSON
        page.keyboard.press('Tab')
        page.wait_for_timeout(150)
    page.screenshot(path=f'{OUT}/09d_tucson_changes.png')
    page.keyboard.press('Enter')  # revert the newest
    settle(page, 900)
    check('agent1' not in docs('tucson_plan_nodes') and f'{plan_id}__agent1' not in docs('tucson_plan_placements'),
          "reverting TUCSON's change from the palette removes what it added")
    check(docs('tucson_plan_changes')['chg1'].get('revertedAt') is not None, 'the change is marked reverted')
    page.keyboard.press('Escape')
    settle(page, 300)

    # ── Resize a card by its corner grip ────────────────────────────────
    put('tucson_plan_nodes/resize1', {**agent_node, 'title': 'Resize me', 'notes': 'Notes show once the card is tall enough.'})
    put(f'tucson_plan_placements/{plan_id}__resize1', {'canvasId': plan_id, 'nodeId': 'resize1', 'x': 0.0, 'y': 1200.0})
    settle(page, 900)
    find(page, 'Resize me')  # flown to the centre, selected
    settle(page, 1500)  # the view is saved 0.7 s after it stops changing
    s = next(c for c in docs('tucson_plan_canvases').values() if c['name'] == 'Plan')['viewScale']
    corner = (W / 2 + 114 * s - 1, H / 2 + 27 * s - 1)
    page.mouse.move(*corner)
    settle(page, 200)
    page.mouse.down()
    page.mouse.move(corner[0] + 100 * s, corner[1] + 66 * s, steps=10)
    page.screenshot(path=f'{OUT}/09e_resizing.png')
    page.mouse.up()
    settle(page)
    rp = docs('tucson_plan_placements').get(f'{plan_id}__resize1', {})
    check((rp.get('w'), rp.get('h')) == (328.0, 120.0) and rp.get('x') == 0.0,
          f'dragging a card\'s corner grip resizes it on the canvas (got {rp.get("w")}×{rp.get("h")})')

    # ── Chat with TUCSON ────────────────────────────────────────────────
    page.keyboard.press('c')
    settle(page, 600)
    page.keyboard.type('Break this down', delay=30)
    page.keyboard.press('Enter')
    sent = until(page, lambda: [m for m in docs('messages').values() if m.get('role') == 'operator'])
    check(len(sent) == 1 and sent[0]['status'] == 'queued' and sent[0]['text'].startswith('Break this down')
          and 'task "Resize me" (id resize1)' in sent[0]['text'],
          'the chat sends TUCSON a message with the canvas and the selection')
    if sent:
        put('messages/reply1', {'threadId': sent[0]['threadId'], 'role': 'agent', 'agent': 'tucson',
                                'text': 'Added **3 tasks** under *Resize me*:\n\n- Outline\n- Draft\n- Review',
                                'createdAt': dt.datetime.now(SGT) + dt.timedelta(seconds=2)})
        settle(page, 900)
    page.screenshot(path=f'{OUT}/09f_chat.png')
    page.keyboard.press('Escape')
    settle(page, 300)
    page.close()

    # ── Light theme ─────────────────────────────────────────────────────
    page = browser.new_page(viewport={'width': W, 'height': H}, color_scheme='light')
    page.on('pageerror', lambda e: errors.append(str(e)))
    sign_in(page)
    page.mouse.click(W - 40, 40)
    page.keyboard.press('Meta+1')
    settle(page, 900)
    page.keyboard.press('f')
    settle(page)
    page.screenshot(path=f'{OUT}/10_flow_light.png')
    page.close()

    # ── Split view: two canvases side by side ───────────────────────────
    page = browser.new_page(viewport={'width': W, 'height': H}, color_scheme='dark')
    page.on('pageerror', lambda e: errors.append(str(e)))
    sign_in(page)
    settle(page, 1200)
    split_pref = lambda: page.evaluate("localStorage.getItem('tucson.split')") or ''
    sched_vertical = lambda: bool(next(c for c in docs('tucson_plan_canvases').values() if c['name'] == 'Schedule').get('vertical'))
    page.mouse.click(W / 4, H / 2)
    page.keyboard.press('Meta+Backslash')
    settle(page, 1200)
    page.screenshot(path=f'{OUT}/12_split.png')
    check(split_pref().count('|') == 2, f'⌘\\ opens a second pane (kept: {split_pref()})')
    v0 = sched_vertical()
    page.mouse.click(W * 3 / 4, H / 2)  # the right pane (Schedule) takes the focus
    settle(page, 400)
    page.keyboard.press('v')
    settle(page, 900)
    right_ok = sched_vertical() != v0
    page.keyboard.press('v')
    settle(page, 900)
    page.mouse.click(W / 4, H / 2)  # the left pane (Plan, a Flow canvas): V does nothing there
    settle(page, 400)
    page.keyboard.press('v')
    settle(page, 900)
    check(right_ok and sched_vertical() == v0, 'keys go to the focused pane: V turns the right (Schedule) pane, not the left (Plan)')
    page.mouse.move(W / 2 - 3 + 1, H / 2 + 100)
    page.mouse.down()
    page.mouse.move(W / 2 - 200, H / 2 + 100, steps=10)
    page.mouse.up()
    settle(page, 600)
    ratio = float(split_pref().split('|')[1]) if split_pref().count('|') == 2 else 0
    check(abs(ratio - (W / 2 - 200) / W) < 0.03, f'dragging the divider resizes the panes (kept: {ratio})')
    # (Kept across a reload: the widget test re-mounts with the same prefs; here a
    # reload would need a second emulator sign-in in the same browser context.)
    page.screenshot(path=f'{OUT}/12b_split_resized.png')
    page.keyboard.press('Meta+Backslash')
    settle(page, 900)
    check(split_pref() == '', '⌘\\ again: one canvas')
    page.close()

    # ── Phone: read-only ────────────────────────────────────────────────
    count = len(docs('tucson_plan_nodes'))
    page = browser.new_page(viewport={'width': 390, 'height': 844}, color_scheme='dark', is_mobile=True, has_touch=True)
    page.on('pageerror', lambda e: errors.append(str(e)))
    sign_in(page)
    settle(page, 1200)
    page.screenshot(path=f'{OUT}/11_phone.png')
    page.mouse.dblclick(195, 600)
    settle(page)
    check(len(docs('tucson_plan_nodes')) == count, 'a phone on a Flow canvas creates nothing')
    page.close()

    # ── Phone: Events on the timescale (touch) ──────────────────────────
    sched_id = next(k for k, c in docs('tucson_plan_canvases').items() if c['name'] == 'Schedule')
    page = browser.new_page(viewport={'width': 390, 'height': 844}, color_scheme='dark', is_mobile=True, has_touch=True)
    page.add_init_script(f"localStorage.setItem('tucson.canvas', '{sched_id}')")
    page.on('pageerror', lambda e: errors.append(str(e)))
    sign_in(page)
    settle(page, 1500)
    page.screenshot(path=f'{OUT}/11b_phone_timescale.png')
    SHEET_TOP_BAR = png_rgb(page.screenshot())[2](195, 26)
    touch = page.context.new_cdp_session(page)

    def hold_drag(x, y, dx, dy=0):
        pt = lambda px, py: [{'x': px, 'y': py, 'id': 1}]
        touch.send('Input.dispatchTouchEvent', {'type': 'touchStart', 'touchPoints': pt(x, y)})
        page.wait_for_timeout(800)  # a long press
        for i in range(1, 11):
            touch.send('Input.dispatchTouchEvent', {'type': 'touchMove', 'touchPoints': pt(x + dx * i / 10, y + dy * i / 10)})
            page.wait_for_timeout(30)
        touch.send('Input.dispatchTouchEvent', {'type': 'touchEnd', 'touchPoints': []})
        settle(page, 900)

    def drag_touch(x, y, dx, dy=0):
        pt = lambda px, py: [{'x': px, 'y': py, 'id': 1}]
        touch.send('Input.dispatchTouchEvent', {'type': 'touchStart', 'touchPoints': pt(x, y)})
        page.wait_for_timeout(60)
        for i in range(1, 11):
            touch.send('Input.dispatchTouchEvent', {'type': 'touchMove', 'touchPoints': pt(x + dx * i / 10, y + dy * i / 10)})
            page.wait_for_timeout(30)
        touch.send('Input.dispatchTouchEvent', {'type': 'touchEnd', 'touchPoints': []})
        settle(page, 1200)

    def knobs(page):
        """The open Event's grab handles: the white discs on the canvas (screen centres, left to right)."""
        w, h, px = png_rgb(page.screenshot())
        hits = [(x, y) for y in range(104, h - 320) for x in range(w) if px(x, y) == (255, 255, 255)]
        groups = []
        for x, y in hits:
            for g in groups:
                if abs(g[0][0] - x) <= 12 and abs(g[0][1] - y) <= 12:
                    g.append((x, y))
                    break
            else:
                groups.append([(x, y)])
        big = [g for g in groups if len(g) >= 40]
        return sorted((sum(p[0] for p in g) / len(g), sum(p[1] for p in g) / len(g)) for g in big)

    def node_titled(title):
        return next((n for n in docs('tucson_plan_nodes').values() if n.get('title') == title), None)

    CAL_WRITES.clear()
    page.touchscreen.tap(346, 764)  # +
    settle(page, 900)
    page.screenshot(path=f'{OUT}/11c_phone_add.png')
    entry(page, 'Swim')
    settle(page, 900)
    swim = until(page, lambda: node_titled('Swim'))
    check(swim and swim.get('calendarId') == 'primary' and swim['startAt'].minute % 30 == 0
          and swim['endAt'] - swim['startAt'] == dt.timedelta(hours=1) and any(w.startswith('INSERT') for w in CAL_WRITES),
          f'phone: + makes a 1 h Event at a half hour, in Google Calendar too (writes {CAL_WRITES})')

    CAL_WRITES.clear()
    ry = 400  # above the sheet: no pan to reveal the draft
    hold_drag(60, ry, 120)
    page.screenshot(path=f'{OUT}/11d_phone_hold_drag.png')
    entry(page, 'Run')
    settle(page, 900)
    run = node_titled('Run')
    check(run and run['endAt'] > run['startAt'] and any(w.startswith('INSERT') for w in CAL_WRITES),
          f'phone: hold, then drag on empty time makes an Event over that range (writes {CAL_WRITES})')

    CAL_WRITES.clear()
    page.touchscreen.tap(110, 143)  # new Events take the first free lane: Run's bar, from 12:00
    settle(page, 1200)
    page.screenshot(path=f'{OUT}/11e_phone_sheet.png')
    check(not page_has_dialog(page), 'phone: the sheet opens low, with no picker dialog')
    hs = knobs(page)
    check(len(hs) == 2, f'phone: the open Event shows its two grab handles (found {hs})')
    page.touchscreen.tap(*SHEET['title'])
    settle(page, 300)
    page.keyboard.press('End')
    page.keyboard.type(' 5k', delay=30)
    page.touchscreen.tap(*SHEET['start'])  # the start time: typed, keeping the length
    settle(page, 300)
    page.keyboard.type('1330', delay=30)
    settle(page, 300)
    page.screenshot(path=f'{OUT}/11e2_phone_typed.png')
    page.touchscreen.tap(*SHEET['save'])
    settle(page, 1200)
    r5 = node_titled('Run 5k')
    check(r5 and r5['startAt'].astimezone(SGT).strftime('%H:%M') == '13:30' and run and r5['endAt'] - r5['startAt'] == run['endAt'] - run['startAt']
          and any(w.startswith('PATCH') for w in CAL_WRITES),
          f'phone: rename and a typed start ("1330") save to Google Calendar too, the length kept (writes {CAL_WRITES})')

    CAL_WRITES.clear()
    if len(hs) == 2:  # where the handles were: the bar between them
        page.touchscreen.tap((hs[0][0] + hs[1][0]) / 2, hs[0][1])
    settle(page, 1200)
    hs = knobs(page)
    if len(hs) == 2:
        (sx, sy), (ex, ey) = hs
        drag_touch(ex, ey, 40)  # the end handle: later
        page.screenshot(path=f'{OUT}/11f_phone_resized.png')
    after = node_titled('Run 5k')
    check(r5 and after and after['startAt'] == r5['startAt'] and after['endAt'] > r5['endAt'] and any(w.startswith('PATCH') for w in CAL_WRITES),
          f'phone: dragging the end handle resizes it, in Google Calendar too (writes {CAL_WRITES})')

    CAL_WRITES.clear()
    before = after
    hs = knobs(page)
    if len(hs) == 2:
        (sx, sy), (ex, ey) = hs
        hold_drag((sx + ex) / 2, sy, 20)  # the body: moves it
    after = node_titled('Run 5k')
    check(before and after and after['startAt'] > before['startAt'] and after['endAt'] - after['startAt'] == before['endAt'] - before['startAt']
          and any(w.startswith('PATCH') for w in CAL_WRITES),
          f'phone: hold the Event, then drag: it moves, in Google Calendar too (writes {CAL_WRITES})')

    CAL_WRITES.clear()
    page.touchscreen.tap(*SHEET['delete'])
    settle(page, 2200)
    page.screenshot(path=f'{OUT}/11g_phone_deleted.png')
    rid = after['eventId'] if after else None
    check(node_titled('Run 5k') is None and rid and CAL.get(rid, {}).get('status') == 'cancelled',
          f'phone: Delete in the sheet removes it from both (writes {CAL_WRITES})')
    page.touchscreen.tap(335, 799)  # the snackbar's Undo
    settle(page, 2200)
    check(node_titled('Run 5k') is not None and CAL.get(rid, {}).get('status') == 'confirmed',
          f'phone: Undo on the snackbar restores it in both (writes {CAL_WRITES})')
    page.close()

    # ── The browser's copy of the plan ──────────────────────────────────
    page = browser.new_page(viewport={'width': W, 'height': H}, color_scheme='dark')
    page.on('pageerror', lambda e: errors.append(str(e)))
    sign_in(page)
    settle(page, 1500)
    local = "async () => (await indexedDB.databases()).map(d => d.name).filter(n => n.startsWith('firestore'))"
    kept = page.evaluate(local)
    check(kept and page.evaluate("document.getElementById('boot') === null"),
          'the plan is kept in the browser for the next visit; the opening screen is gone')
    page.keyboard.press('Meta+k')
    settle(page, 400)
    page.keyboard.type('Sign out', delay=20)
    settle(page, 400)
    with page.expect_navigation(timeout=10000):
        page.keyboard.press('Enter')
    settle(page, 4000)
    page.screenshot(path=f'{OUT}/13_signed_out.png')
    check(page.evaluate(local) == [], f'signing out deletes the browser\'s copy (left: {page.evaluate(local)})')
    browser.close()

real = [e for e in errors if 'Cross-Origin-Opener-Policy' not in e and 'status of 400' not in e]
check(not real, 'no errors in the page' + ('' if not real else f': {real[:3]}'))
print(f'\n{len(failures)} failure(s)')
sys.exit(1 if failures else 0)
