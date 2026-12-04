package main

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
profile_load_switch_and_refresh :: proc(t: ^testing.T) {
	if !test_isolated("profile_load_switch_and_refresh") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1100, 900, "Profile loading")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1100, 900})
	defer delete(memory)

	dir, err := os.make_directory_temp("/tmp", "wn-profile-load-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	deployment: ^marmot.Deployment
	if !testing.expect_value(t, marmot.deployment_white_noise(&deployment), .OK) {return}
	defer marmot.deployment_free(deployment)
	client: ^marmot.Client
	store := vault_secret_store()
	if !testing.expect_value(t, marmot.client_new_with_secret_store(
		strings.clone_to_cstring(dir, context.temp_allocator), nil, 0, &store, deployment, &client,
	), .OK) {return}
	defer marmot.client_free(client)

	NPUB :: "npub1klkk3vrzme455yh9rl2jshq7rc8dpegj3ndf82c3ks2sk40dxt7qulx3vt"
	ui := Ui_State{page = .Profile, account_ref = mention_hex(NPUB)}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	defer profile_load_reset(&ui)
	defer profile_load_stop(&ui)
	defer {
		delete(ui.name_input); delete(ui.about_input)
		delete(ui.nip05_input); delete(ui.lud16_input)
	}

	marmot.strict_ui_begin()
	defer marmot.strict_ui_end()
	ed_set(&ui, &ui.name_input, "Previous draft")
	ui.page = .Settings
	settings_edit_profile(&ui, client)
	phone_back_action(&ui)
	testing.expect_value(t, ui.page, Page.Settings)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	testing.expect(t, !ui.profile_edit_wait, "Back cancels the edit without discarding a draft")
	ui.page = .Profile
	request_profile_edit(&ui, client)
	nendo.begin()
	profile_pane(&ui)
	nendo.end(0)
	testing.expect(t, nendo.element(nendo.id("ProfileLoadProgress")).found)
	testing.expect(t, !nendo.element(nendo.id("ProfileForm")).found)
	profile_load_drain(&ui, client)

	// A result from before a switch away and back has the same account id.
	profile_load_reset(&ui)
	request_profile_edit(&ui, client)
	deadline := time.tick_now()
	for !thread.is_done(ui.profile_job.worker) && time.tick_since(deadline) < 2 * time.Second {
		time.sleep(time.Millisecond)
	}
	if !testing.expect(t, thread.is_done(ui.profile_job.worker)) {return}
	profile_load_drain(&ui, client)
	testing.expect(t, !ui.profile.loaded && !ui.profile.editing, "discard the old result even for the same key")

	drain := proc(t: ^testing.T, ui: ^Ui_State, client: ^marmot.Client) -> bool {
		deadline := time.tick_now()
		for ui.profile_pending && time.tick_since(deadline) < 2 * time.Second {
			time.sleep(time.Millisecond)
			profile_load_drain(ui, client)
		}
		return testing.expect(t, !ui.profile_pending, "profile worker completed")
	}
	if !drain(t, &ui, client) {return}
	testing.expect_value(t, ui.profile.npub, NPUB)
	testing.expect(t, ui.profile.editing, "enter the editor after the snapshot is ready")
	ed_set(&ui, &ui.name_input, "Unpublished draft")

	reload_profile(&ui, client)
	testing.expect_value(t, ui.profile.npub, NPUB)
	if !drain(t, &ui, client) {return}
	testing.expect_value(t, string(ui.name_input[:]), "Unpublished draft")

	reload_profile(&ui, client)
	profile_load_drain(&ui, client)
	profile_load_stop(&ui)
	testing.expect(t, ui.profile_job == nil && !ui.profile_pending)
}
