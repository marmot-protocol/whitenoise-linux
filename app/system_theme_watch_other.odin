#+build !linux
package main

import "core:sync"

@(private)
Theme_Watch :: struct {}

@(private = "file")
theme_stop: sync.Sema

@(private)
theme_stop_init :: proc() -> bool {
	theme_stop = {}
	return true
}

@(private)
theme_stop_signal :: proc() {sync.sema_post(&theme_stop)}

@(private)
theme_stop_destroy :: proc() {}

@(private)
theme_watch_open :: proc(path: string) -> Theme_Watch {return {}}

@(private)
theme_watch_close :: proc(watch: ^Theme_Watch) {}

@(private)
theme_watch_wait :: proc(watch: ^Theme_Watch, refresh: bool) -> Theme_Wake {
	return sync.sema_wait_with_timeout(&theme_stop, THEME_REFRESH) ? .Stopped : .Refresh
}
