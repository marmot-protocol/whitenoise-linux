package main

// nendo and the UI caches are global. Run this check alone:
// tests/odin.sh app -- -tests:chat_title_overflow
import marmot "../marmot"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
composer_message_limit :: proc(t: ^testing.T) {
	at_limit := strings.repeat("日", 8000, context.temp_allocator)
	testing.expect_value(t, message_overage(at_limit), 0)
	over := fmt.tprintf("%se\u0301", at_limit)
	testing.expect_value(t, message_overage(over), 1)
	draft := fmt.tprintf("%s👩‍💻!", over)
	testing.expect_value(t, message_overage(draft), 3)

	testing.expect(t, !send_retryable(.EVENT_TOO_LARGE))
}

@(test)
pending_invite_renders_without_remote_previews :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1000, 700, "Invite preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {1000, 700})
	defer delete(memory)

	ui := Ui_State {
		page        = .Chats,
		account_ref = "self",
		row_menu    = -1,
	}
	ui.prefs.link_previews = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; delete(ui.chats); delete(ui.messages); delete(ui.thread_stack)
		wrap_clear()}
	chat := Chat_Row_Ui {
		group_id   = "invite",
		title      = "Invitation",
		pending    = true,
		avatar_url = "https://example.invalid/avatar.png",
	}
	append(&ui.chats, chat)
	line :: "See https://example.invalid/photo.png"
	append(&ui.messages, Msg_Ui{id = "hello", group = "invite", sender = "Inviter", body = line})
	for pinned in ([]bool{false, true}) {
		if pinned {append(&ui.thread_stack, Thread_Root{id = "hello", group = chat.group_id})}
		commands := build_layout(&ui, 0)
		shown := false
		for cmd in commands {
			if cmd.kind == .Text && cmd.text.text == line {shown = true}
		}
		testing.expect(t, shown, "The invite still shows message text")
		testing.expect(t, nendo.element(nendo.id("InviteAccept")).found)
		testing.expect(t, !nendo.element(nendo.id("FilesBtn")).found)
		testing.expect(t, !nendo.element(nendo.id("ImageLink", 0)).found)
	}
}

@(test)
reinitialized_chat_keeps_readable_history :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1000, 700, "Reinitialized chat")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1000, 700})
	defer delete(memory)

	ui := Ui_State {
		page = .Chats,
		account_ref = "self",
		row_menu = -1,
		prefs = {reduce_motion = true},
	}
	g_ui, g_prefs = &ui, &ui.prefs
	job := Timeline_Work {
		account = "self",
		group   = "chat",
	}
	timeline_job = &job
	previous_ticket := send_ticket
	defer {
		g_ui, g_prefs, timeline_job, send_ticket = nil, nil, nil, previous_ticket
		for &p in ui.pending {free_pending(&p)}
		chats_replace(&ui.chats, {})
		chats_collect()
		delete(ui.pending); delete(ui.messages); delete(ui.thread_stack)
		delete(ui.compose); delete(ui.react_pending); wrap_clear()
	}
	append(&ui.compose, "Unsent draft")
	append(
		&ui.messages,
		Msg_Ui{id = "root", group = "chat", body = "Earlier message", thread_replies = 1},
		Msg_Ui{id = "reply", group = "chat", body = "Earlier reply", thread_of = "root"},
	)
	presented := marmot.Presented_Chat_Row {
		row = {group_id_hex = "chat", conversation_kind = .GROUP, self_membership = .MEMBER},
		presentation = {title = {tag = .Literal, body = {literal = "Test chat"}}},
	}
	rows := marmot.Presented_Chat_List {
		rows     = &presented,
		rows_len = 1,
	}
	snapshot := Chat_List_Work {
		rows           = &rows,
		notes_complete = true,
		account        = "self",
	}
	append(&ui.chats, row_to_ui(nil, &presented, ui.account_ref))
	for in_thread in ([]bool{false, true}) {
		if in_thread {
			append(&ui.thread_stack, Thread_Root{id = "root", group = "chat"})
			ui.thread_placement = .Ready
		}
		for state in ([]marmot.Group_Lifecycle_State{.STABLE, .REINITIALIZED}) {
			active := state == .STABLE
			presented.row.lifecycle_state = state
			chat_list_apply(&ui, &snapshot)
			build_layout(&ui, 0)
			testing.expect(
				t,
				nendo.element(nendo.id("MsgRow", 0)).found,
				"The root stays readable",
			)
			testing.expect_value(t, nendo.element(nendo.id("MsgRow", 1)).found, in_thread)
			testing.expect_value(t, nendo.element(nendo.id("Composer")).found, active)
			testing.expect_value(t, nendo.element(nendo.id("ReinitializedCompose")).found, !active)
			if !active {
				testing.expect(t, !ui.poll_open && !ui.mention_active && ui.focus == .Compose)
				send_composer(&ui, nil)
				message_op(&ui, nil, .React, "root", "👍", "chat")
				testing.expect_value(t, len(ui.react_pending), 0)
			} else if in_thread {
				ui.mention_active = true
			} else {
				ui.poll_open, ui.focus = true, .PollQ
			}
			queue_send(&ui, nil, "Shortcut send")
			testing.expect_value(t, len(ui.pending), active ? 1 : 0)
			testing.expect_value(t, string(ui.compose[:]), "Unsent draft")
			for &p in ui.pending {free_pending(&p)}
			clear(&ui.pending)
		}
	}
}

