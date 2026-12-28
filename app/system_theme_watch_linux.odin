package main

import "core:slice"
import "core:strings"
import "core:sys/linux"
import "core:time"

@(private = "file")
THEME_WATCH_PARENTS :: 3

@(private)
Theme_Watch :: struct {
	inotify:  linux.Fd,
	entries:  [THEME_WATCH_PARENTS + 1]struct {
		wd:   linux.Wd,
		name: string,
	},
	count:    int,
	complete: bool,
}

@(private = "file")
theme_stop_event: linux.Fd = -1

@(private)
theme_stop_init :: proc() -> bool {
	event, err := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
	if err != .NONE {return false}
	theme_stop_event = event
	return true
}

@(private)
theme_stop_signal :: proc() {
	one: u64 = 1
	linux.write(theme_stop_event, (transmute([^]u8)&one)[:size_of(one)])
}

@(private)
theme_stop_destroy :: proc() {
	linux.close(theme_stop_event)
	theme_stop_event = -1
}

@(private)
theme_watch_open :: proc(path: string) -> (watch: Theme_Watch) {
	err: linux.Errno
	watch.inotify, err = linux.inotify_init1({.NONBLOCK, .CLOEXEC})
	if err != .NONE {watch.inotify = -1; return}

	parents: [THEME_WATCH_PARENTS]struct {
		dir, name: string,
	}
	depth := 0
	for dir := path; depth < len(parents); depth += 1 {
		slash := strings.last_index_byte(dir, '/')
		if slash <= 0 {break}
		parents[depth] = {dir[:slash], dir[slash + 1:]}
		dir = dir[:slash]
	}
	failed := false
	#reverse for parent in parents[:depth] {
		failed |= !theme_watch_add(
			&watch,
			parent.dir,
			parent.name,
			{.CREATE, .MOVED_TO, .CLOSE_WRITE, .DELETE_SELF, .MOVE_SELF, .ONLYDIR},
		)
	}
	watch.complete = watch.count > 0 && !failed
	if !theme_watch_add(&watch, path, "", {.CLOSE_WRITE, .ATTRIB, .DELETE_SELF, .MOVE_SELF}) {
		watch.complete = false
	}
	return
}

@(private = "file")
theme_watch_add :: proc(
	watch: ^Theme_Watch,
	path, name: string,
	mask: linux.Inotify_Event_Mask,
) -> bool {
	wd, err := linux.inotify_add_watch(
		watch.inotify,
		strings.clone_to_cstring(path, context.temp_allocator),
		mask,
	)
	if err == .ENOENT || err == .ENOTDIR {return true}
	if err != .NONE {return false}
	watch.entries[watch.count] = {wd, name}
	watch.count += 1
	return true
}

@(private)
theme_watch_close :: proc(watch: ^Theme_Watch) {
	if watch.inotify >= 0 {linux.close(watch.inotify)}
	watch^ = {
		inotify = -1,
	}
}

@(private)
theme_watch_wait :: proc(watch: ^Theme_Watch, refresh: bool) -> Theme_Wake {
	start := time.tick_now()
	for {
		timeout: i32 = -1
		if refresh || !watch.complete {
			left := THEME_REFRESH - time.tick_since(start)
			if left <= 0 {return .Refresh}
			timeout = i32(left / time.Millisecond) + 1
		}
		fds := [2]linux.Poll_Fd {
			{fd = theme_stop_event, events = {.IN}},
			{fd = watch.inotify, events = {.IN}},
		}
		linux.poll(fds[:], timeout)
		if .IN in fds[0].revents {return .Stopped}
		if .IN in fds[1].revents && theme_watch_changed(watch) {return .Changed}
	}
}

@(private = "file")
theme_watch_changed :: proc(watch: ^Theme_Watch) -> bool {
	words: [512]u64
	buffer := slice.to_bytes(words[:])
	n, err := linux.read(watch.inotify, buffer)
	if err != .NONE {return false}
	for at := 0; at + size_of(linux.Inotify_Event) <= n; {
		event := (^linux.Inotify_Event)(&buffer[at])
		at += size_of(linux.Inotify_Event) + int(event.len)
		if .Q_OVERFLOW in event.mask {return true}
		if .IGNORED in event.mask {continue}
		name := event.len > 0 ? string(cstring(raw_data(&event.name))) : ""
		for entry in watch.entries[:watch.count] {
			if entry.wd == event.wd && (name == "" || name == entry.name) {return true}
		}
	}
	return false
}
