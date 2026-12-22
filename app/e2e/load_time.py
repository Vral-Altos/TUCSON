"""How long TUCSON takes to open, on a production-sized plan (README, "Load time").

    python3 e2e/load_time.py <build dir under build/> <backup dir> [-v]

Loads the plan from a `tucson_mcp backup` directory into the Firestore
emulator, serves the build with the hosting headers of firebase.json, and
opens it cold (nothing cached but the sign-in) and warm (a second visit),
over a 40 Mbit/s, 40 ms connection with the database 200 ms away (us-central1
from Singapore). Prints first paint, canvas usable (the app's own
`tucson-usable` mark), bytes and main-thread time, the median of three
(-v: one run each, with the largest downloads).
"""
import asyncio
import gzip
import hashlib
import json
import mimetypes
import re
import statistics
import sys
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from playwright.sync_api import sync_playwright

APP = Path(__file__).resolve().parents[1]
sys.path.insert(0, next(str(p / 'meshes/agent_mesh/python') for p in APP.parents if (p / 'meshes/agent_mesh/python').is_dir()))
from va_browser import launch  # noqa: E402

# The account the app lets in (ownerEmails).
OWNER = re.search(r"ownerEmails = \{'([^']+)'", (Path(__file__).parent.parent / 'lib/data/firebase.dart').read_text())[1]

BUILD, DATA = Path(sys.argv[1]).resolve(), Path(sys.argv[2])
PORT, SLOW_DB = 5071, 5072
EMU = 'http://127.0.0.1:8087'
VERBOSE = '-v' in sys.argv
RUNS = 1 if VERBOSE else 3


def rules():
    """firebase.json's header rules, as hosting applies them (the last match wins)."""
    conf = json.loads((BUILD.parents[1] / 'firebase.json').read_text())
    out = []
    for h in conf['hosting']['headers']:
        glob = h.get('source') or h.get('glob')
        rx = re.escape(glob).replace(r'\*\*/', '(?:.*/)?').replace(r'\*\*', '.*').replace(r'\*', '[^/]*')
        rx = re.sub(r'\\?@\\?\(([^)]*)\\?\)', lambda m: '(?:' + m[1].replace(r'\|', '|').rstrip('\\') + ')', rx)
        out.append((re.compile('^/?' + rx.lstrip('/') + '$'), {x['key']: x['value'] for x in h['headers']}))
    return out


RULES = rules()
CACHE = {}


class Hosting(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *a):
        pass

    def do_GET(self):
        path = self.path.split('?')[0]
        f = BUILD / path.lstrip('/')
        if not f.is_file():
            f = BUILD / 'index.html'
        if f not in CACHE:
            body = f.read_bytes()
            CACHE[f] = (gzip.compress(body, 9), '"' + hashlib.sha256(body).hexdigest() + '"')
        body, etag = CACHE[f]
        headers = {}
        for rx, h in RULES:
            if rx.match(path):
                headers.update(h)
        fresh = self.headers.get('If-None-Match') == etag
        self.send_response(304 if fresh else 200)
        for k, v in headers.items():
            self.send_header(k, v)
        self.send_header('ETag', etag)
        self.send_header('Content-Type', mimetypes.guess_type(f.name)[0] or 'application/octet-stream')
        self.send_header('Content-Encoding', 'gzip')
        self.send_header('Content-Length', '0' if fresh else str(len(body)))
        self.end_headers()
        if not fresh:
            self.wfile.write(body)


async def slow_db():
    """The emulator, 100 ms away in each direction."""
    async def pump(r, w):
        q = asyncio.Queue()

        async def send():
            while True:
                at, data = await q.get()
                await asyncio.sleep(max(0, at - loop.time()))
                if not data:
                    w.close()
                    return
                w.write(data)

        loop = asyncio.get_running_loop()
        t = asyncio.create_task(send())
        try:
            while True:
                data = await r.read(65536)
                q.put_nowait((loop.time() + 0.1, data))
                if not data:
                    break
            await t
        except (ConnectionError, asyncio.CancelledError):
            t.cancel()

    async def client(r, w):
        er, ew = await asyncio.open_connection('127.0.0.1', 8087)
        await asyncio.gather(pump(r, ew), pump(er, w), return_exceptions=True)

    async with await asyncio.start_server(client, '127.0.0.1', SLOW_DB) as s:
        await s.serve_forever()


def seed():
    base = f'{EMU}/v1/projects/vral-altos/databases/platform/documents'
    urllib.request.urlopen(urllib.request.Request(base.replace('/v1/', '/emulator/v1/'), method='DELETE')).read()
    writes = []
    for c in ('nodes', 'links', 'canvases', 'placements', 'changes', 'sync'):
        for i, fields in json.loads((DATA / f'tucson_plan_{c}.json').read_text()).items():
            writes.append({'update': {'name': f'projects/vral-altos/databases/platform/documents/tucson_plan_{c}/{i}', 'fields': fields}})
    for i in range(0, len(writes), 200):
        urllib.request.urlopen(urllib.request.Request(
            base + ':commit', data=json.dumps({'writes': writes[i:i + 200]}).encode(),
            headers={'Authorization': 'Bearer owner', 'Content-Type': 'application/json'})).read()
    return len(writes)


