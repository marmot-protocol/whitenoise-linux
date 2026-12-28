package main

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:text/edit"
import "core:thread"
import "core:time"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"
import sdl "vendor:sdl3"

@(test)
devices_event_dispatch :: proc(t: ^testing.T) {
	live: Live
	defer {
		for account in live.dirty_devices {delete(account)}
		delete(live.dirty_devices)
		for change in live.dirty_groups {delete(change.group); delete(change.account)}
		delete(live.dirty_groups)
	}

	event: marmot.Runtime_Event
	// A non-nil word beyond the account prefix must not be read as a group.
	event.body.group.group = "not-a-group"
	event.body.account.account = "account-a"
	event.tag = .Device_Link_Changed
	testing.expect(t, queue_live_event(&live, &event))
	event.tag = .Linked_Devices_Changed
	testing.expect(t, queue_live_event(&live, &event))
	event.tag = .Recovery_Status_Changed
	testing.expect(t, queue_live_event(&live, &event))
	event.tag = .Device_Unlinked
	testing.expect(t, queue_live_event(&live, &event))
	event.tag = .Peer_Pq_Key_Alerts_Changed
	testing.expect(t, queue_live_event(&live, &event))

	if !testing.expect_value(t, len(live.dirty_groups), 1) {return}
	testing.expect_value(t, live.dirty_groups[0].group, "")
	testing.expect(t, live.dirty_groups[0].activation_signal)
	testing.expect_value(t, len(live.dirty_devices), 1)
	testing.expect_value(
		t,
		live.dirty_devices["account-a"],
		Device_Parts{.Link, .Roster, .Started_Fresh, .Unlinked, .Peer_Keys},
	)

	event.tag = .Group_Event
	event.body.group.account = "account-a"
	event.body.group.group = "older-dm"
	testing.expect(t, queue_live_event(&live, &event))
	testing.expect_value(t, live.dirty_groups[1].group, "older-dm")
	testing.expect(t, live.dirty_groups[1].activation_signal)
	event.tag = .Group_Change_Superseded
	testing.expect(t, queue_live_event(&live, &event))
	testing.expect(t, live.dirty_groups[2].activation_signal)
}

@(test)
devices_snapshot_scope :: proc(t: ^testing.T) {
	ui: Ui_State
	defer devices_stop(&ui)
	ui.account_ref = "account-a"
	devices_select(&ui)
	profile := ui.devices.profiles["account-a"]
	first := Device_Job {
		account = profile.account,
		active = true,
		generation = ui.devices.generation,
		reads = {.Started_Fresh},
		data = {started_fresh = true},
	}
	device_apply(&ui.devices, profile, &first)
	testing.expect(t, profile.view.started_fresh)

	failed := first
	failed.failed = {.Started_Fresh}
	failed.data.started_fresh = false
	device_apply(&ui.devices, profile, &failed)
	testing.expect(t, profile.view.started_fresh)
	testing.expect(t, .Started_Fresh in profile.known && .Started_Fresh in profile.stale)

	ui.account_ref = "account-b"
	devices_select(&ui)
	ui.account_ref = "account-a"
	devices_select(&ui)
	device_apply(&ui.devices, profile, &first)
	testing.expect(t, !profile.view.started_fresh && .Started_Fresh not_in profile.known)

	first.generation = ui.devices.generation
	ui.account_ref = "account-b"
	devices_select(&ui)
	devices_mark_unlinked(&ui, "account-a", "A")
	device_apply(&ui.devices, profile, &first)
	testing.expect(t, profile.revoked && profile.known == {} && !profile.view.started_fresh)
}

@(private = "file")
device_test_ui :: proc(ui: ^Ui_State, memory: ^[]u8) -> ^nendo.Context {
	sync.lock(&nendo_test_mutex)
	old := nendo.current_context()
	rl.InitWindow(1140, 840, "Device flow")
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	init_layout(memory, 32768, {1140, 840})
	ui^ = Ui_State {
		page          = .Settings,
		selected      = -1,
		row_menu      = -1,
		member_menu   = -1,
		audit_scanned = true,
	}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	ui.account_ref = "account-a"
	append(&ui.accounts, Account_Row_Ui{id_hex = "account-a", name = "Profile A", local = true})
	edit.init(&ui.ed, context.allocator, context.allocator)
	g_ui, g_prefs = ui, &ui.prefs
	devices_select(ui)
	return old
}

@(private = "file")
device_test_finish :: proc(ui: ^Ui_State, memory: []u8, old: ^nendo.Context) {
	devices_stop(ui)
	delete(ui.accounts)
	delete(ui.settings_search)
	session_media_clear()
	g_ui, g_prefs = nil, nil
	nendo.set_context(old)
	delete(memory)
	rl.CloseWindow()
	sync.unlock(&nendo_test_mutex)
}

@(private = "file")
device_test_frame :: proc(ui: ^Ui_State) -> string {
	nendo.set_pointer({-100, -100}, .Up)
	anim_tick(1.0 / 60)
	commands := build_layout(ui, 0)
	text := make([dynamic]u8, context.temp_allocator)
	for cmd in commands {
		if cmd.kind == .Text {append(&text, cmd.text.text); append(&text, ' ')}
	}
	return string(text[:])
}

@(test)
devices_layout_is_balanced :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	errors := 0
	nendo.current_context().error_handler = {
		handler = proc(err: nendo.Error) {(^int)(err.user_data)^ += 1},
		user_data = &errors,
	}
	settings_open(&ui, nil, .Devices)
	profile := device_current(&ui)
	if !testing.expect(t, profile != nil) {return}
	profile.dirty, profile.known = {}, DEVICE_READS
	testing.expect(t, !handle_devices(&ui, nil))
	device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("DevicesSignInFooter")).found)
	testing.expect(t, !handle_devices(&ui, nil))
	testing.expect_value(t, errors, 0)

	profiles := ui.devices.profiles
	ui.devices.profiles = nil
	device_test_frame(&ui)
	ui.devices.profiles = profiles
	testing.expect(t, nendo.element(nendo.id("DevicesPairing")).found)
	testing.expect(t, !nendo.element(nendo.id("DevicesSignIns")).found)
	testing.expect_value(t, errors, 0)
}

@(test)
devices_visibility :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)

	append(&ui.settings_search, "manage linked devices")
	for _ in 0 ..< 2 {device_test_frame(&ui)}
	index := -1
	for task, i in SETTINGS_TASKS {if task.section == .Devices {index = i; break}}
	if !testing.expect(t, index >= 0) {return}
	result_id := nendo.id("SettingsTask", u32(index))
	result := nendo.element(result_id)
	testing.expect(t, result.found)
	if result.found {
		r := result.rect
		nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
		forced_release = true
		testing.expect(t, settings_handle_navigation(&ui, nil))
		forced_release = false
		testing.expect_value(t, ui.settings_section, Settings_Section.Devices)
		testing.expect_value(t, ui.settings_anchor, "DevicesRoster")
		device_test_frame(&ui)
		testing.expect(t, nendo.element(nendo.id("DevicesRoster")).found)
	}
	ui.prefs.page, ui.prefs.settings_category = .Settings, .Account
	restore_workspace(&ui, nil)
	testing.expect_value(t, ui.settings_section, Settings_Section.Account)
	device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("RowLinkedDevices")).found)
	if profile := device_current(&ui); profile != nil {
		ui.page = .Chats
		profile.first_import = true
		profile.known = {.Link, .Roster, .Started_Fresh, .Sign_Ins}
		devices_present(&ui, true)
		testing.expect_value(t, ui.devices.panel, Device_Panel.None)
		signed := marmot.Unrecognized_Sign_In {
			before_this_device = true,
			state              = .PROMPT,
		}
		list := marmot.Unrecognized_Sign_In_List {
			items = &signed,
			len   = 1,
		}
		profile.view.sign_ins = &list
		devices_present(&ui, true)
		text := device_test_frame(&ui)
		testing.expect(t, strings.contains(text, "Signed in on another device?"))
		rl.PushKey(.ESCAPE, true)
		handle_device_modal(&ui, nil)
		rl.PushKey(.ESCAPE, false)
		devices_present(&ui, true)
		testing.expect_value(t, ui.devices.panel, Device_Panel.None)
		testing.expect_value(t, device_busy(profile), Device_Action.None)
		profile.view.sign_ins = nil
	}
	ui.account_ref = ""
	devices_select(&ui)
	restore_workspace(&ui, nil)
	testing.expect_value(t, ui.settings_section, Settings_Section.Account)
	device_test_frame(&ui)
	testing.expect(t, !nendo.element(nendo.id("RowLinkedDevices")).found)
}

