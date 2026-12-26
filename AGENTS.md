# TUCSON: working rules

Open work of this repository is in `CURRENT_TASK.md`, the technical decisions that hold in `DECISIONS.md`: read both, keep both current.

The operator's plan and calendar: `plan_core/` (models and their meaning), `server/` (`tucson_mcp`), `app/` (Flutter web, tucson.vraltos.dev). Ironforge builds from `plan_core` at a pinned commit.

- **Plan and calendar change together or not at all;** every change is a version and can be rolled back.
- What a plan means (blocked, overdue, next) is decided in `plan_core` only. App and server ask it.
- The server, not a prompt, decides whether a proposal is applied or waits. Events with other people in them wait for the operator.
- Times are the operator's (UTC+8) on screen and UTC in data. Agents' work (`executor: ironforge`) never takes calendar time.
- The rules of its data are in the Console's repository (`firestore.rules`).
- Models are `freezed`; state in apps is Riverpod. The analyzer reports nothing, infos included.

## Build and check

`forge deps` (once per checkout, and after changing a pin) gets the packages: other repositories are git dependencies pinned to a commit, replaced by the checkout beside this one where there is
one. To use newer shared code, `forge deps --update` moves the pin; a change in both repositories lands in the other one first. Then `masonry checks` runs what `masonry.yaml` sets.
`dart run build_runner build` in `plan_core/`, then `app/`, after changing a model. `app/e2e` needs emulators and a build: not in a session.

## Rules of Vral Altos

- **No mock data in production.** What shows live data shows it from its source, or says "not configured", "no connection" or "no data". Fakes and emulators are for tests.
- **No secrets** in files, logs or command lines. They are in Secret Manager; on the operator's Mac in an ignored `.env`. No personal details of the operator or others in code, tests or documents.
- **One implementation.** Don't run old and new side by side. If several places use the old shape, change the thing they share and move them all.
- **Don't invent architecture, or an API you have not seen documented.** A decision the brief does not cover goes in your report as a question; carry on with the rest.
- Generated files (`*.g.dart`, `*.freezed.dart`) and builds stay out of git. Identity, money and sending get tests of the whole path, not only of units.
- Google Cloud is changed with Terraform only (repository Infrastructure), never `gcloud … create` or `delete`. **Deploy nothing** unless the brief says so.
- Commits: `feat(part): …`, `fix(part): …`. Commit only what builds and passes. Decisions that outlive the change belong in the report: they are recorded centrally.
