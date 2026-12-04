"""Prod E2E of TUCSON web push, no phone needed: the deployed /sw.js is the
only worker at /, a real FCM token in Google Chrome (a persistent profile:
off-the-record contexts refuse push), the Settings test button's backend
(pushTests → Eventarc → runner → FCM), and a real Event reminder: an Event
starting just past the lead time, the sweep run by hand, its Cloud Task
calling the runner's /tick at the reminder's minute, the notification shown.
The token, the Event and its sent-marker are removed after.

  ../../Autobench/server/.venv/bin/python e2e/push_e2e.py <operator uid> .env
Needs the operator's gcloud login (Firestore REST, Cloud Scheduler) and
Google Chrome. Any other TUCSON device of the operator gets the reminder too.
"""
import datetime as dt, hashlib, json, os, subprocess, sys, tempfile, time, urllib.error, urllib.request
sys.path.insert(0, os.environ.get('VA_PY') or os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../../../meshes/agent_mesh/python'))
from playwright.sync_api import sync_playwright
from va_browser import LiveView

UID = sys.argv[1]
ENV = dict(l.strip().split('=', 1) for l in open(sys.argv[2]) if '=' in l)
CFG = {'apiKey': ENV['FIREBASE_API_KEY'], 'appId': ENV['FIREBASE_APP_ID'], 'messagingSenderId': ENV['FIREBASE_MESSAGING_SENDER_ID'],
       'projectId': ENV['FIREBASE_PROJECT_ID'], 'authDomain': ENV['FIREBASE_AUTH_DOMAIN']}
ORIGIN = os.environ.get('TUCSON_URL', 'https://va-tucson.web.app')
BASE = 'https://firestore.googleapis.com/v1/projects/vral-altos/databases/platform/documents'


def rest(method, path, body=None):
    tok = subprocess.check_output(['gcloud', 'auth', 'print-access-token'], text=True).strip()
    req = urllib.request.Request(f'{BASE}/{path}', method=method, data=json.dumps(body).encode() if body else None,
                                 headers={'Authorization': f'Bearer {tok}', 'x-goog-user-project': 'vral-altos', 'Content-Type': 'application/json'})
    with urllib.request.urlopen(req) as r:
        return json.loads(r.read() or b'{}')


def ts(t):
    return {'timestampValue': t.strftime('%Y-%m-%dT%H:%M:%SZ')}


def shown(p):
    return p.evaluate("navigator.serviceWorker.getRegistration('/').then(r => r.getNotifications())"
                      ".then(ns => ns.map(n => [n.title, n.body, n.tag, n.data && n.data.url]))")


def wait_for(p, tag, seconds):
    for _ in range(seconds // 3):
        time.sleep(3)
        got = [n for n in shown(p) if n[2] == tag]
        if got:
            return got
    return []


ok = True
with sync_playwright() as pw:
    ctx = pw.chromium.launch_persistent_context(tempfile.mkdtemp(), channel='chrome', headless=False,
                                                ignore_default_args=['--disable-background-networking', '--disable-component-update'])
    view = LiveView('TUCSON web push E2E')
    ctx.on('page', view.attach)
    ctx.grant_permissions(['notifications'], origin=ORIGIN)
    p = ctx.new_page()
    view.attach(p)
    p.goto(ORIGIN + '/', wait_until='networkidle')
    p.wait_for_function('window.vaPush !== undefined', timeout=20000)
    regs0 = p.evaluate("navigator.serviceWorker.getRegistrations().then(r => r.map(x => (x.active||x.installing||x.waiting||{}).scriptURL))")
    print('registrations before enable (Flutter must register none):', regs0)
    ok &= regs0 == []
    token = p.evaluate('([c]) => vaPush.enable(c, "")', [json.dumps(CFG)])
    print('token:', token[:16] + '…', len(token))
    regs = p.evaluate("navigator.serviceWorker.getRegistrations().then(r => r.map(x => [x.scope, (x.active||x.installing||x.waiting||{}).scriptURL]))")
    print('registrations:', regs)
    ok &= regs == [[ORIGIN + '/', ORIGIN + '/sw.js']]
    now = dt.datetime.now(dt.timezone.utc)
    h = 'e2e-' + hashlib.sha256(token.encode()).hexdigest()[:36]
    rest('PATCH', f'users/{UID}/pushTokens/{h}', {'fields': {'token': {'stringValue': token}, 'app': {'stringValue': 'tucson'},
         'ua': {'stringValue': 'push_e2e.py (Playwright Chrome)'}, 'createdAt': ts(now)}})
    node = f'e2e-push-{int(time.time())}'
    start = now
    try:
        # 1. The Settings test button's backend.
        rest('POST', f'users/{UID}/pushTests', {'fields': {'app': {'stringValue': 'tucson'}, 'status': {'stringValue': 'queued'}, 'createdAt': ts(now)}})
        got = wait_for(p, 'test', 90)
        print('test notification:', got)
        ok &= bool(got)

        # 2. A real reminder: start = now + lead + 4 min; the sweep (by hand)
        # asks for a tick at start - lead.
        try:
            prefs = rest('GET', f'users/{UID}/notifyPrefs/tucson').get('fields', {})
        except urllib.error.HTTPError:
            prefs = {}
        lead = int(prefs.get('eventLeadMin', {}).get('integerValue', 10))
        start = (now + dt.timedelta(minutes=lead + 4)).replace(second=0, microsecond=0)
        rest('PATCH', f'tucson_plan_nodes/{node}', {'fields': {
            'kind': {'stringValue': 'event'}, 'title': {'stringValue': 'Push E2E'}, 'status': {'stringValue': 'planned'},
            'notes': {'stringValue': ''}, 'priority': {'integerValue': '0'},
            'startAt': ts(start), 'endAt': ts(start + dt.timedelta(minutes=30)), 'createdAt': ts(now), 'updatedAt': ts(now)}})
        subprocess.check_call(['gcloud', 'scheduler', 'jobs', 'run', 'va-mailbox-sweep', '--location', 'us-central1', '--project', 'vral-altos'])
        print(f'Event {node} at {start:%H:%M}Z, lead {lead}: waiting for the tick at {start - dt.timedelta(minutes=lead):%H:%M}Z')
        got = wait_for(p, f'node-{node}', 9 * 60)
        print('reminder:', got)
        ok &= bool(got) and got[0][0] == 'Push E2E' and got[0][3].endswith(f'/?n={node}')
    finally:
        for path in [f'users/{UID}/pushTokens/{h}', f'tucson_plan_nodes/{node}',
                     f'tucson_reminders_sent/{UID}_{node}_start_{int(start.timestamp() * 1000)}']:
            try:
                rest('DELETE', path)
            except Exception as e:  # noqa: BLE001
                print('cleanup', path, e)
        ctx.close()
print('OK' if ok else 'FAILED')
sys.exit(0 if ok else 1)
