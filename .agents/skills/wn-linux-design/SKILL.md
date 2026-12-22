---
name: wn-linux-design
description: Design or change White Noise Linux screens, controls, interactions, layouts, and UI copy in Odin and nendo. Use for bounded Linux UI work, not protocol work or macOS and mobile implementation.
---

# White Noise Linux design

Keep names, actions, and content relationships familiar across White Noise
clients. Adapt their presentation to the Linux window, pointer, and keyboard.
Use nendo for app controls and the existing desktop integration for system
operations. Preserve the selected theme and its semantics.

Read [AGENTS.md](../../../AGENTS.md), then the organization and foundations in
[Linux UI patterns](../../../docs/linux-ui-patterns.md). Use only the pattern
IDs relevant to the task. For implementation, read
[delivery](references/delivery.md). For a requested design review, use
[wn-linux-design-review](../wn-linux-design-review/SKILL.md) too.

1. Identify the screen or bounded interaction, its state owner, and its existing
   actions. Read the current issue if one was supplied. Check related work before
   changing shared controls or action routing.
2. Choose the container, control, content grouping, and action target. Trace
   selection, commit, cancellation, focus, and the loading and error paths before
   editing. Reuse the existing pane or helper where it fits. A custom control needs
   a gap the existing controls cannot cover.
3. Read the current theme roles and logical dimensions. Design for the desktop
   shell and its narrow layout. Do not import the Mac palette, mobile metrics, or
   a new widget toolkit. Name the Linux benefit if you change shared terminology
   or grouping.
4. Preserve production semantics. Moving a control does not change consent, the
   account or chat that receives an action, secret storage, retention, or worker
   ownership. Do not show an affordance for unsupported behavior.
5. Verify the changed interaction, not the entire app. Follow the delivery guide
   for isolated data and capture. A design reference does not authorize work on
   other issues, operation of the user's app, or publication.