@(test)
devices_post_link_review :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	defer delete(ui.chats)
	settings_open(&ui, nil, .Devices)
	profile := device_current(&ui)
	profile.known = {.Link, .Roster, .Closed_Chats}
	profile.dirty = {}
	attempt := marmot.New_Device_Link_State {
		tag = .LINKED,
	}
	link := marmot.Device_Link_Snapshot {
		new_device = &attempt,
	}
	profile.view.link = &link
	defer profile.view.link = nil
	attempt.tag = .WAITING_FOR_ANSWER
	devices_show(&ui, .New)
	waiting := device_test_frame(&ui)
	testing.expect(t, strings.contains(waiting, "Connect devices"))
	testing.expect(t, strings.contains(waiting, "Waiting for the other device to answer."))
	device_test_click(t, &ui, nil, "DeviceClose")
	testing.expect_value(t, ui.devices.panel, Device_Panel.None)
	attempt.tag = .LINKED
	devices_show(&ui, .New)
	checking := device_test_frame(&ui)
	testing.expect(t, strings.contains(checking, "Checking for earlier messages…"))
	testing.expect(t, nendo.element(nendo.id("DeviceHistorySteps")).found)
	testing.expect(t, nendo.element(nendo.id("DeviceStart")).found)
	profile.known += {.History}
	profile.view.history_receiving = 2
	profile.dirty += {.History}
	append(&ui.chats, Chat_Row_Ui{group_id = "one", title = "Studio chat"})
	text := device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "You can open the chats already on this device."))
	testing.expect(t, strings.contains(text, "Earlier messages are still arriving in 2 chats."))
	testing.expect(t, !strings.contains(text, "Checking for earlier messages…"))
	testing.expect(t, strings.contains(text, "Receive history"))
	device_test_click(t, &ui, nil, "DeviceOpenChats")
	testing.expect_value(t, ui.page, Page.Chats)
	testing.expect_value(t, ui.devices.panel, Device_Panel.None)
	devices_show(&ui, .New)
	device_test_frame(&ui)
	testing.expect(t, !nendo.element(nendo.id("DeviceOpenChats")).found)
	devices_close(&ui)
	ended := marmot.New_Device_Link_State {
		tag = .ENDED,
	}
	ended.body.ended.reason = .TIMED_OUT
	ended_link := marmot.Device_Link_Snapshot {
		new_device = &ended,
	}
	job := Device_Job {
		account = profile.account,
		active = true,
		generation = ui.devices.generation,
		incarnation = profile.incarnation,
		reads = {.Link},
		data = {link = &ended_link},
	}
	device_apply(&ui.devices, profile, &job)
	devices_show(&ui, .New)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "The link request expired."))
	testing.expect(t, strings.contains(text, "Try again"))
	devices_close(&ui)

	settings_open(&ui, nil, .Devices)
	profile.view.closed_chats = 3
	devices_show(&ui, .Chat_Review)
	device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("DevicesChatReviewBusy")).found)
	profile.dirty = {}
	profile.known += {.Chat_Review}
	rows := [?]marmot.Presented_Chat_Row {
		{
			row = {group_id_hex = "one"},
			presentation = {title = {tag = .Literal, body = {literal = "Studio chat"}}},
		},
		{
			row = {group_id_hex = "two", archived = true},
			presentation = {title = {tag = .Literal, body = {literal = "Family group"}}},
		},
		{
			row = {group_id_hex = "three"},
			presentation = {title = {tag = .Literal, body = {literal = "Book club"}}},
		},
	}
	list := marmot.Presented_Chat_List {
		rows     = raw_data(rows[:]),
		rows_len = len(rows),
	}
	profile.view.chat_review.chats = &list
	defer profile.view.chat_review.chats = nil
	append(
		&profile.view.chat_review.rows,
		Device_Chat_Block{0, .Ready},
		Device_Chat_Block{1, .Needs_Admin},
		Device_Chat_Block{2, .Waiting_For_Support},
	)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "turn on linked devices"))
	testing.expect(t, strings.contains(text, "Only a chat admin"))
	testing.expect(t, strings.contains(text, "Waiting for every device"))

	client, _ := temp_test_client(t)
	if client == nil {return}
	defer {members_stop(); timeline_stop(); activation_stop(&ui)}
	defer {
		for chat in ui.chats[1:] {chat_free(chat)}
		for chat in ui.archived {chat_free(chat)}
		delete(ui.archived)
	}
	device_test_click(t, &ui, client, "DeviceReviewChat0")
	testing.expect_value(t, ui.page, Page.Chats)
	testing.expect_value(t, ui.selected, 0)
	testing.expect(t, ui.show_members && ui.info_tab == .Settings)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	settings_open(&ui, nil, .Devices)
	devices_show(&ui, .Chat_Review)
	profile.dirty -= {.Chat_Review, .Closed_Chats}
	device_test_frame(&ui)
	device_test_click(t, &ui, client, "DeviceReviewChat1")
	testing.expect_value(t, ui.page, Page.Chats)
	if !testing.expect_value(t, ui.selected, 1) {return}
	testing.expect(t, ui.show_members && ui.info_tab == .Settings)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	chat_free(pop(&ui.chats))
	gs_keep_open_chat(&ui, "two")
	if !testing.expect_value(t, len(ui.chats), 2) {return}
	testing.expect(t, ui.chats[1].archived && ui.chats[1].search_only)
	testing.expect_value(t, ui.chats[1].group_id, "two")
}

@(private = "file")
device_test_click :: proc(t: ^testing.T, ui: ^Ui_State, client: ^marmot.Client, id: string) {
	element := nendo.element(nendo.id(id))
	if !testing.expect(t, element.found, id) {return}
	r := element.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	handle_device_modal(ui, client)
	forced_release = false
}

@(test)
devices_outdated_group_prompt :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	profile := device_current(&ui)
	profile.known = {.Link, .Roster}
	prompt := marmot.Device_Link_Prompt {
		prompt_id = "opaque-request",
		state = {tag = .CANNOT_LINK},
	}
	link := marmot.Device_Link_Snapshot {
		prompts     = &prompt,
		prompts_len = 1,
	}
	profile.view.link = &link
	defer profile.view.link = nil
	settings_open(&ui, nil, .Devices)

	// The suite can come with other gaps; the way out is the same.
	cases := [?]struct {
		missing:  []cstring,
		outdated: bool,
	} {
		{{"mls_ciphersuite:0x0001"}, true},
		{{"mls_ciphersuite:0x0001", "app_component:0x8011"}, true},
		{{"mls_ciphersuite:0x0020"}, false},
		{{"app_component:0x8011"}, false},
		{{}, false},
	}
	for c in cases {
		prompt.state.body.cannot_link = {raw_data(c.missing), len(c.missing)}
		devices_present(&ui, true)
		testing.expect_value(t, ui.devices.panel, Device_Panel.Approve)
		text: string
		for _ in 0 ..< 2 {text = device_test_frame(&ui)}
		testing.expect_value(t, strings.contains(text, "older encryption type"), c.outdated)
		testing.expect_value(
			t,
			strings.contains(text, "Updating White Noise doesn't change it"),
			c.outdated,
		)
		testing.expect_value(t, nendo.element(nendo.id("DeviceResetOutdated")).found, c.outdated)
		testing.expect_value(t, device_command_current(profile, {kind = .Reset}), c.outdated)
		// The device can still sync; only a stalled one shows the roster notice.
		testing.expect(t, !strings.contains(text, "can't catch up"))
		testing.expect_value(
			t,
			strings.contains(text, "Missing capabilities:"),
			!c.outdated && len(c.missing) > 0,
		)
		if c.outdated {
			testing.expect(t, !strings.contains(text, "mls_ciphersuite"))
			testing.expect(t, !strings.contains(text, "app_component"))
		}
		testing.expect(t, nendo.element(nendo.id("DeviceDecline")).found)
		devices_close(&ui)
	}

	missing := [?]cstring{"mls_ciphersuite:0x0001"}
	prompt.state.body.cannot_link = {raw_data(missing[:]), len(missing)}

	// A refusal from before this device joined its current group is not about
	// that group, and stale link data can't confirm one.
	own := marmot.Linked_Device {
		slot_id_hex    = "own",
		is_this_device = true,
		linked_at      = 100,
	}
	roster := marmot.Linked_Device_List{&own, 1}
	profile.view.roster = &roster
	defer profile.view.roster = nil
	prompt.requested_at = 99
	testing.expect(t, !device_command_current(profile, {kind = .Reset}))
	devices_present(&ui, true)
	for _ in 0 ..< 2 {device_test_frame(&ui)}
	device_test_click(t, &ui, nil, "DeviceResetOutdated")
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	devices_close(&ui)
	prompt.requested_at = 100
	testing.expect(t, device_command_current(profile, {kind = .Reset}))
	profile.stale += {.Link}
	testing.expect(t, !device_command_current(profile, {kind = .Reset}))
	profile.stale -= {.Link}

	for status in ([?]marmot.Status{.RUNTIME, .OK, .PUBLISH}) {
		profile.view.link = &link
		profile.known += {.Link, .Roster}
		devices_present(&ui, true)
		for _ in 0 ..< 2 {device_test_frame(&ui)}
		device_test_click(t, &ui, nil, "DeviceResetOutdated")
		testing.expect_value(t, ui.confirm.kind, Confirm_Kind.Reset_Devices)
		testing.expect_value(t, device_busy(profile), Device_Action.None)
		run_confirm(&ui, nil)
		testing.expect_value(t, device_busy(profile), Device_Action.Reset)

		fresh: marmot.Device_Link_Snapshot
		job := Device_Job {
			active      = true,
			generation  = ui.devices.generation,
			incarnation = profile.incarnation,
			account     = profile.account,
			command     = profile.queued,
			status      = status,
		}
		profile.queued = {}
		// .RUNTIME: MDK refused the reset. .PUBLISH: it reset, then the relays
		// didn't take the new key package.
		if status != .RUNTIME {job.reads, job.data.link = {.Link}, &fresh}
		device_apply(&ui.devices, profile, &job)
		device_finish(&ui, profile, &job)
		device_command_free(&job.command)
		testing.expect_value(t, ui.devices.panel, status == .RUNTIME ? Device_Panel.Approve : .Add)
		text: string
		for _ in 0 ..< 2 {text = device_test_frame(&ui)}
		testing.expect_value(
			t,
			strings.contains(text, "Couldn't reset the device list"),
			status == .RUNTIME,
		)
		testing.expect_value(
			t,
			strings.contains(text, "key package couldn't be published"),
			status == .PUBLISH,
		)
		if status != .RUNTIME {
			// Starting here would found the group from the new device instead.
			testing.expect(t, strings.contains(text, "Linking starts on the new device"))
			testing.expect(t, !nendo.element(nendo.id("DeviceStart")).found)
			testing.expect(t, !device_command_current(profile, {kind = .Reset}))
		}
		profile.view.link = nil
		devices_close(&ui)
	}
}

