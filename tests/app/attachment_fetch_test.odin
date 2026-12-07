package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import rl "sdlrl"

@(private = "file")
fetch_wait :: proc(job: ^Attachment_Fetch) {
	for !thread.is_done(job.worker) {time.sleep(time.Millisecond)}
}

@(private = "file")
fetch_bytes :: proc(text: string) -> []u8 {
	return transmute([]u8)strings.clone(text)
}

// A save lands as a status once its worker has written the file, the modal
// shows the download until its bytes land, and a newer open replaces an
// older one instead of the reverse.
@(test)
attachment_fetch_lands :: proc(t: ^testing.T) {
	if !test_isolated("attachment_fetch_lands") {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("", "wn-fetch-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	rl.InitWindow(1024, 700, "Attachment fetch")
	defer rl.CloseWindow()
	UI_ZOOM = 1
	refresh_ui_scale()
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer delete(memory)
	ui := Ui_State {
		prefs            = default_prefs(),
		selected         = 0,
		selected_contact = -1,
		row_menu         = -1,
		member_menu      = -1,
	}
	ui.prefs.reduce_motion = true
	ui.account_ref = "offline-fixture"
	// The preview modal mounts in the open conversation.
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "fetch", title = "Fetch"})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		fetch_stop()
		preview_close()
		for worker in send_threads {thread.join(worker); thread.destroy(worker)}
		delete(send_threads)
		send_threads = {}
		delete(ui.toast)
		delete(ui.client_status)
		delete(ui.chats)
		delete(ui.accounts)
		g_ui, g_prefs = nil, nil
	}

	path := fmt.tprintf("%s/notes.txt", dir)
	save := fetch_start(&ui, nil, .Save, {name = "notes.txt"}, path, fetch_bytes("kept"))
	if !testing.expect(t, save != nil) {return}
	toast(&ui, "Saving notes.txt…")
	ui.toast_busy = true
	save.busy_toast = strings.clone(ui.toast)
	fetch_wait(save)
	fetch_drain(&ui)
	testing.expect_value(t, ui.client_status_kind, Status_Kind.Info)
	testing.expect(t, strings.contains(ui.client_status, path))
	testing.expect(t, !ui.toast_busy, "the busy toast ends with the save")
	written, read_err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, string(written), "kept")
	delete(ui.client_status)

	missing := fmt.tprintf("%s/gone/notes.txt", dir)
	failed := fetch_start(&ui, nil, .Save, {name = "notes.txt"}, missing, fetch_bytes("lost"))
	fetch_wait(failed)
	fetch_drain(&ui)
	testing.expect_value(t, ui.client_status_kind, Status_Kind.Error)
	testing.expect(t, strings.contains(ui.client_status, "Couldn't save notes.txt"))

	open :: proc(ui: ^Ui_State, name, text: string) -> ^Attachment_Fetch {
		preview_close()
		preview = {
			kind = .Downloading,
			name = strings.clone(name),
		}
		preview_shown = true
		return fetch_start(ui, nil, .Open, {name = name}, bytes = fetch_bytes(text))
	}
	older := open(&ui, "old.md", "old")
	newer := open(&ui, "new.md", "new")
	fetch_wait(older)
	fetch_wait(newer)
	older.phase, newer.phase = .Download, .Cache
	shown: [dynamic]string
	defer delete(shown)
	for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
	for command in build_layout(&ui, 0) {
		if command.kind == .Text {append(&shown, command.text.text)}
	}
	testing.expect(t, slice.contains(shown[:], "Checking this device for new.md…"))
	testing.expect(t, !slice.contains(shown[:], "Downloading and decrypting old.md…"))
	testing.expect(t, !slice.contains(shown[:], "Save"), "nothing to save before the bytes land")
	newer.phase = .Download
	clear(&shown)
	for command in build_layout(&ui, 0) {
		if command.kind == .Text {append(&shown, command.text.text)}
	}
	testing.expect(t, slice.contains(shown[:], "Downloading and decrypting new.md…"))
	fetch_drain(&ui)
	testing.expect_value(t, preview.kind, Preview_Kind.Preparing)
	preview_load_wait()
	testing.expect_value(t, preview.kind, Preview_Kind.Text)
	testing.expect_value(t, preview.name, "new.md")

	// Closing the modal while it downloads keeps it closed.
	closed := open(&ui, "late.md", "late")
	preview_close()
	fetch_wait(closed)
	fetch_drain(&ui)
	testing.expect(t, !preview_shown)
}