@(test)
bare_profile_reference_respects_link_preview_opt_in :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1000, 700, "Profile reference")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1000, 700})
	defer delete(memory)

	ui := Ui_State {
		page        = .Chats,
		account_ref = "self",
		row_menu    = -1,
	}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; delete(ui.chats); delete(ui.messages); wrap_clear()}
	append(&ui.chats, Chat_Row_Ui{group_id = "accepted", accepted = true})
	npub := hex_npub(strings.repeat("aa", 32, context.temp_allocator))
	defer delete(npub)
	append(&ui.messages, Msg_Ui{id = "hello", group = "accepted", sender = "Contact", body = npub})
	build_layout(&ui, 0)
	testing.expect(t, !nendo.element(nendo.id("ProfileCard", 0)).found)
	testing.expect(
		t,
		nendo.element(nendo.id("SegMention", 0)).found,
		"Keep profile navigation available",
	)
}

// Run alone because nendo and SDL state are global.
@(test)
group_settings_permissions :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1200, 1000, "Group settings permissions")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {1200, 1000})
	defer delete(memory)
	ui := Ui_State {
		show_members        = true,
		info_tab            = .Settings,
		row_menu            = -1,
		member_menu         = -1,
		member_nick         = -1,
		selected_contact    = -1,
		group_desc          = "Shared description",
		group_retention     = 7776000,
		group_relays_status = .Ready,
	}
	ui.prefs.rail_w = RAIL_W_MIN
	ui.prefs.reduce_motion = true
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "test", title = "Shared group", conversation_kind = .GROUP},
	)
	append(
		&ui.members,
		Member_Ui{name = "Self", is_self = true},
		Member_Ui{name = "Hazel", is_admin = true},
	)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		delete(ui.accounts); delete(ui.chats); delete(ui.members)
		delete(ui.compose); delete(ui.mention_cands); delete(ui.rename_input)
		delete(ui.client_status); delete(ui.confirm.arg); delete(ui.confirm.name)
		confirm_shown = .None
	}
	ui.info_tab = .Members
	ed_set(&ui, &ui.rename_input, "Previous group")
	open_group_info(&ui, nil, .Settings)
	testing.expect_value(t, string(ui.rename_input[:]), "Shared group")
	ed_set(&ui, &ui.rename_input, "Unpublished rename")
	open_group_info(&ui, nil, .Settings)
	testing.expect_value(t, string(ui.rename_input[:]), "Unpublished rename")
	open_group_info(&ui, nil, .Members)
	ui.chats[0].title = "Updated group"
	open_group_info(&ui, nil, .Settings)
	testing.expect_value(t, string(ui.rename_input[:]), "Updated group")
	contains_text :: proc(commands: []nendo.Render_Command, text: string, exact := false) -> bool {
		for cmd in commands {
			if cmd.kind != .Text {continue}
			if exact ? cmd.text.text == text : strings.contains(cmd.text.text, text) {return true}
		}
		return false
	}
	invite_note :: "Only admins can invite people."
	rename_note :: "Only admins can change this name."
	timer_note :: "Only admins can change the timer."
	checking :: "Checking your group role…"
	unavailable :: "Your group role is unavailable."
	current_timer := retention_text(ui.group_retention)

	// Include demotion with stale editor/menu state.
	for admin, i in ([]bool{false, true, false}) {
		ui.members[0].is_admin = admin
		ui.desc_editing, ui.gpic_menu_open = i == 2, i == 2
		for _ in 0 ..< 3 {build_layout(&ui, 0)}
		commands := build_layout(&ui, 0)
		for id in ([]string{"RenameBox", "RenameBtn", "HeroPicBtn", "DescEditBtn", "RetentionRow", "RetChip2"}) {
			testing.expect(t, nendo.element(nendo.id(id)).found == admin, id)
		}
		for id in ([]string{"DescBox", "DescSave", "GpicMenu"}) {
			testing.expect(t, !nendo.element(nendo.id(id)).found, id)
		}
		testing.expect(t, nendo.element(nendo.id("InfoTimerCard")).found)
		testing.expect(t, contains_text(commands, ui.group_desc))
		testing.expect_value(t, contains_text(commands, rename_note), !admin)
		testing.expect_value(t, contains_text(commands, timer_note), !admin)
		testing.expect_value(t, contains_text(commands, current_timer), !admin)
		testing.expect_value(
			t,
			contains_text(commands, "Everyone in the group sees the new name."),
			admin,
		)
		ui.info_tab = .Members
		commands = build_layout(&ui, 0)
		testing.expect_value(t, nendo.element(nendo.id("InviteBtn")).found, admin)
		testing.expect_value(t, contains_text(commands, invite_note), !admin)
		testing.expect(t, contains_text(commands, "YOU", exact = true))
		testing.expect(t, contains_text(commands, "Admin", exact = true))
		ui.info_tab = .Settings
	}

	ui.desc_editing, ui.gpic_menu_open = false, false
	job := Members_Work {
		account = "offline-fixture",
		group   = "test",
	}
	previous_job := members_job
	defer {members_job = previous_job}
	for loading in ([]bool{true, false}) {
		// Cached membership is still useful for the roster but can't grant actions.
		ui.members[0].is_admin = loading
		ui.group_relays_status = loading ? .Loading : .Failed
		members_job = loading ? &job : nil
		for tab in Info_Tab {
			ui.info_tab = tab
			commands := build_layout(&ui, 0)
			testing.expect_value(t, contains_text(commands, checking), loading)
			testing.expect_value(t, contains_text(commands, unavailable), !loading)
			testing.expect_value(t, contains_text(commands, current_timer), tab == .Settings)
			for note in ([]string{invite_note, rename_note, timer_note}) {
				testing.expect(t, !contains_text(commands, note), note)
			}
			for id in ([]string{"InviteBtn", "RenameBtn", "RetentionRow"}) {
				testing.expect(t, !nendo.element(nendo.id(id)).found, id)
			}
		}
	}

	ui.info_tab = .Settings
	ui.group_relays_status = .Ready
	ui.members[0].is_admin = true
	confirm_ask(&ui, .Retention, "test", "1 day", 86400)
	ui.group_relays_status = .Failed
	ticket := op_ticket
	run_confirm(&ui, nil)
	testing.expect_value(t, ui.group_retention, u64(7776000))
	testing.expect_value(t, op_ticket, ticket)

	ui.group_relays_status = .Ready
	ui.members[0].is_self = false
	testing.expect(t, contains_text(build_layout(&ui, 0), unavailable))

	ui.chats[0].conversation_kind = .DIRECT
	ui.info_tab = .Members
	ui.members[0].is_self = true
	commands := build_layout(&ui, 0)
	for note in ([]string{invite_note, rename_note, timer_note, checking, unavailable}) {
		testing.expect(t, !contains_text(commands, note), note)
	}
	testing.expect(t, !nendo.element(nendo.id("InfoNameCard")).found)
	testing.expect(t, !nendo.element(nendo.id("InfoInviteCard")).found)
	testing.expect(t, contains_text(commands, current_timer))
	column := nendo.element(nendo.id("InfoColumn"))
	timer := nendo.element(nendo.id("InfoTimerCard"))
	testing.expect(
		t,
		column.found &&
		timer.found &&
		timer.rect.x == column.rect.x &&
		timer.rect.width == column.rect.width &&
		timer.rect.y > column.rect.y &&
		timer.rect.y + timer.rect.height <= column.rect.y + column.rect.height,
		"DM timer must stay inside the info column",
	)
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:thread_reply_count_layout
@(test)
thread_reply_count_layout :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(600, 400, "Thread reply counts")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {600, 400})
	defer delete(memory)
	ui: Ui_State
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	append(&ui.messages, Msg_Ui{id = "parent", sender = "Parent", thread_replies = 1})
	append(
		&ui.messages,
		Msg_Ui{id = "child", sender = "Child", thread_of = "parent", thread_replies = 2},
	)
	defer {g_ui, g_prefs = nil, nil; delete(ui.messages); delete(ui.thread_stack)}
	for root in ([]string{"", "parent", "child", "parent", ""}) {
		clear(&ui.thread_stack)
		if root != "" {append(&ui.thread_stack, Thread_Root{id = root})}
		nendo.begin()
		if nendo.box(nendo.id("ThreadCountTest"))(
		{direction = .Column, width = nendo.fixed(600)},
		) {
			if root != "" {thread_root_plate(&ui, false)}
			for msg, i in ui.messages {
				if msg.id != root {message_row(u32(i), msg)}
			}
		}
		nendo.end(0)
		for msg, i in ui.messages {
			testing.expect_value(
				t,
				nendo.element(nendo.id("MsgThreadChip", u32(i))).found,
				msg.id != root,
			)
			testing.expect_value(t, msg.thread_replies, i + 1)
		}
	}
}

