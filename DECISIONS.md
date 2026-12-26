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