@(test)
devices_start_refusal :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	profile := device_current(&ui)
	profile.known = {.Link, .Roster}

	own := marmot.Linked_Device {
		slot_id_hex    = "own",
		is_this_device = true,
		label          = "Phone",
	}
	group := marmot.Linked_Device_List{&own, 1}
	no_group: marmot.Linked_Device_List
	defer profile.view.roster = nil

	HELD :: "key_package_not_published"
	UNANNOUNCED :: "marmot runtime error: key package is not announced in the device group yet"
	OFFLINE :: "marmot runtime error: relay unreachable"
	cases := [?]struct {
		kind:     Device_Action,
		detail:   string,
		// Why the rotation inside Start failed, if it did.
		rotation: string,
		roster:   ^marmot.Linked_Device_List,
		waiting:  bool,
	} {
		{.Start, HELD, "", &group, true},
		{.Start, HELD, UNANNOUNCED, &group, true},
		{.Start, HELD, OFFLINE, &group, false},
		// Nothing is held back without a group: the relays refused it.
		{.Start, HELD, "", &no_group, false},
		{.Start, OFFLINE, "", &group, false},
		{.Start, "", "", &group, false},
		{.Confirm, HELD, "", &group, false},
	}
	for c in cases {
		profile.view.roster = c.roster
		devices_show(&ui, .New)
		profile.dirty = {}
		job := Device_Job {
			active = true,
			account = profile.account,
			generation = ui.devices.generation,
			incarnation = profile.incarnation,
			command = {kind = c.kind},
			status = c.detail == HELD ? .REFUSED : .RUNTIME,
			detail = strings.clone(c.detail),
		}
		defer delete(job.detail)
		if c.rotation != "" {
			device_rotation_failed(&job, .RUNTIME, strings.clone(c.rotation))
		}
		device_finish(&ui, profile, &job)
		text: string
		for _ in 0 ..< 2 {text = device_test_frame(&ui)}
		testing.expect_value(t, strings.contains(text, "isn't ready to link yet"), c.waiting)
		testing.expect_value(
			t,
			strings.contains(text, "Couldn't start linking."),
			c.kind == .Start && !c.waiting,
		)
	}
}

@(test)
devices_pairing_projection :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	profile := device_current(&ui)
	profile.known = {.Link, .Roster}
	emoji := [?]marmot.Device_Link_Emoji {
		{"🐶", "Dog"},
		{"🔑", "Key"},
		{"🌵", "Cactus"},
		{"🚲", "Bicycle"},
		{"🎸", "Guitar"},
		{"🍎", "Apple"},
		{"⚓", "Anchor"},
	}
	code := marmot.Device_Link_Code{raw_data(emoji[:]), len(emoji)}
	prompt := marmot.Device_Link_Prompt {
		prompt_id = "opaque-request",
		state = {tag = .COMPARING},
	}
	prompt.state.body.comparing = code
	link := marmot.Device_Link_Snapshot {
		prompts     = &prompt,
		prompts_len = 1,
	}
	profile.view.link = &link
	defer profile.view.link = nil
	settings_open(&ui, nil, .Devices)
	notices := [?]struct {
		tag:  type_of(prompt.state.tag),
		text: string,
	} {
		{.UPDATE_NEW_DEVICE, "Update White Noise on the new device and try again."},
		{.UPDATE_THIS_DEVICE, "Update White Noise on this device and try again."},
	}
	for notice in notices {
		prompt.state.tag = notice.tag
		text := device_test_frame(&ui)
		testing.expect(t, nendo.element(nendo.id("DeviceRequest", 0)).found)
		testing.expect(t, strings.contains(text, notice.text))
		devices_present(&ui, true)
		testing.expect_value(t, ui.devices.panel, Device_Panel.Approve)
		for _ in 0 ..< 2 {text = device_test_frame(&ui)}
		testing.expect(t, strings.contains(text, notice.text))
		testing.expect(t, !nendo.element(nendo.id("DeviceLink")).found)
		testing.expect(t, !nendo.element(nendo.id("DeviceDecline")).found)
		testing.expect(
			t,
			!device_command_current(profile, {kind = .Decline, prompt = "opaque-request"}),
		)
		devices_close(&ui)
	}
	prompt.state.tag = .COMPARING
	device_test_frame(&ui)
	request := nendo.element(nendo.id("DeviceRequest", 0))
	roster := nendo.element(nendo.id("DevicesRoster"))
	if !testing.expect(t, request.found && roster.found && request.rect.y < roster.rect.y) {return}
	request_rect := request.rect
	nendo.set_pointer(
		{request_rect.x + request_rect.width / 2, request_rect.y + request_rect.height / 2},
		.Up,
	)
	forced_release = true
	testing.expect(t, handle_devices(&ui, nil))
	forced_release = false
	text: string
	for _ in 0 ..< 2 {text = device_test_frame(&ui)}
	after := text
	for cell in emoji {
		label := string(cell.description)
		at := strings.index(after, label)
		if !testing.expect(t, at >= 0, label) {break}
		after = after[at + len(label):]
	}
	testing.expect(t, strings.contains(text, "They match, link device"))
	testing.expect(t, strings.contains(text, "Compare codes"))
	testing.expect(t, ui.devices.add_to_all && ui.devices.bring_history)
	device_test_click(t, &ui, nil, "DeviceBringHistory")
	testing.expect(t, ui.devices.add_to_all && !ui.devices.bring_history)
	device_test_click(t, &ui, nil, "DeviceAddToChats")
	testing.expect(t, !ui.devices.add_to_all)
	clear(&ui.devices.name)
	for _ in 0 ..< 21 {append(&ui.devices.name, "界")}
	append(&ui.devices.name, "ab")
	testing.expect(t, !device_name_valid(string(ui.devices.name[:])))
	emoji[0].emoji = "dog"
	testing.expect(t, !device_code_valid(code))
	prompt.state.tag = .COMPETING_REQUESTS
	text = device_test_frame(&ui)
	testing.expect(t, !strings.contains(text, "They match, link device"))
	testing.expect(t, strings.contains(text, "Not now"))
	prompt.state.tag = .LINKING
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Linking the other device…"))
	testing.expect(t, nendo.element(nendo.id("DeviceLinkSteps")).found)
	prompt.state.tag = .LINKED
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Device linked"))
	testing.expect(t, !strings.contains(text, "Not now"))
	link.prompts_len = 0
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "This request is no longer active."))

	profile.dirty = {}
	devices_show(&ui, .Add)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Checking device information"))
	testing.expect(t, nendo.element(nendo.id("DeviceChecking")).found)
	testing.expect(t, !strings.contains(text, "Waiting for a link request"))
	profile.dirty = {}
	profile.stale = {.Link}
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Couldn't refresh device information."))
	testing.expect(t, !strings.contains(text, "Waiting for a link request"))
	button := nendo.element(nendo.id("DeviceCheckRequest"))
	if !testing.expect(t, button.found) {return}
	r := button.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	handle_device_modal(&ui, nil)
	forced_release = false
	text = device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("DeviceChecking")).found)
	testing.expect(t, !nendo.element(nendo.id("DeviceCheckRequest")).found)

	read := Device_Job {
		reads = {.Link},
	}
	profile.dirty, profile.stale = {}, {}
	profile.job = &read
	prompt.state.tag, link.prompts_len = .COMPARING, 1
	devices_present(&ui, true)
	device_test_frame(&ui)
	testing.expect_value(t, ui.devices.panel, Device_Panel.Add)
	testing.expect(t, nendo.element(nendo.id("DeviceChecking")).found)
	profile.job = nil
	link.prompts_len = 0
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Waiting for a link request"))
	testing.expect(t, nendo.element(nendo.id("DeviceCheckRequest")).found)
	link.prompts_len = 1
	devices_present(&ui, true)
	text = device_test_frame(&ui)
	testing.expect_value(t, ui.devices.panel, Device_Panel.Approve)
	testing.expect(t, !strings.contains(text, "Waiting for a link request"))
	devices_close(&ui)

	append(&ui.accounts, Account_Row_Ui{id_hex = "account-b", name = "Profile B", local = true})
	other := device_profile(&ui.devices, "account-b")
	other.signed_in, other.known = true, {.Link, .Roster}
	other_prompt := marmot.Device_Link_Prompt {
		prompt_id = "request-b",
		state = {tag = .UPDATE_THIS_DEVICE},
	}
	other_link := marmot.Device_Link_Snapshot {
		prompts     = &other_prompt,
		prompts_len = 1,
	}
	other.view.link = &other_link
	defer other.view.link = nil
	link.prompts_len = 0
	text = device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("DeviceRequest", 0)).found)
	testing.expect(t, strings.contains(text, "Other profiles"))
	devices_present(&ui, true)
	testing.expect_value(t, ui.devices.panel, Device_Panel.Other_Profile)
	testing.expect_value(t, ui.devices.panel_account, "account-b")
	ui.account_ref = other.account
	devices_review(&ui, nil)
	devices_select(&ui)
	refresh := Device_Job {
		active     = true,
		account    = other.account,
		generation = ui.devices.generation,
		reads      = {.Link},
	}
	device_finish(&ui, other, &refresh)
	testing.expect_value(t, ui.devices.panel, Device_Panel.Approve)
	for _ in 0 ..< 2 {text = device_test_frame(&ui)}
	testing.expect(t, strings.contains(text, "Update White Noise on this device and try again."))
	testing.expect(t, !nendo.element(nendo.id("DeviceDecline")).found)
}

