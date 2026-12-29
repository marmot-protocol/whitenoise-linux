// Media cache and encrypted backups for Privacy & storage.
//
// Encryption at rest: cached attachment bytes are sealed with the
// vault's blob key (vault.odin), so nothing decrypted touches the disk
// in the clear. A blob that fails its tag reads as a miss and is
// downloaded again.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

// ── Media cache ─────────────────────────────────────────────────────

media_cache_dir :: proc(allocator := context.temp_allocator) -> string {
	return fmt.aprintf("%s/media-cache", data_home, allocator = allocator)
}

// Blob hashes come off the wire, so a key that isn't a plain sha256
// hex string never becomes a path.
@(private)
cache_key_ok :: proc(sha: string) -> bool {
	if len(sha) != 64 {
		return false
	}
	for c in sha {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

@(private)
cache_path :: proc(sha: string) -> string {
	return fmt.tprintf("%s/%s.bin", media_cache_dir(), sha)
}

// Attachment bytes for a timeline media reference: the disk cache
// first, marmot's download+decrypt otherwise. The returned slice is
// the caller's to keep or delete.
media_load :: proc(
	client: ^marmot.Client,
	account, group: cstring,
	msg_id: string,
	reference: ^marmot.Media_Attachment_Reference,
	phase: ^Attachment_Phase = nil,
) -> (
	[]u8,
	bool,
) {
	timing_start := time.tick_now()
	defer local_timing_end(.media_load, timing_start)
	sha := reference.plaintext_sha256 != nil ? string(reference.plaintext_sha256) : ""
	cacheable := cache_key_ok(sha)
	if cacheable {
		// A failed tag (corrupt file, or a blob from another vault) reads
		// as a miss, which downloads and re-seals it.
		if sealed, read_err := os.read_entire_file(cache_path(sha), context.temp_allocator);
		   read_err == nil {
			if data, opened := vault_open_blob(sealed); opened {
				local_timing_end(.media_cache_read, timing_start)
				return data, true
			}
		}
	}

	if phase != nil {
		sync.atomic_store(phase, Attachment_Phase.Download)
		frame_wake()
	}
	result: ^marmot.Media_Download_Result
	message := strings.clone_to_cstring(msg_id, context.temp_allocator)
	if marmot.download_media(client, account, group, message, reference, &result) != .OK {
		return nil, false
	}
	defer marmot.media_download_result_free(result)

	bytes := make([]u8, result.plaintext_len)
	copy(bytes, result.plaintext[:result.plaintext_len])
	if cacheable {
		if sealed, ok := vault_seal_blob(bytes, context.temp_allocator); ok {
			os.make_directory(media_cache_dir())
			_ = os.write_entire_file(cache_path(sha), sealed, {.Read_User, .Write_User})
		}
	}
	return bytes, true
}

// Sum the cache dir; best-effort, a missing dir reads as 0 B.
cache_scan :: proc(ui: ^Ui_State) {
	ui.cache_scanned = true
	ui.cache_bytes = 0

	files, read_err := os.read_directory_by_path(media_cache_dir(), -1, context.temp_allocator)
	if read_err != nil {
		return
	}
	for file in files {
		ui.cache_bytes += file.size
	}
}

cache_clear :: proc(ui: ^Ui_State) {
	os.remove_all(media_cache_dir())
	cache_scan(ui)
	set_status(ui, tr("Media cache cleared."), .Info)
}

// ── Backup flow ─────────────────────────────────────────────────────

Backup_Mode :: enum {
	None,
	Create, // password box, then the save dialog
	Import, // file already read into ui.backup_blob, password box next
	Saving,
}

// Set while a sealed backup is on its way to the save dialog, so the
// receipt only lands once the bytes are actually written.
backup_saving: bool

// The mode the modal renders while it animates out, after the live
// state has gone back to .None.
backup_shown: Backup_Mode

@(private)
backup_confirm: [dynamic]u8
@(private = "file")
backup_confirm_focus: bool
@(private = "file")
backup_check: Password_Check
@(private = "file")
backup_error: string

@(private = "file")
backup_password_valid :: proc(ui: ^Ui_State) -> bool {
	return(
		password_bits(string(ui.backup_pw[:]), &backup_check) >= PASSWORD_MIN_BITS &&
		string(ui.backup_pw[:]) == string(backup_confirm[:]) \
	)
}

@(private = "file")
backup_forget_password :: proc(ui: ^Ui_State) {
	if ui.ed_target == &ui.backup_pw || ui.ed_target == &backup_confirm {editor_forget(ui)}
	session_buffer_forget(&backup_confirm)
	session_buffer_forget(&ui.backup_pw)
	backup_confirm_focus = false
	backup_check = {}
	ui.backup_pw_required = false
}

backup_close :: proc(ui: ^Ui_State) {
	backup_forget_password(ui)
	backup_error = ""
	ui.backup_mode = .None
	delete(ui.backup_blob)
	ui.backup_blob = nil
	ui.focus = .Compose
}

@(private)
Backup_Work :: struct {
	worker:        ^thread.Thread,
	mode:          Backup_Mode,
	password:      [dynamic]u8,
	blob:          []u8,
	result:        []u8,
	reading_emoji: bool,
}

@(private = "file")
backup_start :: proc(ui: ^Ui_State) {
	job := new(Backup_Work)
	job.mode = ui.backup_mode
	job.password, ui.backup_pw = ui.backup_pw, {}
	job.blob, ui.backup_blob = ui.backup_blob, nil
	backup_forget_password(ui)
	backup_error = ""
	ui.backup_job = job
	if job.mode != .Create || !emoji_save_publishing(ui) {backup_launch(job)}
}

@(private = "file")
backup_launch :: proc(job: ^Backup_Work) {
	job.reading_emoji = job.mode == .Create
	job.worker = thread.create(proc(t: ^thread.Thread) {
		context.allocator = reload_allocator()
		defer free_all(context.temp_allocator)
		job := (^Backup_Work)(t.data)
		if job.mode == .Create {
			plain, ok := backup_pack()
			sync.atomic_store(&job.reading_emoji, false)
			frame_wake()
			if ok {
				job.result = backup_seal(plain, string(job.password[:]))
				mem.zero_slice(plain)
			}
		} else {
			job.result, _ = backup_open(job.blob, string(job.password[:]))
		}
		session_buffer_forget(&job.password)
		frame_wake()
	})
	job.worker.data = job
	thread.start(job.worker)
}

@(private)
backup_reads_emoji :: proc(ui: ^Ui_State) -> bool {
	job := ui.backup_job
	return job != nil && sync.atomic_load(&job.reading_emoji)
}

@(private)
backup_stop :: proc(ui: ^Ui_State) {
	job := ui.backup_job
	if job == nil {return}
	if job.worker != nil {
		thread.join(job.worker)
		thread.destroy(job.worker)
	}
	session_buffer_forget(&job.password)
	mem.zero_slice(job.result)
	delete(job.result)
	delete(job.blob)
	free(job)
	ui.backup_job = nil
}

@(private)
backup_drain :: proc(ui: ^Ui_State) {
	job := ui.backup_job
	if job == nil {return}
	if job.worker == nil {
		if ui.backup_mode ==
		   .None {backup_stop(ui)} else if !emoji_save_publishing(ui) {backup_launch(job)}
		return
	}
	if !thread.is_done(job.worker) {return}
	thread.join(job.worker)
	// A picked emoji source can itself be a file this restore rewrites.
	if ui.backup_mode != .None &&
	   job.mode == .Import &&
	   job.result != nil &&
	   ui.emoji_save != nil {return}
	defer backup_stop(ui)
	if ui.backup_mode == .None {return}
	if job.mode == .Create {
		if job.result == nil {
			backup_error = tr("Couldn't create the backup. Please try again.")
			return
		}
		backup_choose_destination(ui, job.result)
		job.result = nil
		return
	}
	ui.backup_blob, job.blob = job.blob, nil
	if job.result == nil {
		backup_error = tr("Couldn't open the backup. Double-check the password and try again.")
		return
	}
	backup_apply(ui, job.result)
}

@(private = "file")
backup_choose_destination :: proc(ui: ^Ui_State, sealed: []u8) {
	start_blob_save(BACKUP_FILE_NAME, sealed, take_ownership = true)
	backup_saving = true
	backup_close(ui)
	ui.backup_mode = .Saving
}

@(private = "file")
backup_control_state :: proc(ui: ^Ui_State) -> Settings_Control_State {
	return ui.backup_job == nil && !ui.picking_backup ? .Enabled : .Disabled
}

// The save dialog wrote the archive: stamp the receipt.
backup_saved :: proc(ui: ^Ui_State, path: string) {
	backup_saving = false
	backup_close(ui)
	ui.prefs.last_backup = time.time_to_unix(time.now())
	save_settings(ui)
	set_status(ui, tr("Backup created."), .Info)
	status_reveal_file(ui, path)
}

// A picked file becomes the import source; the password comes next.
backup_stage :: proc(ui: ^Ui_State, path: string) {
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		set_status(ui, tr("Couldn't read the backup file. Please try again."), .Error)
		return
	}
	delete(ui.backup_blob)
	ui.backup_blob = data
	ui.backup_mode = .Import
	ui.backup_pw_required = false
	clear(&ui.backup_pw)
	ui.focus = .BackupPw
}

@(private = "file")
backup_apply :: proc(ui: ^Ui_State, plain: []u8) {
	written, restored := backup_restore(plain)
	if !restored {
		backup_error = tr("Couldn't read the backup. Please try again.")
		return
	}
	backup_close(ui)

	load_settings(ui)
	apply_theme(ui.theme, ui.accent)
	set_locale(ui.prefs.locale)
	custom_emoji_scan()
	if ui.prefs.emoji_set != emoji_set {
		emoji_set_load(ui.prefs.emoji_set)
	}
	set_status(ui, fmt.aprintf(tr("Backup imported: %d files restored."), written), .Info)
}

// ── Page ────────────────────────────────────────────────────────────

@(private = "file")
DEFAULT_RETENTION_KEYS :: [len(RETENTION_SECS)]string {
	"DefaultRetention0",
	"DefaultRetention1",
	"DefaultRetention2",
	"DefaultRetention3",
	"DefaultRetention4",
}

settings_storage :: proc(ui: ^Ui_State) {
	settings_group(tr("Window privacy"))
	if nendo.box(nendo.id("RowWindowPrivacy"))(settings_box()) {
		settings_check(
			"TgWindowPrivacy",
			ui.prefs.hide_when_unfocused,
			tr("Hide content when the window loses focus"),
			tr(
				"Live previews can show a blank window. Saved previews may still show chats. This does not lock the app or block screenshots, screen sharing or recording.",
			),
		)
	}

	if ui.account_ref != "" {
		settings_group(tr("Disappearing messages"))
		if nendo.box(nendo.id("RowDefaultRetention"))(settings_box()) {
			row_labels(
				tr("Default disappearing messages"),
				tr(
					"Applies to new chats you create with this account. Existing chats keep their timers.",
				),
			)
			for key in DEFAULT_RETENTION_KEYS {settings_register(key)}
			retention_choices(
				"DefaultRetention",
				DEFAULT_RETENTION_KEYS,
				ui.prefs.default_retention[ui.account_ref],
				kb_focus,
			)
		}
	}
	settings_usage(ui)
	if !ui.cache_scanned {
		cache_scan(ui)
	}

	settings_group(tr("Media cache"))
	if nendo.box(nendo.id("StorageCacheGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowCache"))(settings_row(true)) {
			row_labels(
				tr("Cached attachments"),
				tr(
					"Images and files kept on this device so they don't download twice, sealed with your vault key.",
				),
			)
			if nendo.box(nendo.id("CacheActions"))(settings_choices(nendo.id("CacheActions"))) {
				nendo.text(
					human_size(ui.cache_bytes),
					{font = FONT_BODY, size = 12, color = TEXT_DIM},
				)
				settings_button(
					"CacheClear",
					ui.keys_confirm == "CacheClear" ? tr("Confirm clear") : tr("Clear cache"),
					DANGER,
					ui.cache_bytes > 0 ? .Enabled : .Disabled,
				)
			}
		}
	}

	settings_group(tr("Data folder"))
	if nendo.box(nendo.id("StorageLocationGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowLocation"))(settings_row(true)) {
			row_labels(
				tr("Location"),
				text_ellipsis(data_home, settings_body_width(ui) - 48, FONT_BODY, 11),
			)
			if hovered() {tooltip(data_home)}
			if nendo.box(nendo.id("LocationActions"))(
				settings_choices(nendo.id("LocationActions")),
			) {
				settings_button("LocCopy", tr("Copy"))
				when ODIN_OS != .OpenBSD {
					if !single_pane() {settings_button("LocOpen", tr("Open folder"))}
				}
			}
		}
	}

	settings_group(tr("Encrypted backups"))
	if nendo.box(nendo.id("StorageBackupsGroup"))(settings_box()) {
		action_row := settings_line()
		if single_pane() {action_row = settings_row(true)}
		if nendo.box(nendo.id("RowBackup"))(action_row) {
			row_labels(
				tr("Back up local data"),
				tr(
					"Pack your settings, drafts, custom emoji, and themes into one encrypted file.",
				),
			)
			settings_button("BackupBtn", tr("Create backup..."), state = backup_control_state(ui))
		}
		settings_divider()
		if nendo.box(nendo.id("RowImport"))(action_row) {
			row_labels(
				tr("Import a backup"),
				tr("Replaces the settings, drafts, custom emoji, and themes on this device."),
			)
			settings_button(
				"ImportBtn",
				ui.keys_confirm == "ImportBtn" ? tr("Confirm import") : tr("Import..."),
				DANGER,
				backup_control_state(ui),
			)
		}
		settings_divider()
		if nendo.box(nendo.id("RowLastBackup"))(settings_line()) {
			row_labels(tr("Last backup"), last_backup_line(ui))
		}
		nendo.text(
			tr(
				"Backups include your settings, drafts, custom emoji, and themes. Your account keys and message history are not included.",
			),
			{font = FONT_BODY, size = 11, color = TEXT_DIM},
		)
	}
	when FOLDER_EXPORT_SUPPORTED {
		if ui.account_ref != "" {
			settings_group(tr("Chat export"))
			if nendo.box(nendo.id("AccountExport"))(settings_box()) {
				row_labels(
					tr("Chat history"),
					tr("Save all local chats, including archived chats, as Markdown with cached attachments. These files are not encrypted."),
				)
				settings_button("ExportAllChats", tr("Export all chats..."), state = ui.transcript == nil ? .Enabled : .Disabled)
			}
		}
	}
}

