package main

import geo_test_runtime "base:runtime"
import geo_test_sync "core:sync"
import "core:testing"

@(test)
geo_hidpi_tiles :: proc(t: ^testing.T) {
	for row in ([]struct {
			zoom:            int,
			scale:           f32,
			tile_zoom, size: int,
		}{{15, 1, 15, 256}, {15, 1.25, 15, 256}, {15, 1.5, 16, 128}, {15, 2, 16, 128}, {18, 2, 19, 128}, {19, 2, 19, 256}}) {
		tile_zoom, size := geo_tile_grid(row.zoom, row.scale)
		testing.expect_value(t, tile_zoom, row.tile_zoom)
		testing.expect_value(t, size, row.size)
	}
}

@(test)
geo_repeated_link_views :: proc(t: ^testing.T) {
	geo_test_sync.lock(&nendo_test_mutex)
	defer geo_test_sync.unlock(&nendo_test_mutex)
	old_views, old_ui, old_owner, old_scale := geo_views, g_ui, geo_owner, UI_SCALE
	old_busy := geo_place_busy
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 4096, {800, 700})
	defer {
		nendo.set_context(previous)
		for key in geo_views {delete(key)}
		delete(geo_views)
		delete(memory)
		geo_views, g_ui, geo_owner, UI_SCALE = old_views, old_ui, old_owner, old_scale
		geo_place_busy = old_busy
	}
	ui: Ui_State
	ui.prefs.map_consent = true
	geo_views, g_ui, geo_owner, UI_SCALE = nil, &ui, "message", 2
	geo_place_busy = true
	URL :: "https://www.openstreetmap.org/#map=15/52.5/13.4"
	link, _ := geo_ref(URL)
	build :: proc(link: Geo_Link) {
		geo_pass_begin()
		nendo.begin()
		geo_card(1, URL, link)
		geo_card(2, URL, link)
		_ = nendo.end(0)
	}
	build(link)
	testing.expect_value(t, len(geo_views), 2)
	testing.expect_value(t, nendo.element(nendo.id("GeoTile", 32)).rect.width, f32(GEO_TILE / 2))

	geo_pass_begin()
	first, second := geo_card_key(URL), geo_card_key(URL)
	testing.expect(t, first != second)
	geo_zoom(&geo_views[first], 1, {})
	testing.expect_value(t, geo_views[first].zoom, 16)
	testing.expect_value(t, geo_views[second].zoom, 15)
	geo_pass_begin()
	testing.expect_value(t, geo_card_key(URL), first)
	testing.expect_value(t, geo_card_key(URL), second)
}

@(test)
geo_picker_transitions :: proc(t: ^testing.T) {
	geo_test_sync.lock(&nendo_test_mutex)
	defer geo_test_sync.unlock(&nendo_test_mutex)
	old_views := geo_views
	geo_views = nil
	defer {
		for key in geo_views {delete(key)}
		delete(geo_views)
		geo_views = old_views
	}
	ui := Ui_State {
		selected    = 0,
		account_ref = "account-a",
		replying    = "reply-a",
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "group-a"})
	append(&ui.compose, ..transmute([]u8)string("unsent draft"))
	append(&ui.staged, Staged_File{name = "unsent.txt"})
	defer {delete(ui.chats); delete(ui.compose); delete(ui.staged)}
	defer geo_picker_close(&ui)

	geo_picker_open(&ui)
	testing.expect(t, geo_picker_valid(&ui))
	testing.expect(t, !ui.location_selected, "the neutral starting point must not be sendable")
	testing.expect(t, !ui.prefs.map_consent, "opening a picker must not grant map consent")

	// A device fix may be outside the map projection's latitude range.
	geo_picker_center(&ui, {-89, 179.5})
	testing.expect_value(t, ui.location_pin, Geo_Point{-89, 179.5})
	testing.expect(t, ui.location_selected)
	request := ui.location_request
	ui.location_busy = true
	geo_picker_select(&ui, geo_settle({1.25, 0.5}))
	testing.expect(
		t,
		ui.location_request > request,
		"manual selection invalidates the pending fix",
	)
	testing.expect(t, !ui.location_busy)
	testing.expect(t, abs(ui.location_pin.lat) < 0.000001)
	testing.expect_value(t, ui.location_pin.lon, f64(-90))

	ui.account_ref = "account-b"
	testing.expect(t, !geo_picker_valid(&ui), "an account change must invalidate the destination")
	ui.account_ref = "account-a"
	ui.chats[0].group_id = "group-b"
	testing.expect(
		t,
		!geo_picker_valid(&ui),
		"a conversation change must invalidate the destination",
	)
	ui.chats[0].group_id = "group-a"
	append(&ui.thread_stack, Thread_Root{id = "thread-a", group = "group-a"})
	testing.expect(t, !geo_picker_valid(&ui), "a thread change must invalidate the destination")
	delete(ui.thread_stack)
	ui.thread_stack = nil

	geo_picker_close(&ui)
	testing.expect(t, !ui.location_open)
	testing.expect_value(t, string(ui.compose[:]), "unsent draft")
	testing.expect_value(t, ui.staged[0].name, "unsent.txt")
	testing.expect_value(t, ui.replying, "reply-a")
	geo_picker_open(&ui)
	testing.expect(
		t,
		!ui.location_selected,
		"reopening must not reuse a previously selected location",
	)
	ui.editing = "existing-message"
	testing.expect(t, !geo_picker_valid(&ui), "sharing must not send while editing a message")
}

@(test)
geo_view_survives_second_pass :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = geo_test_runtime.default_context().allocator
	UI_ZOOM, UI_SCALE = 1, 1
	memory: []u8
	init_layout(&memory, 32768, {1200, 800})
	ui := Ui_State {
		row_menu         = -1,
		member_menu      = -1,
		selected_contact = -1,
	}
	ui.prefs.rail_w = RAIL_W_MIN
	ui.prefs.map_consent, ui.prefs.link_previews = true, true
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "test", title = "Maps"})
	text := "https://www.openstreetmap.org/#map=15/52.5/13.4"
	append(
		&ui.messages,
		Msg_Ui {
			id = strings.clone("message"),
			sender = strings.clone("Alice"),
			body = strings.clone(text),
			blocks = parse_md_text(text),
		},
	)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	build_layout(&ui, 0)
	if !testing.expect_value(t, len(geo_views), 1) {return}
	for _, &view in geo_views {view.zoom = 12}
	build_layout(&ui, 0)
	build_layout(&ui, 0)
	testing.expect_value(t, len(geo_views), 1)
	for _, view in geo_views {testing.expect_value(t, view.zoom, 12)}
}
