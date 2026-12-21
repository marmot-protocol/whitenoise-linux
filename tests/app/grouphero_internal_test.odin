// Appended to grouphero.odin by tests/odin.sh for private queue inspection.
package main

import "base:runtime"
import "core:testing"

@(test)
pending_invite_holds_group_avatar :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = context.temp_allocator
	old_queue, old_asked := gimg_queue, gimg_asked
	gimg_queue, gimg_asked = {}, {}
	defer {gimg_queue, gimg_asked = old_queue, old_asked}
	ui := Ui_State {
		account_ref = "account",
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "invite", pending = true, image_hash = "photo"})
	queue_group_pics(&ui, nil)
	testing.expect_value(t, len(gimg_queue), 0)
	ui.chats[0].pending = false
	queue_group_pics(&ui, nil)
	if testing.expect_value(t, len(gimg_queue), 1) {
		testing.expect_value(t, gimg_queue[0].url, "blossom://photo")
	}
}

photo_test_layout :: proc(ui: ^Ui_State) {
	nendo.begin()
	if nendo.box(nendo.id("PhotoTestRoot"))(
	{
		width = nendo.fixed(f32(rl.GetScreenWidth())),
		height = nendo.fixed(f32(rl.GetScreenHeight())),
	},
	) {
		photo_preview_modal(ui)
	}
	nendo.end(1.0 / 60)
}