@(private = "file")
last_backup_line :: proc(ui: ^Ui_State) -> string {
	if ui.prefs.last_backup == 0 {
		return tr("No backup made from this device yet.")
	}
	stamp := time.unix(i64(local_seconds(u64(ui.prefs.last_backup))), 0)
	year, month, day := time.date(stamp)
	hour, minute, _ := time.clock(stamp)
	return fmt.tprintf("%04d-%02d-%02d · %02d:%02d", year, int(month), day, hour, minute)
}

// ── Interactions ────────────────────────────────────────────────────

@(private)
storage_retention :: proc(ui: ^Ui_State, keyboard := "") -> bool {
	if keyboard == "TgWindowPrivacy" {
		flip(ui, &ui.prefs.hide_when_unfocused)
		return true
	}
	if ui.account_ref == "" {return false}
	for key, i in DEFAULT_RETENTION_KEYS {
		if key != keyboard && (keyboard != "" || !clicked(key)) {continue}
		secs := RETENTION_SECS[i]
		previous := ui.prefs.default_retention[ui.account_ref]
		if secs == previous {return true}
		if secs == 0 {
			retired, _ := delete_key(&ui.prefs.default_retention, ui.account_ref)
			delete(retired)
		} else if stored, found := &ui.prefs.default_retention[ui.account_ref]; found {
			stored^ = secs
		} else {
			ui.prefs.default_retention[strings.clone(ui.account_ref)] = secs
		}
		ui.settings_dirty = true
		return true
	}
	return false
}