@(test)
chat_title_overflow :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(987, 1382, "Layout regression")
	defer rl.CloseWindow()
	UI_ZOOM = 1.875
	UI_SCALE = UI_ZOOM
	init_fonts()
	memory := make([]u8, int(nendo.min_memory_size()))
	defer delete(memory)
	previous := nendo.current_context()
	defer nendo.set_context(previous)
	nendo.init(memory, {400, 700}, {})
	nendo.set_measure_text(measure_text, nil)

	ui := Ui_State {
		row_menu         = -1,
		member_menu      = -1,
		selected_contact = -1,
	}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; set_locale("en")}
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	defer delete(ui.accounts)
	ui.prefs.rail_w = RAIL_W_MIN
	append(
		&ui.chats,
		Chat_Row_Ui {
			group_id = "test",
			title = "01e88b174112addb56b562777c32c5f",
			conversation_kind = .GROUP,
		},
	)
	defer delete(ui.chats)
	append(
		&ui.messages,
		Msg_Ui {
			sender = "Alice",
			body = "This is a longer message with several words to exercise wrapping in a narrow window.",
		},
	)
	append(
		&ui.messages,
		Msg_Ui {
			sender = "Another participant",
			body = "A short reply",
			reply_from = "Alice",
			reply_text = ui.messages[0].body,
		},
	)
	append(&ui.messages, Msg_Ui{system = true, body = "Disappearing timer changed", at = "12:00"})
	defer delete(ui.messages)
	Search_Step :: enum {
		Closed,
		Opening,
		Closing,
		Reduced_Motion,
	}
	for locale in ([]string{"en", "it", "de", "ja", "ko", "fi"}) {
		set_locale(locale)
		for width in ([]f32{526.4, 340, 400, 700}) {
			rl.SetWindowSize(i32(width * UI_ZOOM), 1382)
			nendo.set_dimensions({width, 700})
			phone := width < PHONE_W
			anim_snap_all()
			collapsed, expanded: f32
			for step in Search_Step {
				ui.search_open = step == .Opening || step == .Reduced_Motion
				ui.prefs.reduce_motion = step == .Reduced_Motion
				frames := !phone && (step == .Opening || step == .Closing) ? 6 : 1
				first, last: f32
				for frame in 0 ..< frames {
					anim_tick(0.02)
					commands := build_layout(&ui, 0)
					for id in ([]string{"ChatPane", "ChatHeader", "ChatHeadTitleClip", "SearchBtn", "Composer", "ChatBack", "ChatHeadMore", "FilesBtn", "BellBtn", "GroupSettingsBtn", "MembersBtn"}) {
						element := nendo.element(nendo.id(id))
						expected := true
						switch id {
						case "ChatBack", "ChatHeadMore":
							expected = phone
						case "FilesBtn", "BellBtn", "GroupSettingsBtn", "MembersBtn":
							expected = !phone
						}
						testing.expectf(
							t,
							element.found == expected,
							"%s at %.1f (%s)",
							id,
							width,
							locale,
						)
						if element.found {
							testing.expect(
								t,
								element.rect.x >= 0 &&
								element.rect.x + element.rect.width <= width + 0.01,
								id,
							)
						}
					}
					testing.expect_value(
						t,
						nendo.element(nendo.id("SearchBar")).found,
						ui.search_open,
					)
					view := nendo.element(nendo.id("ChatHeadTitleClip")).rect
					clipped := false
					for command in commands {
						if command.kind == .Scissor_Start &&
						   command.clip.x &&
						   command.rect == view {
							clipped = true
							break
						}
					}
					testing.expect(t, clipped, "title must be clipped inside the header")
					previous_width := last
					last = nendo.element(nendo.id("SearchBtn")).rect.width
					if frame == 0 {first = last}
					if frame == 5 {testing.expect_value(t, last, previous_width)}
				}
				switch step {
				case .Closed:
					collapsed = last
				case .Opening:
					if phone {
						testing.expect_value(t, last, collapsed)
					} else {
						testing.expect(
							t,
							collapsed < first && first < last,
							"active search label animates",
						)
					}
					expanded = last
				case .Closing:
					testing.expect_value(t, last, collapsed)
				case .Reduced_Motion:
					testing.expect_value(t, last, expanded)
				}
			}
		}
	}
}

