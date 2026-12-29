package main

import "core:c"
import "core:thread"

import rl "sdlrl"

_ :: c
_ :: thread
_ :: rl

@(private = "file")
GLIBC_HEAP :: ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android

@(private = "file")
HEAP_ARENAS :: 4
@(private = "file")
HEAP_RETURN_ON_FREE_BYTES :: 1 << 20
@(private = "file")
HEAP_TRIM_SECONDS :: 60

@(private = "file")
heap_trim_at: f64

when GLIBC_HEAP {
	@(private = "file")
	M_MMAP_THRESHOLD :: -3
	@(private = "file")
	M_ARENA_MAX :: -8

	foreign import glibc "system:c"
	@(default_calling_convention = "c")
	foreign glibc {
		@(private = "file")
		mallopt :: proc(param, value: c.int) -> c.int ---
		@(private = "file")
		malloc_trim :: proc(pad: c.size_t) -> c.int ---
	}
}

@(private)
heap_limit_retention :: proc() {
	when GLIBC_HEAP {
		mallopt(M_ARENA_MAX, HEAP_ARENAS)
		mallopt(M_MMAP_THRESHOLD, HEAP_RETURN_ON_FREE_BYTES)
	}
}

@(private)
heap_trim_when_idle :: proc() {
	when GLIBC_HEAP {
		now := rl.GetTime()
		if now < heap_trim_at {return}
		heap_trim_at = now + HEAP_TRIM_SECONDS
		append(&send_threads, thread.create_and_start(proc() {malloc_trim(0)}))
	}
}
