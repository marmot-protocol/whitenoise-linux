---
name: wn-debug-shell
description: Drive and inspect a running White Noise Linux app. devctl (WN_DEV_CMD) clicks, types, scrolls, screenshots, reads and writes any Ui_State field, and selects or sends chats without a restart or a debugger; lldb covers crashes, hangs and deadlocks. Use when asked to drive or script the app, reproduce a UI state, check or change a value at runtime, take a screenshot of the running app, or when it segfaults, panics, freezes, or renders the wrong thing. Triggers - devctl, drive the app, script the UI, click, type, scroll, screenshot, inspect state, dump memory, lldb, debugger, breakpoint, backtrace, segfault, SIGSEGV, hang, deadlock, "why did it crash", "what is X at runtime".
---

# Driving and debugging White Noise Linux

## Driving the app: use devctl, not lldb

**To make the app *do* something, do not use the debugger.** Stopping,
patching and resuming costs a round trip per action, and Odin procs take a
hidden `context` parameter so lldb cannot call them at all.

`app/devctl.odin` polls the file named by `WN_DEV_CMD` and runs what it
finds. `just dev` exports it as `build/dev-cmd` already; outside `just dev`, set
it yourself. Output goes to the app's stdout, so redirect that to a log and
tail it.

Two primitives carry almost everything, which is why devctl does not need a
new command every time the app grows one:

```sh
# input: every user action goes through the mouse and keyboard, so these
# reach a button that did not exist when devctl was written.
echo 'move X Y'          >> "$WN_DEV_CMD"
echo 'click X Y'         >> "$WN_DEV_CMD"
echo 'key BACKSPACE'     >> "$WN_DEV_CMD"   # rl.KeyboardKey names
echo 'type hello'        >> "$WN_DEV_CMD"
echo 'scroll 25 1100 700' >> "$WN_DEV_CMD"  # DY, then where
echo 'unpoint'           >> "$WN_DEV_CMD"   # hand the pointer back

# memory: reflection over Ui_State, so a field added tomorrow reads today.
echo 'get chats[0].title' >> "$WN_DEV_CMD"
echo 'set theme 3'        >> "$WN_DEV_CMD"
echo 'fields '            >> "$WN_DEV_CMD"  # empty path = Ui_State itself
echo 'len chats'          >> "$WN_DEV_CMD"
echo 'x chats[0].title 32' >> "$WN_DEV_CMD" # hex + ASCII, like a debugger

# shorthand for what a script does constantly
echo 'chats'                    >> "$WN_DEV_CMD"
echo 'select New group'         >> "$WN_DEV_CMD"
echo 'send hello'               >> "$WN_DEV_CMD"
echo 'archive New group off'    >> "$WN_DEV_CMD"
echo 'state'                    >> "$WN_DEV_CMD"
echo 'shot /tmp/x.png'          >> "$WN_DEV_CMD"
echo 'help'                     >> "$WN_DEV_CMD"
```

`fields` with an empty path lists all of `Ui_State`: that is how to find the
field for a feature you have not read the code for yet.

### What will bite you

**Clicking is destructive.** Coordinates are raw window pixels, and the
screenshot is in *physical* pixels while nendo works in logical ones (they
differ by the display's scale factor, 1.25 here). A click computed off a
screenshot can land a row or two away, and rail rows sit next to archive and
delete controls. Screenshot, click, screenshot, and check `state` before
trusting a coordinate. Prefer `select`/`send` over clicking the same thing.

**The rail reorders between runs.** Never hardcode a chat index; match on
