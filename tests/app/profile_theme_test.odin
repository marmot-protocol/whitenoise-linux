package main

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:thread"

import "nendo"
import rl "sdlrl"

@(test)
profile_theme_and_shapes :: proc(t: ^testing.T) {
	raw := `{"kind":16767,"tags":[["c","#123456","background"],["c","#f1f2f3","text"],["c","#abcdef","primary"],["f","Body","https://example.org/body.woff2"],["f","Title","https://example.org/title.otf","title"],["bg","url https://example.org/tile.png","mode tile","m image/png"]]}`
	theme := profile_theme_parse(raw)
	defer {delete(theme.background); for font in theme.fonts {delete(font)}}
	testing.expect_value(t, theme.colors[0], nendo.Color{18, 52, 86, 255})
	testing.expect_value(t, theme.colors[1], nendo.Color{241, 242, 243, 255})
	testing.expect_value(t, theme.fonts[0], "https://example.org/body.woff2")
	testing.expect_value(t, theme.fonts[1], "https://example.org/title.otf")
	testing.expect(t, theme.tile && theme.background == "https://example.org/tile.png")
	for bad in ([]string{"{}", `{"kind":0,"tags":[]}`, `{"kind":16767,"content":"{\"background\":\"red\"}"}`, `{"kind":16767,"tags":[["c","#123456","background"],["c","#ffffff","text"],["c","#nope00","primary"]]}`, `{"kind":16767,"tags":[["c","#123456","background"],["c","#ffffff","text"],["c","#111111","primary"],["c","#222222","primary"]]}`}) {
		testing.expect(
			t,
			profile_theme_parse(bad).colors[0].a == 0,
			"incomplete or malformed themes must leave the app palette intact",
		)
	}
	for url in ([]string{"file:///etc/passwd", "javascript:alert(1)", "https://example.org/\nheader", "data:image/png,abc"}) {
		testing.expect(t, !profile_asset_url(url))
	}
	before := BG
	old := profile_palette(profile_colors(theme))
	testing.expect_value(t, BG, theme.colors[0])
	profile_palette(old)
	testing.expect_value(t, BG, before)
	for tc in ([][2]string{{`{"shape":"⭐"}`, "⭐"}, {`{"shape":"🐱"}`, "🐱"}, {`{"shape":"🇮🇹"}`, "🇮🇹"}, {`{"shape":"👩🏽‍💻"}`, "👩🏽‍💻"}, {`{"shape":"1️⃣"}`, "1️⃣"}, {`{"shape":"circle"}`, ""}, {`{"shape":"⭐🌙"}`, ""}, {`{"shape":42}`, ""}}) {
		shape := profile_shape_parse(tc[0])
		testing.expect_value(t, shape, tc[1])
		delete(shape)
	}
	pixels := make([]u8, 64 * 64 * 4, context.temp_allocator)
	for &byte in pixels {byte = 255}
	image := rl.Image{raw_data(pixels), 64, 64}
	for shape in ([]string{"circle", "rounded", "square", "⭐", "invalid"}) {
		masked := avatar_mask_pixels(image, shape)
		testing.expect(t, masked[(32 * 64 + 32) * 4 + 3] == 255, shape)
		testing.expect(t, masked[3] == (shape == "square" ? 255 : 0), shape)
		if shape == "square" {testing.expect(t, slice.equal(masked, pixels))}
		delete(masked)
	}
	for shape in Crop_Shape {
		pixels, side := crop_circle_pixels(strings.repeat("ab", 32, context.temp_allocator), shape)
		testing.expect(t, side > 0 && len(pixels) == int(side * side * 4))
		delete(pixels)
	}
	prefs := Prefs {
		avatar_shape      = .Square,
		crop_avatar_shape = .Rounded,
	}
	encoded, err := json.marshal(prefs, allocator = context.temp_allocator)
	testing.expect(t, err == nil)
	round_trip: Prefs
	testing.expect(t, json.unmarshal(encoded, &round_trip) == nil)
	testing.expect(
		t,
		round_trip.avatar_shape == .Square && round_trip.crop_avatar_shape == .Rounded,
	)
}

