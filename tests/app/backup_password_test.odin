package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "core:thread"
import "nendo"
import rl "sdlrl"

// SDL and nendo use process globals; the canonical suite runs this separately.
@(test)
backup_password_dispatch :: proc(t: ^testing.T) {
	if !test_isolated("backup_password_dispatch") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Backup password")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	locale := g_prefs != nil ? g_prefs.locale : "en"
	set_locale("en")
	defer set_locale(locale)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(previous); delete(memory)}
	ui := Ui_State {
		page          = .Settings,
		selected      = -1,
		row_menu      = -1,
		member_menu   = -1,
		audit_scanned = true,
		cache_scanned = true,
	}
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	edit.init(&ui.ed, context.allocator, context.allocator)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		forced_release = false
		backup_stop(&ui)
		backup_close(&ui)
		edit.destroy(&ui.ed)
	}
	settings_open(&ui, nil, .Privacy, "BackupBtn")
	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		commands := build_layout(ui, 0)
		if settings_resolve_scroll(ui) {commands = build_layout(ui, 0)}
		return commands
	}
	click :: proc(t: ^testing.T, id: nendo.Id) -> bool {
		data := nendo.element(id)
		if !testing.expect(t, data.found, "button exists") {return false}
		b := data.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		return testing.expect(t, nendo.pointer_over(id), "button reachable")
	}
	for mode in ([]Backup_Mode{.Create, .Import}) {
		for keyboard in ([]bool{false, true}) {
			ui.client_status, ui.banner, ui.banner_seen = "", "", ""
			if mode == .Create {
				for _ in 0 ..< 3 {frame(&ui)}
				if !click(t, nendo.id("BackupBtn")) {return}
				forced_release = true
				handle_storage(&ui)
				forced_release = false
			} else {
				ui.backup_mode = .Import
				ui.focus = .BackupPw
				ui.backup_blob = transmute([]u8)strings.clone("fixture")
			}
			testing.expect_value(t, ui.backup_mode, mode)
			for attempt in 0 ..< 2 {
				if attempt == 0 {
					for _ in 0 ..< 3 {frame(&ui)}
					testing.expect(
						t,
						!nendo.element(nendo.id("BackupPwError")).found,
						"opening starts without stale validation",
					)
				}
				if attempt == 1 {
					rl.PushChar('x')
					handle_backup(&ui)
					testing.expect_value(t, string(ui.backup_pw[:]), "x")
					frame(&ui)
					testing.expect(
						t,
						!nendo.element(nendo.id("BackupPwError")).found,
						"typing clears required feedback",
					)
					rl.PushKey(.BACKSPACE, true)
					handle_backup(&ui)
					rl.PushKey(.BACKSPACE, false)
					rl.WindowShouldClose()
				}
				for _ in 0 ..< 3 {frame(&ui)}
				if keyboard {
					rl.PushKey(.ENTER, true)
					handle_backup(&ui)
					rl.PushKey(.ENTER, false)
					rl.WindowShouldClose()
				} else {
					if !click(t, nendo.id("BackupGo")) {return}
					forced_release = true
					handle_backup(&ui)
					forced_release = false
				}
				expected :=
					mode == .Create ? tr("Enter a password to encrypt your backup.") : tr("Enter the backup password.")
				testing.expect_value(t, ui.backup_mode, mode)
				testing.expect_value(t, ui.focus, Focus.BackupPw)
				testing.expect_value(t, len(ui.backup_pw), 0)
				testing.expect(t, !backup_saving, "no save dialog on invalid input")
				testing.expect_value(t, string(ui.backup_blob), mode == .Import ? "fixture" : "")
				commands := frame(&ui)
				visible := false
				for command in commands {
					if command.kind != .Text {continue}
					data := command.text.text
					if strings.contains(data, expected) {visible = true}
				}
				testing.expect(t, visible, "feedback renders on next frame")
				error_data := nendo.element(nendo.id("BackupPwError"))
				modal_data := nendo.element(nendo.id("BackupModal"))
				testing.expect(
					t,
					error_data.found,
					"feedback belongs to the modal, above its backdrop",
				)
				if error_data.found && modal_data.found {
					e, m := error_data.rect, modal_data.rect
					testing.expect(
						t,
						e.x >= m.x &&
						e.y >= m.y &&
						e.x + e.width <= m.x + m.width &&
						e.y + e.height <= m.y + m.height,
					)
				}
			}
			// A nonempty but wrong import password still reaches decryption,
			// and its error renders inside the modal, not behind its backdrop.
			if mode == .Import {
				append(&ui.backup_pw, 'x')
				rl.PushKey(.ENTER, true)
				handle_backup(&ui)
				rl.PushKey(.ENTER, false)
				rl.WindowShouldClose()
				if !testing.expect(t, ui.backup_job != nil) {return}
				thread.join(ui.backup_job.worker)
				backup_drain(&ui)
				testing.expect_value(t, ui.backup_mode, Backup_Mode.Import)
				testing.expect_value(t, len(ui.backup_pw), 0)
				testing.expect_value(t, ui.client_status, "")
				wrong := tr("Couldn't open the backup. Double-check the password and try again.")
				commands := frame(&ui)
				m := nendo.element(nendo.id("BackupModal")).rect
				inside := false
				for command in commands {
					if command.kind != .Text {continue}
					data := command.text.text
					if !strings.contains(data, wrong) {continue}
					e := command.rect
					inside =
						e.x >= m.x &&
						e.y >= m.y &&
						e.x + e.width <= m.x + m.width &&
						e.y + e.height <= m.y + m.height
				}
				testing.expect(t, inside, "wrong password feedback renders inside the modal")
			}
			for _ in 0 ..< 3 {frame(&ui)}
			if !click(t, nendo.id("BackupCancel")) {return}
			forced_release = true
			handle_backup(&ui)
			forced_release = false
			testing.expect_value(t, ui.backup_mode, Backup_Mode.None)
			testing.expect_value(t, len(ui.backup_pw), 0)
			testing.expect_value(t, len(ui.backup_blob), 0)
		}
	}

	home, err := os.make_directory_temp("", "wn-backup-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	settings_test_dir, data_home = home, home
	if !testing.expect_value(t, os.make_directory_all(config_dir()), nil) {return}
	if !testing.expect_value(t, os.make_directory_all(emoji_dir()), nil) {return}
	old_emoji := fmt.tprintf("%s/party", emoji_dir())
	new_emoji := fmt.tprintf("%s/party.png", emoji_dir())
	pick := fmt.tprintf("%s/party.png", home)
	if !testing.expect_value(t, os.write_entire_file(old_emoji, BUILTIN_EMOJI[1].png), nil) ||
	   !testing.expect_value(t, os.write_entire_file(pick, BUILTIN_EMOJI[0].png), nil) {return}
	custom_emoji_scan()
	defer {
		backup_stop(&ui)
		emoji_sets_stop(&ui)
		delete(ui.emoji_staged); delete(ui.emoji_name)
		for name in custom_emoji_names {delete(name)}
		delete(custom_emoji_names)
		emoji_sources_clear()
	}
	stage_emoji(&ui, pick)
	save_staged_emoji(&ui)
	if !testing.expect(t, emoji_save_advance(&ui, .Publish, wait = true)) {return}
	thread.join(ui.emoji_save.worker)
	source := settings_path(filename = "hidden.json")
	if !testing.expect_value(t, os.write_entire_file(source, "original"), nil) {return}
	PASSWORD :: "marmot on burrowed time thimble lantern"
	submit :: proc(ui: ^Ui_State, password: string) {
		append(&ui.backup_pw, password)
		rl.PushKey(.ENTER, true)
		handle_backup(ui)
		rl.PushKey(.ENTER, false)
		rl.WindowShouldClose()
	}

	ui.backup_mode, ui.focus = .Create, .BackupPw
	append(&backup_confirm, PASSWORD)
	submit(&ui, PASSWORD)
	if !testing.expect(t, ui.backup_job != nil && pending_blob == nil) {return}
	commands := frame(&ui)
	rl.BeginDrawing()
	render_nendo(commands)
	rl.EndDrawing()
	testing.expect(t, nendo.element(nendo.id("BackupProgress")).found)
	testing.expect(t, !nendo.element(nendo.id("BackupGo")).found)
	backup_drain(&ui)
	if !testing.expect(t, ui.backup_job.worker == nil && pending_blob == nil) {return}
	test_emoji_save_drain(&ui)
	backup_drain(&ui)
	if !testing.expect(t, ui.backup_job.worker != nil) {return}
	thread.join(ui.backup_job.worker)
	backup_drain(&ui)
	testing.expect_value(t, ui.backup_mode, Backup_Mode.Saving)
	if !testing.expect(t, len(pending_blob) > BACKUP_HEADER) {return}
	manifest, opened := backup_open(pending_blob, PASSWORD)
	if !testing.expect(t, opened) {return}
	defer delete(manifest)
	testing.expect(t, strings.contains(string(manifest), `"emoji/party.png"`))
	testing.expect(t, !strings.contains(string(manifest), `"emoji/party"`))
	archive := settings_path(filename = "test.wnbk")
	if !testing.expect_value(t, os.write_entire_file(archive, pending_blob), nil) {return}
	delete(pending_blob); pending_blob = nil
	backup_saving = false
	backup_close(&ui)
	if !testing.expect_value(t, os.write_entire_file(source, "changed"), nil) {return}

	if !testing.expect_value(
		t,
		os.write_entire_file(new_emoji, BUILTIN_EMOJI[1].png),
		nil,
	) {return}
	copy_emoji := fmt.tprintf("%s/party_copy.png", emoji_dir())
	for cancel in ([]bool{true, false}) {
		if !cancel {
			// Restore targets the exact file the save is reading.
			stage_emoji(&ui, new_emoji)
			clear(&ui.emoji_name)
			append(&ui.emoji_name, "party_copy")
			save_staged_emoji(&ui)
			if !testing.expect(t, ui.emoji_save != nil) {return}
		}
		backup_stage(&ui, archive)
		submit(&ui, PASSWORD)
		if !testing.expect(t, ui.backup_job != nil) {return}
		if cancel {
			rl.PushKey(.ESCAPE, true)
			handle_backup(&ui)
			rl.PushKey(.ESCAPE, false)
			rl.WindowShouldClose()
		}
		thread.join(ui.backup_job.worker)
		backup_drain(&ui)
		if !cancel {
			testing.expect(t, ui.emoji_save.phase == .Stage && !os.exists(copy_emoji))
			testing.expect_value(t, ui.backup_mode, Backup_Mode.Import)
			data, read_err := os.read_entire_file(new_emoji, context.temp_allocator)
			testing.expect_value(t, read_err, nil)
			testing.expect_value(t, string(data), string(BUILTIN_EMOJI[1].png))
			if !testing.expect(t, emoji_save_advance(&ui, .Publish, wait = true)) {return}
			thread.join(ui.emoji_save.worker)
			backup_drain(&ui)
			testing.expect_value(t, ui.backup_mode, Backup_Mode.Import)
			copy_bytes, copy_err := os.read_entire_file(copy_emoji, context.temp_allocator)
			testing.expect_value(t, copy_err, nil)
			testing.expect_value(t, string(copy_bytes), string(BUILTIN_EMOJI[1].png))
			test_emoji_save_drain(&ui)
			backup_drain(&ui)
			data, read_err = os.read_entire_file(new_emoji, context.temp_allocator)
			testing.expect_value(t, read_err, nil)
			testing.expect_value(t, string(data), string(BUILTIN_EMOJI[0].png))
		}
		data, read_err := os.read_entire_file(source, context.temp_allocator)
		testing.expect_value(t, read_err, nil)
		testing.expect_value(t, string(data), cancel ? "changed" : "original")
		testing.expect_value(t, ui.backup_mode, Backup_Mode.None)
	}
}
