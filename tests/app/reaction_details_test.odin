package main

import marmot "../marmot"
import "base:runtime"
import "core:encoding/hex"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "nendo"
import rl "sdlrl"
import sdl "vendor:sdl3"

@(test)
reaction_details_dispatch :: proc(t: ^testing.T) {
	if !test_isolated("reaction_details_dispatch") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Reaction details")
	defer rl.CloseWindow()
	load_themes(); apply_theme(0, 0); init_fonts()
	UI_ZOOM, UI_SCALE = 1, 1
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(nil); delete(memory)}
	ui := Ui_State {
		page        = .Chats,
		row_menu    = -1,
		member_menu = -1,
		prefs       = default_prefs(),
	}
	ui.prefs.reduce_motion = true
	ui.account_ref = "0000000000000000000000000000000000000000000000000000000000000001"
	append(&ui.chats, Chat_Row_Ui{group_id = "test", title = "Trail crew"})
	append(&ui.accounts, Account_Row_Ui{id_hex = ui.account_ref, name = "Test profile"})
	append(&ui.compose, "Unsent draft")
	edit.init(&ui.ed, context.allocator, context.allocator)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs, kb_focus = nil, nil, ""
		forced_press, forced_release, long_pressed, menu_press = false, false, false, {}
		close_msg_menu(&ui)
		delete(ui.ctx_items)
		delete(ui.reply_hint)
		edit.destroy(&ui.ed)
		delete(ui.compose); delete(ui.accounts); delete(ui.chats)
		delete(ui.messages_account); delete(ui.messages_group)
		for msg in ui.messages {message_free(msg)}
		delete(ui.messages)
		messages_collect()
		profile_session_clear()
	}

	people: [24]cstring
	for &sender, i in people {sender = fmt.ctprintf("%064x", i + 1)}
	last: [1]cstring = {fmt.ctprintf("%064x", len(people) + 1)}
	key_hex := string(people[1])
	payload: [42]u8
	payload[2], payload[3], payload[36], payload[37] = 2, 32, 3, 4
	hex.decode_into_buffer(transmute([]u8)key_hex, payload[4:36])
	shape_ref := bech32_encode("naddr", payload[:])
	nev_cards[shape_ref] = {
		done = true,
	}
	defer {delete_key(&nev_cards, shape_ref); delete(shape_ref)}
	pixels: [64][4]u8
	for &pixel in pixels {pixel = {180, 102, 154, 255}}
	PHOTO_URL :: "starter://reaction-test"
	register_starter_pic(
		key_hex,
		"Mira Vale",
		PHOTO_URL,
		{data = &pixels[0][0], width = 8, height = 8},
	)
	portrait := local_pic(PHOTO_URL)
	if !testing.expect(t, portrait != nil && portrait.tex != nil) {return}
	tallies := [?]marmot.Timeline_Reaction_Emoji {
		{
			emoji = "👍",
			count = len(people),
			senders = raw_data(people[:]),
			senders_len = len(people),
		},
		{emoji = "🎉", count = 1, senders = raw_data(last[:]), senders_len = len(last)},
	}
	record := marmot.Timeline_Message_Record {
		kind = KIND_CHAT_MESSAGE,
		message_id_hex = "trailhead",
		sender = people[0],
		plaintext = "Meet at the trailhead?",
		reactions = {by_emoji = raw_data(tallies[:]), by_emoji_len = len(tallies)},
	}
	page := marmot.Timeline_Page {
		messages     = &record,
		messages_len = 1,
	}
	timeline_apply(nil, &ui, &page)
	client: marmot.Client

	layout :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		anim_tick(1.0 / 60)
		commands: []nendo.Render_Command
		for _ in 0 ..< 3 {commands = build_layout(ui, 0)}
		return commands
	}
	shows :: proc(commands: []nendo.Render_Command, text: string) -> bool {
		for command in commands {
			if command.kind == .Text && command.text.text == text {return true}
		}
		return false
	}
	shows_portrait :: proc(commands: []nendo.Render_Command, photo: ^rl.Texture2D) -> bool {
		for command in commands {
			if command.kind == .Image && command.image.image == rawptr(photo) {return true}
		}
		return false
	}
	key :: proc(ui: ^Ui_State, client: ^marmot.Client, k: rl.KeyboardKey) {
		rl.WindowShouldClose()
		rl.PushKey(k, true)
		if ui.reaction_details_id == "" {handle_chat(ui, client)} else {handle_reaction_modal(ui)}
		rl.PushKey(k, false)
	}
	layout(&ui)
	key(&ui, &client, .TAB)
	more := message_more_id("trailhead")
	if !testing.expect_value(t, ui.timeline_focus.id.id, more.id) {return}
	commands := layout(&ui)
	testing.expect(t, shows(commands, "⋯"), "the focused message exposes More actions")

	event: sdl.Event
	event.type = .KEY_DOWN
	event.key.scancode = .LSHIFT
	testing.expect(t, sdl.PushEvent(&event))
	event.key.scancode = .F10
	testing.expect(t, sdl.PushEvent(&event))
	rl.WindowShouldClose()
	handle_chat(&ui, &client)
	event.type = .KEY_UP
	testing.expect(t, sdl.PushEvent(&event))
	event.key.scancode = .LSHIFT
	testing.expect(t, sdl.PushEvent(&event))
	if !testing.expect_value(t, ui.ctx_message, "trailhead") {return}
	commands = layout(&ui)
	testing.expect(t, shows(commands, "Copy text"))
	key(&ui, &client, .DOWN)
	layout(&ui)
	key(&ui, &client, .ESCAPE)
	testing.expect(t, !ui.ctx_open)
	testing.expect_value(t, ui.timeline_focus.id.id, more.id)
	layout(&ui)
	key(&ui, &client, .ENTER)
	layout(&ui)
	for _ in 0 ..< len(ui.ctx_items) {
		if ui.ctx_focus == nendo.id("CtxCopy").id {break}
		key(&ui, &client, .DOWN)
		layout(&ui)
	}
	key(&ui, &client, .ENTER)
	clipboard := sdl.GetClipboardText()
	defer sdl.free(clipboard)
	testing.expect_value(t, string(cstring(clipboard)), "Meet at the trailhead?")
	testing.expect_value(t, ui.timeline_focus.id.id, more.id)
	layout(&ui)
	key(&ui, &client, .ENTER)
	if !testing.expect_value(t, ui.ctx_message, "trailhead") {return}
	rows_with_menu := [2]marmot.Timeline_Message_Record{record, record}
	rows_with_menu[0].message_id_hex = "earlier-message"
	page.messages, page.messages_len = raw_data(rows_with_menu[:]), len(rows_with_menu)
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	for _ in 0 ..< len(ui.ctx_items) {
		if ui.ctx_focus == nendo.id("CtxReply").id {break}
		key(&ui, &client, .DOWN)
		layout(&ui)
	}
	key(&ui, &client, .ENTER)
	if !testing.expect_value(t, ui.replying, "trailhead") {return}
	testing.expect_value(t, string(ui.compose[:]), "Unsent draft")
	ui.replying = ""
	page.messages, page.messages_len = &record, 1
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	first_name := profile_label(nil, string(people[1]))
	last_name := profile_label(nil, string(last[0]))
	key(&ui, &client, .TAB)
	commands = layout(&ui)
	testing.expect(t, !shows(commands, first_name), "the roster starts hidden")
	chip := nendo.element(reaction_chip_id(nendo.id("trailhead").id, "👍"))
	if !testing.expect(t, chip.found) {return}
	nendo.set_pointer({chip.rect.x + chip.rect.width / 2, chip.rect.y + chip.rect.height / 2}, .Up)
	commands = layout(&ui)
	testing.expect(t, shows(commands, first_name), "hover works while More actions has focus")
	testing.expect(t, shows_portrait(commands, portrait), "hover shows the sender's profile photo")
	testing.expect(t, shows(commands, "+19 more"), "large rosters have a bounded preview")
	testing.expect(t, !shows(commands, last_name), "the other emoji's sender is not previewed")
	testing.expect(t, shows(commands, "24 reactions"), "the card counts the emoji's reactors")

	// The card takes the pointer: crossing the gap from the chip and
	// resting on a reactor keeps it open, and its rows are clickable.
	peek := nendo.element(nendo.id("ReactionPeek")).rect
	bridge_y := peek.y < chip.rect.y ? chip.rect.y - 2 : chip.rect.y + chip.rect.height + 2
	nendo.set_pointer({chip.rect.x + chip.rect.width / 2, bridge_y}, .Up)
	testing.expect(t, shows(layout(&ui), first_name), "the gap to the chip keeps the card open")
	reactor := nendo.element(nendo.id("ReactionPeekSender", 0)).rect
	nendo.set_pointer({reactor.x + reactor.width / 2, reactor.y + reactor.height / 2}, .Up)
	testing.expect(t, shows(layout(&ui), first_name), "the card stays open under the pointer")
	append(&ui.contacts, Contact_Ui{}) // the peer popup skips its contact load
	defer delete(ui.contacts)
	focus := ui.timeline_focus
	forced_release = true
	handle_reaction_peek_click(&ui, &client)
	forced_release = false
	testing.expect(t, ui.peer_open, "clicking a reactor opens their profile")
	testing.expect_value(t, ui.peer_hex, string(people[0]))
	ui.peer_open = false
	delete(ui.peer_hex); delete(ui.peer_name); delete(ui.peer_pic); delete(ui.peer_npub)
	ui.peer_hex, ui.peer_name, ui.peer_pic, ui.peer_npub = "", "", "", ""
	layout(&ui)
	all := nendo.element(nendo.id("ReactionPeekMore")).rect
	nendo.set_pointer({all.x + all.width / 2, all.y + all.height / 2}, .Up)
	layout(&ui)
	forced_release = true
	handle_reaction_peek_click(&ui, &client)
	forced_release = false
	testing.expect_value(t, ui.reaction_details_id, "trailhead")
	reaction_modal_close(&ui)
	ui.timeline_focus = focus

	// An imported set's emoji names its set, and the name opens it.
	custom_emoji_scanned = true
	append(&custom_emoji_names, strings.clone("vector_pixel.png"))
	append(
		&emoji_sources,
		Emoji_Source {
			name = strings.clone("vector_pixel.png"),
			title = strings.clone("Vector Pixel Pack"),
			coordinate = fmt.aprintf("30030:%s:pixels", key_hex),
		},
	)
	pixel := [1]marmot.Timeline_Reaction_Emoji {
		{emoji = ":vector_pixel:", count = 1, senders = raw_data(last[:]), senders_len = 1},
	}
	record.reactions = {by_emoji = raw_data(pixel[:]), by_emoji_len = 1}
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	pixel_chip := nendo.element(reaction_chip_id(nendo.id("trailhead").id, ":vector_pixel:")).rect
	nendo.set_pointer(
		{pixel_chip.x + pixel_chip.width / 2, pixel_chip.y + pixel_chip.height / 2},
		.Up,
	)
	testing.expect(t, shows(layout(&ui), "Vector Pixel Pack"), "the card names the emoji's set")
	set_row := nendo.element(nendo.id("ReactionPeekSet")).rect
	nendo.set_pointer({set_row.x + set_row.width / 2, set_row.y + set_row.height / 2}, .Up)
	layout(&ui)
	busy: Emoji_Set_Job
	ui.emoji_sets_job = &busy // keeps the fetch off the network
	forced_release = true
	handle_reaction_peek_click(&ui, &client)
	forced_release = false
	ui.emoji_sets_job = nil
	defer delete(ui.emoji_sets_query)
	_, set_ref := nostr_at(string(ui.emoji_sets_query[:]), 0)
	testing.expect(
		t,
		ui.page == .Settings && ui.settings_section == .Chats && ui.emoji_sets_open,
		"the set name opens the emoji sets browser",
	)
	testing.expect(
		t,
		set_ref.kind == .Address &&
		set_ref.event_kind == EMOJI_SET_KIND &&
		set_ref.author == key_hex &&
		set_ref.identifier == "pixels",
		"the browser is addressed to the emoji's set",
	)
	ui.page, ui.emoji_sets_open = .Chats, false
	clear(&ui.emoji_sets_query)
	emoji_sources_clear()
	for name in custom_emoji_names {delete(name)}
	clear(&custom_emoji_names)
	custom_emoji_scanned = false

	// Without the emoji, the set the reaction named is offered for Add,
	// and Add shows its progress while the import runs.
	remote_emoji_sets[strings.clone("vector_pixel")] = fmt.aprintf("30030:%s:pixels", key_hex)
	defer {
		for code, set in remote_emoji_sets {delete(code); delete(set)}
		clear(&remote_emoji_sets)
	}
	nendo.set_pointer(
		{pixel_chip.x + pixel_chip.width / 2, pixel_chip.y + pixel_chip.height / 2},
		.Up,
	)
	commands = layout(&ui)
	testing.expect(t, shows(commands, "pixels"), "a received emoji names the set it came from")
	testing.expect(t, shows(commands, "Add"), "a received emoji can be added")
	adding := Emoji_Set_Job {
		op   = .Add,
		code = "vector_pixel",
	}
	ui.emoji_sets_job = &adding
	commands = layout(&ui)
	ui.emoji_sets_job = nil
	testing.expect(t, shows(commands, "Adding…"), "Add shows its progress")
	testing.expect(t, !shows(commands, "Add"), "a running Add can't start twice")
	record.reactions = {by_emoji = raw_data(tallies[:]), by_emoji_len = len(tallies)}
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	nendo.set_pointer({chip.rect.x + chip.rect.width / 2, chip.rect.y + chip.rect.height / 2}, .Up)
	layout(&ui)
	nendo.set_pointer({-1, -1}, .Up)
	commands = layout(&ui)
	testing.expect(
		t,
		!shows(commands, first_name),
		"the preview dismisses when the pointer leaves",
	)

	key(&ui, &client, .TAB)
	commands = layout(&ui)
	testing.expect(t, shows(commands, first_name), "Tab previews the first chip without a pointer")
	// A card opened by focus alone lets the pointer through: a click
	// on one of its rows doesn't open that reactor's profile.
	row_at := nendo.element(nendo.id("ReactionPeekSender", 0)).rect
	nendo.set_pointer({row_at.x + row_at.width / 2, row_at.y + row_at.height / 2}, .Up)
	layout(&ui)
	forced_release = true
	handle_reaction_peek_click(&ui, &client)
	forced_release = false
	testing.expect(t, !ui.peer_open, "a focus-opened card passes clicks through")
	nendo.set_pointer({-1, -1}, .Up)
	layout(&ui)
	key(&ui, &client, .TAB)
	commands = layout(&ui)
	testing.expect(t, shows(commands, last_name), "Tab advances to the next chip's roster")
	testing.expect(t, !shows(commands, first_name), "only the focused chip is previewed")
	key(&ui, &client, .ENTER)
	if !testing.expect_value(t, ui.reaction_details_id, "trailhead") {return}
	testing.expect_value(t, string(ui.compose[:]), "Unsent draft")
	testing.expect_value(t, len(ui.react_pending), 0)
	commands = layout(&ui)
	testing.expect(
		t,
		shows(commands, profile_label(nil, string(people[1]))),
		"first emoji's sender",
	)
	testing.expect(t, shows_portrait(commands, portrait), "the roster shows the sender photo")
	key(&ui, &client, .END)
	commands = layout(&ui)
	testing.expect(
		t,
		shows(commands, profile_label(nil, string(last[0]))),
		"other emoji beyond the first viewport",
	)
	key(&ui, &client, .ESCAPE)
	testing.expect_value(t, ui.reaction_details_id, "")
	layout(&ui)

	chip = nendo.element(reaction_chip_id(nendo.id("trailhead").id, "👍"))
	chip_point := nendo.Vector2 {
		chip.rect.x + chip.rect.width / 2,
		chip.rect.y + chip.rect.height / 2,
	}
	click :: proc(t: ^testing.T, from, to: nendo.Vector2) {
		event: sdl.Event
		event.type = .MOUSE_BUTTON_DOWN
		event.button.button, event.button.down = 1, true
		event.button.x, event.button.y = from.x, from.y
		testing.expect(t, sdl.PushEvent(&event))
		event.type, event.button.down = .MOUSE_BUTTON_UP, false
		event.button.x, event.button.y = to.x, to.y
		testing.expect(t, sdl.PushEvent(&event))
		rl.WindowShouldClose()
		nendo.set_pointer(to, .Up)
	}
	// The hover control and right click both open the same menu.
	box := nendo.element(more).rect
	more_at := nendo.Vector2{box.x + box.width / 2, box.y + box.height / 2}
	nendo.set_pointer(more_at, .Up)
	testing.expect(t, shows(layout(&ui), "⋯"))
	click(t, more_at, chip_point)
	testing.expect(t, timeline_pointer(&ui, &client))
	testing.expect(t, !ui.ctx_open, "releasing away from More cancels the click")
	click(t, more_at, more_at)
	testing.expect(t, timeline_pointer(&ui, &client))
	testing.expect_value(t, ui.ctx_message, "trailhead")
	testing.expect(t, shows(layout(&ui), "Copy text"))
	key(&ui, &client, .ESCAPE)
	layout(&ui)
	rl.WindowShouldClose()
	rl.PushMouseButton(.RIGHT, true)
	nendo.set_pointer(chip_point, .Up)
	handle_chat(&ui, &client)
	testing.expect_value(t, ui.ctx_message, "trailhead")
	testing.expect(t, shows(layout(&ui), "Copy text"))
	rl.PushMouseButton(.RIGHT, false)
	// A menu consumes an outside press through release even if the
	// targeted message is tombstoned between those two frames.
	send := nendo.element(nendo.id("SendBtn")).rect
	send_at := nendo.Vector2{send.x + send.width / 2, send.y + send.height / 2}
	rl.WindowShouldClose()
	rl.PushMouseButton(.LEFT, true)
	nendo.set_pointer(send_at, .Down)
	layout(&ui)
	record.deleted = true
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	handle_ctx_menu(&ui, &client)
	testing.expect(t, ui.ctx_open)
	rl.WindowShouldClose()
	rl.PushMouseButton(.LEFT, false)
	nendo.set_pointer(send_at, .Up)
	testing.expect(t, !composer_clicked("SendBtn"))
	handle_ctx_menu(&ui, &client)
	testing.expect(t, !ui.ctx_open)
	rl.WindowShouldClose()
	layout(&ui)
	handle_chat(&ui, &client) // an idle frame does not give focus to the composer
	key(&ui, &client, .ENTER)
	key(&ui, &client, .ENTER)
	testing.expect_value(t, len(ui.pending), 0)
	record.deleted = false
	timeline_apply(nil, &ui, &page)
	testing.expect_value(t, string(ui.compose[:]), "Unsent draft")
	ui.timeline_focus = {}
	layout(&ui)

	ui.prefs.reduce_motion = false
	ui.mention_active = true
	anim_tick(1.0 / 60)
	layout(&ui)
	mention := nendo.id("MentionPop")
	testing.expect(
		t,
		nendo.element(mention).found,
		"suggestions are visible before opening details",
	)

	row := nendo.element(nendo.id("MsgRow", 0)).rect
	nendo.set_pointer({row.x + row.width / 2, row.y + row.height / 2}, .Down)
	long_pressed = true
	handle_chat(&ui, &client)
	long_pressed = false
	if !testing.expect_value(t, ui.ctx_message, "trailhead") {return}
	rows := [2]marmot.Timeline_Message_Record{record, record}
	rows[0].message_id_hex = "another-message"
	rows[0].reactions = {}
	page.messages, page.messages_len = raw_data(rows[:]), len(rows)
	timeline_apply(nil, &ui, &page)
	commands = layout(&ui)
	testing.expect(t, !shows_portrait(commands, portrait), "the menu hides the reaction preview")
	for _ in 0 ..< len(ui.ctx_items) + 1 {
		if ui.ctx_focus == nendo.id("CtxViewReactions").id {break}
		key(&ui, &client, .DOWN)
		layout(&ui)
	}
	key(&ui, &client, .ENTER)
	if !testing.expect_value(t, ui.reaction_details_id, "trailhead") {return}
	layout(&ui)
	testing.expect(t, !nendo.element(mention).found, "no outgoing suggestions over details")
	ui.prefs.reduce_motion = true
	testing.expect_value(t, len(ui.react_pending), 0)

	page.messages, page.messages_len = &record, 1
	record.reactions.by_emoji, record.reactions.by_emoji_len = &tallies[1], 1
	timeline_apply(nil, &ui, &page)
	messages_collect()
	commands = layout(&ui)
	testing.expect(
		t,
		!shows(commands, profile_label(nil, string(people[1]))),
		"removed senders do not linger",
	)
	testing.expect(
		t,
		shows(commands, profile_label(nil, string(last[0]))),
		"the remaining reaction stays visible",
	)
	page.messages_len = 0
	timeline_apply(nil, &ui, &page)
	messages_collect()
	testing.expect_value(t, ui.reaction_details_id, "")

	page.messages_len = 1
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	key(&ui, &client, .ENTER)
	testing.expect_value(t, ui.ctx_message, "trailhead")
	key(&ui, &client, .ESCAPE)
	key(&ui, &client, .ESCAPE)
	layout(&ui)
	key(&ui, &client, .TAB)
	key(&ui, &client, .TAB)
	page.messages_len = 0
	timeline_apply(nil, &ui, &page)
	messages_collect()
	layout(&ui)
	handle_chat(&ui, &client)
	key(&ui, &client, .ENTER)
	testing.expect_value(t, string(ui.compose[:]), "Unsent draft")
	testing.expect_value(t, len(ui.pending), 0)

	wide: [16]marmot.Timeline_Reaction_Emoji
	wide[0] = tallies[0]
	for i in 1 ..< len(wide) {
		wide[i] = tallies[1]
		wide[i].emoji = fmt.ctprintf(":test-reaction-%02d:", i)
	}
	wide[len(wide) - 1].emoji = fmt.ctprintf(":%0128d:", 1)
	rows[1].reactions = {
		by_emoji     = raw_data(wide[:]),
		by_emoji_len = len(wide),
	}
	page.messages, page.messages_len = &rows[1], 1
	timeline_apply(nil, &ui, &page)
	nendo.set_pointer({-1, -1}, .Up)
	layout(&ui)
	key(&ui, &client, .TAB)
	key(&ui, &client, .TAB)
	testing.expect(t, shows(layout(&ui), first_name), "the first chip is focused before scrolling")
	strip := nendo.scroll(nendo.id("MsgReactions", nendo.id("trailhead").id))
	if !testing.expect(t, strip.found && strip.content.width > strip.viewport.width + 20) {return}
	for _ in 1 ..< len(wide) {
		key(&ui, &client, .TAB)
		layout(&ui)
	}
	last_chip := reaction_chip_id(nendo.id("trailhead").id, string(wide[len(wide) - 1].emoji))
	testing.expect_value(t, ui.timeline_focus.id, last_chip)
	testing.expect(
		t,
		strip.position.x < -20 && shows(layout(&ui), last_name),
		"Tab reveals the last chip even with a long missing shortcode",
	)
	last_scroll := strip.position.x
	key(&ui, &client, .ENTER)
	if !testing.expect_value(t, ui.reaction_details_id, "trailhead") {return}
	strip.position.x = -20
	layout(&ui)
	key(&ui, &client, .ESCAPE)
	testing.expect(
		t,
		strip.position.x <= last_scroll + 0.5 && shows(layout(&ui), last_name),
		"Esc reveals the return chip after its strip scrolls",
	)
	append(
		&ui.react_pending,
		Pending_React{ticket = 1, msg_id = "trailhead", emoji = string(wide[len(wide) - 1].emoji)},
	)
	defer delete(ui.react_pending)
	rows[1].reactions.by_emoji_len -= 1
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	key(&ui, &client, .ENTER)
	layout(&ui)
	key(&ui, &client, .ENTER)
	testing.expect_value(t, ui.reaction_details_id, "")
	testing.expect_value(t, ui.timeline_focus.id, nendo.id("Timeline"))
	testing.expect_value(t, len(ui.pending), 0)
	testing.expect_value(t, string(ui.compose[:]), "Unsent draft")
	clear(&ui.react_pending)
	rows[1].reactions.by_emoji_len = len(wide)
	timeline_apply(nil, &ui, &page)
	strip.position.x = last_scroll
	ui.timeline_focus = {
		id    = last_chip,
		strip = nendo.id("MsgReactions", nendo.id("trailhead").id),
	}
	layout(&ui)
	strip.position.x = -20
	layout(&ui)
	testing.expect(
		t,
		timeline_keys(&ui, &client),
		"the timeline keeps focus when a chip is clipped",
	)
	key(&ui, &client, .ESCAPE)
	strip.position.x = 0

	history: [42]marmot.Timeline_Message_Record
	history[0] = record
	for i in 1 ..< len(history) {
		history[i] = {
			kind           = KIND_CHAT_MESSAGE,
			message_id_hex = fmt.ctprintf("older-%d", i),
			sender         = people[i % len(people)],
			deleted        = true,
		}
	}
	page.messages, page.messages_len = raw_data(history[:]), len(history)
	timeline_apply(nil, &ui, &page)
	append(
		&ui.pending,
		Pending_Send {
			ticket = 42,
			account_ref = ui.account_ref,
			group_id = "test",
			sender = "You",
			body = "Failed message",
			failed = true,
		},
	)
	defer delete(ui.pending)
	layout(&ui)
	view := nendo.scroll(nendo.id("Timeline"))
	view.position.y = 0
	layout(&ui)
	rl.PushKey(.LEFT_SHIFT, true)
	key(&ui, &client, .TAB)
	layout(&ui)
	testing.expect(t, view.position.y < 0, "reverse Tab reveals the retry below the viewport")
	key(&ui, &client, .TAB)
	rl.PushKey(.LEFT_SHIFT, false)
	layout(&ui)
	key(&ui, &client, .ENTER)
	testing.expect_value(t, ui.reaction_details_id, "trailhead")
	testing.expect_value(t, string(ui.compose[:]), "Unsent draft")
	key(&ui, &client, .ESCAPE)
	view.position.y = 0
	layout(&ui)
	viewport := nendo.element(nendo.id("Timeline")).rect
	button_box := nendo.element(more).rect
	view.position.y -= button_box.y + button_box.height - viewport.y + 3
	layout(&ui)
	row = nendo.element(nendo.id("MsgRow", 0)).rect
	rl.WindowShouldClose()
	rl.PushMouseButton(.RIGHT, true)
	nendo.set_pointer({row.x + 100, row.y + row.height - 5}, .Up)
	handle_chat(&ui, &client)
	if !testing.expect_value(t, ui.ctx_message, "trailhead") {return}
	rl.PushMouseButton(.RIGHT, false)
	layout(&ui)
	timeline := nendo.id("Timeline")
	thumb := nendo.element(nendo.id("ScrollThumb", timeline.id))
	if !testing.expect(t, thumb.found) {return}
	rl.WindowShouldClose()
	rl.PushMouseButton(.LEFT, true)
	nendo.set_pointer({thumb.rect.x + 1, thumb.rect.y + 1}, .Down)
	layout(&ui)
	testing.expect(t, scroll_drag.container != timeline.id, "the background thumb cannot grab")
	rl.PushMouseButton(.LEFT, false)
	key(&ui, &client, .ESCAPE)
	layout(&ui)
	testing.expect(
		t,
		nendo.element(more).rect.y >= viewport.y - 0.5,
		"Esc reveals the restored focus",
	)
	key(&ui, &client, .ENTER)
	layout(&ui)
	for _ in ui.ctx_items {
		if ui.ctx_focus == nendo.id("CtxViewReactions").id {break}
		key(&ui, &client, .DOWN)
		layout(&ui)
	}
	key(&ui, &client, .ENTER)
	if !testing.expect_value(t, ui.reaction_details_id, "trailhead") {return}
	view.position.y -= nendo.element(more).rect.y + button_box.height - viewport.y + 8
	layout(&ui)
	testing.expect(t, nendo.element(more).rect.y < viewport.y, "scroll hides More actions")
	key(&ui, &client, .ESCAPE)
	layout(&ui)
	key(&ui, &client, .ENTER)
	testing.expect_value(t, ui.ctx_message, "trailhead")
	key(&ui, &client, .ESCAPE)

	// Notes use a small floating overflow control. On touch its hidden
	// geometry must not intercept a swipe or the long-press timer.
	ui.prefs.notes_group = "test"
	view.position.y = 0
	layout(&ui)
	box = nendo.element(more).rect
	more_at = {box.x + box.width / 2, box.y + box.height / 2}
	rl.InjectFinger(.Down, more_at.x, more_at.y)
	rl.WindowShouldClose()
	nendo.set_pointer(more_at, .Down)
	testing.expect(t, !timeline_pointer(&ui, &client))
	update_drag_scroll(&ui, false)
	long_pressed = true
	handle_chat(&ui, &client)
	long_pressed = false
	if !testing.expect_value(t, ui.ctx_message, "trailhead") {return}
	position := view.position.y
	rl.InjectFinger(.Move, more_at.x, more_at.y - 80)
	rl.WindowShouldClose()
	update_drag_scroll(&ui, true)
	testing.expect_value(t, view.position.y, position)
	rl.InjectFinger(.Up, more_at.x, more_at.y)
	rl.WindowShouldClose()
}
