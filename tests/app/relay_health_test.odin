package main

import "base:runtime"
import "core:testing"
import "core:thread"

import "nendo"
import rl "sdlrl"

@(test)
relay_health_worker :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 900, "Relay health")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1024, 900})
	defer delete(memory)
	client, _ := temp_test_client(t)
	if client == nil {return}
	defer health_stop()

	ui := Ui_State {
		page             = .Settings,
		settings_section = .Connection,
		selected         = -1,
		selected_contact = -1,
	}
	ui.prefs = default_prefs()
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}

	health_check(&ui, nil)
	testing.expect(t, !health_checking)
	testing.expect_value(t, ui.client_status_kind, Status_Kind.Error)

	health_tick(&ui, client)
	if !testing.expect(t, health_job != nil) {return}
	thread.join(health_job.worker)
	ui.client_status = ""
	health_check(&ui, client)
	nendo.begin()
	settings_network(&ui)
	nendo.end(0)
	testing.expect(t, nendo.element(nendo.id("NetRefreshProgress")).found)
	health_tick(&ui, client)
	testing.expect(t, !ui.health_ok, "a poll from before the request is discarded")
	testing.expect(t, health_checking)
	if !testing.expect(t, health_job != nil) {return}
	thread.join(health_job.worker)
	health_tick(&ui, client)
	testing.expect(t, ui.health_ok && !health_checking)
	testing.expect_value(t, ui.client_status_kind, Status_Kind.Info)
	testing.expect(t, ui.client_status != "")
	testing.expect(t, health_job == nil)

	health_check(&ui, client)
	health_tick(&ui, client)
	health_stop()
	testing.expect(t, health_job == nil && !health_checking)
}
