package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
group_files_filter_history :: proc(t: ^testing.T) {
	testing.expect_value(
		t,
		group_file_type("PHOTO.PNG", "application/octet-stream"),
		Group_File_Type.Images,
	)
	testing.expect_value(t, group_file_type("notes.txt", ""), Group_File_Type.Documents)
	for item in ([]struct {
			name, mime: string,
			kind:       Group_File_Type,
		}{{"photo.png", "image/png", .Images}, {"ANIM.GIF", "", .Images}, {"film.mp4", "", .Videos}, {"voice.ogg", "", .Audio}, {"plan.pdf", "", .Documents}, {"notes.txt", "text/plain", .Documents}, {"table.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", .Documents}, {"backup.zip", "", .Archives}, {"part.stl", "", .Models}, {"font.ttf", "", .Fonts}, {"unknown.bin", "", .Other}}) {testing.expect_value(t, group_file_type(item.name, item.mime), item.kind)}
	when ODIN_OS == .OpenBSD {
		testing.expect_value(t, group_file_type("game.xdc", ""), Group_File_Type.Other)
	} else {
		testing.expect_value(t, group_file_type("game.xdc", ""), Group_File_Type.Apps)
	}
	media := [?]marmot.Media_Attachment_Outcome {
		{tag = .REJECTED, body = {rejected = {0, {.INVALID_STRUCTURE, "bad"}}}},
		{
			body = {
				accepted = {
					1,
					{
						file_name = "photo.png",
						display_name = "photo.png",
						media_type = "image/png",
					},
				},
			},
		},
		{body = {accepted = {2, {file_name = "notes.pdf", display_name = "notes.pdf"}}}},
	}
	records := [?]marmot.Timeline_Message_Record {
		{message_id_hex = "old", sender = "alice", timeline_at = 1},
		{message_id_hex = "hidden", sender = "alice", timeline_at = 2},
		{message_id_hex = "deleted", deleted = true},
		{message_id_hex = "invalid", invalidation_status = "invalid"},
		{message_id_hex = "edit", kind = 1009},
		{message_id_hex = "expiry", has_retention_expires_at = true, retention_expires_at = 1},
		{message_id_hex = "new", sender = "bob", timeline_at = 3, kind = 1111},
	}
	for &record in records {record.media, record.media_len = raw_data(media[:]), len(media)}
	job: Group_Files_Job
	defer delete(job.files)
	// Newest page first, then an older page, just like the store cursor.
	newer := marmot.Timeline_Page {
		messages     = &records[1],
		messages_len = len(records) - 1,
	}
	older := marmot.Timeline_Page {
		messages     = &records[0],
		messages_len = 1,
	}
	group_files_collect(&job, "group", &newer)
	group_files_collect(&job, "group", &older)
	testing.expect_value(t, len(job.files), 8)
	testing.expect_value(t, string(job.files[0].record.message_id_hex), "new")
	testing.expect_value(t, string(job.files[7].record.message_id_hex), "old")
	testing.expect_value(t, job.files[0].index, 1)
	testing.expect_value(t, job.files[1].index, 2)
	ui: Ui_State
	ui.hidden["hidden"] = true
	defer delete(ui.hidden)
	for filter in ([]struct {
			kind:   Group_File_Type,
			sender: string,
			count:  int,
		}{{.All, "", 4}, {.Images, "", 2}, {.All, "alice", 2}, {.Documents, "bob", 1}, {.Audio, "bob", 0}, {.All, "former-member", 0}}) {
		ui.group_files_type, ui.group_files_sender = filter.kind, filter.sender
		count := 0
		for file in job.files {if group_file_matches(&ui, file) {count += 1}}
		testing.expect_value(t, count, filter.count)
	}
}

