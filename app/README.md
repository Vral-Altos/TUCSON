# TUCSON app

The operator's planning canvas (Flutter web, Firebase Hosting site `va-tucson`
in `vral-altos`): **https://tucson.vraltos.dev** (also https://va-tucson.web.app).
It grew out of LH2 (`Repositories/LH2_old`): its spec, kinds and branch model,
rebuilt from scratch on a custom canvas engine.

One fullscreen canvas, a few overlays, nothing else. Desktop edits everything.
Below 700 px wide (a phone) you pan, pinch, tap for details and see Next; on a
timescale, Events are editable too: hold on empty time, then drag, to make one
(or tap "+" for the next half hour); tap an Event to open a low sheet under it
with its title, typed times ("930", "9:30", "21:30", "9p"; start keeps the
length, end changes it; unreadable input is flagged in place), days with ‹ ›,
all-day and calendar (Save / Delete, with Undo on the snackbar). The open
Event gets grab handles at its start and end: drag one to resize it (snapped,
with a time readout; the sheet follows). Hold an Event, then drag, to move it.
Each gesture is one undo step and writes Google Calendar first, as on the
desktop. Other kinds stay read-only on a phone.

## Canvases

- **Flow** — free 2-D. Nodes (goal, subgoal, strategy, project,
  milestone, deliverable, stratagem, task, session, event, decision, note) joined by connectors:
  **breakdown** (part of), **dependency** (after) and **branch** (a scenario
  that happens if its condition holds; pending, taken or rejected).