@(test)
devices_peer_key_invite_recovery :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	defer delete(ui.chats)
	ui.page, ui.selected = .Chats, 0
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "invite-group", title = "Pending group", pending = true},
	)
	invite := Account_Job {
		kind          = .Accept,
		account       = ui.account_ref,
		group         = "invite-group",
		accept_status = .PEER_PQ_KEY_UNCONFIRMED,
	}
	testing.expect(t, account_accept_key_unconfirmed(&ui, &invite))
	testing.expect_value(t, ui.page, Page.Settings)
	testing.expect_value(t, ui.settings_section, Settings_Section.Devices)
	testing.expect_value(t, ui.settings_anchor, "DevicePeerKeys")
	testing.expect(t, ui.chats[0].pending)
	testing.expect(t, strings.contains(ui.client_status, "Invitation still pending."))

	profile := device_current(&ui)
	alert := marmot.Peer_Pq_Key_Alert {
		account_id_hex           = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
		observed_pq_key_hash_hex = "aaaaaaaaaaaaaaaabbbbbbbbbbbbbbbbccccccccccccccccdddddddddddddddd",
		pinned_pq_key_hash_hex   = "1111111111111111222222222222222233333333333333334444444444444444",
		source                   = .WELCOME,
	}
	other := alert
	other.account_id_hex = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdee"
	missing := alert
	missing.observed_pq_key_hash_hex = nil
	alerts := [?]marmot.Peer_Pq_Key_Alert{alert, other, alert, missing}
	list := marmot.Peer_Pq_Key_Alert_List {
		items = &alerts[0],
		len   = len(alerts),
	}
	append(&ui.contacts, Contact_Ui{id_hex = string(alert.account_id_hex), name = "Robin"})
	append(&ui.contacts, Contact_Ui{id_hex = string(other.account_id_hex), name = "Sam"})
	defer delete(ui.contacts)
	profile.view.peer_keys = &list
	defer profile.view.peer_keys = nil
	profile.dirty, profile.known = {}, DEVICE_READS
	text: string
	for _ in 0 ..< 2 {text = device_test_frame(&ui)}
	testing.expect(t, strings.contains(text, "Robin"))
	testing.expect(t, strings.contains(text, "Sam"))
	testing.expect(t, strings.contains(text, "Encryption key changed."))
	testing.expect(t, strings.contains(text, "sometimes missing."))
	testing.expect(t, nendo.element(nendo.id("DeviceReviewPeerKey1")).found)
	testing.expect(t, !nendo.element(nendo.id("DeviceReviewPeerKey2")).found)
	testing.expect(t, !nendo.element(nendo.id("DeviceReviewPeerKey3")).found)
	ui.contacts[0].name = strings.repeat("W", 100, context.temp_allocator)
	for _ in 0 ..< 2 {device_test_frame(&ui)}
	row := nendo.element(nendo.id("DeviceReviewPeerKey0"))
	if !testing.expect(t, row.found) {return}
	r := row.rect
	section := nendo.element(nendo.id("DevicePeerKeys")).rect
	testing.expect(t, r.x + r.width <= min(section.x + section.width, 1140))
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	testing.expect(t, handle_devices(&ui, nil))
	forced_release = false

	for _ in 0 ..< 2 {text = device_test_frame(&ui)}
	testing.expect(t, strings.contains(text, "Key alert 1 of 2"))
	testing.expect(
		t,
		strings.contains(text, "WWW") && !strings.contains(text, ui.contacts[0].name),
	)
	ui.contacts[0].name = "Robin"
	device_test_click(t, &ui, nil, "DeviceNextPeerKey")
	for _ in 0 ..< 2 {text = device_test_frame(&ui)}
	testing.expect(t, strings.contains(text, "Key alert 2 of 2"))
	testing.expect(t, strings.contains(text, "Remove saved key"))
	testing.expect_value(t, ui.devices.peer_key, device_peer_key(&missing))
	testing.expect_value(t, device_busy(profile), Device_Action.None)
	device_test_click(t, &ui, nil, "DeviceNextPeerKey")
	list.items, list.len = &alert, 1
	for _ in 0 ..< 2 {text = device_test_frame(&ui)}
	testing.expect(t, !nendo.element(nendo.id("DeviceNextPeerKey")).found)
	testing.expect(t, strings.contains(text, "0123456789abcdef"))
	testing.expect(t, strings.contains(text, "aaaaaaaaaaaaaaaa"))
	testing.expect(t, strings.contains(text, "1111111111111111"))
	confirm := nendo.element(nendo.id("DeviceConfirmPeerKey"))
	if !testing.expect(t, confirm.found) {return}
	r = confirm.rect

	alert.observed_pq_key_hash_hex = "5555555555555555666666666666666677777777777777778888888888888888"
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	handle_device_modal(&ui, nil)
	forced_release = false
	testing.expect_value(t, device_busy(profile), Device_Action.None)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "This alert is no longer current."))
	testing.expect(t, !nendo.element(nendo.id("DeviceConfirmPeerKey")).found)

	devices_close(&ui)
	alert.observed_pq_key_hash_hex = nil
	device_test_frame(&ui)
	row = nendo.element(nendo.id("DeviceReviewPeerKey0"))
	if !testing.expect(t, row.found) {return}
	r = row.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	testing.expect(t, handle_devices(&ui, nil))
	forced_release = false
	for _ in 0 ..< 2 {text = device_test_frame(&ui)}
	testing.expect(t, strings.contains(text, "No key presented"))
	testing.expect(t, strings.contains(text, "Remove saved key"))
	testing.expect(t, !strings.contains(text, "Trust observed key"))
	device_test_click(t, &ui, nil, "DeviceConfirmPeerKey")
	testing.expect_value(t, device_busy(profile), Device_Action.Confirm_Peer_Key)
	alert.pinned_pq_key_hash_hex = "9999999999999999eeeeeeeeeeeeeeeeffffffffffffffff0000000000000000"
	testing.expect(t, !device_command_current(profile, profile.queued))
	testing.expect(t, ui.chats[0].pending)
}

