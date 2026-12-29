package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
album_mosaic :: proc(t: ^testing.T) {
	near :: proc(a, b: nendo.Rect) -> bool {
		return(
			abs(a.x - b.x) < 0.01 &&
			abs(a.y - b.y) < 0.01 &&
			abs(a.width - b.width) < 0.01 &&
			abs(a.height - b.height) < 0.01 \
		)
	}
	Case :: struct {
		n, cell: int,
		want:    nendo.Rect,
	}
	sizes: [10][2]f32
	for &size in sizes {size = {1920, 1080}}
	square := f32(542) / 3
	for item in ([]Case{{1, 0, {0, 0, 550, 309.375}}, {2, 1, {277, 0, 273, 153.5625}}, {3, 0, {0, 0, 364, 350}}, {3, 2, {368, 177, 182, 173}}, {4, 3, {277, 177, 273, 173}}, {5, 2, {0, 157.5625, square, square}}, {7, 0, {0, 0, 550, 280}}, {9, 8, {2 * (square + 4), 2 * (square + 4), square, square}}, {10, 1, {0, 284, square, square}}}) {
		got := album_layout(sizes[:item.n], 550)[item.cell]
		testing.expectf(t, near(got, item.want), "%d images, cell %d: %v", item.n, item.cell, got)
	}
	sizes[1] = {1080, 1920}
	testing.expect_value(t, album_layout(sizes[:2], 550)[0].height, 273)
	for n in 1 ..= 10 {
		for rect in album_layout(sizes[:n], 120) {
			testing.expect(t, rect.x + rect.width <= 120.01 && rect.width > 0 && rect.height > 0)
		}
	}
}