@(test)
profile_theme_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1100, 950, "Profile themes")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	memory: []u8
	init_layout(&memory, 32768, {1100, 950})
	defer delete(memory)
	data_home = "/tmp/wn-profile-layout"
	for dir in ([]string{"", "/events", "/events/fonts"}) {os.make_directory(fmt.tprintf("%s%s", data_home, dir))}
	key := strings.repeat("ab", 32)
	background := "https://example.invalid/theme-background.png"
	font := "https://example.invalid/profile-font.woff2"
	sum := string(
		hex.encode(
			hash.hash_string(.SHA256, font, context.temp_allocator),
			context.temp_allocator,
		),
	)
	path := fmt.tprintf("%s/events/fonts/%s.ttf", data_home, sum)
	bytes, err := os.read_entire_file(
		"vendor/fonts/LiberationMono-Regular.ttf",
		context.temp_allocator,
	)
	testing.expect(t, err == nil && os.write_entire_file(path, bytes) == nil)
	for kind in ([2]u32{16767, 0}) {
		payload: [42]u8
		payload[2], payload[3], payload[36], payload[37] = 2, 32, 3, 4
		for &byte in payload[4:36] {byte = 0xab}
		payload[40], payload[41] = u8(kind >> 8), u8(kind)
		ref := bech32_encode("naddr", payload[:])
		raw := fmt.tprintf(
			`{{"kind":16767,"tags":[["c","#171229","background"],["c","#fff2d9","text"],["c","#ffb66d","primary"],["f","Mono","%s","body"],["f","Mono","%s","title"],["bg","url %s","mode tile","m image/png"]]}}`,
			font,
			font,
			background,
		)
		nev_cards[ref] = {
			done    = true,
			raw     = kind == 16767 ? strings.clone(raw) : "",
			content = kind == 0 ? `{"shape":"⭐"}` : "",
		}
	}
	image := rl.LoadImage("assets/whitenoise-linux.png")
	texture := rl.LoadTextureFromImage(image)
	nev_test_image(background, &texture)
	defer {nev_test_image(background, nil); rl.UnloadTexture(texture)}
	register_local_pic("test://avatar", image)
	rl.UnloadImage(image)
	ui := Ui_State {
		account_ref      = key,
		selected_contact = 0,
	}
	ui.profile = {
		name  = "Theme visitor",
		about = "A profile with Ditto colors, a tiled background and custom fonts.",
		npub  = hex_npub(key),
	}
	ui.my_pic_url = "test://avatar"
	append(
		&ui.contacts,
		Contact_Ui {
			id_hex = key,
			name = "Theme visitor",
			npub = ui.profile.npub,
			pic_url = ui.my_pic_url,
		},
	)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	// A timeline/list avatar resolves its shape before any profile has been opened.
	style := profile_style(key, .Avatar)
	testing.expect(
		t,
		style.shape == "⭐" && !style.done[0],
		"avatar lookup must not load profile themes",
	)
	photo := local_pic(ui.my_pic_url)
	ui.prefs.avatar_shape = .Square
	nendo.begin()
	avatar("OutsideProfile", 0, key, "Visitor", 42, photo)
	avatar_commands := nendo.end(0)
	for command in avatar_commands {
		if command.kind != .Image {continue}
		testing.expect(
			t,
			command.image.image == rawptr(shaped_avatar(photo, "⭐")),
			"published shapes override the local default outside profiles too",
		)
	}
	profile_style(key)
	profile_font(font)
	nev_img(background)
	for worker in send_threads {thread.join(worker); thread.destroy(worker)}
	clear(&send_threads)
	drain_nev()
	testing.expect(t, profile_font(font) >= 32 && nev_img(background) != nil)
	before := BG
	for pane in 0 ..< 3 {
		for frame in 0 ..< 3 {
			nendo.update_scroll(.Off, {}, 0)
			nendo.begin()
			if nendo.box(nendo.id("ProfileTestRoot"))(
			{width = nendo.fixed(1100), height = nendo.fixed(950), color = CARD},
			) {
				if nendo.box(nendo.id("UnstyledSidebar"))(
				{
					width = nendo.fixed(220),
					height = nendo.grow(),
					padding = nendo.pad(20),
					color = CARD,
				},
				) {
					avatar("SidebarShape", 0, key, "Visitor", 30, photo)
					nendo.text("App stays unchanged", {font = FONT_BODY, size = 14, color = TEXT})
				}
				switch pane {
				case 0:
					contacts_pane(&ui)
				case 1:
					profile_pane(&ui)
				case 2:
					if nendo.box(nendo.id("SettingsTest"))(
					{
						width = nendo.grow(),
						height = nendo.grow(),
						direction = .Column,
						padding = nendo.pad(20),
						gap = 10,
					},
					) {settings_appearance(&ui)}
				}
			}
			commands := nendo.end(0)
			testing.expect(
				t,
				BG == before,
				"profile colors must not leak to the sidebar or settings",
			)
			if pane < 2 {
				found_background, found_font := false, false
				for cmd in commands {
					if cmd.kind == .Custom &&
					   (^Model_Kind)(cmd.custom.custom)^ ==
						   .Profile_Background {found_background = true}
					if cmd.kind == .Text && cmd.text.font >= 32 {found_font = true}
				}
				testing.expect(t, found_background && found_font)
			}
			rl.BeginDrawing()
			render_nendo(commands)
			rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-profile-theme-%d.png", pane))
			rl.EndDrawing()
		}
	}
}

