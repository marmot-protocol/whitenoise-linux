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
title with `chats` or `select`.

**`set` is a raw memory write, exactly like a debugger's.** It does not run
the code that reacts to the field. `set theme N` changes the number without
calling `apply_theme`, so the app keeps the old palette; the real path is
`theme_switch` (reveal.odin). Use `set` to observe, not to drive a feature
that has a proper entry point.

**Scroll needs a position.** nendo scrolls the container under the pointer, so
`scroll DY` only works if the pointer is already somewhere useful; `scroll DY
X Y` moves first. Scrolling down at the bottom is correctly a no-op, which
looks like a broken command.

**Only one instance may run.** A leftover holds the data-dir lock and the
next launch exits with "White Noise is already running". `pkill -x appdbg`
(never `pkill -f`, which matches the shell running it), then wait for
`pgrep -x appdbg` to come back empty.

**`shot` is taken in the draw phase** (`devctl_draw`, called before
`EndDrawing`). Taken anywhere else the backbuffer is undefined and the PNG
comes back fully transparent, which an image viewer shows as white.

`WN_TEST_*` still covers boot-time state. devctl covers everything after it.
lldb is for the questions below: crashes, hangs, and values you cannot reach
any other way.

The release binary (`-o:speed`, no `-debug`) has no usable line info. Build a
separate debug binary. It takes ~5s and does not disturb `build/app`, so
`just dev` can keep running.

```sh
odin build app -debug -o:none -out:build/appdbg
```

`just build` only needs its `ODIN_ROOT` overlay when the installed Odin lacks
`vendor/stb/lib/stb_truetype.a`. If `build/odin-root` exists, prefix with
`env ODIN_ROOT=build/odin-root`.

## Running it

Always batch mode (`-b`), never interactive: the app is a GUI frame loop and
an interactive prompt will just sit there until the turn times out.

```sh
SDL_VIDEODRIVER=dummy WN_VAULT_PW=unlockMe WN_SHOT=1 WN_SHOT_FRAME=40 \
timeout 180 lldb -b \
  -o "b main::some_proc" \
  -o "run" \
  -o "bt 10" -o "frame variable arg_one arg_two" \
  -o "continue" \
  -- build/appdbg /tmp/wn-dbg 2>&1 | tail -40
```

- `--` separates lldb's own flags from the program and its arguments.
- `SDL_VIDEODRIVER=dummy` runs headless. Drop it to watch a real window.
- `WN_VAULT_PW=unlockMe` skips the vault gate (test account).
- `WN_SHOT=1 WN_SHOT_FRAME=N` exits after N frames, so the run ends on its
  own. Without it the app runs forever and `timeout` is the only exit.
- Pass a scratch data dir instead of `~/.local/share/whitenoise` when the run
  would write state worth keeping.
- `WN_TEST_*` (see `app/main.odin`) drives the app to the pane or action the
  breakpoint cares about. Reaching a chat pane by hand is not an option
  headless.
- End with `continue`, or the process is left stopped when lldb exits.

## Symbol names

Odin emits C++-style namespaced names. **Bare proc names do not resolve** -
`b apply_theme` silently becomes a pending breakpoint that never fires.

| Want | Write |
| --- | --- |
| An app proc | `b main::apply_theme` (package `main` is every `app/*.odin`) |
| The binding layer | `b marmot::...` |
| Odin runtime | `b runtime::panic`, `b runtime::bounds_check_error.handle_error-0` |
| A source line | `b state.odin:12` (bare filename, no path) |
| Find one | `lldb -b -o "image lookup -r -n apply_theme" build/appdbg` |

Odin procs are **not callable** from `expr`: `main::foo(...)` fails with
"'main' is not a class, namespace, or enumeration" (it collides with C
`main`), and Odin's implicit `context` argument cannot be synthesized anyway.
The `marmot_*` C entry points are plain C ABI and technically callable, but
they block on the Rust runtime and lldb SIGSTOPs them at its expression
timeout. Patch state and let the app's own code run it, or use devctl.

DWARF line info is accurate: `state.odin:12` really is line 12, and lldb
prints the surrounding source at each stop.

## Stopping where you mean to

Set every breakpoint **before** `run`. Regaining the prompt by sending SIGINT
to lldb mid-run leaves thread 1 with an unwindable stack (frame 0 in libc,
frame 1 garbage), and nothing useful can be read from it.

Breakpoint conditions cannot reference `frame`: the Rust objects linked in
