package main

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "core:time"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"
import sdl "vendor:sdl3"

// SDL and nendo have process globals; run this in its own test invocation.
@(test)
login_input_required :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Import key validation")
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
		selected    = -1,
		row_menu    = -1,
		member_menu = -1,
	}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		forced_release = false
		rl.PushKey(.ENTER, false)
		delete(ui.login_error)
		delete(ui.login_input)
	}
	// Rejected input must never dereference the opaque runtime handle.
	client: marmot.Client
	defer {g_client = nil}
	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		nendo.update_scroll(.Off, {}, 1.0 / 60)
		return build_layout(ui, 0)
	}
	click :: proc(
		t: ^testing.T,
		ui: ^Ui_State,
		client: ^marmot.Client,
		name: string,
		handler: proc(_: ^Ui_State, _: ^marmot.Client) = handle_login,
	) {
		data := nendo.element(nendo.id(name))
		if !testing.expect(t, data.found, "button exists") {return}
		b := data.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		if !testing.expect(t, nendo.pointer_over(nendo.id(name)), "button is reachable") {return}
		forced_release = true
		handler(ui, client)
		forced_release = false
	}
	for _ in 0 ..< 3 {frame(&ui)}
	for name in ([]string{"LoginCreate", "LoginImportBtn", "LoginBunkerBtn", "LoginPairBtn", "LoginInput"}) {
		testing.expect(t, !nendo.element(nendo.id(name)).found, name)
	}
	testing.expect(t, nendo.element(nendo.id("LoginProxy")).found)
	{
		clipboard := sdl.GetClipboardText()
		defer {
			if clipboard != nil {sdl.SetClipboardText(cstring(clipboard))}
			sdl.free(clipboard)
		}
		sdl.SetClipboardText("previous clipboard contents")
		ui.login_error = strings.clone(
			"Couldn't use WN_RELAYS entry 2. Check the relay URL and restart the app.",
		)
		for _ in 0 ..< 3 {frame(&ui)}
		click(t, &ui, nil, "LoginErrorCopy")
		copied := sdl.GetClipboardText()
		defer sdl.free(copied)
		testing.expect_value(t, string(cstring(copied)), ui.login_error)
		delete(ui.login_error)
		ui.login_error, ui.toast_until = "", 0
	}
	g_client = &client
	resize :: proc(ui: ^Ui_State, size: [2]i32) {
		rl.SetWindowSize(size[0], size[1])
		apply_zoom(ui)
		refresh_ui_scale()
		nendo.reset_measure_cache()
		nendo.set_dimensions({f32(size[0]) / UI_ZOOM, f32(size[1]) / UI_ZOOM})
	}
	resize(&ui, {1024, 700})
	card_id := nendo.id("LoginCard")
	choices := [?]string {
		"LoginCreate",
		"LoginImportBtn",
		"LoginBunkerBtn",
		"LoginPairBtn",
		"LoginBackup",
		"LoginProxy",
	}
	for signer in ([2]bool{false, true}) {
		local_signer_found = signer
		for _ in 0 ..< 3 {frame(&ui)}
		for name in choices {
			testing.expectf(
				t,
				fully_in_scroll_view(card_id, nendo.id(name)),
				"%s must fit at 1024x700 (local signer: %v)",
				name,
				signer,
			)
		}
		if signer {testing.expect(t, fully_in_scroll_view(card_id, nendo.id("LoginLocal")))}
	}
	local_signer_found = false
	press :: proc(ui: ^Ui_State, client: ^marmot.Client, key: rl.KeyboardKey, shift := false) {
		rl.PushKey(.LEFT_SHIFT, shift)
		rl.PushKey(key, true)
		handle_login(ui, client)
		rl.PushKey(key, false)
		rl.PushKey(.LEFT_SHIFT, false)
	}
	for size in ([2][2]i32{{1024, 360}, {320, 220}}) {
		resize(&ui, size)
		kb_focus = ""
		for _ in 0 ..< 3 {frame(&ui)}
		for i := len(choices) - 1; i >= 0; i -= 1 {
			press(&ui, &client, .TAB, true)
			for _ in 0 ..< 2 {frame(&ui)}
			testing.expect_value(t, kb_focus, choices[i])
			testing.expectf(
				t,
				fully_in_scroll_view(card_id, nendo.id(choices[i])),
				"%s must be visible when focused at %v",
				choices[i],
				size,
			)
		}
		press(&ui, &client, .TAB, true)
		for _ in 0 ..< 2 {frame(&ui)}
		press(&ui, &client, .ENTER)
		for _ in 0 ..< 2 {frame(&ui)}
		testing.expect(t, ui.socks5_login_open && nendo.element(nendo.id("LoginProxyHost")).found)
		press(&ui, &client, .ESCAPE)
		for _ in 0 ..< 2 {frame(&ui)}
		testing.expect(
			t,
			!ui.socks5_login_open && fully_in_scroll_view(card_id, nendo.id("LoginProxy")),
		)
		kb_focus = "" // A mouse press clears the focus before its click.
		click(t, &ui, &client, "LoginProxy")
		for _ in 0 ..< 2 {frame(&ui)}
		testing.expect(t, ui.socks5_login_open)
		press(&ui, &client, .ESCAPE)
		for _ in 0 ..< 2 {frame(&ui)}
		testing.expect(
			t,
			kb_focus == "LoginProxy" && fully_in_scroll_view(card_id, nendo.id("LoginProxy")),
		)
		pending := Backup_Work {
			mode = .Import,
		}
		if size[0] == 1024 {
			folder, err := os.make_directory_temp("", "wn-login-backup", context.temp_allocator)
			if !testing.expect_value(t, err, nil) {return}
			defer os.remove_all(folder)
			path := strings.concatenate({folder, "/synthetic.wnbackup"}, context.temp_allocator)
			if !testing.expect_value(
				t,
				os.write_entire_file(path, "synthetic backup"),
				nil,
			) {return}
			press(&ui, &client, .TAB, true)
			for _ in 0 ..< 2 {frame(&ui)}
			for attempt in 0 ..< 3 {
				press(&ui, &client, .ENTER)
				testing.expect(t, ui.picking_backup)
				kb_focus = ""
				for _ in 0 ..< 3 {frame(&ui)}
				if attempt > 0 {backup_stage(&ui, path)}
				ui.picking_backup = false
				rl.DiscardFileDialogResult()
				for _ in 0 ..< 3 {frame(&ui)}
				if attempt > 0 {
					testing.expect_value(t, ui.backup_mode, Backup_Mode.Import)
					if attempt == 2 {ui.backup_job = &pending}
					kb_focus = ""
					rl.PushKey(.ESCAPE, true)
					handle_backup(&ui)
					rl.PushKey(.ESCAPE, false)
					for _ in 0 ..< 2 {frame(&ui)}
				}
				if ui.backup_job == nil {
					testing.expect(
						t,
						kb_focus == "LoginBackup" &&
						fully_in_scroll_view(card_id, nendo.id("LoginBackup")),
					)
				}
			}
		}
		press(&ui, &client, .TAB, true)
		press(&ui, &client, .TAB, true)
		for _ in 0 ..< 2 {frame(&ui)}
		press(&ui, &client, .SPACE)
		for _ in 0 ..< 2 {frame(&ui)}
		testing.expect_value(t, ui.login_method, Login_Method.Pair)
		testing.expect(t, fully_in_scroll_view(card_id, nendo.id("LoginInput")))
		ui.backup_job = nil
		press(&ui, &client, .ESCAPE)
		for _ in 0 ..< 2 {frame(&ui)}
		testing.expect_value(t, ui.login_method, Login_Method.Menu)
		testing.expect_value(t, kb_focus, "LoginPairBtn")
		testing.expect(
			t,
			len(ui.login_input) == 0 && fully_in_scroll_view(card_id, nendo.id("LoginPairBtn")),
		)
		if size[0] == 1024 {
			ui.backup_job = &pending
			frame(&ui)
			press(&ui, &client, .TAB)
			for _ in 0 ..< 2 {frame(&ui)}
			press(&ui, &client, .ENTER)
			for _ in 0 ..< 2 {frame(&ui)}
			testing.expect(t, ui.socks5_login_open)
			press(&ui, &client, .ESCAPE)
			for _ in 0 ..< 2 {frame(&ui)}
			testing.expect(
				t,
				kb_focus == "LoginProxy" && fully_in_scroll_view(card_id, nendo.id("LoginProxy")),
			)
			ui.backup_job = nil
		}
	}
	kb_focus = ""
	rl.SetWindowSize(1024, 700)
	UI_ZOOM = 1
	refresh_ui_scale()
	nendo.reset_measure_cache()
	nendo.set_dimensions({1024, 700})
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, &client, "LoginImportBtn")
	testing.expect_value(t, ui.login_method, Login_Method.Import)
	for _ in 0 ..< 3 {frame(&ui)}
	when LOGIN_SCAN_AVAILABLE {
		testing.expect(t, fully_in_scroll_view(nendo.id("LoginCard"), nendo.id("LoginScan")))
		handle_login(&ui, &client)
		click(t, &ui, &client, "LoginScan")
		testing.expect(t, ui.login_scan == nil, "release without a matching press cannot open a camera")
		// Present the pending state without opening a camera.
		pending := new(Login_Scan)
		ui.login_scan = pending
		for _ in 0 ..< 3 {frame(&ui)}
		testing.expect(t, nendo.element(nendo.id("LoginScanCancel")).found)
		testing.expect(t, !nendo.element(nendo.id("LoginInput")).found)
		testing.expect(t, !nendo.element(nendo.id("LoginGo")).found)
		click(t, &ui, &client, "LoginScanCancel")
		testing.expect(t, ui.login_scan == nil && pending.state == .Cancelled)
		login_scan_complete(pending)
		for _ in 0 ..< 3 {frame(&ui)}
	} else {
		testing.expect(t, !nendo.element(nendo.id("LoginScan")).found)
	}
	click(t, &ui, &client, "LoginGo")
	testing.expect_value(t, ui.login_error, "Enter your nsec to continue.")
	testing.expect(t, auth_job == nil)
	commands := frame(&ui)
	visible := false
	for command in commands {
		if command.kind != .Text {continue}
		text := command.text.text
		if text == "Enter your nsec to continue." {visible = true}
	}
	testing.expect(t, visible, "required-key feedback is rendered on the next frame")
	// Keyboard submission takes the same path, including repeated attempts.
	delete(ui.login_error); ui.login_error = ""
	rl.PushKey(.ENTER, true)
	handle_login(&ui, &client)
	rl.PushKey(.ENTER, false)
	testing.expect_value(t, ui.login_error, "Enter your nsec to continue.")
	testing.expect(t, auth_job == nil)
	// Accounts uses the same form while another identity is already selected.
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	defer delete(ui.accounts)
	ui.add_account_open = true
	for language in ([]string{"en", "it", "de", "ja", "ko", "fi"}) {
		set_locale(language)
		rl.PushKey(.ENTER, true)
		handle_login(&ui, &client)
		rl.PushKey(.ENTER, false)
		testing.expect_value(t, ui.login_error, tr("Enter your nsec to continue."))
		testing.expect(t, auth_job == nil)
	}
	set_locale("en")
	// A valid public address still cannot sign in.
	delete(ui.login_error); ui.login_error = ""
	public_key: [32]u8
	public_key[0] = 1
	append(&ui.login_input, bech32_encode("npub", public_key[:]))
	frame(&ui)
	click(t, &ui, &client, "LoginGo")
	testing.expect_value(
		t,
		ui.login_error,
		"That key isn't an nsec. Double-check it and try again.",
	)
	testing.expect(t, auth_job == nil)
	// Both sign-in surfaces submit through the real Bunker button and Enter.
	for adding in ([]bool{false, true}) {
		ui.add_account_open = adding
		ui.account_ref = adding ? "offline-fixture" : ""
		if !adding {clear(&ui.accounts)} else {append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})}
		ui.login_method = .Menu
		for _ in 0 ..< 3 {frame(&ui)}
		if adding {
			click(t, &ui, &client, "LoginExisting")
			for _ in 0 ..< 3 {frame(&ui)}
		}
		click(t, &ui, &client, "LoginBunkerBtn")
		testing.expect_value(t, ui.login_method, Login_Method.Bunker)
		for language in ([]string{"en", "it", "de", "ja", "ko", "fi"}) {
			set_locale(language)
			for input in ([]string{"", " 	\r\n", "\u00a0\u2003"}) {
				clear(&ui.login_input)
				append(&ui.login_input, ..transmute([]u8)input)
				for keyboard in ([]bool{false, true}) {
					delete(ui.login_error); ui.login_error = ""
					for _ in 0 ..< 3 {frame(&ui)}
					if keyboard {
						rl.PushKey(.ENTER, true)
						handle_login(&ui, &client)
						rl.PushKey(.ENTER, false)
					} else {click(t, &ui, &client, "LoginGo")}
					if !testing.expect_value(
						t,
						ui.login_error,
						tr("Enter your bunker link to continue."),
					) {return}
					testing.expect(t, auth_job == nil)
					testing.expect_value(t, string(ui.login_input[:]), input)
					commands := frame(&ui)
					visible := false
					for command in commands {
						if command.kind != .Text {continue}
						text := command.text.text
						if text == tr("Enter your bunker link to continue.") {visible = true}
					}
					testing.expect(
						t,
						visible,
						"required-link feedback is rendered on the next frame",
					)
				}
			}
		}
	}
	set_locale("en")
	// Pair retains its existing empty-input behavior, without Bunker feedback.
	phone_back_action(&ui)
	testing.expect_value(t, ui.login_method, Login_Method.Existing)
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, &client, "LoginPairBtn")
	testing.expect_value(t, string(ui.login_input[:]), string(DEFAULT_RELAYS[0]))
	clear(&ui.login_input)
	rl.PushKey(.ENTER, true)
	handle_login(&ui, &client)
	rl.PushKey(.ENTER, false)
	testing.expect_value(t, ui.login_error, "")
	testing.expect(t, auth_job == nil)
	policy_home, policy_err := os.make_directory_temp(
		"",
		"wn-signer-relay-policy",
		context.temp_allocator,
	)
	if !testing.expect(t, policy_err == nil) {return}
	defer os.remove_all(policy_home)
	policy_previous_home := data_home
	data_home = policy_home
	defer if data_home == policy_home {vault_lock(); data_home = policy_previous_home}
	if !testing.expect_value(t, vault_create("disposable-test-password"), Vault_Err.None) {return}
	policy_client := test_client_open(t, policy_home)
	if policy_client == nil {return}
	bunker :: "bunker://79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
	for attempt in ([]struct {
			url, feedback: string,
			keyboard:      bool,
			method:        Login_Method,
		}{{"WSS://signer.ONION:443/ws", "Remote signing doesn't support onion relays", true, .Pair}, {"wss://signer。onion:443/ws", "Remote signing doesn't support onion relays", true, .Pair}, {"wss://signer.onion:bad", "Enter a valid address", false, .Pair}, {bunker + "?relay=wss%3A%2F%2Frelay.example&relay=wss%3A%2F%2Fsigner.OnIoN%3A443", "Remote signing doesn't support onion relays", false, .Bunker}, {bunker + "?relay=wss%3A%2F%2Fsigner.onion&secret=%00", "Couldn't complete the signer request", true, .Bunker}, {bunker + "?relay=wss%3A%2F%2Frelay.example%3Abad&relay=wss%3A%2F%2Fsigner.onion", "Couldn't complete the signer request", true, .Bunker}}) {
		ui.login_method = attempt.method
		ed_set(&ui, &ui.login_input, attempt.url)
		for _ in 0 ..< 3 {frame(&ui)}
		if attempt.keyboard {
			rl.PushKey(.ENTER, true)
			handle_login(&ui, policy_client)
			rl.PushKey(.ENTER, false)
		} else {
			click(t, &ui, policy_client, "LoginGo")
		}
		testing.expect_value(t, string(ui.login_input[:]), attempt.url)
		testing.expect(t, auth_job == nil)
		visible := false
		for command in frame(&ui) {
			if command.kind ==
			   .Text {visible ||= strings.contains(command.text.text, attempt.feedback)}
		}
		testing.expect(t, visible, attempt.url)
	}
	testing.expect_value(
		t,
		signer_relay_warning(
			policy_client,
			.Bunker,
			bunker + "?relay=wss%3A%2F%2Frelay.example%2Fpage.onion&secret=not-a-relay.onion",
		),
		"",
	)
	testing.expect_value(
		t,
		signer_relay_warning(
			policy_client,
			.Bunker,
			"bunker://not-a-key?relay=wss%3A%2F%2Fsigner.onion",
		),
		"",
	)
	marmot.client_free(policy_client)
	vault_lock()
	data_home = policy_previous_home
	for expected in ([]Login_Method{.Existing, .Menu}) {
		for _ in 0 ..< 3 {frame(&ui)}
		click(t, &ui, &client, "LoginBack")
		testing.expect_value(t, ui.login_method, expected)
		testing.expect(t, ui.add_account_open)
	}
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, &client, "LoginBack")
	testing.expect(t, !ui.add_account_open)

	ui.page = .Profile
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, &client, "PrAddAccount", handle_pages)
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, &client, "LoginExisting")
	// Desktop navigation dismisses Add account without walking the Back stack.
	ui.add_account_open = false
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, &client, "PrAddAccount", handle_pages)
	for _ in 0 ..< 3 {frame(&ui)}
	testing.expect(
		t,
		nendo.element(nendo.id("LoginCreate")).found,
		"reopening Add account offers both account choices",
	)

	home, err := os.make_directory_temp("", "wn-starter-review", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	previous_home := data_home
	data_home = home
	defer {vault_lock(); data_home = previous_home}
	if !testing.expect_value(t, vault_create("disposable-test-password"), Vault_Err.None) {return}
	local_relays := []cstring{TEST_RELAY}
	previous_relays := DEFAULT_RELAYS
	DEFAULT_RELAYS = local_relays
	defer DEFAULT_RELAYS = previous_relays
	runtime_client := test_client_open(t, home, local_relays)
	if runtime_client == nil {return}
	defer marmot.client_free(runtime_client)
	defer auth_stop()

	g_client = runtime_client
	ui.account_ref, ui.add_account_open, ui.login_method = "", false, .Menu
	clear(&ui.accounts)
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, runtime_client, "LoginCreate")
	started := time.tick_now()
	for auth_job != nil &&
	    auth_job.starter_phase == .Prepare &&
	    time.tick_since(started) < 5 * time.Second {
		time.sleep(time.Millisecond)
		drain_auth(&ui, runtime_client)
	}
	if !testing.expect(
		t,
		auth_job != nil && auth_job.starter_phase == .Review,
		ui.login_error,
	) {return}
	for size in ([2][2]i32{{1024, 700}, {390, 740}}) {
		rl.SetWindowSize(size[0], size[1])
		nendo.set_dimensions({f32(size[0]), f32(size[1])})
		for _ in 0 ..< 2 {frame(&ui)}
		picture := nendo.element(nendo.id("LoginStarterPicture"))
		publish := nendo.element(nendo.id("LoginCreatePublish"))
		testing.expect(t, picture.found && publish.found && picture.rect.y < publish.rect.y)
	}
	publish := nendo.element(nendo.id("LoginCreatePublish")).rect
	x, y := publish.x + publish.width / 2, publish.y + publish.height / 2
	rl.InjectFinger(.Down, x, y)
	rl.InjectFinger(.Up, x, y)
	_ = rl.WindowShouldClose()
	nendo.set_pointer({x, y}, .Up)
	handle_login(&ui, runtime_client)
	_ = rl.WindowShouldClose()
	if !testing.expect(
		t,
		auth_job != nil && auth_job.starter_phase == .Review,
		"queued input cannot authorize a newly drawn button",
	) {return}

	if !testing.expect(t, len(ui.login_input) > 0, "review shows a generated name") {return}
	input := nendo.element(nendo.id("LoginInput")).rect
	nendo.set_pointer({input.x + input.width / 2, input.y + input.height / 2}, .Down)
	rl.UseMouse()
	before := len(ui.login_input)
	rl.PushChar('x')
	forced_press = true
	handle_login(&ui, runtime_client)
	forced_press = false
	text_drag = nil
	testing.expect_value(t, len(ui.login_input), before + 1)
	rl.PushKey(.ENTER, true)
	handle_login(&ui, runtime_client)
	rl.PushKey(.ENTER, false)
	if !testing.expect(
		t,
		auth_job != nil && auth_job.starter_phase == .Review,
		"Enter in the name field must not publish",
	) {return}
	picture := nendo.element(nendo.id("LoginStarterPicture")).rect
	rl.InjectFinger(.Down, picture.x + picture.width / 2, picture.y + picture.height / 2)
	rl.InjectFinger(.Up, x, y)
	_ = rl.WindowShouldClose()
	nendo.set_pointer({x, y}, .Up)
	if !testing.expect(
		t,
		mouse_released() && nendo.pointer_over(nendo.id("LoginCreatePublish")),
		"the batched release reached the consent button",
	) {return}
	handle_login(&ui, runtime_client)
	_ = rl.WindowShouldClose()
	rl.UseMouse()
	if !testing.expect(
		t,
		auth_job != nil && auth_job.starter_phase == .Review,
		"a coalesced press outside the button must not authorize publication",
	) {return}

	rl.SetWindowSize(320, 220)
	nendo.set_dimensions({320, 220})
	for _ in 0 ..< 3 {frame(&ui)}
	card := nendo.element(nendo.id("LoginCard")).rect
	field := nendo.element(nendo.id("LoginInput")).rect
	testing.expect(
		t,
		field.y >= card.y && field.y + field.height <= card.y + card.height,
		"focused name stays visible above the keyboard",
	)
	rl.PushKey(.TAB, true)
	handle_login(&ui, runtime_client)
	rl.PushKey(.TAB, false)
	rl.PushKey(.ENTER, true)
	handle_login(&ui, runtime_client)
	rl.PushKey(.ENTER, false)
	testing.expect(t, auth_job == nil && ui.account_ref == "")
	for _ in 0 ..< 2 {frame(&ui)}
	testing.expect(
		t,
		kb_focus == "LoginCreate" && fully_in_scroll_view(card_id, nendo.id("LoginCreate")),
	)
	accounts: ^marmot.Account_Summary_List
	if testing.expect_value(
		   t,
		   marmot.list_accounts(runtime_client, &accounts),
		   marmot.Status.OK,
	   ) &&
	   accounts != nil {
		defer marmot.account_summary_list_free(accounts)
		testing.expect_value(t, accounts.len, uint(0))
	}
	rl.SetWindowSize(390, 740)
	nendo.set_dimensions({390, 740})
	session: marmot.Nip46_Session
	job: Auth_Job
	auth_job = &job
	defer {auth_job = nil}
	for tc in ([]struct {
			method:          Login_Method,
			stage:           Auth_Stage,
			heading, active: string,
		}{{.Import, .Check_Accounts, "Checking accounts on this device", "Check saved accounts"}, {.Import, .Sign_In, "Signing you in", "Sign in"}, {.Pair, .Prepare_Code, "Preparing your pairing code", "Connect signer"}, {.Pair, .Sign_In, "Signing you in", "Sign in"}, {.Local, .Save_Signer, "Saving your signer on this device", "Save signer"}, {.Create, .Create_Account, "Creating your account", "Create account"}, {.Create, .Upload_Photo, "Uploading your profile photo", "Upload photo"}, {.Create, .Publish_Profile, "Publishing your profile", "Publish profile"}}) {
		job.method, job.stage, job.starter_phase = tc.method, tc.stage, .Create
		job.session = tc.method == .Pair ? &session : nil
		commands := frame(&ui)
		heading, active := false, false
		for command in commands {
			if command.kind != .Text {continue}
			heading ||= command.text.text == tc.heading
			active ||=
				command.text.text == tc.active &&
				command.text.font == FONT_TITLE &&
				command.text.size == 11
		}
		testing.expect(t, heading && active, tc.heading)
		rl.BeginDrawing()
		render_nendo(commands)
		rl.EndDrawing()
	}
}