- **Timescale** — x is time. Timed nodes are bars from start to end (a
  milestone is a diamond); untimed ones float. The sticky ruler thins from
  `1100 1200 1300` to alternate hours to days `21 TUE` to weeks as you zoom
  (LH2 §2.2.3). ⌘-scroll or pinch stretches time; text stays the same size.
  Dependencies scheduled out of order are drawn red. Every timed node shows
  here until you place it, in rows packed **by time** (items share a row
  only when their times don't overlap), so zooming never moves anything up
  or down. Titles are always inside their shape: a short bar fades its
  title at its edge, a bar starting off screen keeps its title pinned to the
  left edge, and a milestone is a pill (diamond on its moment, title inside)
  that shrinks to its diamond rather than run into its neighbour.
  Zoomed fully out, about **three years** fit the screen (0.05 px/h; the
  ruler goes months → quarters → years). **Level of detail**: a bar under
  3 px along the time axis is not drawn (back over 4 px, so nothing flickers
  at the threshold) and leaves its row, so rows compact; what is selected,
  hovered, dragged or being renamed always shows. Past ~6 px a day,
  milestones become fixed-size diamond pips and only priority 2+ and each
  project's next one show (`lib/ui/canvas/layout.dart`, `Lod`).
- **Vertical timescale** (**V**, right-click, or ⌘K; saved per canvas) — time
  runs down the screen, so short events keep their titles readable even
  zoomed out over days. Short items (and branch scenarios) are packed in the
  left 70% like a calendar: alone, an item takes the full width; overlapping
  ones share it. All-day, multi-day items and milestones sit in the right 30%,
  their labels pinned at the top while their span is on screen. The time
  gutter on the left keeps the day of the top edge in view. Untimed nodes
  show only on the horizontal layout.

A node exists once; canvases show it through placements. Tabs (bottom left)
hold any number of canvases; each remembers its view.

## What the plan means (shared with the agent)

`../plan_core` derives, for the app and TUCSON's MCP server alike:
**off plan** (only behind a rejected branch: faded), **contingent** (behind a
pending branch: dashed amber), **blocked** (an unfinished dependency: lock),
**overdue**, **slipped**, **open decisions**, breakdown **progress**, and the
**next actions** (⌘J). Taking a branch rejects its pending siblings.

## Google Calendar and TUCSON

- **Calendar events are Event nodes, and Events live in a calendar.**
  TUCSON's server mirrors the calendars shown in your Google Calendar (14
  days back, 90 ahead) into the plan every 30 minutes (cloud runner sweep),
  after each calendar commit, and on `calendar_sync`. Each event keeps **its
  colour in Google Calendar** (its own, else its calendar's). Every Event has
  a **Calendar** (inspector picker; quick entry `+name`, e.g. `Dentist @fri
  @10-11 +work`; `+none` = plan only). New Events (a drag on empty time, `#event`) go to
  the calendar used last, at first the primary one. An event removed from the
  calendar is dropped (kept, struck through) when you added anything to it,
  else deleted. **Notifications** says how fresh the mirror is.
- **Colour by calendar.** On the timescale (both orientations) an Event
  in a calendar is filled with its colour in Google Calendar (the event's
  own colour first, as Google shows it); every other node, and Events with
  no calendar, sit on a neutral surface with their kind's colour as outline
  and icon. Flow keeps kind colours. **Calendars** beside the canvas tabs is
  the legend: one row per calendar with its colour and event count; clicking one
  hides or shows its events on this timescale (saved with the canvas as
  `hiddenCalendars`, undoable).
- **Editing an Event edits Google Calendar.** Creating it, its title, its
  times (drag, resize, inspector), its calendar (Events: move; None deletes
  it there and keeps a plan-only event) and deleting it write Calendar API v3
  from the app with your Google token (`calendar.events` scope; the first
  time, and then about hourly, Google's window opens and closes by itself).
  The calendar is written first, then the plan, as one edit: ⌘Z undoes both
  (a deleted event is restored). If the event changed in Google Calendar
  since the last mirror, the edit is refused. A recurring event asks *This
  event / This and following events / All events* when dragged (⌘ at the drop:
  this one only); its title and deletion apply to this event; its calendar
  is changed in Google Calendar (the whole series moves). The calendar list
  comes from the mirror (`calendarList` on `tucson_plan_sync/calendar`; the
  server's own token reads it), so the app needs no extra Google scope. An
  app-made event stores its id, so the mirror brings it back as the same node.
  Notion Calendar shows the same Google calendars.
- **Schedule with TUCSON** (inspector) has TUCSON find the node a time; it
  comes as a proposal on the canvas.
- **TUCSON edits the plan on its own** (create, change, delete anything).
  Each edit is logged with its reason: **Notifications** counts the last
  day's, and ⌘K → *TUCSON* lists them; ↵ reverts one (undoable; refused if you
  edited the same items since).

## The control bar

At the foot of the screen, on a computer and a phone, these eight and nothing
else (`ui/overlays/control_bar.dart`). What a view shows is worked out in
`plan_core` (`Uso`, `OrderEdits`, `Today`, `Breakdown`, `SchedulingQueue`);
while the plan loads there are grey lines in its place.

| | Key | |
|---|---|---|
| **USO** | O | the Unified Standing Order, one column per thread of work |
| **Today** | J | today in time order; what is now, what is next |
| **T-Processing** | Q | the plan level by level: what is to be broken down |
| **Rollouts** | W | possible sequences of events |
| **Contexts** | E | what a stretch of time is good for |
| **Split** | ⌘\ | two views side by side |
| **Chat** | C | TUCSON |
| **Notifications** | B | what is there to know; the reminders' settings |

**USO**: each column a project, or an area for work outside projects, with its
open Deliverables and their Tasks (never Sessions): what blocks each, when it
is due, its priority, the share done. Drag an entry within its column to order
it (writes `sequence`), or into another column to move it there, where the plan
allows. A column's ⋮ renames, moves, merges, splits and hides it
(`tucson_plan_settings/threads`); *hidden* brings one back. A click goes to the
entry's place in the plan; the page icon opens its text in SOC. ⌘Z undoes each.

**Today**: Sessions, Events, and the Milestones and Deliverables due; Ironforge's
Sessions apart. ✓ on a Session marks its outcome.

**T-Processing**: the cascade as an outline, Deliverables and below at first; what
has nothing beneath it or is too coarse is marked. From the keyboard: ↑ ↓ ← →,
↵ adds after, Tab adds beneath, R rewords, M moves under something else, ⌥↑ ⌥↓
order, A asks TUCSON for a breakdown (it arrives there, to change, accept or
reject). It never sets a time: *Schedule →* opens **To schedule**, whose rows are
dragged onto the timescale or given to TUCSON. Only Sessions wait there: a Task
gets its Sessions first.

**Notifications**: what agents left about the plan (`agent_updates`), proposals that
wait, Sessions late or failed, what is overdue, TUCSON's changes, the calendar's
freshness. Nothing there causes a push.

## Planning a node

The inspector's **Planning** section (below Notes) sets a node's area,
estimate (`45m`, `1h30m`), repetition (`daily`, `weekdays`, or an RRULE such
as `FREQ=WEEKLY;BYDAY=MO`) and objectives. A **Session** (date-agnostic work
for one sitting; its tasks are breakdown links) also has its context: the
block it needs (one of the operator's context blocks), location, energy
tier, the shortest stretch it needs and its resources. TUCSON fills these
when it front-loads a task (`plan_frontload`) and schedules Sessions into
matching free time.

## Entering things without losing the thread

Double-click (or N) and type one line; tokens are parsed live:

    Ship beta #ms ^fri !!          milestone, due Friday, priority 2
    Gym @tmr @7-8am                tomorrow 07:00–08:00
    Deep work ~2h                  on the timescale: 2 h from where you clicked

`#kind` (`#feature` and `#deadline` are Deliverables; or any prefix), `@date @time @range`,
`~duration`, `^due`, `! !! !!!`. **Tab** commits and starts a child (kind one
level down; a
decision's children are branches), **⌘↵** a sibling, **Esc** stops. The
editor never loses focus between nodes. Rename (↵ / double-click) takes the
same tokens.

Drag the ● handle of a hovered card onto another to link (kind inferred:
broader → narrower is a breakdown, out of a decision a branch, otherwise a
dependency); drop it on empty canvas to create the next node there.
On the timescale, **drag on empty time** to sweep a new **Event** over it,
as in Google Calendar (snapped to the zoom's step, previewed as you drag;
down the screen when vertical; touch: long-press, then drag); on release the
editor opens with the time set: type its title, ↵ saves (in Google Calendar
too), Esc or an empty title discards, ⌘Z undoes. A click (under 6 px and one
snap step) makes nothing. **⇧-drag** selects what its box touches, adding to
the selection; ⌘-drag draws a time block (a task); panning stays on scroll,
trackpad and Space-drag. Flow canvases are unchanged (a drag selects).
Dragging a bar moves it in time
(snapped to a step that follows the zoom; ⌘ for free); its edges resize it;
⌘ while dragging an untimed card drops it onto the timescale. While something
is made, moved or resized (mouse or touch, either orientation), its exact start
and end stand in the timescale at its edges, live; the day too when it changes.

**Unschedule** (**U**, right-click, the inspector's × by *When*, the phone
sheet; several at once): a calendar event leaves Google Calendar (of a
recurring one, this event only), the times go, and the object waits in
**To schedule** with its links and notes. One undo step. What can't go is
kept and named: read-only calendars, events someone else organises. An
unscheduled Event given a time returns to its calendar.

**Questions** (in T-Processing): what still needs a parent, another level or a
decision, by reason. It holds what he or TUCSON put there
(`tucson_plan_processing/{node id}`) and what the audit finds now (`plan_core`
`PlanAudit`: nothing above it, the wrong level, an Event that reads like work,
milestones that don't add up). **Q** with something selected, right-click → *To
Processing*, or a card dropped on the panel puts it there. A row's suggestion is
one tap; ⋮ has *Move under…*, *Make it a Session/Task…*, *It really is an event*
(remembered for its name or series), *Hand it to TUCSON* and snooze; ✓ takes it
off, and for a finding means "fine as it is" (`tucson_plan_answers`).

**The levels**: goal → subgoal → strategy → project → milestone → deliverable →
stratagem → task → session (some may be skipped); events, decisions and notes stand alone. A new link or kind that
does not fit, or a time on a Task, is refused with the reason (`plan_core`
`PlanRules`). A Session given to **Ironforge** is drawn in a lane of its own and
has no Google event; every Session can have an **outcome** (inspector).

**Rollouts** (**W**): different
possible sequences of events, told apart by their preconditions
(`tucson_plan_rollouts`, `plan_core` `Rollouts`). What is in no Rollout is
**Default** and looks as always. An event of a possible Rollout has a dashed
border and its precondition under the title and times, and is edited like any
other; it is planning only and stays out of Google Calendar until the Rollout
is **taken**. Taking one rejects its alternatives, puts its events into Google
Calendar and takes what it leaves out off the plan; one undo step. The panel
lists every Rollout with its preconditions and what is in it, makes new ones
(empty, or from copies), and focuses one: the Schedule then shows that sequence
alone. New events go where you say: a chip in the inline editor, the
inspector's and phone sheet's *Rollout* row, or `?rain` / `?default` in quick
entry; while one is focused, into it. A Default event can be left out of one
(*Except in…*). A Rollout tied to a branch follows its outcome;
one that comes from a contingency links to it in SOC.

**Contexts** (**E**): what a stretch of
time is good for (LETR: place, energy 1–5, uninterrupted time, resources) and
when that holds (`tucson_contexts`, `plan_core` `ContextResolver`). A context's
rules are the same hours on some days (weekdays, or the rota: shift, off day 1,
off day 2), a stretch around events ("20 min to 3 h after coffee"), after
another context, or one stretch set by hand; each may have conditions ("only if
no nap earlier that day"). One with an energy level says what the time is; one
that is "1 better" changes what the others say. Where they overlap the higher
priority decides. They fill the **timescale's background** (never the
canvas's); what changes one is a line along its edge. Pointing at the timescale
(tap on a phone) names the context and why it holds. Dragging the event it
hangs on moves it live, and so does typing in its form. TUCSON makes and
changes them too, marked with its reason.

**Proposals**: TUCSON changes the schedule without asking. With the app on
screen its changes are drawn first: dashed ghosts where things would go, an
arrow from where they are, a strike through what would go, and the reason on
each (`tucson_proposals`, `ui/canvas/proposal_layer.dart`). The card has
**Allow**, **Reject** and **Advise** (what it should be instead; TUCSON answers
in the chat with a new proposal), and ✓ / ✕ for each part; a row shows its part
on the timescale. Left alone, it goes through two minutes after you leave
(hidden or closed tabs send no heartbeat). What only you can allow says why and
waits. The next visit lists what was done **while you were away**, with
**Revert**. On a phone the card is one line until tapped. The server applies
everything; the app only writes the answer.

**Resize** by the grips of a hovered or selected node: a card's corners and
edges set its size on that canvas (8 px steps, ⌘ for free; a taller card
wraps its title and shows its notes; double-click a grip for the kind's
size again); a bar's end tabs are its start and end (not a calendar
event's).

## Chat with TUCSON

**C** opens the chat beside the canvas. The model and effort stand under its
header: Sonnet 5.6 at medium unless you choose another.
It is the Console's mailbox: the same conversations (TUCSON project), run by
the Mac worker or the cloud runner. Each message says which canvas you are on
and what is selected (click the line above the input to leave it out), so
"break this down" means the selection. TUCSON edits the plan as it answers;
the canvas shows its edits live and ⌘K → *TUCSON* lists them to revert. Its
reply streams in with what it is doing; *Stop* ends the turn. Changes
to the schedule come as proposals on the canvas.

**Split** (`⌘\`): two canvases, or a canvas and the USO or Today, side by
side (stacked below 1100 px wide; none on a phone). Each pane picks its canvas
(the bar at its top; × closes it) and keeps its own view, so the same canvas
can show two time ranges. The pane clicked last has the focus (accent border):
shortcuts, the canvas tabs, ⌘1…9, the inspector and the chat follow it. Both
edit the same plan, live, with one undo stack. The divider drags; the split,
its ratio and the second pane's view are kept in this browser.

The panels (USO, Today, T-Processing, chat, inspector, palette) float: drag one by its
header to put it anywhere; the place is kept in this browser, clamped into the
window (again when it changes size) and snapped to an edge when close. Its
grip, double-clicked, docks it again (⌘K → *Dock all panels* for every one).
The canvas underneath never moves with it.

All shortcuts: `?` in the app (`lib/ui/overlays/chrome.dart`, `HelpSheet`).
Every edit is undoable (⌘Z / ⌘⇧Z), including deletes with their links.

## Data

Platform Firestore (`platform`), owner-only client rules in
`apps/console/firestore.rules` (the one rules file for that database):

| Collection | Holds |
|---|---|
| `tucson_plan_nodes` | kind, title, notes, status, priority, startAt, endAt, dueAt; planning: area, sequence, recurrence, pin, estMinutes, objectives, context (block, location, energyTier, minBlockMinutes, resources), scheduledEventId |
| `tucson_plan_links` | from, to, kind, condition, outcome |
| `tucson_plan_canvases` | name, kind, order, view (x, y, scale, pxPerHour), showAllTimed, vertical, hiddenCalendars |
| `tucson_plan_placements` | `<canvasId>__<nodeId>`: x, y (timescale x is a time in ms), w, h (a resized card) |
| `tucson_plan_changes` | TUCSON's edits: summary, reason, writes (before/after), revertedAt |
| `tucson_plan_sync/calendar` | the calendar mirror's last run |

Calendar events are nodes with `source: calendar`, `calendarId`, `eventId`,
`link`, id `calendarNodeId(calendar, event)`.

Every edit is a `Change` (documents before/after) applied in one batch;
undo applies its inverse (`lib/data/plan_repository.dart`, `plan_edits.dart`).

### Loading

Everything but Events is always loaded and live. Events load by date
(`_PlanFeed` in `lib/data/plan_repository.dart`): 14 days back to 21 ahead at
once, 30 back to 120 ahead three seconds later, further as the timescale is
panned (`ensureRange`), and always those a link or a card refers to. Each
snapshot parses only the documents that changed.

Firestore keeps a local copy in the browser (IndexedDB, shared by all tabs):
a revisit draws from it, then updates; the status shows "Updating…" until the
server has answered. Signing out deletes the copy and reloads the page. Undo
and the write order (Google Calendar first, then the plan) are unchanged.

`web/index.html` shows an opening screen until the app has drawn (`bootDone`).

## Rendering

`lib/ui/canvas/plan_canvas.dart`: the grid, links and pointer feedback are
painters that repaint on view changes; nodes are widgets in a `Flow` that
paints only those in view with the view's transform; on the timescale a
painter pins the titles of bars cut off at the left edge. Panning and zooming
rebuild nothing; hit-testing runs against the layout. Cards rebuild only when
their node or its derived state changes.

## Develop

```
forge deps . ../plan_core && dart run build_runner build -d      # also in ../plan_core; Ironforge/forge/README.md
flutter analyze && flutter test
```

Debug builds use the emulators only (Auth :9099, Firestore :8080).

## End-to-end test (emulators)

`e2e/tucson_e2e.py` drives a release build with mouse and keyboard (semantics
off) and checks Firestore after each step:

```
java -jar ~/.cache/firebase/emulators/cloud-firestore-emulator-*.jar --port 8087 --rules ../../../apps/console/firestore.rules &
(cd ../../../apps/console && JAVA_HOME=/opt/homebrew/opt/openjdk@21 npx firebase-tools emulators:start --only auth --project vral-altos) &
flutter build web --release --dart-define-from-file=.env --dart-define=USE_EMULATORS=true \
  --dart-define=FIRESTORE_EMULATOR_PORT=8087 --dart-define=CALENDAR_TEST_TOKEN=e2e \
  --dart-define=CALENDAR_API_BASE=http://127.0.0.1:5057/calendar/v3 -o build/e2e
(cd build/e2e && python3 -m http.server 5056 --bind 127.0.0.1) &
../../Autobench/server/.venv/bin/python e2e/tucson_e2e.py /tmp/tucson-e2e
```

The script serves a stand-in for Google Calendar on :5057 (the build's
`CALENDAR_API_BASE`; `TUCSON_E2E_URL` and `TUCSON_E2E_CALENDAR_PORT` move
the ports). `CALENDAR_TEST_TOKEN` is honoured only with `USE_EMULATORS`.

Known: with Flutter's *semantics* on (a screen reader), a semantics-tree
change next to the focused editor can blur it; normal use is unaffected.

## Load time

`e2e/load_time.py` opens a build cold and warm on a production-sized plan: a
`tucson_mcp backup DIR` directory, loaded into the emulator, over a 40 Mbit/s,
40 ms connection with the database 200 ms away. Same emulators and build as
above, plus `python3 tool/version_build.py build/e2e`:

```
../../Autobench/server/.venv/bin/python e2e/load_time.py build/e2e <backup dir> [-v]
```

| 1852 documents (22/12/26) | first paint | usable |
|---|---|---|
| cold, before → after | 2.1 s → 0.14 s | 3.2 s → 3.0 s |
| warm, before → after | 1.4 s → 0.14 s | 2.5 s → 1.2 s |

(Cold "before" had CanvasKit already cached; "after" downloads it too.)

## Notifications

**Notifications** (**B**) → *Reminders* turns web push on for this device; on iPhone it needs the Home Screen app. TUCSON
pushes only the reminders set in TUCSON: a node's own, or the operator's
defaults (by calendar, for Sessions, for deadlines); Google Calendar's popups
are Google's. A tap opens TUCSON with that node
selected (`/?n=<id>`). The reminders run in the cloud runner
(`server/lib/src/reminders.dart`, `tucson_mcp reminders`): each 30-minute
sweep sends what is due and schedules a Cloud Task at each reminder's minute
(the runner's `/tick`); each reminder is sent once (`tucson_reminders_sent`).
An event made in the app under ~30 min before its reminder is reminded at
the next sweep, if it has not started. The only service worker is
`web/sw.js` (ui_mesh `va_push_sw.js`): `web/flutter_bootstrap.js` does not
register Flutter's. `FIREBASE_VAPID_KEY` in `.env` is optional (see Genie's
README).

## Deploy

```
flutter build web --release --dart-define-from-file=.env   # .env: Firebase web config (not committed)
npx firebase-tools deploy --only hosting --project vral-altos
```

The deploy refuses while the live Firestore rules are not those of apps/console's
`main` (its `tool/rules.sh live`), then runs `tool/version_build.py` (firebase.json `predeploy`): code
and assets move under `v/<content hash>/`, cached for good; index.html is
asked for on every visit and names the current version, so a deploy shows at
the next load.

Rules for the plan collections deploy from `apps/console`
(`npx firebase-tools deploy --only firestore:platform --project vral-altos`).
Hosting site, web app and `tucson.vraltos.dev` are Terraform (`infra/`,
`var.apps`, `domains.tf`); DNS is at Porkbun (CNAME `tucson` →
`va-tucson.web.app`). Icons: `python3 tool/make_icons.py`.
