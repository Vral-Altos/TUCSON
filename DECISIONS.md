# Technical decisions

Newest last: `## <dd/mm/yy>: <what>`, then the decision and why. What the operator decided about the project itself is in SOC.

## 19/11/26: a drag in the app writes Google Calendar first

All or nothing, then the node, as one undo step; refused when the event changed since the mirror.

## 11/12/26: reminders are opt-in per node with defaults

TUCSON never writes reminders to Google (it would notify twice). Writers stamp `remindAt`; no polling.

## 22/12/26: one object, one node

A scheduled item carries its own `calendarId`/`eventId`; no companion Event node. The Google event is its projection.

## 22/12/26: the server decides what waits

`Proposals`, not a prompt: what only the operator may allow (guests, others' events, whole series) waits even under Full Permissions.

## 22/12/26: events load by date window

Everything else always loads; one range query, no composite index; Firestore's persistent cache instead of an own one.

## 25/12/26: agents' work takes no calendar time

`executor: ironforge` is left out of scheduling, reminders, processing and the audit.

## 31/12/26: what a Claude account's week holds is told per account

From each account's own window: the cost charged to it since the window began (replies in `messages`, Ironforge's sessions in `forge_sessions`), over the share used; then the median. `usage_days` has no account and no Ironforge sessions, and one cost over all windows once gave US$0.0026 a week. Thin windows tell nothing and the stored figure holds. A figure under US$20 a week, stored or new, counts as not known: use that our costs do not explain is somebody else's. While nothing is known, as just after all windows were reset, `ClaudeRoom.firstCap` (US$250, just under the lowest live estimate of 31/12/26) stands in, so Sessions still get a start. It is reported as a guess and never stored as `capUsd`, or the first real estimate could only move it by quarter steps. An incomplete read fails the run.