// Run alone: SDL_VIDEODRIVER=dummy tests/odin.sh app
// -- -tests:photo_preview_flow
@(test)
photo_preview_flow :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	rl.InitWindow(320, 300, "Photo preview regression")
	defer rl.CloseWindow()
	defer profile_session_clear()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes(); apply_theme(0, 0); set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {320, 300})
	defer delete(memory)
	ui := photo_test_ui()
	defer photo_test_free(&ui)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; forced_release = false}
	dir, err := os.make_directory_temp("", "wn-photo-preview", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/photo.webp", dir)
	bytes := photo_test_bytes()
	defer delete(bytes)
	testing.expect(t, os.write_entire_file(path, bytes) == nil)
	old_local := gpic_local
	gpic_local = make(map[string]string)
	defer {
		for key, value in gpic_local {delete(key); delete(value)}
		delete(gpic_local); gpic_local = old_local
		for job in gimg_queue {delete(job.account); delete(job.group_id); delete(job.data)}
		delete(gimg_queue); gimg_queue = {}; gimg_uploads = 0
	}

	for kind in ([]Photo_Kind{.Profile, .Group}) {
		testing.expect(t, photo_pick_begin(&ui, kind))
		photo_pick_complete(&ui, []string{path})
		testing.expect(t, ui.photo.texture.tex != nil && ui.photo.draft.image.data != nil)
		testing.expect(
			t,
			!ppic_busy && len(gimg_queue) == 0 && len(gpic_local) == 0,
			"Staging does not dispatch or change the avatar",
		)
		photo_test_layout(&ui)
		pane := nendo.id("PhotoPreview")
		preview := nendo.element(pane)
		testing.expect(
			t,
			preview.found && preview.rect.y >= 0 && preview.rect.y + preview.rect.height <= 300,
		)
		for id in ([]string{"PhotoImage", "PhotoCancel", "PhotoUse"}) {
			target := nendo.id(id)
			if kind == .Profile && id == "PhotoUse" {
				scroll_into_view(pane, nendo.id("PhotoPublishBlock"))
				photo_test_layout(&ui)
				testing.expect(t, fully_in_scroll_view(pane, nendo.id("PhotoPublishDisclosure")))
			}
			testing.expect(t, fully_in_scroll_view(pane, target), id)
		}
		scroll_into_view(pane, nendo.id("PhotoImage"))
		photo_test_layout(&ui)
		// Exercise Crop and Use original through real modal hit testing. Neither may
		// dispatch uploads or replace the source/committed avatar.
		original_data := ui.photo.draft.data
		box := nendo.element(nendo.id("PhotoCrop")).rect
		nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
		forced_release = true
		handle_photo_preview(&ui, nil)
		forced_release = false
		testing.expect(t, ui.photo.crop.active)
		photo_test_layout(&ui)
		testing.expect(t, nendo.element(nendo.id("PhotoCropBox")).found)
		for i in 1 ..= 4 {
			handle := nendo.element(nendo.id("PhotoCropHandle", u32(i)))
			size := tap_size() ? f32(44) : f32(24)
			testing.expect(
				t,
				handle.found && handle.rect.width == size && handle.rect.height == size,
			)
			crop := nendo.element(nendo.id("PhotoCropBox")).rect
			corner_x := crop.x + (i == 2 || i == 4 ? crop.width : 0)
			corner_y := crop.y + (i >= 3 ? crop.height : 0)
			testing.expect(
				t,
				abs(handle.rect.x + size / 2 - corner_x) < 0.1 &&
				abs(handle.rect.y + size / 2 - corner_y) < 0.1,
				"Crop hit targets must stay centered on their visible corners",
			)
			// Real button state and nendo hit testing select the resize mode,
			// rather than starting an interior move or dispatching an upload.
			nendo.set_pointer({corner_x, corner_y}, .Down)
			rl.PushMouseButton(.LEFT, true)
			handle_photo_preview(&ui, nil)
			testing.expect(t, ui.photo.crop_drag)
			testing.expect_value(t, ui.photo.crop_corner, i)
			rl.PushMouseButton(.LEFT, false)
			handle_photo_preview(&ui, nil)
			testing.expect(t, !ui.photo.crop_drag && ui.photo.crop.active)
		}
		// A taller viewport leaves interior space between the finger-sized handles.
		rl.SetWindowSize(320, 640)
		nendo.set_dimensions({320, 640})
		photo_test_layout(&ui)
		crop_box := nendo.element(nendo.id("PhotoCropBox")).rect
		nendo.set_pointer(
			{crop_box.x + crop_box.width / 2, crop_box.y + crop_box.height / 2},
			.Down,
		)
		rl.PushMouseButton(.LEFT, true)
		handle_photo_preview(&ui, nil)
		testing.expect(t, ui.photo.crop_drag && ui.photo.crop_corner == 0)
		// Releasing outside during an active drag ends it without Cancel.
		nendo.set_pointer({0, 0}, .Up)
		rl.PushMouseButton(.LEFT, false)
		handle_photo_preview(&ui, nil)
		testing.expect(t, !ui.photo.crop_drag && ui.photo.crop.active)
		rl.WindowShouldClose() // clear injected per-frame flags
		rl.SetWindowSize(320, 300)
		nendo.set_dimensions({320, 300})
		photo_test_layout(&ui)
		testing.expect(t, !nendo.element(nendo.id("PhotoSmaller")).found)
		testing.expect(t, !nendo.element(nendo.id("PhotoLarger")).found)
		box = nendo.element(nendo.id("PhotoOriginal")).rect
		nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
		forced_release = true
		handle_photo_preview(&ui, nil)
		forced_release = false
		testing.expect(t, !ui.photo.crop.active)
		testing.expect(t, raw_data(ui.photo.draft.data) == raw_data(original_data))
		testing.expect(t, !ppic_busy && len(gimg_queue) == 0 && len(gpic_local) == 0)
		photo_crop_start(&ui.photo)
		captured := photo_input_capture(&ui)
		photo_cancel(&ui)
		testing.expect(
			t,
			captured && !photo_input_capture(&ui),
			"The closing frame retains its input latch",
		)
		testing.expect(t, ui.photo.draft.data == nil && ui.photo.texture.tex == nil)
	}

	// A one-pixel crop in a larger source has overlapping handle hit areas.
	// Each actual corner remains selectable, including bottom/right at minimum size.
	pixels: [10 * 10 * 4]u8
	tiny := Ui_State {
		photo = {
			draft = {image = {data = &pixels[0], width = 10, height = 10}},
			crop = {true, 4, 4, 1},
		},
	}
	photo_test_layout(&tiny)
	image_box := nendo.element(nendo.id("PhotoImage")).rect
	selected_box := nendo.element(nendo.id("PhotoCropBox")).rect
	shaded_area := f32(0)
	for i in 0 ..< 4 {
		shade := nendo.element(nendo.id("PhotoCropShade", u32(i)))
		testing.expect(t, shade.found)
		b := shade.rect
		testing.expect(t, b.x >= image_box.x && b.y >= image_box.y)
		testing.expect(
			t,
			b.x + b.width <= image_box.x + image_box.width &&
			b.y + b.height <= image_box.y + image_box.height,
		)
		testing.expect(
			t,
			b.x + b.width <= selected_box.x ||
			b.x >= selected_box.x + selected_box.width ||
			b.y + b.height <= selected_box.y ||
			b.y >= selected_box.y + selected_box.height,
		)
		shaded_area += b.width * b.height
	}
	testing.expect_value(
		t,
		shaded_area,
		image_box.width * image_box.height - selected_box.width * selected_box.height,
	)
	for i in 1 ..= 4 {
		handle := nendo.element(nendo.id("PhotoCropHandle", u32(i))).rect
		nendo.set_pointer({handle.x + handle.width / 2, handle.y + handle.height / 2}, .Down)
		rl.PushMouseButton(.LEFT, true)
		photo_crop_input(&tiny.photo)
		testing.expect(t, tiny.photo.crop_drag)
		testing.expect_value(t, tiny.photo.crop_corner, i)
		rl.PushMouseButton(.LEFT, false)
		photo_crop_input(&tiny.photo)
	}
	rl.WindowShouldClose()

	// Replacement frees the earlier decoded draft and texture.
	testing.expect(t, photo_pick_begin(&ui, .Group))
	photo_pick_complete(&ui, []string{path})
	testing.expect(t, photo_pick_begin(&ui, .Profile))
	testing.expect(t, ui.photo.draft.image.data == nil && ui.photo.texture.tex == nil)
	photo_pick_complete(&ui, nil)

	testing.expect(t, photo_pick_begin(&ui, .Group))
	photo_pick_complete(&ui, []string{path})
	ppic_busy = true
	testing.expect(t, !photo_can_use(&ui))
	ppic_busy = false
	job := Account_Job {
		account = "account-a",
		kind    = .Profile,
	}
	old_jobs := account_jobs
	account_jobs = {}
	defer {delete(account_jobs); account_jobs = old_jobs}
	append(&account_jobs, &job)
	testing.expect(t, !photo_can_use(&ui))
	clear(&account_jobs)
	testing.expect(t, photo_can_use(&ui))

	// Real runtime handle; no image worker is started in this queue test.
	client := test_client_open(t, dir)
	if client == nil {return}
	defer marmot.client_free(client)
	defer photo_crop_stop()
	// Cancellation wins even if encoding has completed before this frame.
	photo_crop_start(&ui.photo)
	photo_use(&ui, client)
	crop_job := ui.photo.crop_job
	if !testing.expect(t, crop_job != nil) {return}
	thread.join(crop_job.worker)
	photo_test_layout(&ui)
	testing.expect(t, nendo.element(nendo.id("PhotoCropBusy")).found)
	photo_crop_drain(&ui, client, false)
	testing.expect_value(t, len(gimg_queue), 0)
	rl.PushKey(.ESCAPE, true)
	handle_photo_preview(&ui, client)
	rl.PushKey(.ESCAPE, false)
	photo_crop_drain(&ui, client)
	testing.expect(t, !photo_input_capture(&ui) && len(gimg_queue) == 0)

	// A completed crop cannot upload after permission/account/busy changes.
	for invalidation in ([]string{"permission", "account", "busy"}) {
		testing.expect(t, photo_pick_begin(&ui, .Group))
		photo_pick_complete(&ui, []string{path})
		photo_crop_start(&ui.photo)
		photo_use(&ui, client)
		thread.join(ui.photo.crop_job.worker)
		switch invalidation {
		case "permission":
			ui.members[0].is_admin = false
		case "account":
			ui.account_ref = "account-b"
		case "busy":
			ppic_busy = true
		}
		photo_crop_drain(&ui, client)
		testing.expect(t, !photo_input_capture(&ui) && len(gimg_queue) == 0)
		ui.members[0].is_admin = true; ui.account_ref = "account-a"; ppic_busy = false
	}
	// Use runs a real encoder worker, then transfers only the PNG result.
	testing.expect(t, photo_pick_begin(&ui, .Group))
	photo_pick_complete(&ui, []string{path})
	photo_crop_start(&ui.photo)
	photo_use(&ui, client)
	testing.expect(t, ui.photo.crop_job != nil && len(gimg_queue) == 0)
	thread.join(ui.photo.crop_job.worker)
	photo_crop_drain(&ui, client)
	testing.expect_value(t, len(gimg_queue), 1)
	testing.expect_value(t, gimg_queue[0].account, "account-a")
	testing.expect_value(t, gimg_queue[0].group_id, "group-a")
	testing.expect_value(t, gimg_queue[0].media_type, "image/png")
	uploaded := rl.LoadImageFromMemory(
		".png",
		raw_data(gimg_queue[0].data),
		i32(len(gimg_queue[0].data)),
	)
	testing.expect(t, uploaded.data != nil && uploaded.width == 1 && uploaded.height == 1)
	rl.UnloadImage(uploaded)
	testing.expect(t, ui.photo.draft.data == nil && ui.photo.texture.tex == nil)
	photo_use(&ui, client)
	testing.expect(t, len(gimg_queue) == 1, "Use transfers the draft exactly once")
	// Local cache registration is allowed only after Use.
	testing.expect_value(t, len(gpic_local), 1)
	gimg_uploads = 0

	// Pointer cancellation uses the real modal handler and hit testing.
	testing.expect(t, photo_pick_begin(&ui, .Group))
	photo_pick_complete(&ui, []string{path})
	photo_test_layout(&ui)
	nendo.set_pointer({0, 0}, .Up)
	forced_release = true
	handle_photo_preview(&ui, client)
	forced_release = false
	testing.expect(t, !photo_input_capture(&ui))
	testing.expect_value(t, len(gimg_queue), 1)

	for action in ([]string{"escape", "cancel"}) {
		testing.expect(t, photo_pick_begin(&ui, .Profile))
		photo_pick_complete(&ui, []string{path})
		photo_test_layout(&ui)
		if action == "escape" {
			rl.PushKey(.ESCAPE, true)
		} else {
			box := nendo.element(nendo.id("PhotoCancel")).rect
			nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
			forced_release = true
		}
		handle_photo_preview(&ui, client)
		rl.PushKey(.ESCAPE, false); forced_release = false
		testing.expect(t, !photo_input_capture(&ui))
		testing.expect_value(t, len(gimg_queue), 1)
	}

	// Profile Use starts exactly one real worker. This disposable runtime has
	// no account, so the upload fails locally rather than contacting relays.
	testing.expect(t, photo_pick_begin(&ui, .Profile))
	photo_pick_complete(&ui, []string{path})
	before := len(send_threads)
	photo_use(&ui, client)
	testing.expect(t, ppic_busy && ui.photo.draft.data == nil)
	testing.expect_value(t, len(send_threads), before + 1)
	photo_use(&ui, client)
	testing.expect_value(t, len(send_threads), before + 1)
	worker := send_threads[before]
	thread.join(worker); thread.destroy(worker)
	ordered_remove(&send_threads, before)
	delete(ui.client_status); ui.client_status = ""
	ui.account_ref = "account-b"
	drain_ppic(&ui)
	testing.expect(t, !ppic_busy && !ui.profile.pic_set && ui.my_pic_url == "")
	ui.account_ref = "account-a"

	testing.expect(t, photo_pick_begin(&ui, .Profile))
	photo_pick_complete(&ui, []string{path})
	locked := Ui_State {
		photo = ui.photo,
	}
	ui.photo = {}
	lock_scrub_ui(&locked)
	testing.expect(t, !photo_input_capture(&locked))
	testing.expect(t, locked.photo.draft.image.data == nil && locked.photo.texture.tex == nil)
}