// A preview too long for its row ends in an ellipsis inside the clip,
// and the fit stays put frame to frame and follows a rail resize.
// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:chat_preview_ellipsis
@(test)
chat_preview_ellipsis :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1400, 700, "Chat previews")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {1400, 700})
	defer delete(memory)
	ui := Ui_State {
		selected         = -1,
		row_menu         = -1,
		member_menu      = -1,
		selected_contact = -1,
	}
	ui.prefs.rail_w = RAIL_W_MIN
	ui.prefs.reduce_motion = true
	account :: "1111111111111111111111111111111111111111111111111111111111111111"
	ui.account_ref = account
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	long_word :=
		"Pneumonoultramicroscopicsilicovolcanoconiosis" +
		"Pneumonoultramicroscopicsilicovolcanoconiosis"
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "a", title = "New group", preview = long_word, tick = .DELIVERED},
		Chat_Row_Ui {
			group_id = "b",
			title = "New group",
			preview = "日本語の長いメッセージを送ります。マーモットは山に住んでいます。山の上で会いましょう。お弁当と水を忘れないでください。",
		},
		Chat_Row_Ui {
			group_id = "c",
			title = "Hikers",
			preview = "Are you still coming to the marmot meetup tonight? Bring snacks 🧀 and water 🥾",
			tick = .PENDING,
		},
	)
	media_start := len(ui.chats)
	for fixture in ([2]struct {
			title, caption: cstring,
			kind:           Chat_Attachment_Kind,
		}{{"Image chat", "Look at this", .Photo}, {"Video chat", nil, .Video}}) {
		last := marmot.Chat_List_Message_Preview {
			kind                = 9,
			plaintext           = fixture.caption,
			sender              = account,
			has_attachment_kind = true,
			attachment_kind     = i32(fixture.kind),
			attachment_count    = 1,
			delivery_state      = .DELIVERED,
		}
		row := marmot.Presented_Chat_Row {
			row = {group_id_hex = fixture.title, last_message = &last},
			presentation = {title = {tag = .Literal, body = {literal = fixture.title}}},
		}
		append(&ui.chats, row_to_ui(nil, &row, ui.account_ref))
	}
	media_end := len(ui.chats)
	token := strings.trim_prefix(TEST_PRIMAL, "https://primal.net/e/")
	short_event := fmt.tprintf("Look at nostr:%s today", token)
	ordinary_url := fmt.tprintf("https://example.com/%s", token)
	relay := fmt.tprintf(
		"wss://relay.example/%s",
		strings.repeat("r", 120, context.temp_allocator),
	)
	payload := make([]u8, 36 + len(relay), context.temp_allocator)
	payload[1], payload[34], payload[35] = 32, 1, u8(len(relay))
	copy(payload[36:], transmute([]u8)relay)
	long_event := bech32_encode("nevent", payload)
	for source, i in ([]string{short_event, long_event, "nostr:nevent1qqqq"}) {
		last := marmot.Chat_List_Message_Preview {
			kind      = 9,
			plaintext = strings.clone_to_cstring(source, context.temp_allocator),
		}
		row := marmot.Chat_List_Row {
			last_message = &last,
		}
		preview, _ := chat_row_preview(nil, &row, ui.account_ref, nil)
		append(
			&ui.chats,
			Chat_Row_Ui {
				group_id = fmt.tprintf("event-%d", i),
				title = "Event link",
				preview = preview.text,
			},
		)
	}
	url_message := marmot.Chat_List_Message_Preview {
		kind      = 9,
		plaintext = strings.clone_to_cstring(ordinary_url, context.temp_allocator),
	}
	url_row := marmot.Chat_List_Row {
		last_message = &url_message,
	}
	url_preview, _ := chat_row_preview(nil, &url_row, ui.account_ref, nil)
	testing.expect_value(t, url_preview.text, ordinary_url)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		for chat in ui.chats[media_start:media_end] {chat_free(chat)}
		delete(ui.accounts); delete(ui.chats); delete(ui.rail_rows)
		wrap_clear()
	}

	// Text drawn inside each row's preview clip, joined.
	shown :: proc(commands: []nendo.Render_Command, index: u32) -> (string, bool) {
		clip := nendo.element(nendo.id("ChatRowPrevClip", index)).rect
		parts: [dynamic]string
		parts.allocator = context.temp_allocator
		inside := true
		for command in commands {
			box := command.rect
			if command.kind != .Text ||
			   box.y < clip.y ||
			   box.y >= clip.y + clip.height ||
			   box.x < clip.x ||
			   box.x >= clip.x + clip.width {
				continue
			}
			text := command.text.text
			append(&parts, text)
			inside &&= box.x + box.width <= clip.x + clip.width + 0.5
		}
		return strings.concatenate(parts[:], context.temp_allocator), inside
	}

	for rail_w in ([]int{RAIL_W_MIN, RAIL_W_MAX, RAIL_W_MIN}) {
		ui.prefs.rail_w = rail_w
		for _ in 0 ..< 3 {anim_snap_all(); build_layout(&ui, 0)}
		commands := build_layout(&ui, 0)
		for index in 0 ..< u32(3) {
			text, inside := shown(commands, index)
			testing.expect(t, strings.has_suffix(text, "…"), text)
			testing.expect(t, inside, text)
			frame := strings.clone(text, context.temp_allocator)
			again, _ := shown(build_layout(&ui, 0), index)
			testing.expect_value(t, again, frame)
			commands = build_layout(&ui, 0)
		}
		for want, i in ([]string{"You:\uf03eLook at this", "You:\uf03dVideo", "Look at Nostr event today", "Nostr event", "Invalid Nostr reference"}) {
			text, inside := shown(commands, u32(3 + i))
			testing.expect_value(t, text, want)
			testing.expect(t, inside, text)
		}
		rl.BeginDrawing()
		draw_frame(commands)
		rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-chat-previews-%d.png", rail_w))
		rl.EndDrawing()
	}

	clip := nendo.element(nendo.id("ChatRowPrevClip", u32(media_start))).rect
	room := clip.width - rl.MeasureTextLine(FONT_BODY, 12, ":…", 0).x - 2
	glyph_width := rl.MeasureTextLine(FONT_BODY, 12, "W", 0).x
	sender := strings.repeat("W", int(room / glyph_width), context.temp_allocator)
	chat := &ui.chats[media_start]
	preview, icon := chat.preview, chat.preview_icon
	defer {chat.preview, chat.preview_icon = preview, icon}
	chat.preview = fmt.tprintf("%s: Image", sender)
	chat.preview_icon.at = len(sender) + len(": ")
	commands := build_layout(&ui, 0)
	text, inside := shown(commands, u32(media_start))
	testing.expect_value(t, text, fmt.tprintf("%s:…", sender))
	testing.expect(t, inside, text)
}