@(test)
notes_files_order_and_save_reference :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	job := Group_Files_Job {
		account = "notes-account",
	}
	old_job := group_files_job
	group_files_job = &job
	defer {group_files_job = old_job; delete(job.files)}
	outcomes := [?]marmot.Media_Attachment_Outcome {
		{body = {accepted = {0, {file_name = "first.pdf", display_name = "first.pdf"}}}},
		{body = {accepted = {0, {file_name = "last.pdf", display_name = "last.pdf"}}}},
		{body = {accepted = {0, {file_name = "middle.pdf", display_name = "middle.pdf"}}}},
	}
	records := [?]marmot.Timeline_Message_Record {
		{
			message_id_hex = "shared-id",
			source_message_id_hex = "primary-source",
			timeline_at = 1,
			media = &outcomes[0],
			media_len = 1,
		},
		{message_id_hex = "last", timeline_at = 3, media = &outcomes[1], media_len = 1},
		{
			message_id_hex = "shared-id",
			source_message_id_hex = "legacy-source",
			timeline_at = 2,
			media = &outcomes[2],
			media_len = 1,
		},
	}
	primary := marmot.Timeline_Page {
		messages     = &records[0],
		messages_len = 2,
	}
	legacy := marmot.Timeline_Page {
		messages     = &records[2],
		messages_len = 1,
	}
	group_files_collect(&job, "primary", &primary)
	group_files_collect(&job, "legacy", &legacy)
	group_files_sort(job.files[:])
	if !testing.expect_value(t, len(job.files), 3) {return}
	for name, i in ([3]string{"last.pdf", "middle.pdf", "first.pdf"}) {
		file := job.files[i]
		testing.expect_value(t, string(media_reference(file.record, file.index).file_name), name)
	}
	ui := Ui_State {
		account_ref = "notes-account",
	}
	source: cstring
	testing.expect(
		t,
		group_file_ref(&ui, "legacy", "shared-id", 0, &source) ==
		&outcomes[2].body.accepted.reference,
	)
	testing.expect_value(t, string(source), "legacy-source")
	testing.expect(
		t,
		group_file_ref(&ui, "primary", "shared-id", 0, &source) ==
		&outcomes[0].body.accepted.reference,
	)
	testing.expect_value(t, string(source), "primary-source")
	testing.expect(t, group_file_ref(&ui, "other", "shared-id", 0) == nil)
}

@(test)
group_files_cancel_scope :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	gate: sync.Sema
	job := new(Group_Files_Job)
	job.account = strings.clone_to_cstring("old")
	job.groups = make([]cstring, 1)
	job.groups[0] = strings.clone_to_cstring("group")
	job.worker = thread.create(
		proc(t: ^thread.Thread) {sync.sema_wait_with_timeout((^sync.Sema)(t.data), time.Second)},
	)
	job.worker.data = &gate
	thread.start(job.worker)
	group_files_job = job
	defer group_files_stop()
	ui := Ui_State {
		selected           = -1,
		group_files_open   = true,
		group_files_sender = "old-sender",
	}
	group_files_tick(&ui, nil)
	testing.expect(t, sync.atomic_load(&job.cancel))
	testing.expect(t, !thread.is_done(job.worker), "closing must not block on the history worker")
	testing.expect_value(t, ui.group_files_sender, "")
	sync.sema_post(&gate)
	thread.join(job.worker)
	group_files_tick(&ui, nil)
	testing.expect(t, group_files_job == nil && !ui.group_files_open)
}

