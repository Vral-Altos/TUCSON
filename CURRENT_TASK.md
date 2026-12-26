# Current task

Live work only: what is being done, what is left, how to run it. Finished work leaves this file; Git has the history.

- [ ] No `release.yaml`: the repository's own deploy script deploys, so the forge does not try, undo or watch a release.
- [ ] `app/e2e` needs emulators and a build, so no session runs it.
- [ ] Hosting is not yet deployed with 341c2ac (`npx firebase-tools deploy --only hosting --project vral-altos`, run by the operator: a session is refused it). Then check the live page loads and take this line out.