handle_storage :: proc(ui: ^Ui_State) {
	if storage_retention(ui) {return}
	if clicked("ExportAllChats") {
		start_folder_export(ui, .Account)
		return
	}
	if clicked("LocCopy") {
		copy_text(ui, data_home, tr("Path copied"))
		return
	}
	when ODIN_OS != .OpenBSD {
		if clicked("LocOpen") {
			open_external(data_home)
			return
		}
	}
	if clicked("CacheClear") {
		if ui.cache_bytes == 0 {return}
		if armed(ui, "CacheClear") {
			cache_clear(ui)
		}
		return
	}
	if backup_control_state(ui) == .Disabled {return}
	if clicked("BackupBtn") {
		backup_close(ui)
		ui.backup_mode = .Create
		ui.backup_pw_required = false
		clear(&ui.backup_pw)
		ui.focus = .BackupPw
		return
	}
	if clicked("ImportBtn") {
		if armed(ui, "ImportBtn") {
			ui.picking_backup = true
			rl.OpenFileDialog(false)
		}
		return
	}
}

// The modal owns input while open, on the settings page and on the
// login screen alike.
handle_backup :: proc(ui: ^Ui_State) {
	if ui.backup_job != nil || ui.backup_mode == .Saving {
		if clicked("BackupCancel") ||
		   clicked("BackupClose") ||
		   rl.IsKeyPressed(.ESCAPE) ||
		   (ui.backup_mode == .Saving && rl.SaveDialogCancelled()) {
			if ui.backup_mode == .Saving {
				backup_saving = false
				delete(pending_blob); pending_blob = nil
			}
			backup_close(ui)
		}
		return
	}
	edit_text(ui, backup_confirm_focus ? &backup_confirm : &ui.backup_pw)
	confirm_clicked := clicked("BackupConfirmBox")
	if confirm_clicked || clicked("BackupPwBox") {
		backup_confirm_focus = confirm_clicked
		ui.focus = .BackupPw
		when ODIN_PLATFORM_SUBTARGET == .Android {
			rl.ReopenTextInput()
		}
	}
	if ui.backup_mode == .Create &&
	   rl.IsKeyPressed(.TAB) {backup_confirm_focus = !backup_confirm_focus}
	if len(ui.backup_pw) > 0 {
		ui.backup_pw_required = false
	}

	if rl.IsKeyPressed(.ESCAPE) || clicked("BackupClose") || clicked("BackupCancel") {
		backup_close(ui)
		return
	}
	if !clicked("BackupGo") && !rl.IsKeyPressed(.ENTER) {
		return
	}
	if len(ui.backup_pw) == 0 {
		ui.backup_pw_required = true
		ui.focus = .BackupPw
		return
	}
	if ui.backup_mode == .Create && !backup_password_valid(ui) {return}
	backup_start(ui)
}