// Run alone to render the large list at desktop and narrow widths.
// SDL_VIDEODRIVER=dummy tests/odin.sh app -define:ODIN_TEST_NAMES=group_files_layout
@(test)
group_files_layout :: proc(t: ^testing.T) {
	if #config(ODIN_TEST_NAMES, "") != "group_files_layout" {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1000, 800, "Group files")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	for label in ([]string{"Short.png", "日本語の長いファイル名.png", "Mountain marmot.png"}) {
		width := rl.MeasureTextLine(FONT_TITLE, 12, label, 0).x / 2
		short := text_ellipsis(label, width, FONT_TITLE, 12)
		testing.expect(t, strings.has_suffix(short, "…"))
		testing.expect(t, rl.MeasureTextLine(FONT_TITLE, 12, short, 0).x <= width)
		testing.expect(t, strings.has_prefix(label, strings.trim_suffix(short, "…")))
	}
	load_themes()
	apply_theme(0, 0)
	nendo.set_max_element_count(32768)
	memory := make([]u8, int(nendo.min_memory_size()))
	nendo.init(memory, {1000, 800}, {
		handler = proc(err: nendo.Error) {
			testing.expect((^testing.T)(err.user_data), false, err.text)
		},
		user_data = t,
	})
	nendo.set_measure_text(measure_text, nil)
	defer delete(memory)
	ui := Ui_State {
		show_members     = false,
		group_files_open = true,
		member_menu      = -1,
		member_nick      = -1,
		row_menu         = -1,
	}
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "group", title = "Workshop"})
	defer {delete(ui.accounts); delete(ui.chats)}
	photo := #load("assets/marmot.png")
	decoded := rl.LoadImageFromMemory("", raw_data(photo), i32(len(photo)))
	tex := rl.LoadTextureFromImage(decoded)
	rl.UnloadImage(decoded)
	media_textures["fixture-photo"] = &tex
	defer {delete_key(&media_textures, "fixture-photo"); rl.UnloadTexture(tex)}
	media := [?]marmot.Media_Attachment_Outcome {
		{
			body = {
				accepted = {
					0,
					{
						file_name = "Mountain marmot.png",
						display_name = "Mountain marmot.png",
						media_type = "image/png",
						plaintext_sha256 = "fixture-photo",
					},
				},
			},
		},
		{
			body = {
				accepted = {
					0,
					{
						file_name = "Project notes.pdf",
						display_name = "Project notes.pdf",
						media_type = "application/pdf",
					},
				},
			},
		},
		{
			body = {
				accepted = {
					0,
					{
						file_name = "white-noise-diagnostic-logs.zip",
						display_name = "white-noise-diagnostic-logs.zip",
					},
				},
			},
		},
		{
			body = {
				accepted = {
					0,
					{
						file_name = "Design review.wav",
						display_name = "Design review.wav",
						media_type = "audio/wav",
					},
				},
			},
		},
	}
	records: [len(media)]marmot.Timeline_Message_Record
	for &record, i in records {record = {
			message_id_hex = "file",
			sender         = "alice",
			media          = &media[i],
			media_len      = 1,
			timeline_at    = 1790070000,
		}}
	job := Group_Files_Job {
		account = "account",
	}
	for i in 0 ..< 600 {
		j := i % len(records)
		ref := &media[j].body.accepted.reference
		append(
			&job.files,
			Group_File {
				record = &records[j],
				group = "group",
				kind = group_file_type(string(ref.file_name), string(ref.media_type)),
			},
		)
	}
	append(&job.senders, "alice")
	group_files_job = &job
	defer {group_files_job = nil; delete(job.files); delete(job.senders)}
	ui.nicknames["alice"] = "Alice"
	defer delete(ui.nicknames)
	panel, list := nendo.id("GroupFilesPanel"), nendo.id("GroupFilesList")
	last_card := nendo.id("GroupFile", u32(len(job.files) - 1))
	for width in ([]f32{1000, 400}) {
		rl.SetWindowSize(i32(width), 800)
		nendo.set_dimensions({width, 800})
		if data := nendo.scroll(panel); data.found {data.position.y = 0}
		for _ in 0 ..< 3 {
			nendo.update_scroll(.Off, {}, 0)
			build_layout(&ui, 0)
		}
		data := nendo.scroll(panel)
		if !testing.expect(t, data.found) {return}
		first := nendo.element(nendo.id("GroupFile", 0))
		if !testing.expect(t, first.found) {return}
		card := first.rect
		grid := nendo.element(list).rect
		columns := int((grid.width + GROUP_FILE_GAP) / (card.width + GROUP_FILE_GAP) + 0.5)
		if !testing.expect(t, columns > 0) {return}
		testing.expect_value(t, card.height, width == 1000 ? f32(GROUP_FILE_CARD_H) : 216)
		testing.expect_value(
			t,
			grid.height,
			f32((len(job.files) + columns - 1) / columns) * (card.height + GROUP_FILE_GAP),
		)
		travel := data.content.height - data.viewport.height
		testing.expect(t, travel > 0)
		viewport := nendo.element(panel).rect
		for step in 0 ..< 3 {
			delta: f32
			if step != 0 {
				nendo.set_pointer({card.x + card.width + GROUP_FILE_GAP / 2, viewport.y + 10}, .Up)
				delta =
					step == 1 ? -travel / (2 * NENDO_SCROLL_PIXELS) : -travel / NENDO_SCROLL_PIXELS
			}
			nendo.update_scroll(.Off, {0, delta}, 0)
			commands := build_layout(&ui, 0)
			data = nendo.scroll(panel)
			testing.expect(t, abs(data.position.y + f32(step) * travel / 2) < 0.01)
			testing.expect_value(t, nendo.element(panel).rect, viewport)
			mounted := 0
			for _, i in job.files {if nendo.element(nendo.id("GroupFile", u32(i))).found {mounted += 1}}
			testing.expect(t, mounted > 0 && mounted < 50)
			testing.expect(t, !layout_overflow)
			testing.expect(t, viewport.x + viewport.width <= width + 0.01)
			if step == 2 {
				rl.BeginDrawing(); render_nendo(commands)
				rl.TakeScreenshot(
					width == 1000 ? "/tmp/wn-group-files-wide.png" : "/tmp/wn-group-files-narrow.png",
				)
				rl.EndDrawing()
			}
		}
		last := nendo.element(last_card)
		testing.expect(t, last.found && last.rect.y >= viewport.y)
		testing.expect(t, last.rect.y + last.rect.height <= viewport.y + viewport.height + 0.01)
		nendo.set_pointer({-100, -100}, .Up)
		data.position.y = 0
		build_layout(&ui, 0)
		list_y := nendo.element(list).rect.y
		ui.group_files_menu = .Sender
		build_layout(&ui, 0)
		testing.expect_value(t, nendo.element(list).rect.y, list_y)
		testing.expect(t, nendo.element(nendo.id("GroupFilesOption", 1)).found)
		menu := nendo.element(nendo.id("GroupFilesOptions")).rect
		trigger := nendo.element(nendo.id("GroupFilesFilter", u32(Group_File_Menu.Sender))).rect
		testing.expect_value(t, menu.x, trigger.x)
		testing.expect_value(t, menu.width, trigger.width)
		testing.expect(t, menu.x >= 0 && menu.x + menu.width <= width)
		ui.group_files_menu = .None
	}
	data := nendo.scroll(panel)
	mid := -(data.content.height - data.viewport.height) / 2
	data.position.y = mid
	nendo.update_scroll(.Off, {}, 0)
	build_layout(&ui, 0)
	rl.SetWindowSize(400, 220)
	nendo.set_dimensions({400, 220})
	nendo.update_scroll(.Off, {}, 0)
	build_layout(&ui, 0)
	short := nendo.scroll(panel)
	if !testing.expect(t, short.found) {return}
	testing.expect_value(t, short.position.y, mid)
	viewport := nendo.element(panel).rect
	nendo.set_pointer({viewport.x + viewport.width / 2, viewport.y + viewport.height / 2}, .Up)
	nendo.update_scroll(.Off, {0, -short.content.height / NENDO_SCROLL_PIXELS}, 0)
	commands := build_layout(&ui, 0)
	last := nendo.element(last_card)
	testing.expect(
		t,
		last.found && last.rect.y < viewport.y + viewport.height,
		fmt.tprintf("last=%v viewport=%v", last, viewport),
	)
	testing.expect(t, last.rect.y + last.rect.height > viewport.y)
	rl.BeginDrawing(); render_nendo(commands)
	rl.TakeScreenshot("/tmp/wn-group-files-short.png")
	rl.EndDrawing()
	nendo.set_pointer({-100, -100}, .Up)
	nendo.scroll(panel).position.y = mid
	rl.SetWindowSize(400, 800)
	nendo.set_dimensions({400, 800})
	nendo.update_scroll(.Off, {}, 0)
	build_layout(&ui, 0)
	testing.expect_value(t, nendo.scroll(panel).position.y, mid)
	nendo.scroll(panel).position.y = 0
	build_layout(&ui, 0)
	press :: proc(ui: ^Ui_State, key: rl.KeyboardKey) {
		rl.PushKey(key, true)
		handle_group_files(ui)
		rl.PushKey(key, false)
	}
	press(&ui, .TAB)
	testing.expect_value(t, ui.group_files_menu, Group_File_Menu.Type)
	press(&ui, .DOWN)
	press(&ui, .ENTER)
	testing.expect_value(t, ui.group_files_type, Group_File_Type.Images)
	build_layout(&ui, 0)
	testing.expect(t, nendo.element(nendo.id("GroupFile", 0)).found)
	testing.expect(t, !nendo.element(nendo.id("GroupFile", 1)).found)
	press(&ui, .TAB)
	press(&ui, .TAB)
	press(&ui, .DOWN)
	press(&ui, .ENTER)
	testing.expect_value(t, ui.group_files_sender, "alice")
	build_layout(&ui, 0)
	card := nendo.element(nendo.id("GroupFilePreview", 0)).rect
	nendo.set_pointer({card.x + card.width / 2, card.y + card.height / 2}, .Up)
	rl.PushMouseButton(.LEFT, false)
	handle_group_files(&ui)
	testing.expect(t, preview_shown && preview.kind == .Slides)
	testing.expect_value(t, len(preview.slides), 1)
	preview_close()
	nendo.set_pointer({-100, -100}, .Up)
	press(&ui, .ESCAPE)
	testing.expect(t, !ui.group_files_open)
}

