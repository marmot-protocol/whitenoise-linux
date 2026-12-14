package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "nendo"
import rl "sdlrl"

// SDL and nendo own process globals. The canonical suite runs this alone.
@(test)
invite_input_dispatch :: proc(t: ^testing.T) {
	if !test_isolated("invite_input_dispatch") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Invite input")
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
		show_members        = true,
		info_tab            = .Members,
		row_menu            = -1,
		member_menu         = -1,
		member_nick         = -1,
		selected_contact    = -1,
		audit_scanned       = true,
		group_relays_status = .Ready,
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	append(&ui.chats, Chat_Row_Ui{group_id = "offline-group", title = "Example group"})
	append(&ui.members, Member_Ui{is_self = true, is_admin = true, name = "You"})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		forced_release, text_field_live = false, false
		rl.PushKey(.ENTER, false)
	}
	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		banner_tick(ui)
		return build_layout(ui, 0)
	}
	click :: proc(t: ^testing.T, id: string) -> bool {
		data := nendo.element(nendo.id(id))
		if !testing.expect(t, data.found, id) {return false}
		b := data.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		return testing.expect(t, nendo.pointer_over(nendo.id(id)), id)
	}
	error := "Couldn't invite the member. Enter a public key or verified address and try again."
	for input in ([]string{"", " \t\n", "\u3000"}) {
		for keyboard in ([]bool{false, true}) {
			ed_set(&ui, &ui.invite_input, input)
			ui.focus = keyboard ? .Invite : .Rename
			ui.client_status, ui.banner, ui.banner_seen = "", "", ""
			for _ in 0 ..< 3 {frame(&ui)}
			if keyboard {
				rl.PushKey(.ENTER, true)
			} else {
				if !click(t, "InviteBtn") {return}
				forced_release = true
			}
			handle_members(&ui, nil)
			forced_release = false
			rl.PushKey(.ENTER, false)
			commands := frame(&ui)
			testing.expect_value(t, ui.nip05_ticket, 0)
			testing.expect_value(t, string(ui.invite_input[:]), input)
			testing.expect(t, ui.show_members)
			// Blank input keeps the Invite button in its idle style.
			idle := false
			for command in commands {
				if command.id != nendo.id("InviteBtn").id || command.kind != .Rectangle {continue}
				idle = command.rectangle.color == ROW_BG
			}
			testing.expect(t, idle, "blank invite button is idle")
			if !keyboard {
				// A click on the idle button does nothing.
				testing.expect_value(t, ui.client_status, "")
				testing.expect_value(t, ui.banner, "")
				testing.expect_value(t, ui.focus, Focus.Rename)
				continue
			}
			testing.expect_value(t, ui.client_status, error)
			testing.expect_value(t, ui.client_status_kind, Status_Kind.Error)
			testing.expect_value(t, ui.focus, Focus.Invite)
			visible := false
			for command in commands {
				if command.kind != .Text {continue}
				text := command.text.text
				visible ||= strings.contains(text, error)
			}
			testing.expect(t, visible, "required-input feedback is rendered")
			if ui.banner == "" {continue}
			if !click(t, "BannerClose") {return}
			forced_release = true
			// Match the main loop's BannerClose dispatch.
			if clicked("BannerClose") {ui.banner = ""}
			forced_release = false
			frame(&ui)
			testing.expect_value(t, ui.banner, "")
			handle_members(&ui, nil)
			frame(&ui)
			testing.expect_value(t, ui.banner, "")
			// The same rejected action rearms a dismissed banner.
			rl.PushKey(.ENTER, true)
			handle_members(&ui, nil)
			rl.PushKey(.ENTER, false)
			frame(&ui)
			testing.expect_value(t, ui.banner, error)
		}
	}
	ui.show_members = false
	frame(&ui)
	testing.expect(t, ui.banner == error, "Closing Members stays in the same chat")
	ui.page = .Contacts
	frame(&ui)
	testing.expect(t, ui.banner == "", "The invite error is not shown in People")
	ui.page = .Chats
	ui.show_members = true
	frame(&ui)
	testing.expect(t, ui.banner == "", "Returning does not resurrect the error")
	ui.new_chat_open = true
	ui.nc_page = .Group
	set_status(&ui, error, .Error)
	banner_tick(&ui)
	selected := ui.selected
	ui.selected = -1
	banner_tick(&ui)
	testing.expect_value(t, ui.banner, error)
	ui.nc_page = .Contacts
	banner_tick(&ui)
	testing.expect_value(t, ui.banner, "")
	ui.new_chat_open = false
	ui.selected = selected

	// Permissions and unrelated Enter presses still leave the action alone.
	for allowed in ([]bool{false, true}) {
		ui.members[0].is_admin = allowed
		ui.focus = allowed ? .Compose : .Invite
		ui.client_status, ui.banner, ui.banner_seen = "", "", ""
		rl.PushKey(.ENTER, true)
		handle_members(&ui, nil)
		rl.PushKey(.ENTER, false)
		testing.expect_value(t, ui.client_status, "")
	}

	dir, err := os.make_directory_temp("", "wn-invite-input-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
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

	for focus in ([]Focus{.Invite, .Rename}) {
		ui.info_tab = focus == .Invite ? .Members : .Settings
		ui.focus = focus
		buf := active_buf(&ui)
		ed_set(&ui, buf, "Saved draft")
		ui.group_relays_status = .Loading
		frame(&ui)
		text_field_live = false
		rl.PushChar('!')
		handle_chat(&ui, client)
		testing.expect_value(t, string(buf[:]), "Saved draft")
		testing.expect(t, !text_field_live)
		// The next SDL frame discards input that no field consumed.
		for rl.GetCharPressed() != 0 {}

		ui.group_relays_status = .Ready
		frame(&ui)
		rl.PushChar('?')
		handle_chat(&ui, client)
		testing.expect_value(t, string(buf[:]), "Saved draft?")
		testing.expect(t, text_field_live)
	}
}