@(test)
chat_draft_text_resolution :: proc(t: ^testing.T) {
	ui := Ui_State {
		account_ref = "acct-a",
		selected    = -1,
	}
	defer {
		delete(ui.chats)
		delete(ui.compose)
		delete(ui.drafts)
	}
	alpha := Chat_Row_Ui {
		group_id = "alpha",
		preview  = "Last message",
	}
	beta := Chat_Row_Ui {
		group_id = "beta",
		preview  = "Older message",
	}
	invite := Chat_Row_Ui {
		group_id = "invite",
		pending  = true,
	}
	append(&ui.chats, alpha, beta, invite)

	testing.expect_value(t, chat_draft_text(nil, alpha), "")
	testing.expect_value(t, chat_draft_text(&ui, alpha), "")

	ui.drafts["acct-a:alpha"] = "  see you soon  "
	ui.drafts["acct-a:beta"] = "   \n\t  "
	ui.drafts["acct-a:invite"] = "ignored invite draft"
	ui.drafts["acct-b:alpha"] = "other account draft"

	testing.expect_value(t, chat_draft_text(&ui, alpha), "see you soon")
	testing.expect_value(t, chat_draft_text(&ui, beta), "")
	testing.expect_value(t, chat_draft_text(&ui, invite), "")

	// While selected, live composer text takes precedence over stale stashed text.
	ui.selected = 0
	testing.expect_value(t, chat_draft_text(&ui, alpha), "")
	append(&ui.compose, "live reply")
	testing.expect_value(t, chat_draft_text(&ui, alpha), "live reply")
	testing.expect_value(
		t,
		chat_draft_text(&ui, Chat_Row_Ui{group_id = "alpha", archived = true}),
		"live reply",
	)

	// While editing a sent message, the composer holds the edit, not a draft.
	ui.editing = "msg-1"
	testing.expect_value(t, chat_draft_text(&ui, alpha), "see you soon")
	ui.editing = ""

	// Switching accounts isolates drafts by account_ref.
	ui.selected = -1
	ui.account_ref = "acct-b"
	testing.expect_value(t, chat_draft_text(&ui, alpha), "other account draft")
}