@(test)
devices_roster_repair :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	settings_open(&ui, nil, .Devices)
	profile := device_current(&ui)
	profile.known = {.Link, .Roster}
	row := marmot.Linked_Device {
		slot_id_hex = "sibling",
	}
	roster := marmot.Linked_Device_List {
		items = &row,
		len   = 1,
	}
	profile.view.roster = &roster
	command := Device_Command {
		kind = .Remove_Sibling,
		slot = "sibling",
	}
	testing.expect(t, device_command_current(profile, command))
	row.is_this_device = true
	testing.expect(t, !device_command_current(profile, command))
	row.is_this_device, row.removal_pending = false, true
	testing.expect(t, !device_command_current(profile, command))
	profile.view.roster = nil
	siblings := [?]marmot.Device_Group_Move_Sibling {
		{slot_id_hex = "slot-hint", label = "Old kitchen device", question_suppressed = true},
		{slot_id_hex = "slot-hidden", label = "Not a hint"},
	}
	move := marmot.Device_Group_Move_View {
		move_id          = "move-a",
		state            = .JOINING,
		old_siblings     = raw_data(siblings[:]),
		old_siblings_len = len(siblings),
	}
	link := marmot.Device_Link_Snapshot {
		moves     = &move,
		moves_len = 1,
	}
	profile.view.link = &link
	defer profile.view.link = nil
	text := device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Old kitchen device is still"))
	testing.expect(t, !strings.contains(text, "Not a hint"))
	testing.expect(t, !strings.contains(text, "Moved to your other device group."))
	testing.expect(t, !nendo.element(nendo.id("DeviceReset")).found)
	testing.expect(
		t,
		device_command_current(
			profile,
			{kind = .Dismiss_Sibling, move_id = "move-a", slot = "slot-hint"},
		),
	)
	testing.expect(
		t,
		!device_command_current(
			profile,
			{kind = .Dismiss_Sibling, move_id = "move-a", slot = "slot-hidden"},
		),
	)
	move.state = .MADE
	link.device_group_stalled = true
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Moved to your other device group."))
	testing.expect(t, nendo.element(nendo.id("DeviceReset")).found)
	confirm_ask(&ui, .Reset_Devices, "")
	defer {delete(ui.confirm.arg); delete(ui.confirm.name); delete(ui.confirm.account)}
	ui.account_ref = "account-b"
	run_confirm(&ui, nil)
	testing.expect_value(t, device_busy(profile), Device_Action.None)
	ui.account_ref = "account-a"

	job := Device_Job {
		active = true,
		generation = ui.devices.generation,
		account = profile.account,
		command = {kind = .Reset},
		status = .RUNTIME,
	}
	device_apply(&ui.devices, profile, &job)
	device_finish(&ui, profile, &job)
	testing.expect(t, profile.view.link == &link && profile.view.link.device_group_stalled)
	fresh: marmot.Device_Link_Snapshot
	job.status, job.reads, job.data.link = .PUBLISH, {.Link}, &fresh
	device_apply(&ui.devices, profile, &job)
	device_finish(&ui, profile, &job)
	testing.expect(t, profile.view.link == &fresh && !profile.view.link.device_group_stalled)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Start linking"))
	testing.expect(t, strings.contains(text, "key package couldn't be published"))
	testing.expect_value(t, device_busy(profile), Device_Action.None)
}

@(test)
devices_account_fence :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	ui.account_ref = strings.clone("account-a")
	ui.accounts[0].id_hex, ui.accounts[0].name = strings.clone("account-a"), strings.clone("A")
	append(
		&ui.accounts,
		Account_Row_Ui{id_hex = strings.clone("account-b"), name = strings.clone("B")},
	)
	ui.accounts_revision = 1
	devices_seed(&ui)
	ui.page = .Chats
	ui.selected = 0
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = strings.clone("chat-a"), title = strings.clone("Chat A")},
	)
	append(&ui.compose, "a draft")
	a := Pending_Send {
		account_ref = "account-a",
		group_id    = "chat-a",
	}
	b := Pending_Send {
		account_ref = "account-b",
		group_id    = "chat-a",
	}
	testing.expect(t, pending_in_workspace(&ui, a, "chat-a"))
	testing.expect(t, !pending_in_workspace(&ui, b, "chat-a"))
	testing.expect(t, pending_send_allowed(&ui, b))
	{
		old_jobs := account_jobs
		account_jobs = {}
		defer {delete(account_jobs); account_jobs = old_jobs; test_send_now = false}
		departing := Account_Job {
			kind    = .Wipe,
			account = ui.account_ref,
		}
		append(&account_jobs, &departing)
		test_send_now = true
		client: marmot.Client
		handle_chat(&ui, &client)
		testing.expect(t, !test_send_now)
		testing.expect_value(t, string(ui.compose[:]), "a draft")
		testing.expect_value(t, len(ui.pending), 0)
		spec := sdl.AudioSpec {
			format   = .S16,
			channels = 1,
			freq     = VOICE_RATE,
		}
		stream := sdl.CreateAudioStream(&spec, &spec)
		if testing.expect(t, stream != nil) {
			voice.stream = stream
			defer voice_cancel()
			append(&voice.samples, i16(123))
			voice_send(&ui, &client)
			testing.expect(t, voice.stream == stream)
			testing.expect_value(t, len(voice.samples), 1)
			testing.expect_value(t, len(ui.pending), 0)
		}
	}
	devices_mark_unlinked(&ui, "account-b", "B")
	testing.expect_value(t, ui.account_ref, "account-a")
	testing.expect_value(t, ui.selected, 0)
	testing.expect_value(t, string(ui.compose[:]), "a draft")
	testing.expect(t, !pending_send_allowed(&ui, b))
	finish_account_switch(&ui, "account-b", nil)
	testing.expect_value(t, ui.account_ref, "account-a")

	profile_a := ui.devices.profiles["account-a"]
	profile_a.unlink_check = true
	remaining := marmot.Account_Summary {
		account_id_hex = "account-a",
		label          = "A",
		running        = true,
	}
	accounts := marmot.Account_Summary_List {
		items = &remaining,
		len   = 1,
	}
	accounts_adopt(&ui, nil, &accounts)
	testing.expect_value(t, ui.account_ref, "account-a")
	testing.expect(t, !profile_a.unlink_check && !profile_a.revoked)

	profile_a.unlink_check = true
	remaining.running = false
	accounts_adopt(&ui, nil, &accounts)
	testing.expect_value(t, ui.account_ref, "account-a")
	testing.expect_value(t, ui.selected, 0)
	testing.expect_value(t, string(ui.compose[:]), "a draft")
	testing.expect(t, !pending_send_allowed(&ui, a))
	accounts.len = 0
	accounts_adopt(&ui, nil, &accounts)
	ui.devices.inventory_dirty = false
	blocked := device_test_frame(&ui)
	testing.expect(t, strings.contains(blocked, "Couldn't verify that this profile was unlinked."))
	testing.expect(t, !strings.contains(blocked, "Chat A"))
	testing.expect(t, !strings.contains(blocked, "a draft"))
	testing.expect(t, !nendo.element(nendo.id("DeviceWipe")).found)
	testing.expect(t, nendo.element(nendo.id("DeviceVerifyUnlink")).found)
	accounts.len, remaining.running = 1, true
	accounts_adopt(&ui, nil, &accounts)
	testing.expect(t, pending_send_allowed(&ui, a))
	testing.expect_value(t, string(ui.compose[:]), "a draft")
	profile_a.unlink_check = true
	remaining.signed_out, remaining.unlinked = true, true
	accounts_adopt(&ui, nil, &accounts)
	testing.expect_value(t, ui.account_ref, "")
	testing.expect_value(t, ui.selected, -1)
	testing.expect_value(t, len(ui.compose), 0)
	devices_present(&ui, true)
	text := device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Device unlinked"))
	testing.expect(t, strings.contains(text, "Remove from this device"))
	devices_notice_closed(&ui)
	devices_present(&ui, true)
	testing.expect(t, ui.devices.panel_account != "account-a")

	exit := Account_Job {
		account       = "account-a",
		kind          = .Wipe,
		accounts_read = true,
		accounts      = &accounts,
	}
	testing.expect(t, !account_exit_confirmed(&exit, .OK, false))
	accounts.len = 0
	testing.expect(t, account_exit_confirmed(&exit, .IO, false))
	accounts.len = 1
	remaining.label = "A"
	testing.expect_value(
		t,
		auth_unlinked_target(
			&accounts,
			.Import,
			"this device was unlinked from the account: A",
			"",
		),
		"account-a",
	)
	testing.expect_value(
		t,
		auth_unlinked_target(
			&accounts,
			.Bunker,
			"this device was unlinked from the account: A",
			"different",
		),
		"",
	)
}