@(test)
profile_fonts_evict_least_recent :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(400, 300, "Profile fonts")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	home, err := os.make_directory_temp("", "wn-profile-fonts-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	previous := data_home
	data_home = home
	defer data_home = previous
	if !testing.expect_value(
		t,
		os.make_directory_all(fmt.tprintf("%s/events/fonts", home)),
		nil,
	) {return}
	mono, mono_err := os.read_entire_file(
		"vendor/fonts/LiberationMono-Regular.ttf",
		context.temp_allocator,
	)
	sans, sans_err := os.read_entire_file(
		"vendor/fonts/LiberationSans-Regular.ttf",
		context.temp_allocator,
	)
	if !testing.expect(t, mono_err == nil && sans_err == nil) {return}
	load :: proc(t: ^testing.T, index: int, bytes: []u8) -> u16 {
		url := fmt.tprintf("https://example.invalid/%d.woff2", index)
		sum := hash.hash_string(.SHA256, url, context.temp_allocator)
		name := string(hex.encode(sum, context.temp_allocator))
		path := fmt.tprintf("%s/events/fonts/%s.ttf", data_home, name)
		testing.expect(t, os.write_entire_file(path, bytes) == nil)
		anim_frame += 1
		profile_font(url)
		for worker in send_threads {thread.join(worker); thread.destroy(worker)}
		clear(&send_threads)
		return profile_font(url)
	}
	width :: proc(id: u16) -> f32 {return rl.MeasureTextLine(id, 20, "iiii", 0).x}
	ids: [PROFILE_FONTS_MAX]u16
	for &id, i in ids {id = load(t, i, mono)}
	wide := width(ids[0])
	testing.expect(t, wide > 0 && ids[0] >= 32)
	anim_frame += 1
	testing.expect_value(t, profile_font("https://example.invalid/0.woff2"), ids[0])

	fresh := load(t, PROFILE_FONTS_MAX, sans)
	testing.expect(t, fresh >= 32, "a font past the ceiling still loads")
	for id in ids {testing.expect(t, fresh != id, "a cached font id must not change faces")}
	testing.expect(t, width(fresh) < wide, "a reused file slot must not serve old glyphs")
	anim_frame += 1
	testing.expect_value(t, profile_font("https://example.invalid/0.woff2"), ids[0])
	testing.expect_value(t, width(ids[0]), wide)
	again := load(t, 1, mono)
	testing.expect(t, again != ids[1], "the least recently used font was evicted")
	testing.expect_value(t, width(again), wide)

	anim_frame += 1
	for i in 0 ..= PROFILE_FONTS_MAX {profile_font(fmt.tprintf("https://example.invalid/%d.woff2", i))}
	testing.expect_value(t, profile_font("https://example.invalid/0.woff2"), ids[0])
	for worker in send_threads {thread.join(worker); thread.destroy(worker)}
	clear(&send_threads)
}