@(test)
chat_row_draft_preview :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1200, 800, "Chat row draft preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 65536, {1200, 800})
	defer delete(memory)

	ui := Ui_State {
		page             = .Chats,
		selected         = -1,
		row_menu         = -1,
		member_menu      = -1,
		member_nick      = -1,
		selected_contact = -1,
		account_ref      = "acct-draft",
		prefs            = default_prefs(),
	}
	ui.prefs.reduce_motion = true
	append(&ui.accounts, Account_Row_Ui{id_hex = "acct-draft", name = "Self"})
	append(
		&ui.chats,
		Chat_Row_Ui {
			group_id = "g-short",
			title = "Short draft",
			preview = "Image",
			preview_icon = {glyph = GROUP_FILE_ICONS[.Images]},
			tick = .DELIVERED,
		},
		Chat_Row_Ui {
			group_id = "g-long",
			title = "Long draft",
			preview = "Older message",
			tick = .FAILED,
		},
		Chat_Row_Ui{group_id = "g-empty", title = "Brand new chat", preview = ""},
		Chat_Row_Ui{group_id = "g-multi", title = "Multiline draft", preview = "Fallback preview"},
		Chat_Row_Ui {
			group_id = "g-space",
			title = "Blank draft",
			preview = "Visible last message",
			tick = .DELIVERED,
		},
	)
	ui.drafts["acct-draft:g-short"] = "See you at five"
	ui.drafts["acct-draft:g-long"] = "This unsent draft is deliberately much longer than any sidebar width so it must truncate cleanly"
	ui.drafts["acct-draft:g-empty"] = "First message draft"
	ui.drafts["acct-draft:g-multi"] = "First line\nSecond line"
	ui.drafts["acct-draft:g-space"] = "   \n  "

	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		delete(ui.accounts)
		delete(ui.chats)
		delete(ui.archived)
		delete(ui.rail_rows)
		delete(ui.compose)
		delete(ui.drafts)
		delete(ui.sidebar_filter)
		delete(ui.filter_hits)
		delete(ui.filter_previews)
		delete(ui.pending)
		wrap_clear()
	}

	preview_runs :: proc(
		commands: []nendo.Render_Command,
		index: u32,
	) -> (
		joined: string,
		prefix_color: nendo.Color,
		has_prefix: bool,
		inside: bool,
	) {
		clip := nendo.element(nendo.id("ChatRowPrevClip", index)).rect
		parts: [dynamic]string
		parts.allocator = context.temp_allocator
		inside = true
		for command in commands {
			box := command.rect
			if command.kind != .Text ||
			   box.y < clip.y ||
			   box.y >= clip.y + clip.height ||
			   box.x < clip.x ||
			   box.x >= clip.x + clip.width {
				continue
			}
			text := command.text.text
			if len(parts) == 0 && text == "Draft:" {
				has_prefix = true
				prefix_color = command.text.color
			}
			append(&parts, text)
			inside &&= box.x + box.width <= clip.x + clip.width + 0.5
		}
		joined = strings.concatenate(parts[:], context.temp_allocator)
		return
	}

	for rail_w in ([]int{RAIL_W_MIN, RAIL_W_MAX}) {
		ui.prefs.rail_w = rail_w
		for _ in 0 ..< 3 {anim_snap_all(); build_layout(&ui, 0)}
		commands := build_layout(&ui, 0)

		text0, color0, has0, inside0 := preview_runs(commands, 0)
		testing.expect(t, has0, "Short draft should show Draft: prefix")
		testing.expect_value(t, color0, ACCENT)
		testing.expect_value(t, text0, "Draft:See you at five")
		testing.expect(t, inside0, text0)
		// Delivery tick is hidden while showing a draft.
		testing.expect(t, !nendo.element(nendo.id("Tick", 0)).found)

		text1, _, has1, inside1 := preview_runs(commands, 1)
		testing.expect(t, has1, "Long draft should show Draft: prefix")
		testing.expect(t, strings.has_suffix(text1, "…"), text1)
		testing.expect(t, inside1, text1)

		text2, _, has2, inside2 := preview_runs(commands, 2)
		testing.expect(t, has2, "Empty-history chat should still show Draft: prefix")
		testing.expect_value(t, text2, "Draft:First message draft")
		testing.expect(t, inside2, text2)

		text3, _, has3, inside3 := preview_runs(commands, 3)
		testing.expect(t, has3, "Multiline draft should show Draft: prefix")
		testing.expect_value(t, text3, "Draft:First line…")
		testing.expect(t, inside3, text3)

		text4, _, has4, inside4 := preview_runs(commands, 4)
		testing.expect(t, !has4, "Whitespace-only draft must fall back to last message")
		testing.expect_value(t, text4, "Visible last message")
		testing.expect(t, inside4, text4)
		testing.expect(t, nendo.element(nendo.id("Tick", 4)).found)
	}

	// A pending send stays visible alongside the next message's draft.
	append(&ui.pending, Pending_Send{account_ref = "acct-draft", group_id = "g-short"})
	for _ in 0 ..< 2 {anim_snap_all(); build_layout(&ui, 0)}
	commands := build_layout(&ui, 0)
	draft_text, _, _, draft_inside := preview_runs(commands, 0)
	testing.expect_value(t, draft_text, "Draft:See you at five")
	testing.expect(t, draft_inside, draft_text)
	preview := nendo.element(nendo.id("ChatRowPrev", 0)).rect
	sending_visible := false
	for command in commands {
		box := command.rect
		if command.kind == .Text &&
		   command.text.text == "Sending..." &&
		   box.x >= preview.x &&
		   box.x + box.width <= preview.x + preview.width + 0.5 &&
		   box.y >= preview.y &&
		   box.y + box.height <= preview.y + preview.height + 0.5 {
			sending_visible = true
			break
		}
	}
	testing.expect(t, sending_visible, "The draft row must show its pending send")
	clear(&ui.pending)

	// Selecting row 0 uses live composer text and immediately clears when emptied.
	ui.selected = 0
	clear(&ui.compose)
	for _ in 0 ..< 2 {anim_snap_all(); build_layout(&ui, 0)}
	cleared_text, _, cleared_has, _ := preview_runs(build_layout(&ui, 0), 0)
	testing.expect(t, !cleared_has, "Empty composer on active row must not show stale draft")
	testing.expect_value(t, cleared_text, fmt.tprintf("%sImage", GROUP_FILE_ICONS[.Images]))
	testing.expect(t, nendo.element(nendo.id("Tick", 0)).found)

	append(&ui.compose, "Typing live")
	for _ in 0 ..< 2 {anim_snap_all(); build_layout(&ui, 0)}
	live_text, _, live_has, _ := preview_runs(build_layout(&ui, 0), 0)
	testing.expect(t, live_has)
	testing.expect_value(t, live_text, "Draft:Typing live")

	// Sidebar filter match snippet outranks the draft so search hits stay visible.
	ui.selected = -1
	append(&ui.sidebar_filter, "match")
	append(&ui.filter_hits, true, false, false, false, false)
	append(&ui.filter_previews, "Matched search snippet", "", "", "", "")
	for _ in 0 ..< 2 {anim_snap_all(); build_layout(&ui, 0)}
	hit_text, _, hit_has, _ := preview_runs(build_layout(&ui, 0), 0)
	testing.expect(t, !hit_has, "Search snippet must outrank draft")
	testing.expect_value(t, hit_text, "Matched search snippet")
	clear(&ui.sidebar_filter)
	clear(&ui.filter_hits)
	clear(&ui.filter_previews)

	// Archived rows also surface saved drafts.
	append(
		&ui.archived,
		Chat_Row_Ui {
			group_id = "g-arch",
			title = "Archived chat",
			preview = "Video",
			preview_icon = {glyph = GROUP_FILE_ICONS[.Videos]},
			archived = true,
		},
	)
	ui.drafts["acct-draft:g-arch"] = "Archived reply"
	ui.page = .Archived
	for _ in 0 ..< 3 {anim_snap_all(); build_layout(&ui, 0)}
	arch_text, arch_color, arch_has, arch_inside := preview_runs(build_layout(&ui, 0), 0)
	testing.expect(t, arch_has, "Archived row should show Draft: prefix")
	testing.expect_value(t, arch_color, ACCENT)
	testing.expect_value(t, arch_text, "Draft:Archived reply")
	testing.expect(t, arch_inside, arch_text)
}

