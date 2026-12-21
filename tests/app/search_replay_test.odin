package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import sdl "vendor:sdl3"

import marmot "../marmot"
import "nendo"

@(private = "file")
Replay :: struct {
	t:        ^testing.T,
	phase:    enum {
		Start,
		Open,
		Query,
		Select,
		Jump,
		Done,
	},
	issued:   int,
	started:  time.Tick,
	messages: [16]struct {
		group, id, text: string,
	},
	target:   int,
}

@(private = "file")
replay: Replay

@(test)
search_keyboard_replay :: proc(t: ^testing.T) {
	if !test_isolated(
		.Visual,
		os.get_env("WN_VERIFY", context.temp_allocator) == "search.keyboard",
	) {return}
	context.allocator = runtime.default_context().allocator
	if !testing.expect_value(
		t,
		os.get_env("SDL_VIDEODRIVER", context.temp_allocator),
		"dummy",
	) {return}
	home, err := os.make_directory_temp("", "wn-replay-*", context.allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer delete(home)
	defer os.remove_all(home)
	previous := os.args
	os.args = []string{previous[0], home}
	defer os.args = previous
	settings_test_dir = home
	replay = {
		t      = t,
		target = -1,
	}
	test_boot, test_presented = replay_seed, replay_presented
	defer {
		test_boot, test_presented = nil, nil
		settings_test_dir = ""
		for msg in replay.messages {delete(msg.group); delete(msg.id); delete(msg.text)}
		replay = {}
	}
	app_main()
	testing.expect_value(t, replay.phase, .Done)
}

// Only bootstrap is substituted. The app owns the vault, client shutdown,
// search worker, input dispatch, layout and presentation.
@(private = "file")
replay_seed :: proc(home: string, ui: ^Ui_State) -> ^marmot.Client {
	t := replay.t
	client, account := test_client_reopen(t, home, []cstring{TEST_RELAY})
	if client == nil {return nil}
	ui.account_ref = account
	ui.prefs.reduce_motion = true
	accounts: ^marmot.Account_Summary_List
	if !testing.expect_value(t, marmot.list_accounts(client, &accounts), .OK) {return client}
	accounts_adopt(ui, client, accounts)
	marmot.account_summary_list_free(accounts)
	owner := strings.clone_to_cstring(account, context.temp_allocator)
	for name, group in ([2]cstring{"Kitchen", "Pantry"}) {
		created: ^marmot.Group_Creation_Result
		status := marmot.create_group(client, owner, name, nil, 0, "", &created)
		if !testing.expect(t, status == .OK, marmot.last_error()) {return client}
		defer marmot.group_creation_free(created)
		for &msg, i in replay.messages {
			if i % 2 != group {continue}
			msg.group = strings.clone(string(created.group_id_hex))
			msg.text = fmt.aprintf("saffron%02d", i)
			summary: ^marmot.Send_Summary
			text := strings.clone_to_cstring(msg.text, context.temp_allocator)
			status = marmot.send_text(client, owner, created.group_id_hex, text, &summary)
			if !testing.expect(t, status == .OK, marmot.last_error()) {return client}
			defer marmot.send_summary_free(summary)
			if !testing.expect_value(t, summary.message_ids_len, 1) {return client}
			msg.id = strings.clone(string(summary.message_ids[0]))
		}
	}
	testing.expect(t, chat_list_now(client, account, ui))
	replay.started = time.tick_now()
	fmt.eprintln("FRAME\tframe\tms\tphase\tmodal\tloading\thits\tselection\tchat\tjump_pending")
	return client
}

@(private = "file")
replay_key :: proc(code: sdl.Scancode, down: bool, mods: sdl.Keymod = {}) {
	event: sdl.Event
	event.type = down ? .KEY_DOWN : .KEY_UP
	event.key.scancode, event.key.mod = code, mods
	testing.expect(replay.t, sdl.PushEvent(&event))
}

@(private = "file")
replay_inside :: proc(box, clip: nendo.Rect) -> bool {
	return(
		box.width > 0 &&
		box.height > 0 &&
		box.x >= clip.x - 0.01 &&
		box.y >= clip.y - 0.01 &&
		box.x + box.width <= clip.x + clip.width + 0.01 &&
		box.y + box.height <= clip.y + clip.height + 0.01 \
	)
}

@(private = "file")
replay_highlighted :: proc(
	commands: []nendo.Render_Command,
	id: nendo.Id,
	rect: nendo.Rect,
) -> bool {
	for cmd in commands {
		if cmd.id == id.id &&
		   cmd.kind == .Rectangle &&
		   cmd.rectangle.color == SELECTED &&
		   cmd.rect == rect {return true}
	}
	return false
}

@(private = "file")
replay_presented :: proc(ui: ^Ui_State, commands: []nendo.Render_Command, frame: int) -> bool {
	r := &replay
	t := r.t
	if r.started == {} {return true}
	elapsed := time.tick_since(r.started)
	fmt.eprintfln(
		"FRAME\t%d\t%.2f\t%v\t%t\t%t\t%d\t%d\t%d\t%t",
		frame,
		time.duration_milliseconds(elapsed),
		r.phase,
		ui.gs_open,
		ui.gs_loading,
		len(ui.gs_hits),
		ui.gs_result,
		ui.selected,
		ui.gs_jump_pending,
	)
	if !testing.expect(t, elapsed < 10 * time.Second, "Replay timed out") {return true}
	if !testing.expect_value(t, ui.gs_error, "") {return true}
	switch r.phase {
	case .Start:
		if !testing.expect(
			t,
			!ui.gs_open && ui.account_ref != "" && ui.selected == -1,
		) {return true}
		replay_key(.LCTRL, true)
		replay_key(.K, true, sdl.KMOD_LCTRL)
		fmt.eprintfln("INPUT\tctrl+k\tafter=%d", frame)
		r.phase, r.issued = .Open, frame
	case .Open:
		if !nendo.element(nendo.id("GsInput")).found && frame - r.issued < 2 {return false}
		if !testing.expect(
			t,
			ui.gs_open && ui.focus == .GSearch && nendo.element(nendo.id("GsInput")).found,
			"Ctrl+K did not open search within two frames",
		) {return true}
		fmt.eprintfln("PROOF\topened\tframe=%d\tfocus=%v", frame, ui.focus)
		replay_key(.K, false)
		replay_key(.LCTRL, false)
		event: sdl.Event
		event.type, event.text.text = .TEXT_INPUT, "saffron"
		testing.expect(t, sdl.PushEvent(&event))
		fmt.eprintfln("INPUT\tsaffron\tafter=%d", frame)
		r.phase = .Query
	case .Query:
		if !testing.expect_value(t, string(ui.gs_input[:]), "saffron") {return true}
		if ui.gs_loading || len(ui.gs_hits) == 0 {return false}
		if !testing.expect_value(t, len(ui.gs_hits), len(r.messages)) {return true}
		last := len(r.messages) - 1
		if !testing.expect(
			t,
			ui.gs_result == 0 &&
			!nendo.element(nendo.id("GsHit", u32(last))).found &&
			nendo.element(nendo.id("GsHit", 0)).found,
			"Expected a virtualized last result",
		) {return true}
		// Message timestamps can tie. Bind the actual last hit to the seed
		// before moving, rather than assuming insertion order broke the tie.
		hit := ui.gs_hits[last]
		for msg, i in r.messages {
			if msg.group == hit.group &&
			   msg.id == hit.msg_id &&
			   msg.text == hit.snippet {r.target = i}
		}
		if !testing.expect(t, r.target >= 0, "Last hit does not match the seed") {return true}
		fmt.eprintfln(
			"PROOF\toffscreen\tframe=%d\thits=%d\tgroup=%s\tmessage=%s\ttext=%s",
			frame,
			len(ui.gs_hits),
			hit.group,
			hit.msg_id,
			hit.snippet,
		)
		replay_key(.UP, true)
		replay_key(.UP, false)
		fmt.eprintfln("INPUT\tup\tafter=%d", frame)
		r.phase, r.issued = .Select, frame
	case .Select:
		id := nendo.id("GsHit", u32(len(r.messages) - 1))
		row := nendo.element(id)
		list, body :=
			nendo.element(nendo.id("GsList")).rect, nendo.element(nendo.id("GsBody")).rect
		want := r.messages[r.target]
		painted := replay_highlighted(commands, id, row.rect)
		snippet := false
		// The match and suffix are separate text commands on the same line.
		match: nendo.Rect
		for cmd in commands {
			if cmd.kind != .Text ||
			   cmd.text.color.a == 0 ||
			   !replay_inside(cmd.rect, row.rect) {continue}
			if cmd.text.text == "saffron" {match = cmd.rect}
			if match.width > 0 &&
			   cmd.rect.y == match.y &&
			   cmd.text.text == want.text[len("saffron"):] {snippet = true}
		}
		visible := row.found && replay_inside(row.rect, list) && replay_inside(row.rect, body)
		if !painted || !visible || !snippet || ui.gs_result != len(r.messages) {
			if frame - r.issued < 2 {return false}
			testing.expect(
				t,
				false,
				fmt.tprintf(
					"Up: expected row %d within two frames, got %d (painted=%t visible=%t snippet=%t)",
					len(r.messages),
					ui.gs_result,
					painted,
					visible,
					snippet,
				),
			)
			return true
		}
		fmt.eprintfln(
			"PROOF\tselected\tframe=%d\trow=%d\ttext=%s\tpaint=SELECTED\tbox=%v\tlist=%v\tbody=%v",
			frame,
			ui.gs_result,
			want.text,
			row.rect,
			list,
			body,
		)
		replay_key(.RETURN, true)
		replay_key(.RETURN, false)
		fmt.eprintfln("INPUT\tenter\tafter=%d", frame)
		r.phase = .Jump
	case .Jump:
		want := r.messages[r.target]
		if !testing.expect(
			t,
			!ui.gs_open &&
			ui.selected >= 0 &&
			ui.selected < len(ui.chats) &&
			ui.chats[ui.selected].group_id == want.group,
			"Enter did not open the selected conversation",
		) {return true}
		if !testing.expect_value(t, ui.timeline_error, "") {return true}
		if ui.gs_jump_pending || ui.timeline_loading {return false}
		if !testing.expect(
			t,
			ui.gs_flash_id == want.id && ui.gs_flash_group == want.group,
			"Wrong highlighted message",
		) {return true}
		view := nendo.element(nendo.id("Timeline")).rect
		for msg, i in ui.messages {
			if msg.group != want.group || msg.id != want.id {continue}
			id := nendo.id("MsgRow", u32(i))
			row := nendo.element(id)
			if !row.found || !replay_highlighted(commands, id, row.rect) {continue}
			for cmd in commands {
				if cmd.kind != .Text || cmd.text.text != want.text {continue}
				if cmd.text.color.a == 0 ||
				   !replay_inside(cmd.rect, view) ||
				   !replay_inside(cmd.rect, row.rect) {continue}
				fmt.eprintfln(
					"PROOF\tlanded\tframe=%d\tgroup=%s\tmessage=%s\ttext=%s\tpaint=SELECTED\tbox=%v",
					frame,
					msg.group,
					msg.id,
					cmd.text.text,
					cmd.rect,
				)
				r.phase = .Done
				return true
			}
		}
	case .Done:
		return true
	}
	return false
}