// ── Modal ───────────────────────────────────────────────────────────

backup_modal :: proc(ui: ^Ui_State) {
	if ui.backup_mode != .None {
		backup_shown = ui.backup_mode
	}
	creating := backup_shown == .Create || backup_shown == .Saving
	if nendo.box(nendo.id("BackupModal"))(
	{
		direction = .Column,
		width = nendo.fixed(modal_w(nendo.id("BackupModal"), 440)),
		height = nendo.fit(max = modal_h(1200)),
		padding = nendo.pad(18),
		gap = 10,
		floating = {
			attach_to = .Root,
			z = 12,
			offset = {0, rise(nendo.id("BackupModal"))},
			attach = {element = .Center_Center, parent = .Center_Center},
		},
		color = CARD,
		clip = {y = true, scroll = true},
		radius = rr(12),
		border = {color = ELEVATED_BORDER, width = bw()},
	},
	) {
		if nendo.box(nendo.id("BackupHead"))({width = nendo.grow(), align = {y = .Center}}) {
			nendo.text(
				creating ? tr("Create backup") : tr("Import backup"),
				{font = FONT_TITLE, size = 17, color = TEXT},
			)
			if nendo.box(nendo.id("BackupHeadGap"))({width = nendo.grow()}) {}
			if nendo.box(nendo.id("BackupClose"))(
			{
				width = nendo.fixed(settings_tap_size(24)),
				height = nendo.fixed(settings_tap_size(24)),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(6),
			},
			) {
				nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 12, color = TEXT_DIM})
			}
		}

		blurb :=
			creating ? tr("Pick a password to encrypt the backup with. Without it the file cannot be opened again.") : tr("Enter the password this backup was created with. The settings, drafts, custom emoji, and themes on this device will be replaced.")
		job := ui.backup_job
		if job != nil || backup_shown == .Saving {
			message :=
				job == nil ? tr("Choose where to save the backup.") : creating ? tr("Encrypting your backup…") : tr("Opening your backup…")
			if job != nil &&
			   (job.worker == nil ||
					   (job.mode == .Import &&
							   ui.emoji_save != nil &&
							   thread.is_done(job.worker))) {
				message = tr("Waiting for your emoji to finish saving.")
			}
			nendo.text(message, {font = FONT_BODY, size = 13, color = TEXT})
			busy_bar("BackupProgress")
			settings_button("BackupCancel", tr("Cancel"))
			return
		}
		nendo.text(blurb, {font = FONT_BODY, size = 12, color = TEXT_DIM})
		if !creating {
			nendo.text(
				tr("Your account keys and message history are not included."),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
		}

		// Both fields draw through gate_field, so they share height, mask and
		// focus ring; only the field taking keys shows the ring and caret.
		eyebrow(tr("PASSWORD"))
		gate_field(
			ui,
			"BackupPwBox",
			&ui.backup_pw,
			ui.focus == .BackupPw && !backup_confirm_focus,
			tr("Your password"),
		)

		if backup_error != "" {
			nendo.text(backup_error, {font = FONT_BODY, size = 12, color = DANGER})
		}
		if creating {
			secure_password_hint(password_bits(string(ui.backup_pw[:]), &backup_check))
			eyebrow(tr("CONFIRM PASSWORD"))
			gate_field(
				ui,
				"BackupConfirmBox",
				&backup_confirm,
				ui.focus == .BackupPw && backup_confirm_focus,
				tr("Type your password again"),
			)
			if len(backup_confirm) > 0 && string(backup_confirm[:]) != string(ui.backup_pw[:]) {
				nendo.text(
					tr("The passwords don't match. Type them again."),
					{font = FONT_BODY, size = 12, color = DANGER},
				)
			}
		}
		if ui.backup_pw_required {
			if nendo.box(nendo.id("BackupPwError"))({width = nendo.grow()}) {
				nendo.text(
					creating ? tr("Enter a password to encrypt your backup.") : tr("Enter the backup password."),
					{font = FONT_BODY, size = 12, color = DANGER},
				)
			}
		}

		if nendo.box(nendo.id("BackupBtns"))(settings_choices(nendo.id("BackupBtns"))) {
			if nendo.box(nendo.id("BackupCancel"))(
			{
				height = nendo.fit(min = settings_tap_size(32)),
				padding = {left = 22, right = 22, top = 9, bottom = 9},
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(9),
				border = {color = FIELD_BORDER, width = bw()},
			},
			) {
				nendo.text(tr("Cancel"), {font = FONT_TITLE, size = 13, color = TEXT})
			}
			if nendo.box(nendo.id("BackupBtnsGap"))({width = nendo.grow()}) {}
			if nendo.box(nendo.id("BackupGo"))(
			{
				height = nendo.fit(min = settings_tap_size(32)),
				padding = {left = 22, right = 22, top = 9, bottom = 9},
				align = {x = .Center, y = .Center},
				color = creating ? (backup_password_valid(ui) ? ACCENT : ROW_BG) : DANGER,
				radius = rr(9),
			},
			) {
				nendo.text(
					creating ? tr("Create backup") : tr("Import backup"),
					{
						font = FONT_TITLE,
						size = 13,
						color = creating && !backup_password_valid(ui) ? TEXT_DIM : ON_ACCENT,
					},
				)
			}
		}
	}
	scrollbar(nendo.id("BackupModal"), 13)
}