@(test)
devices_sign_in_review :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	profile := device_current(&ui)
	profile.known = DEVICE_READS
	sign_in := marmot.Unrecognized_Sign_In {
		slot_id_hex        = "sign-in-slot",
		state              = .PROMPT,
		before_this_device = true,
		client             = "Fixture client",
	}
	list := marmot.Unrecognized_Sign_In_List {
		items = &sign_in,
		len   = 1,
	}
	profile.view.sign_ins = &list
	warning := marmot.Compromise_Warning_Item {
		reason      = .REJECTED_SIGN_IN,
		occurred_at = 100,
	}
	warnings := marmot.Compromise_Warning_Item_List {
		items = &warning,
		len   = 1,
	}
	profile.view.warning = &warnings
	defer {profile.view.sign_ins = nil; profile.view.warning = nil}
	ui.page = .Chats
	for _ in 0 ..< 3 {device_test_frame(&ui)}
	button := nendo.element(nendo.id("DeviceAttentionBanner"))
	if !testing.expect(t, button.found) {return}
	r := button.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	testing.expect(t, handle_devices_banner(&ui, nil))
	forced_release = false
	testing.expect_value(t, ui.settings_anchor, "DevicesWarning")
	text := device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Someone may have your private key"))
	testing.expect(t, strings.contains(text, "A sign-in was marked as not you"))
	roster := nendo.element(nendo.id("DevicesRoster"))
	review := nendo.element(nendo.id("DevicesSignIns"))
	testing.expect(
		t,
		roster.found && review.found && review.rect.y >= roster.rect.y + roster.rect.height,
	)
	testing.expect(t, device_can_start_fresh(profile))
	command := Device_Command {
		kind = .Answer_Sign_In,
		slot = "sign-in-slot",
	}
	testing.expect(t, device_command_current(profile, command))
	sign_in.state = .NOT_NOW
	testing.expect(t, !device_command_current(profile, command))
	testing.expect(t, !device_can_start_fresh(profile))
	command.response = .REJECT
	testing.expect(t, device_command_current(profile, command))
	device_test_frame(&ui)
	testing.expect(t, !nendo.element(nendo.id("SignInRecognize0")).found)
	button = nendo.element(nendo.id("DeviceSignIn", 0))
	if !testing.expect(t, button.found) {return}
	r = button.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	testing.expect(t, handle_devices(&ui, nil))
	forced_release = false
	device_test_frame(&ui)
	button = nendo.element(nendo.id("SignInRecognize0"))
	if !testing.expect(t, button.found) {return}
	defer {
		sign_in_reviews_drop(&ui.prefs, profile.account)
		delete(ui.prefs.sign_ins_recognized)
	}
	r = button.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	testing.expect(t, handle_devices(&ui, nil))
	forced_release = false
	device_test_frame(&ui)
	testing.expect(t, !nendo.element(nendo.id("SignInRecognize0")).found)
	testing.expect(t, nendo.element(nendo.id("SignInReject0")).found)
	testing.expect(t, ui.devices.panel == .None && profile.queued.kind == .None)
	sign_in.appeared_at += 1
	device_test_frame(&ui)
	testing.expect(t, !nendo.element(nendo.id("SignInReject0")).found)
	button = nendo.element(nendo.id("DeviceSignIn", 0))
	if !testing.expect(t, button.found) {return}
	r = button.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	testing.expect(t, handle_devices(&ui, nil))
	forced_release = false
	device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("SignInRecognize0")).found)
	button = nendo.element(nendo.id("SignInLink0"))
	if !testing.expect(t, button.found) {return}
	r = button.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	testing.expect(t, handle_devices(&ui, nil))
	forced_release = false
	testing.expect_value(t, ui.devices.panel, Device_Panel.Add)
	testing.expect_value(t, ui.devices.panel_slot, "sign-in-slot")
	prompts := [?]marmot.Device_Link_Prompt {
		{prompt_id = "other", slot_id_hex = "other-slot", requested_at = 2},
		{prompt_id = "selected", slot_id_hex = "sign-in-slot", requested_at = 1},
	}
	link := marmot.Device_Link_Snapshot {
		prompts     = raw_data(prompts[:]),
		prompts_len = 1,
	}
	profile.view.link = &link
	defer profile.view.link = nil
	profile.dirty -= {.Link}
	devices_present(&ui, true)
	testing.expect_value(t, ui.devices.panel, Device_Panel.Add)
	link.prompts_len = 2
	devices_present(&ui, true)
	testing.expect_value(t, ui.devices.panel, Device_Panel.Approve)
	testing.expect_value(t, ui.devices.panel_prompt, "selected")
	sign_in.state = .LINKED_ELSEWHERE
	testing.expect(t, !device_command_current(profile, command))
	command.response = .DISMISS
	testing.expect(t, device_command_current(profile, command))
}

