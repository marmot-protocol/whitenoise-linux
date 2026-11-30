---
name: wn-linux-design-review
description: Review a requested White Noise Linux screen, interaction, screenshot, or UI diff against its theme roles, desktop behavior, and existing product contracts. Use for focused Linux design review, not automatic code review or app operation.
---

# White Noise Linux design review

Read [AGENTS.md](../../../AGENTS.md) and use
[wn-linux-design](../wn-linux-design/SKILL.md) for the requested surface. A
review-only request authorizes inspection, not edits, publication, or operating
the app. Use supplied captures or review the source unless the user requests an
interactive check. Permission to inspect a running app does not authorize a
build or restart. Do not invoke a separate review cycle.

## Match the evidence to the claim

Read the requested diff in full, including relevant new files, and read the
current issue when one was supplied. Check related proposals if they touch the
same owner. A capture shows pixels at one size and state. It cannot establish
keyboard routing, persistence, timing, or what happens on error. Keep observed
behavior separate from source deductions and say when a check was not run.

Apply only the relevant IDs from [Linux UI patterns](../../../docs/linux-ui-patterns.md):

| Surface | Patterns |
| --- | --- |
| Shared styling and copy | F01–F03: theme roles, scaling, readable states, and localization |
| Shell and navigation | Organization, N01–N03, K01–K03: selection, clipping, desktop routes, and narrow layout |
| Settings and forms | G01–G03, C01–C04, S01–S03: grouping, control semantics, and ownership |
| Modal or editor | P01–P03, C03–C04, E02–E03: target, focus return, cancellation, and commit result |
| Chat and media | T01–T04, D01–D03: transcript anchors, input, consent, and file lifetime |
| Motion or feedback | M01–M03, E01–E03: first feedback, pending state, and interruption |

Where the change touches them, trace action and enablement across visible
controls, context menus, and shortcuts. Check the account, chat, or message
ID; draft retention; IME; and any desktop integration fallback. A deliberate
Linux adaptation is not a parity defect. The current UI or an old mockup alone
does not prove a design requirement.

Check that the touched controls retain their existing accessibility and keyboard
behavior. A dedicated accessibility audit is a separate task.

## Report defects the user can act on

For each finding, name the pattern, the interaction and its visible consequence,
the evidence (file and line or supplied capture), and the smallest correction.
Group symptoms that share a cause. Separate defects from preferences and missing
runtime evidence. If there are no findings, say so and name the evidence used.
If fixes were requested, make bounded edits and review the changed paths again.
