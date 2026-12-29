package main

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(private = "file")
EXPORT_ACCOUNT :: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"

@(test)
profile_export_images :: proc(t: ^testing.T) {
	npub := hex_npub(EXPORT_ACCOUNT)
	defer delete(npub)
	testing.expect(t, profile_export_png(.Profile, "", "") == nil)
	testing.expect(t, profile_export_png(.Profile, EXPORT_ACCOUNT, "wrong") == nil)

	for kind in Profile_Export {
		png := profile_export_png(kind, EXPORT_ACCOUNT, npub)
		if !testing.expect(t, len(png) > 0) {return}
		uri := fmt.tprintf("marmot://profile/%s?from=qr", npub)
		if kind == .Invite {
			uri = "https://www.whitenoise.chat/download"
			testing.expect(t, slice.equal(png, profile_export_png(.Invite, "", "")))
		}
		qr, ok := qr_image(uri)
		if !testing.expect(t, ok) {return}
		card := rl.LoadImageFromMemory(".png", raw_data(png), i32(len(png)))
		defer rl.UnloadImage(card)
		if !testing.expect(t, card.data != nil && card.width == qr.width && card.height > qr.height) {
			return
		}
		start := (card.height - qr.height) * card.width * 4
		size := qr.width * qr.height * 4
		testing.expect(t, slice.equal(card.data[start:start + size], qr.data[:size]))
	}
}

@(test)
profile_export_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(900, 1400, "Profile exports")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {900, 1400})
	defer delete(memory)
	ui := Ui_State{page = .Profile, account_ref = EXPORT_ACCOUNT}
	ui.profile.name = "River"
	ui.profile.npub = hex_npub(EXPORT_ACCOUNT)
	defer delete(ui.profile.npub)
	ui.profile.qr = qr_texture(ui.profile.npub)
	defer {rl.UnloadTexture(ui.profile.qr^); free(ui.profile.qr)}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	for width in ([]f32{900, 350}) {
		rl.SetWindowSize(i32(width), 1400)
		nendo.set_dimensions({width, 1400})
		for _ in 0 ..< 3 {
			nendo.begin()
			profile_pane(&ui)
			nendo.end(0)
		}
		profile := nendo.element(nendo.id("SaveProfileCard"))
		invite := nendo.element(nendo.id("SaveAppInvite"))
		testing.expect(t, profile.found && invite.found)
		testing.expect(t, profile.rect.y + profile.rect.height < invite.rect.y)
		for button in ([]string{"SaveProfileCard", "SaveAppInvite"}) {
			rect := nendo.element(nendo.id(button)).rect
			testing.expect(t, rect.x >= 0 && rect.x + rect.width <= width)
		}
	}
}
