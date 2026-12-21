# Deliver a Linux UI change

The [Linux UI patterns](../../../../docs/linux-ui-patterns.md) describe the
interaction contracts. Follow [AGENTS.md](../../../../AGENTS.md) for project
rules and [Development](../../../../docs/development.md) for build and test
commands.

1. If the task names an issue, read its current body and overlapping ngit
   proposals. Compare them with what already works. A Mac refresh issue or an
   iOS mockup is a reference, not a Linux work order.
2. Trace the pane's state in [`Ui_State`](../../../../app/state.odin), the
   action handler, and any completion in [`workers.odin`](../../../../app/workers.odin)
   or the feature worker. Panes are flat procs. Keep view state in `Ui_State`,
   blocking work off the UI thread, and apply results at a frame boundary.
   Preserve account and chat ownership when a worker finishes after navigation.
3. Mark new copy with `tr()` or `N_()` as specified in `AGENTS.md`. Keep
   `lang/` out of code branches. Use the existing exit paths and preserve
   drafts, attachment ownership, and retry behavior.

## Verify within the request

Start with the source and supplied evidence. A design brief or issue checklist
does not authorize a build, test run, or app operation. Follow the user's
separate permissions for those actions. A request to inspect a running app does
not authorize building or restarting it.

For an authorized runtime check, target a test instance. If launching one, give
it a scratch data directory, its own `XDG_CONFIG_HOME`, and a unique
`WN_DEV_CMD` file. Send commands only to that instance's file. Two `just dev`
sessions in one checkout otherwise share `build/dev-cmd`, even with separate
data directories. Use [wn-debug-shell](../../wn-debug-shell/SKILL.md) for input
and captures. A raw `Ui_State` write can set up a fixture, but it does not test
the action handler.

Choose cases that can expose the regression: narrow or zoomed layout for
geometry, pointer and keyboard for routing, and a pending and failed action for
worker feedback. The SDL dummy driver can show app-rendered pixels. Use a desktop
session for compositor or native dialog behavior. Use the
[two-frame feedback skill](../../two-frame-ui-feedback/SKILL.md) to measure a
latency claim. Report checks you ran and any limits separately from the PR body.
Keep captures with the review rather than in the repository.
