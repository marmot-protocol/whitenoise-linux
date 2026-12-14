# AGENTS.md

Guidance for AI coding agents working in this repository.

White Noise Linux is an Odin desktop client, laid out by nendo, White Noise's
layout engine (`app/nendo/`), for
[Marmot](https://github.com/marmot-protocol/mdk): MLS group
messaging over Nostr relays. It talks to the Marmot runtime through
`marmot-c`, the same C API the Android, iOS, and macOS apps use.

## Build & run

```sh
just build         # build build/{app,smoke}
just test          # build, then run the app package's tests
just dev           # rebuild and reload in-process, preserving the window
just run           # run against ~/.local/share/whitenoise
```