def sign_in(page):
    page.on('console', lambda m: m.type == 'error' and print('console:', m.text[:300]))
    page.goto(f'http://localhost:{PORT}/')
    page.wait_for_selector('flt-glass-pane', state='attached', timeout=15000)
    page.wait_for_timeout(2500)
    with page.expect_popup() as pop:
        page.mouse.click(720, 450 + 73)
    p = pop.value
    p.wait_for_load_state()
    p.get_by_text('Add new account').click()
    p.locator('#email-input').fill(OWNER)
    p.locator('#display-name-input').fill('Operator')
    p.locator('#sign-in').click()
    page.wait_for_function("performance.getEntriesByName('tucson-usable').length > 0", timeout=25000)
    page.wait_for_timeout(3000)


def visit(ctx, cold):
    page = ctx.new_page()
    cdp = ctx.new_cdp_session(page)
    got = {'bytes': 0, 'db': 0}
    urls, by_url = {}, {}
    page.on('console', lambda m: m.type == 'error' and print('console:', m.text[:300]))
    page.on('requestfailed', lambda r: print('failed:', r.url[:120], r.failure))
    cdp.on('Network.requestWillBeSent', lambda e: urls.__setitem__(e['requestId'], e['request']['url']))

    def data(e):
        n = e.get('encodedDataLength', 0)
        u = urls.get(e['requestId'], '')
        got['db' if ':8087' in u else 'bytes'] += n
        if VERBOSE and ':8087' not in u:
            by_url[u] = by_url.get(u, 0) + n

    cdp.on('Network.dataReceived', data)
    cdp.send('Network.enable')
    cdp.send('Performance.enable')
    if cold:
        cdp.send('Network.clearBrowserCache')
        # Everything but the sign-in (firebaseLocalStorageDb).
        page.goto(f'http://localhost:{PORT}/version.json')
        page.evaluate("""async () => { for (const d of await indexedDB.databases()) if (d.name.startsWith('firestore'))
            await new Promise(r => { const q = indexedDB.deleteDatabase(d.name); q.onsuccess = q.onerror = q.onblocked = r; }); }""")
        cdp.send('Network.clearBrowserCache')
    cdp.send('Network.emulateNetworkConditions', {'offline': False, 'latency': 40, 'downloadThroughput': 5e6, 'uploadThroughput': 1.25e6})
    got.update(bytes=0, db=0)
    before = {m['name']: m['value'] for m in cdp.send('Performance.getMetrics')['metrics']}
    page.goto(f'http://localhost:{PORT}/', wait_until='commit')
    try:
        page.wait_for_function("performance.getEntriesByName('tucson-usable').length > 0", timeout=25000)
    except Exception:
        page.screenshot(path='/tmp/tucson_load_time.png')
        raise
    m = page.evaluate("""() => ({
        paint: performance.getEntriesByName('first-contentful-paint')[0]?.startTime ?? performance.getEntriesByName('first-paint')[0]?.startTime ?? null,
        main: performance.getEntriesByName('tucson-main')[0]?.startTime, usable: performance.getEntriesByName('tucson-usable')[0].startTime})""")
    page.wait_for_timeout(5000)
    after = {x['name']: x['value'] for x in cdp.send('Performance.getMetrics')['metrics']}
    m['task'] = (after['TaskDuration'] - (before['TaskDuration'] if after['TaskDuration'] > before['TaskDuration'] else 0)) * 1000
    m['KB'], m['dbKB'] = got['bytes'] / 1024, got['db'] / 1024
    if VERBOSE:
        for u, n in sorted(by_url.items(), key=lambda x: -x[1])[:12]:
            print(f'  {n // 1024:6} KB {u[:110]}')
    page.close()
    return m


def main():
    print('documents', seed())
    threading.Thread(target=ThreadingHTTPServer(('127.0.0.1', PORT), Hosting).serve_forever, daemon=True).start()
    threading.Thread(target=lambda: asyncio.run(slow_db()), daemon=True).start()
    with sync_playwright() as pw:
        browser = launch(pw, title='TUCSON load time', args=[f'--host-resolver-rules=MAP localhost:8087 127.0.0.1:{SLOW_DB}'])
        ctx = browser.new_context(viewport={'width': 1440, 'height': 900}, timezone_id='Asia/Singapore')
        # FlutterFire checks a remembered sign-in before it switches to the auth
        # emulator: send that check there (a Playwright route would turn the HTTP cache off).
        ctx.add_init_script("""const f = window.fetch; window.fetch = (u, o) => f(typeof u === 'string'
            ? u.replace(/^https:\\/\\/(identitytoolkit|securetoken)\\.googleapis\\.com/, 'http://localhost:9099/$1.googleapis.com') : u, o);""")
        page = ctx.new_page()
        sign_in(page)
        page.close()
        for name, cold in (('cold', True), ('warm', False)):
            runs = [visit(ctx, cold) for _ in range(RUNS)]
            print(name, ' '.join(f'{k} {statistics.median(r[k] or 0 for r in runs):.0f}' for k in ('paint', 'main', 'usable', 'task', 'KB', 'dbKB')),
                  '| usable', [round(r['usable']) for r in runs])
        browser.close()


main()
