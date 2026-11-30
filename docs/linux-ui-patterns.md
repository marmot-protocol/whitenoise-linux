# White Noise Linux UI patterns

White Noise Linux draws its app controls in nendo and uses SDL3 for windowing,
input, and desktop integration. These patterns describe the interaction contracts
for bounded UI changes. The [macOS pattern guide][mac] is the source for the
organization and review approach. Its palette, controls, and deployment rules
apply to the Mac app only.

## Organization

Keep the relationship between chats, conversations, and chat information. Keep
related settings together, and retain an obvious route back from a nested page.
Use familiar White Noise names where the clients share a feature. Linux layouts
follow the Linux shell and the capabilities already available here.

| Area | Linux organization |
| --- | --- |
| Chats | The rail leads to the selected conversation. Chats includes DMs and groups, with Unread and Groups filters. Archive is separate. Narrow layout shows one destination at a time. |
| Identity | The account selector makes the active account clear. Keep public identity, sign-in, sign-out, and vault operations distinct. |
| Settings | The Settings page owns category navigation and search. Nested pages retain their parent context. Appearance owns the existing theme, accent, and zoom choices. |
| Chat information | Group details and members belong to the selected group. Accepted DMs expose the peer's profile without group editing controls. Pending invitations do not expose peer profile actions. |
| Onboarding | The vault step comes before account setup. The vault password and the Nostr identity are separate decisions. |

## Foundations