@(test)
devices_chat_activation :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	defer {delete(ui.chats); delete(ui.confirm.account); delete(ui.confirm.arg)
		delete(ui.confirm.name)
		confirm_shown = .None}
	defer activation_stop(&ui)
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "older-dm", title = "Older DM", conversation_kind = .DIRECT},
	)
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "new-dm", title = "New DM", conversation_kind = .DIRECT},
	)
	ui.page, ui.selected, ui.show_members, ui.info_tab = .Chats, 0, true, .Settings
	activation_refresh(&ui)
	a := &ui.activation
	device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("InfoLinkedDevicesProgress")).found)
	read := Activation_Read {
		account     = "account-a",
		group       = "older-dm",
		revision    = a.revision,
		eligibility = .ALREADY_ENABLED,
		status      = .RUNTIME,
	}
	a.dirty = false
	activation_apply_read(&ui, &read)
	device_test_frame(&ui)
	retry := nendo.element(nendo.id("RetryAccountDevices"))
	if !testing.expect(t, retry.found) {return}
	nendo.set_pointer(
		{retry.rect.x + retry.rect.width / 2, retry.rect.y + retry.rect.height / 2},
		.Up,
	)
	forced_release = true
	handle_members(&ui, nil)
	forced_release = false
	device_test_frame(&ui)
	testing.expect(t, nendo.element(nendo.id("InfoLinkedDevicesProgress")).found)
	a.dirty = false
	read.status = .OK
	read.eligibility = .LEGACY_GROUP
	activation_apply_read(&ui, &read)
	testing.expect(
		t,
		strings.contains(device_test_frame(&ui), "This chat doesn't support linked devices."),
	)
	testing.expect(t, !nendo.element(nendo.id("EnableAccountDevices")).found)
	read.eligibility = .ALREADY_ENABLED
	a.reread_refusal = true
	activation_apply_read(&ui, &read)
	testing.expect(
		t,
		strings.contains(device_test_frame(&ui), "Linked devices are turned on for this chat."),
	)
	testing.expect(t, !nendo.element(nendo.id("EnableAccountDevices")).found)
	read.eligibility = .ELIGIBLE
	activation_apply_read(&ui, &read)
	testing.expect_value(t, a.notice, "")
	device_test_frame(&ui)
	button := nendo.element(nendo.id("EnableAccountDevices"))
	if !testing.expect(t, button.found) {return}
	r := button.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	handle_members(&ui, nil)
	forced_release = false
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.Enable_Account_Devices)
	first := ui.confirm
	testing.expect(t, activation_can_submit(&ui, first))
	ui.selected = 1
	_, accepted := activation_prepare(&ui, first)
	testing.expect(t, !accepted)
	activation_refresh(&ui)
	activation_apply_read(&ui, &read)
	testing.expect(t, !a.known)
	ui.selected = 0
	activation_refresh(&ui)
	read.revision = a.revision
	activation_apply_read(&ui, &read)
	apply := proc(
		ui: ^Ui_State,
		status: marmot.Status,
		disposition: marmot.Send_Accept_Disposition = .PUBLISHED,
		baseline: map[string]bool = nil,
	) {
		a := &ui.activation
		key := Activation_Key{strings.clone(a.key.account), strings.clone(a.key.group)}
		if key not_in a.pending {a.pending[key] = {
				key      = key,
				ticket   = 1,
				revision = a.revision,
			}} else {delete(key.account); delete(key.group)}
		activation_complete(
			ui,
			nil,
			{
				account = strings.clone(a.key.account),
				group = strings.clone(a.key.group),
				ticket = 1,
				activation = {status = status, disposition = disposition, baseline = baseline},
			},
		)
	}
	apply(&ui, .GROUP_CATCHING_UP)
	activation_drain(&ui, nil)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	key := a.key
	if !testing.expect(t, key in a.pending) {return}
	text := device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Waiting for this chat to finish catching up"))
	testing.expect(t, nendo.element(nendo.id("InfoLinkedDevicesProgress")).found)
	cancel_wait := nendo.element(nendo.id("CancelAccountDevicesWait"))
	if !testing.expect(t, cancel_wait.found) {return}
	r = cancel_wait.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	handle_members(&ui, nil)
	forced_release = false
	testing.expect(t, key not_in a.pending)

	apply(&ui, .GROUP_CATCHING_UP)
	activation_live(&ui, {account = "another-account", activation_signal = true})
	activation_live(&ui, {account = key.account, group = "new-dm", activation_signal = true})
	testing.expect(t, !a.pending[key].retry)
	ui.selected = 1
	activation_drain(&ui, nil)
	testing.expect_value(t, len(a.pending), 0)
	ui.selected = 0
	activation_refresh(&ui)

	client, _ := temp_test_client(t)
	if client == nil {return}
	defer {
		for worker in send_threads {thread.join(worker); thread.destroy(worker)}
		delete(send_threads); send_threads = {}
		ops_stop()
		if a.read != nil {thread.join(a.read.worker); activation_drain(&ui, nil)}
	}
	apply(&ui, .GROUP_CATCHING_UP)
	recovery := marmot.Runtime_Event {
		tag = .Recovery_Status_Changed,
	}
	recovery.body.account.account = "account-a"
	live: Live
	defer delete(live.dirty_groups)
	testing.expect(t, queue_live_event(&live, &recovery))
	drain_live(&live, &ui, nil)
	activation_drain(&ui, client)
	activation_drain(&ui, client)
	if !testing.expect_value(t, len(send_threads), 1) {return}
	thread.join(send_threads[0])
	if !testing.expect_value(t, len(ops_done), 1) {return}
	testing.expect_value(t, ops_done[0].group, "older-dm")
	testing.expect_value(t, ops_done[0].account, "account-a")
	// A second refusal waits for another signal. The previous event is spent.
	activation_complete(
		&ui,
		nil,
		{
			account = strings.clone("account-a"),
			group = strings.clone("older-dm"),
			ticket = ops_done[0].ticket,
			activation = {status = .GROUP_CATCHING_UP},
		},
	)
	activation_drain(&ui, client)
	testing.expect_value(t, len(send_threads), 1)
	activation_cancel_wait(&ui)
	if a.read != nil {thread.join(a.read.worker); activation_drain(&ui, nil)}
	read.revision = a.revision

	apply(&ui, .GROUP_COMMIT_UNDELIVERED)
	activation_drain(&ui, nil)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.Activation_Undelivered)
	for _ in 0 ..< 3 {device_test_frame(&ui)}
	cancel := nendo.element(nendo.id("ConfirmCancel"))
	if !testing.expect(t, cancel.found) {return}
	r = cancel.rect
	nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
	forced_release = true
	handle_confirm(&ui, nil)
	forced_release = false
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	apply(&ui, .GROUP_COMMIT_UNDELIVERED)
	activation_drain(&ui, nil)
	status, ok := activation_prepare(&ui, ui.confirm)
	testing.expect(t, ok)
	testing.expect_value(t, status, marmot.Status.GROUP_COMMIT_UNDELIVERED)
	confirm_close(&ui)
	apply(&ui, .GROUP_COMMIT_UNDELIVERED)
	activation_drain(&ui, nil)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	testing.expect(t, strings.contains(a.notice, "Couldn't turn on linked devices"))
	apply(&ui, .ACCOUNT_DEVICES_ACTIVATION_REFUSED)
	read.eligibility = .MEMBERS_NEED_UPDATE
	activation_apply_read(&ui, &read)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "has reported support for linked devices"))
	testing.expect(t, strings.contains(text, "If everyone's app is up to date"))
	testing.expect(t, !nendo.element(nendo.id("EnableAccountDevices")).found)
	for verdict in ([?]marmot.Account_Devices_Activation{.ELIGIBLE, .ALREADY_ENABLED}) {
		key := Activation_Key{strings.clone(a.key.account), strings.clone(a.key.group)}
		a.pending[key] = {
			key      = key,
			ticket   = 1,
			revision = a.revision,
		}
		baseline := make(map[string]bool)
		baseline[strings.clone("older-failure")] = true
		activation_live(&ui, {group = key.group, account = key.account, activation_signal = true})
		apply(&ui, .OK, .ACCEPTED_PENDING, baseline)
		testing.expect_value(t, a.pending[key].phase, Activation_Phase.Settling)
		text := device_test_frame(&ui)
		testing.expect(t, strings.contains(text, "Checking whether linked devices are on"))
		a.dirty = false
		read.status = .RUNTIME
		activation_apply_read(&ui, &read)
		device_test_frame(&ui)
		testing.expect(t, nendo.element(nendo.id("RetryAccountDevices")).found)
		testing.expect(t, !nendo.element(nendo.id("EnableAccountDevices")).found)
		read.status = .OK
		read.ticket, read.eligibility = 1, .ELIGIBLE
		read.failures = make(map[string]bool, context.temp_allocator)
		read.failures["older-failure"] = true
		activation_apply_read(&ui, &read)
		if !testing.expect(
			t,
			key in a.pending,
			"an older refusal cannot clear this attempt",
		) {return}
		if verdict == .ELIGIBLE {read.failures["current-failure"] = true}
		read.ticket, read.eligibility = 1, verdict
		activation_apply_read(&ui, &read)
		testing.expect_value(t, len(a.pending), 0)
		want := verdict == .ELIGIBLE ? "weren't turned on" : "are turned on"
		testing.expect(t, strings.contains(a.notice, want))
	}

	ui.chats[0].title = "Studio chat"
	ui.chats[0].conversation_kind = .GROUP
	ui.nicknames = make(map[string]string)
	ui.nicknames["9842bc97"] = "Casey"
	ui.nicknames["be821f72"] = "Morgan"
	defer delete(ui.nicknames)
	blockers := [?]marmot.Account_Devices_Blocker {
		{"9842bc97", .NEEDS_UPDATE},
		{"be821f72", .NEEDS_REPLACEMENT},
		{"account-a", .DEVICE_LIMIT_EXCEEDED},
	}
	report := marmot.Account_Devices_Readiness {
		activation            = .MEMBERS_NEED_UPDATE,
		blocking_accounts     = raw_data(blockers[:]),
		blocking_accounts_len = len(blockers),
	}
	a.dirty = false
	read.eligibility, read.report = report.activation, &report
	activation_apply_read(&ui, &read)
	defer a.report = nil // The test report lives on the stack, not in marmot-c.
	text = device_test_frame(&ui)
	for line in ([?]string{"Members to check", "Casey A device hasn't reported support.", "Morgan A device needs to be replaced.", "You This member has too many devices in this chat."}) {
		testing.expect(t, strings.contains(text, line), line)
	}
	testing.expect(t, !nendo.element(nendo.id("EnableAccountDevices")).found)
	activation_live(&ui, {group = "older-dm", account = "account-a", activation_signal = true})
	text = device_test_frame(&ui)
	testing.expect(t, !strings.contains(text, "Members to check"))
	testing.expect(t, nendo.element(nendo.id("InfoLinkedDevicesProgress")).found)
	a.read, a.dirty = &read, false
	text = device_test_frame(&ui)
	testing.expect(t, !strings.contains(text, "Members to check"))
	testing.expect(t, nendo.element(nendo.id("InfoLinkedDevicesProgress")).found)
	a.read = nil

	ui.selected = 1
	text = device_test_frame(&ui)
	testing.expect(t, !strings.contains(text, "Members to check"))
}

@(test)
devices_chat_sync :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	account :: "abcdef0000000000000000000000000000000000000000000000000000000000"
	ui.account_ref = account
	devices_select(&ui)
	ui.page, ui.selected = .Chats, 0
	append(&ui.chats, Chat_Row_Ui{group_id = "test-group", title = "Synced chat"})
	defer {
		for msg in ui.messages {message_free(msg)}
		delete(ui.messages); delete(ui.chats); delete(ui.pending); delete(ui.hidden)
		delete(ui.messages_account); delete(ui.messages_group)
		messages_collect()
	}
	profile := device_current(&ui)
	entry := marmot.Chat_History_Import {
		group_id_hex = "test-group",
	}
	imports := marmot.Chat_History_Import_List {
		items = &entry,
		len   = 1,
	}
	profile.view.history_by_group = device_history_index(&imports)
	text := device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Bringing earlier messages from your other device"))
	entry.state.body.receiving.retrying = true
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Still trying to bring earlier messages"))
	entry.state.tag = .IMPORTED
	text = device_test_frame(&ui)
	testing.expect(t, !strings.contains(text, "bring earlier messages"))

	append(
		&ui.pending,
		Pending_Send{body = "Same text", group_id = "test-group", account_ref = account},
	)
	legacy := marmot.History_Import_Source {
		device_slot_id_hex = "source",
		device_label       = "Old name",
	}
	provenance: marmot.History_Import_Provenance
	provenance.body.device.device_slot_id_hex = "source"
	backup := marmot.History_Import_Provenance {
		tag = .BACKUP,
	}
	change := marmot.Group_System_Event {
		text = "A member joined",
	}
	thread := marmot.Timeline_Thread_Ref {
		root_message_id_hex   = "thread-root",
		parent_message_id_hex = "thread-root",
	}
	rows := [?]marmot.Timeline_Message_Record {
		{
			kind = 9,
			message_id_hex = "imported",
			direction = "received",
			sender = "ABCDEF0000000000000000000000000000000000000000000000000000000000",
			plaintext = "Same text",
			imported_from = &legacy,
			history_import_provenance = &provenance,
			timeline_at = 1000,
		},
		{kind = 1210, message_id_hex = "sys", group_system = &change, timeline_at = 1001},
		{
			kind = 9,
			message_id_hex = "hidden",
			direction = "received",
			plaintext = "hidden",
			timeline_at = 1002,
		},
		{
			kind = KIND_THREAD,
			message_id_hex = "thread",
			direction = "received",
			plaintext = "off-route",
			thread = &thread,
			history_import_provenance = &backup,
			timeline_at = 1003,
		},
		{
			kind = 9,
			message_id_hex = "local-in-flight",
			direction = "sent",
			plaintext = "Same text",
			timeline_at = 1004,
		},
		{
			kind = 9,
			message_id_hex = "live",
			direction = "sent",
			plaintext = "Confirmed by recipient",
			recipient_confirmed = true,
			timeline_at = 1005,
		},
	}
	ui.hidden["hidden"] = true
	page := marmot.Timeline_Page {
		messages     = raw_data(rows[:]),
		messages_len = len(rows),
	}
	timeline_apply(nil, &ui, &page)
	if !testing.expect_value(t, len(ui.messages), 4) {return}
	testing.expect(t, ui.messages[0].mine)
	testing.expect_value(t, ui.messages[0].delivery, marmot.Delivery_State.NOT_APPLICABLE)
	testing.expect_value(t, ui.messages[3].id, "live")
	testing.expect_value(t, ui.messages[3].delivery, marmot.Delivery_State.DELIVERED)
	testing.expect_value(t, len(ui.pending), 1)
	legacy.device_label = "Changed in native storage"
	text = device_test_frame(&ui)
	testing.expect(t, !strings.contains(text, "off-route"))
	testing.expect_value(t, strings.count(text, "Messages above were"), 1)
	testing.expect(t, strings.contains(text, "Messages above were imported from Old name"))
	marker := nendo.id("HistoryImportDivider", nendo.id("test-group:live").id)
	testing.expect(t, nendo.element(marker).found)
	live_row := nendo.id("MsgRow", 3)
	row := nendo.element(live_row)
	if !testing.expect(t, row.found) {return}
	baseline := row.rect.y
	roster := marmot.Linked_Device {
		slot_id_hex = "source",
		label       = "Renamed device",
	}
	listed := marmot.Linked_Device_List {
		items = &roster,
		len   = 1,
	}
	profile.known += {.Roster}
	profile.view.roster_labels = device_roster_labels(&listed)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Messages above were imported from Renamed device"))
	row = nendo.element(live_row)
	if testing.expect(t, row.found) {testing.expect_value(t, row.rect.y, baseline)}
	clear(&profile.view.roster_labels)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Messages above were imported from another device"))
	rows[0].history_import_provenance = &backup
	rows[5].invalidation_status = "local_publish_failed"
	timeline_apply(nil, &ui, &page)
	text = device_test_frame(&ui)
	testing.expect(t, strings.contains(text, "Messages above were restored from a backup"))
	testing.expect_value(t, ui.messages[3].delivery, marmot.Delivery_State.FAILED)
}