@(test)
gif_natural_size :: proc(t: ^testing.T) {
	view := Video_View {
		w       = 480,
		h       = 240,
		looping = true,
	}
	for size in ([][2]i64{{48, 32}, {1000, 500}, {300, 1400}}) {
		view.dw, view.dh = size[0], size[1]
		natural := [2]f32{f32(size[0]), f32(size[1])}
		got := media_fit(media_size({kind = .Loop, view = &view}), ALBUM_MAX)
		testing.expect_value(t, got, natural * min(1, 550 / natural.x, 350 / natural.y))
	}
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:embed_layout
@(test)
embed_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(900, 900, "Attachment and Nostr previews")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {900, 900})
	defer delete(memory)
	ui: Ui_State
	ui.prefs.message_lines = DEFAULT_MESSAGE_LINES
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; wrap_clear(); preview_close()}
	for dim, n in ([][2]int{{8000, 200}, {200, 8000}, {800, 600}, {1041, 200}, {48, 32}}) {
		pixels := make([]u8, dim[0] * dim[1] * 4)
		for y in 0 ..< dim[1] {
			for x in 0 ..< dim[0] {
				i := (y * dim[0] + x) * 4
				shade := ((x / 40 + y / 40) % 2 == 0) ? u8(220) : u8(80)
				pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3] = shade, shade, 240, 255
			}
		}
		tex := rl.LoadTextureFromImage(
			{data = raw_data(pixels), width = i32(dim[0]), height = i32(dim[1])},
		)
		delete(pixels)
		defer rl.UnloadTexture(tex)
		msg := Msg_Ui {
			id     = "image-test",
			sender = "Sender",
			mine   = true,
		}
		append(
			&msg.attachments,
			Att_Slot{name = "screenshot.png", kind = .Image, state = .Ready, view = &tex},
		)
		defer delete(msg.attachments)
		for width in ([]f32{280, 800}) {
			for frame in 0 ..< 3 {
				nendo.begin()
				if nendo.box(nendo.id("Timeline"))(
				{width = nendo.fixed(width), direction = .Column, color = CARD},
				) {message_row(0, msg)}
				commands := nendo.end(0)
				if frame < 2 {continue}
				box := nendo.element(nendo.id("MsgImage", 0)).rect
				natural := [2]f32{f32(dim[0]), f32(dim[1])}
				want := natural * min(1, min(body_wrap_w(), 550) / natural.x, 350 / natural.y)
				testing.expectf(
					t,
					abs(box.width - want.x) < 0.1 && abs(box.height - want.y) < 0.1,
					"%v at %v: got %v, want %v",
					dim,
					width,
					box,
					want,
				)
				loading := Att_Slot {
					kind       = .Image,
					state      = .Loading,
					image_size = natural,
				}
				pending := media_fit(media_size(loading), {min(body_wrap_w(), 550), 350})
				testing.expect(
					t,
					abs(pending.x - box.width) < 0.1 && abs(pending.y - box.height) < 0.1,
				)
				testing.expect(t, box.x + box.width <= width)
				testing.expect(t, !nendo.scroll(nendo.id("MsgImage", 0)).found)
				rl.BeginDrawing()
				render_nendo(commands)
				rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-image-%d-%.0f.png", n, width))
				rl.EndDrawing()
			}
		}
		preview.kind = .Slides
		preview_shown = true
		append(&preview.slides, Slide{name = strings.clone("screenshot.png"), tex = &tex})
		for width in ([]i32{900, 360}) {
			rl.SetWindowSize(width, 900)
			nendo.set_dimensions({f32(width), 900})
			for zoom in ([]f32{0, -1, 1, 2}) {
				preview.image_zoom = zoom
				for frame in 0 ..< 3 {
					nendo.begin()
					if nendo.box(nendo.id("Root"))(
					{width = nendo.grow(), height = nendo.grow(), color = BG},
					) {preview_modal(&ui)}
					commands := nendo.end(0)
					if frame < 2 {continue}
					box := nendo.element(nendo.id("PvModal")).rect
					data := nendo.scroll(nendo.id("PvScroll"))
					testing.expect(
						t,
						box.x >= 0 &&
						box.x + box.width <= f32(width) + 0.1 &&
						box.height <= 900 * PV_MAX_HEIGHT,
					)
					testing.expect(t, nendo.element(nendo.id("PvZoomIn")).found)
					if zoom ==
					   -1 {testing.expect(t, data.content.width <= data.viewport.width + 1)}
					if n == 0 &&
					   zoom == 0 {testing.expect(t, data.content.width > data.viewport.width)}
					rl.BeginDrawing()
					render_nendo(commands)
					rl.TakeScreenshot(
						fmt.ctprintf("/tmp/wn-image-modal-%d-%d-%.0f.png", n, width, zoom),
					)
					rl.EndDrawing()
					if n == 0 && width == 900 && zoom == 2 {
						data.position^ = {}
						point := rl.GetMousePosition()
						preview.image_pointer = {point.x + 64, point.y}
						preview.image_drag = true
						nendo.set_pointer({-1, -1}, .Down)
						rl.PushMouseButton(.LEFT, true)
						handle_preview(&ui, nil)
						testing.expect_value(t, data.position.x, f32(-64))
						rl.PushMouseButton(.LEFT, false)
						handle_preview(&ui, nil)
						testing.expect(t, !preview.image_drag)
					}
				}
			}
		}
		preview_close()
		rl.SetWindowSize(900, 900)
		nendo.set_dimensions({900, 900})
	}
	key := strings.repeat("a", 64, context.temp_allocator)
	for threshold in ([]int{3, DEFAULT_MESSAGE_LINES, 0}) {
		ui.prefs.message_lines = threshold
		for kind in NEV_TEXT_KINDS {
			for count in ([]int{6, 7}) {
				text := strings.repeat("line\n", count - 1, context.temp_allocator)
				text = fmt.tprintf("%sfinal line", text)
				for parsed in 0 ..< 2 {
					card := Nev_Card {
						kind    = kind,
						done    = true,
						raw     = "{}",
						content = text,
					}
					if parsed == 1 {
						for i in 0 ..< count {append(&card.blocks, Md_Block_Ui{kind = .Para, text = strings.clone(i == count - 1 ? "final line" : "line")})}
					}
					defer blocks_free(card.blocks)
					nev_cards[key] = card
					nendo.begin()
					if nendo.box(nendo.id("NostrTest"))(
					{direction = .Column, width = nendo.fixed(400)},
					) {nev_card(99, key, "note", nil)}
					commands := nendo.end(0)
					cropped := threshold > 0 && count > threshold
					testing.expect_value(t, nendo.element(nendo.id("NevMore", 99)).found, cropped)
					for command in commands {
						if command.kind != .Text || !cropped {continue}
						text := command.text.text
						testing.expect(t, !strings.contains(text, "final line"))
					}
					for expanded in ([]bool{true, false}) {
						card.excerpt.expanded = expanded
						nev_cards[key] = card
						nendo.begin()
						if nendo.box(nendo.id("NostrTest"))(
						{direction = .Column, width = nendo.fixed(400)},
						) {
							nev_card(99, key, "note", nil)
						}
						commands = nendo.end(0)
						found_tail := false
						for command in commands {
							if command.kind != .Text {continue}
							text := command.text.text
							part := text
							found_tail = found_tail || strings.contains(part, "final line")
						}
						testing.expect_value(t, found_tail, expanded || !cropped)
						testing.expect_value(
							t,
							nendo.element(nendo.id("NevMore", 99)).found,
							threshold > 0 && (expanded || cropped),
						)
						testing.expect_value(t, preview.kind, Preview_Kind.None)
					}
				}
			}
		}
	}
}