| ID | Pattern |
| --- | --- |
| F01 | Pair semantic foreground and surface roles from [`theme.odin`](../app/theme.odin) and [`state.odin`](../app/state.odin), including disabled, selected, and error states. Do not branch on theme identity or hard-code a palette. If a role is missing, define it for the theme packs rather than one built-in theme. Keep readable text and recognizable state without relying on color alone. |
| F02 | Reuse the app's typography, icon, and spacing conventions. Keep message text primary and metadata secondary. Use logical layout units. Account for `UI_ZOOM` and display density where layout meets physical pixels. |
| F03 | Use sentence-case action labels and name the result. Follow the [copy and i18n rules](../AGENTS.md#i18n). Keep essential instructions visible and leave room for translated labels to wrap. |

## Shell, groups, and controls

| ID | Pattern |
| --- | --- |
| N01 | Preserve the window's resize and close behavior. At the default size, the rail and a compact conversation fit together. At narrow widths, keep a route back without losing the open chat or draft. [`build_layout`](../app/main.odin) and [`shell_test.odin`](../tests/app/shell_test.odin) are the entry points. |
| N02 | Keep active chat identity separate from filters, unread state, and any selection set. Preserve it across refreshes and sorting. Chat filtering, global search, and finding a message in a conversation are different actions. |
| N03 | Keep part of the title readable and relevant actions reachable when space runs out. Scroll navigation and page content inside their bounds. Do not make the shell taller to fit a long menu or page. |
| G01 | Group settings by task. Keep explanation, validation, and recovery beside the relevant setting. Use a section rather than a box around every row. Reuse [`settings_pages.odin`](../app/settings_pages.odin) row helpers. |
| G02 | Align labels with their values. Keep a read-only value separate from its Copy action. Distinguish a disclosure that expands in place from a row that changes destination. |
| G03 | Give each pane one primary vertical scroll owner. Clip scrollable children at its boundary and preserve scroll on reflow. Use the existing [virtual row support](development.md#a-flat-architecture-rebuilt-every-frame) for long collections. |
| C01 | Use one primary action for the current task. Keep the disabled reason close when it is not apparent. Label destructive actions by object and scope. Never make irreversible loss the default Return action. |
| C02 | Use a toggle for an independent binary setting and a choice control for mutually exclusive values. Keep the current value visible. An action menu does not stand in for a setting. |
| C03 | Reuse existing field and composer input handling. Keep labels visible, preserve focus, selection and paste, and do not treat IME composition as Save or Send. |
| C04 | Keep Cancel separate from commit. Preserve drafts and staged files when submission fails. A disabled pointer action must also be disabled through the keyboard route. |

## Input and presentation

| ID | Pattern |
| --- | --- |
| K01 | Check existing shortcuts in [`handlers.odin`](../app/handlers.odin) and [`input.odin`](../app/input.odin). Route commands to the focused editor, picker, or modal before a background pane. Restore useful focus on close. |
| K02 | A context menu acts on the row or message that opened it. Visible actions, context menus, and shortcuts share the action's target and eligibility. Do not make a required action hover-only. |
| K03 | Show distinct hover, focus, pressed, and selected states where the control supports them. Reuse existing tooltip handling. Do not put warnings or consent in a tooltip. |
| P01 | Use a bounded modal for a focused edit or consequential decision. Capture its target, keep it stable across background updates, and invalidate it when its owner disappears. |
| P02 | Anchor a short contextual choice to its trigger. Allow pointer travel into it and keyboard dismissal. Use a bounded editor, not a menu, for a task with staged changes. |
| P03 | Use the app's existing modal and confirmation paths. A confirmation states the object and consequence, with a safe exit. Do not close a pending editor as if it saved. |

## Chats, settings, and desktop handoff

| ID | Pattern |
| --- | --- |
| T01 | Keep name and preview prominent in chat rows. Keep time and status secondary. Preserve the order, unread state, and draft indicators when updating the row. |
| T02 | Preserve sender, day, and system-message boundaries, reply context, and delivery status. Reuse the existing timeline measurement and anchoring so new messages or history do not pull someone away from what they are reading. |
| T03 | Keep selectable message text, links, and contextual actions separate. Reactions and reply jumps keep their original message target. Preserve permissions and the distinction between a pending action and its result. |
| T04 | Keep the composer text, reply or edit target, attachments, and Send together. Do not conflate clearing a reply with clearing the draft. Drop or paste stages content through the existing pipeline rather than sending it. |
| S01 | Use the existing Settings groups and page routing in [`settings_home.odin`](../app/settings_home.odin) and [`settings_pages.odin`](../app/settings_pages.odin). Keep search distinct from editing a focused field and preserve the parent page when returning from a child. |
| S02 | State whether a choice affects the device, account, or chat. Keep sign-out, account removal, and vault deletion distinct. Keep key reveal and export behind their existing gates. |
| S03 | Keep group identity, settings, members, and destructive actions in distinct sections. Show actions only for the current account's role and conversation state. A member detail should return to its group. |
| D01 | Use the existing desktop picker, opener, and notification routes for system operations. Do not add a toolkit or change supported backends as part of a restyle. Check the affected Wayland or X11 path and any fallback before relying on a desktop service. |
| D02 | Keep transfer, decode, and playback states with the affected attachment. Reuse the existing viewer or helper. A restyle cannot expand file access, create a plaintext cache, or fetch remote content on hover. |
| D03 | Retain link approval, upload privacy, and file lifetime through cancellation, preview, and export. Chat attachments and public profile pictures use different upload paths. Do not interchange them. |

## Feedback and motion

| ID | Pattern |
| --- | --- |
| E01 | Distinguish empty, no selection, no results, offline, and failure. Keep explanations and any available next action within the affected pane. |
| E02 | Follow the [two-frame feedback contract](../.agents/skills/two-frame-ui-feedback/SKILL.md). Set visible pending state before slow work starts. A spinner needs activity details and a progress bar, indeterminate unless progress is measured. |
| E03 | Keep failure and recovery close to the action. Preserve existing optimistic updates and distinguish them from confirmed success. Keep required notices visible until their existing dismissal condition is met. |
| M01 | Reuse the transition helpers in [`anim.odin`](../app/anim.odin) for layout motion. Preserve stable nendo IDs. Snap on scroll and resize instead of easing behind the pointer. |
| M02 | Animate the element that changes, not the whole pane or timeline. Preserve reading anchors and prevent the same rows from animating again on refresh or paging. Keep working controls usable while motion runs. |
| M03 | Use motion for a visible state change, never to decide when to commit, close, or release data. Respect the effective Reduce motion preference, including the system setting when the app follows it. |

[mac]: https://github.com/marmot-protocol/whitenoise-mac/blob/738dd96777f505c009e29622c07ea1a9a4e62750/docs/macos-ui-patterns.md