@(test)
photo_contact_flow :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	rl.InitWindow(320, 300, "Contact photo preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes(); apply_theme(0, 0); set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {320, 300})
	defer delete(memory)
	fixture := photo_test_ui()
	ui := &fixture
	defer photo_test_free(ui)
	defer photo_crop_stop()
	g_ui, g_prefs = ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	dir, err := os.make_directory_temp("", "wn-contact-photo-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/photo.webp", dir)
	bytes := photo_test_bytes()
	defer delete(bytes)
	if !testing.expect_value(t, os.write_entire_file(path, bytes), nil) {return}

	ui.page, ui.selected_contact = .Contacts, 0
	append(&ui.contacts, Contact_Ui{id_hex = "peer-a"}, Contact_Ui{id_hex = "peer-b"})
	defer {delete(ui.contacts); ui.contacts = {}; ui.page = .Chats}
	ui.contact_edit = {
		owner = strings.clone(ui.account_ref),
		peer  = strings.clone("peer-a"),
	}
	defer contact_edit_close(ui)

	if !testing.expect(t, photo_pick_begin(ui, .Contact)) {return}
	testing.expect_value(t, ui.photo.account, "account-a")
	testing.expect_value(t, ui.photo.peer, "peer-a")
	ui.selected_contact = 1
	photo_check_target(ui)
	testing.expect(t, ui.photo.pending && ui.photo.kind == .None)
	photo_pick_complete(ui, []string{path})
	testing.expect(t, !photo_input_capture(ui))
	ui.selected_contact = 0

	if !testing.expect(t, photo_pick_begin(ui, .Contact)) {return}
	photo_pick_complete(ui, []string{path})
	if !testing.expect(t, ui.photo.crop_job != nil && photo_has_modal(ui)) {return}
	photo_test_layout(ui)
	testing.expect(t, nendo.element(nendo.id("PhotoCropBusy")).found)
	testing.expect(t, !nendo.element(nendo.id("PhotoUse")).found)
	thread.join(ui.photo.crop_job.worker)
	testing.expect_value(t, ui.photo.crop_job.path, "")
	ui.account_ref = "account-b"
	photo_crop_drain(ui, nil)
	testing.expect(t, !photo_input_capture(ui) && ui.contact_edit.change == .Keep)
	ui.account_ref = "account-a"

	groups, sends := len(gimg_queue), len(send_threads)
	for cancel in ([2]bool{true, false}) {
		if !testing.expect(t, photo_pick_begin(ui, .Contact)) {return}
		photo_pick_complete(ui, []string{path})
		if !testing.expect(t, ui.photo.crop_job != nil) {return}
		thread.join(ui.photo.crop_job.worker)
		photo_crop_drain(ui, nil)
		if !testing.expect(t, ui.photo.crop.active && ui.photo.draft.data == nil) {return}
		photo_test_layout(ui)
		testing.expect(t, nendo.element(nendo.id("PhotoUse")).found)
		testing.expect(t, !nendo.element(nendo.id("PhotoOriginal")).found)
		photo_use(ui, nil)
		if !testing.expect(t, ui.photo.crop_job != nil) {return}
		thread.join(ui.photo.crop_job.worker)
		if cancel {photo_cancel(ui)}
		photo_crop_drain(ui, nil)
		testing.expect(t, !photo_input_capture(ui))
		if cancel {
			testing.expect(t, ui.contact_edit.change == .Keep && len(ui.contact_edit.photo) == 0)
		} else {
			testing.expect(
				t,
				ui.contact_edit.change == .Replace && ui.contact_edit.preview.tex != nil,
			)
			png := ui.contact_edit.photo
			testing.expect(t, strings.has_prefix(string(png), "\x89PNG\r\n\x1a\n"))
		}
	}
	testing.expect_value(t, len(gimg_queue), groups)
	testing.expect_value(t, len(send_threads), sends)
	testing.expect(t, !ppic_busy)
}