@(test)
edited_chat_search_hint :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Chat search")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer delete(memory)
	ui := Ui_State {
		page        = .Chats,
		account_ref = "self",
		row_menu    = -1,
		search_open = true,
		focus       = .Search,
		prefs       = {reduce_motion = true},
	}
	append(&ui.accounts, Account_Row_Ui{name = "Alex"})
	append(&ui.chats, Chat_Row_Ui{group_id = "chat", title = "Workshop"})
	job := Timeline_Work{account = "self", group = "chat", search = "agenda"}
	g_ui, g_prefs, timeline_job = &ui, &ui.prefs, &job
	defer {
		g_ui, g_prefs, timeline_job = nil, nil, nil
		delete(ui.accounts); delete(ui.chats); delete(ui.search_input)
	}
	for query in ([]string{"agenda", "minutes", "agenda"}) {
		clear(&ui.search_input)
		append(&ui.search_input, query)
		commands := build_layout(&ui, 0)
		hint, count, empty := false, false, false
		for cmd in commands {
			if cmd.kind != .Text {continue}
			hint ||= cmd.text.text == "Press Enter to search."
			count ||= cmd.text.text == "0 results"
			empty ||= cmd.text.text == "No matching messages"
		}
		applied := query == "agenda"
		testing.expect_value(t, hint, !applied)
		testing.expect_value(t, count, applied)
		testing.expect_value(t, empty, applied)
	}
}