@(test)
impact_frames_on_live_changes :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	ui: Ui_State
	memory: []u8
	old := device_test_ui(&ui, &memory)
	defer device_test_finish(&ui, memory, old)
	ui.prefs.motion_override = true
	defer {
		for msg in ui.messages {message_free(msg)}
		messages_collect()
		delete(ui.messages); delete(ui.messages_group); delete(ui.messages_account)
		delete(ui.chats)
		for &p in ui.pending {free_pending(&p)}
		delete(ui.pending); delete(ui.client_status)
	}

	me :: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	me_npub := hex_npub(me)
	defer delete(me_npub)
	mention := strings.clone_to_cstring(me_npub, context.temp_allocator)
	ui.page, ui.selected, ui.account_ref = .Chats, 0, me
	devices_select(&ui)
	append(&ui.chats, Chat_Row_Ui{group_id = "group", title = "Fixture"})
	added := marmot.Group_System_Event {
		system_type = "member_added",
		text        = "New member",
	}
	removed := marmot.Group_System_Event {
		system_type = "member_removed",
		text        = "Member removed",
	}
	renamed := marmot.Group_System_Event {
		system_type = "group_renamed",
		name        = "New name",
	}
	rows := [?]marmot.Timeline_Message_Record {
		{kind = 9, message_id_hex = "old-mention", plaintext = mention, timeline_at = 1},
		{kind = 1210, message_id_hex = "old-member", group_system = &added, timeline_at = 2},
		{kind = 9, message_id_hex = "new-message", plaintext = "Hello", timeline_at = 3},
		{kind = 9, message_id_hex = "new-mention", plaintext = mention, timeline_at = 4},
		{kind = 1210, message_id_hex = "new-member", group_system = &added, timeline_at = 5},
		{kind = 1210, message_id_hex = "removed-member", group_system = &removed, timeline_at = 6},
		{kind = 1210, message_id_hex = "renamed", group_system = &renamed, timeline_at = 7},
	}
	page := marmot.Timeline_Page {
		messages     = raw_data(rows[:]),
		messages_len = 2,
	}
	timeline_apply(nil, &ui, &page, cached = true)
	page.messages_len = len(rows)
	timeline_apply(nil, &ui, &page, live_at = time.tick_now())
	if !testing.expect_value(t, len(ui.messages), len(rows)) {return}

	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		frame_deadline = rl.GetTime() + 1
		banner_tick(ui)
		commands := build_layout(ui, 0)
		rl.BeginDrawing()
		render_nendo(commands)
		rl.EndDrawing()
		return commands
	}
	ink :: proc(
		commands: []nendo.Render_Command,
		id: nendo.Id,
		kind: nendo.Command_Kind,
	) -> nendo.Color {
		rect := nendo.element(id).rect
		for cmd in commands {
			if cmd.kind != kind {continue}
			if kind == .Border ? cmd.rect != rect : cmd.id != id.id {continue}
			return kind == .Border ? cmd.border.color : cmd.rectangle.color
		}
		return {}
	}
	commands := frame(&ui)
	for id in ([]nendo.Id{nendo.id("MsgRow", 0), nendo.id("MsgRow", 2)}) {
		testing.expect(t, nendo.element(id).found)
		testing.expect_value(t, ink(commands, id, .Border), nendo.Color{})
	}
	for i in ([]u32{1, 6}) {
		testing.expect_value(t, ink(commands, nendo.id("SysPill", i), .Border), FIELD_BORDER)
	}
	for i in ([]u32{4, 5}) {
		border := ink(commands, nendo.id("SysPill", i), .Border)
		testing.expect(t, border.a > 0 && border != FIELD_BORDER)
	}
	mention_id := nendo.id("MsgRow", 3)
	steady := ink(commands, mention_id, .Border)
	testing.expect(t, steady.a > 0, "Reduced motion still marks new mentions")
	ui.messages[3].arrived_at = rl.GetTime() - IMPACT_MARK_SECS - 0.1
	timeline_apply(nil, &ui, &page, live_at = time.tick_now())
	testing.expect_value(t, ink(frame(&ui), mention_id, .Border), nendo.Color{})

	profile := device_current(&ui)
	if !testing.expect(t, profile != nil) {return}
	devices := [2]marmot.Linked_Device {
		{slot_id_hex = "local", is_this_device = true},
		{slot_id_hex = "remote"},
	}
	roster := marmot.Linked_Device_List {
		items = raw_data(devices[:]),
		len   = 1,
	}
	updated := marmot.Linked_Device_List {
		items = raw_data(devices[:]),
		len   = 2,
	}
	defer profile.view.roster = nil
	job := Device_Job {
		account = profile.account,
		generation = ui.devices.generation,
		incarnation = profile.incarnation,
		active = true,
		reads = {.Roster},
		data = {roster = &roster},
	}
	device_apply(&ui.devices, profile, &job)
	linked := nendo.id("DeviceLinkedToast")
	frame(&ui)
	testing.expect(t, !nendo.element(linked).found, "Reading the initial roster is not a new link")
	job.data.roster = &updated
	device_apply(&ui.devices, profile, &job)
	frame(&ui)
	testing.expect(t, nendo.element(linked).found)
	first_notice := profile.linked_at
	job.data.roster = &updated
	device_apply(&ui.devices, profile, &job)
	testing.expect_value(t, profile.linked_at, first_notice)

	append(
		&ui.pending,
		Pending_Send {
			account_ref = strings.clone(ui.account_ref),
			group_id = strings.clone("group"),
			body = strings.clone("Unsent"),
			ticket = 1,
			attempts = MAX_SEND_ATTEMPTS - 2,
		},
	)
	failed :: proc(ui: ^Ui_State) {
		append(
			&sends_done,
			Send_Done{ticket = 1, status = .TIMEOUT, err = strings.clone("Offline")},
		)
		drain_sends(ui, nil)
	}
	failed(&ui)
	testing.expect(t, ui.pending[0].queued && !ui.pending[0].failed)
	frame(&ui)
	banner := nendo.id("Banner")
	testing.expect(t, !nendo.element(banner).found)
	ui.pending[0].queued = false
	failed(&ui)
	testing.expect(t, ui.pending[0].failed)
	failure_ink := ink(frame(&ui), banner, .Rectangle)
	ui.send_failure_at = rl.GetTime() - IMPACT_MARK_SECS - 0.1
	settled := ink(frame(&ui), banner, .Rectangle)
	testing.expect(
		t,
		settled.a > 0 && failure_ink.a > settled.a,
		"The failure banner stays after the cue",
	)
}