@(test)
group_file_preview_clicks :: proc(t: ^testing.T) {
	if !test_isolated("group_file_preview_clicks") {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("/tmp", "wn-group-file-preview-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	old_home := data_home
	data_home = dir
	defer {vault_lock(); data_home = old_home}
	if !testing.expect_value(t, vault_create("test"), Vault_Err.None) {return}
	os.make_directory(media_cache_dir())
	deployment: ^marmot.Deployment
	if !testing.expect_value(
		t,
		marmot.deployment_white_noise(&deployment),
		marmot.Status.OK,
	) {return}
	defer marmot.deployment_free(deployment)
	client: ^marmot.Client
	store := vault_secret_store()
	if !testing.expect_value(
		t,
		marmot.client_new_with_secret_store(
			strings.clone_to_cstring(dir, context.temp_allocator),
			nil,
			0,
			&store,
			deployment,
			&client,
		),
		marmot.Status.OK,
	) {return}
	defer marmot.client_free(client)

	rl.InitWindow(1024, 800, "Group Files")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes(); apply_theme(0, 0); init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {1024, 800})
	defer delete(memory)
	ui := Ui_State {
		group_files_open = true,
		selected         = 0,
		account_ref      = "offline-fixture",
		row_menu         = -1,
		member_menu      = -1,
	}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	append(&ui.chats, Chat_Row_Ui{group_id = "group", title = "Workshop"})
	defer {delete(ui.accounts); delete(ui.chats)}
	job := Group_Files_Job {
		client  = client,
		account = "offline-fixture",
	}
	group_files_job = &job
	defer {group_files_job = nil; delete(job.files)}
	defer {
		fetch_stop()
		att_save_clear()
		delete(ui.toast)
		delete(ui.client_status)
		preview_close()
		for worker in send_threads {thread.join(worker); thread.destroy(worker)}
		delete(send_threads); send_threads = {}
		media_stop()
		session_media_clear()
	}

	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		return build_layout(ui, 0)
	}
	point :: proc(t: ^testing.T, id: nendo.Id) -> bool {
		element := nendo.element(id)
		if !testing.expect(t, element.found) {return false}
		b := element.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		rl.PushMouseButton(.LEFT, false)
		return testing.expect(t, nendo.pointer_over(id))
	}
	sha :: "0000000000000000000000000000000000000000000000000000000000000000"
	pdf :: `%PDF-1.4
1 0 obj
<< /Type /Catalog /Pages 2 0 R >>
endobj
2 0 obj
<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>
endobj
3 0 obj
<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] >>
endobj
4 0 obj
<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 200] >>
endobj
trailer
<< /Root 1 0 R >>
%%EOF
`
	sealed, ok := vault_seal_blob(transmute([]u8)string(pdf), context.temp_allocator)
	if !testing.expect(
		t,
		ok &&
		os.write_entire_file(fmt.tprintf("%s/%s.bin", media_cache_dir(), sha), sealed) == nil,
	) {return}
	media := marmot.Media_Attachment_Outcome {
		body = {
			accepted = {
				0,
				{
					file_name = "Project notes.doc",
					display_name = "Project notes.doc",
					media_type = "application/pdf",
					plaintext_sha256 = sha,
				},
			},
		},
	}
	record := marmot.Timeline_Message_Record {
		message_id_hex = "file",
		sender         = "alice",
		media          = &media,
		media_len      = 1,
	}
	append(&job.files, Group_File{record = &record, group = "group", kind = .Documents})
	frame(&ui)
	if !point(t, nendo.id("GroupFilePreview", 0)) {return}
	handle_group_files(&ui)
	frame(&ui)
	testing.expect(t, pending_save.name == "", "the card did not open Save")
	testing.expect(t, nendo.element(nendo.id("PvAttachmentBusy")).found)
	media_drain(&ui)
	if !testing.expect(t, len(media_jobs) == 1 && media_jobs[0].worker != nil) {return}
	thread.join(media_jobs[0].worker)
	media_drain(&ui)
	frame(&ui)
	testing.expect(t, nendo.element(nendo.id("PvPdf")).found, "the PDF page is visible")
	testing.expect_value(t, preview.name, "Project notes.doc")
	if !point(t, nendo.id("PvPdfNext")) {return}
	handle_preview(&ui, client)
	if !testing.expect(t, len(send_threads) == 1, "flipping queues a page render") {return}
	thread.join(send_threads[0])
	commands := frame(&ui)
	page := nendo.element(nendo.id("PvPdf")).rect
	testing.expect(t, page.height > page.width, "the second page is portrait")
	testing.expect_value(t, pdf_views[sha].page, 0)
	if #config(ODIN_TEST_NAMES, "") == "group_file_preview_clicks" {
		rl.BeginDrawing(); render_nendo(commands)
		rl.TakeScreenshot("/tmp/wn-group-files-pdf.png")
		rl.EndDrawing()
	}
	if !point(t, nendo.id("PvSave")) {return}
	handle_preview(&ui, client)
	if !testing.expect(t, save_name_job != nil && pending_save.name == "") {return}
	preview_close()
	frame(&ui)
	if !point(t, nendo.id("GroupFileSave", 0)) {return}
	handle_group_files(&ui)
	testing.expect(t, !preview_shown)
	testing.expect(t, ui.toast_busy && pending_save.name == "", "Save waits for the local lookup")
	if !testing.expect_value(t, len(attachment_fetches), 2) {return}
	for lookup in attachment_fetches {thread.join(lookup.worker)}
	fetch_drain(&ui)
	testing.expect(t, !ui.toast_busy)
	testing.expect_value(t, pending_save.name, tr("Attachment"))
	path := fmt.tprintf("%s/chosen.filename", dir)
	save_attachment(&ui, client, path)
	if !testing.expect_value(t, len(attachment_fetches), 1) {return}
	thread.join(attachment_fetches[0].worker)
	fetch_drain(&ui)
	written, read_err := os.read_entire_file(path, context.temp_allocator)
	if testing.expect_value(
		t,
		read_err,
		nil,
	) {testing.expect_value(t, string(written), string(pdf))}
}
