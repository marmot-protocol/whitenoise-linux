package main

import marmot "../marmot"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import "nendo"
import rl "sdlrl"

// Reference JS encoder and decoder output for RGB ramps, with and without alpha.
THUMBHASH_WIDE_VECTOR :: "o/YJPJqAh4dwiHiIiHeAcAj4eA=="
THUMBHASH_ALPHA_VECTOR :: "JTeGIhApoZCHd4ihkBj6doCHiIiHiHg="

@(test)
thumbhash_reference :: proc(t: ^testing.T) {
	Vector :: struct {
		wire:        string,
		w, h:        i32,
		first, last: [4]u8,
	}
	vectors := [?]Vector {
		{THUMBHASH_WIDE_VECTOR, 32, 18, {26, 22, 205, 255}, {247, 242, 143, 255}},
		{
			THUMBHASH_WIDE_VECTOR[:len(THUMBHASH_WIDE_VECTOR) - 2],
			32,
			18,
			{26, 22, 205, 255},
			{247, 242, 143, 255},
		},
		{THUMBHASH_ALPHA_VECTOR, 13, 32, {123, 79, 180, 116}, {229, 208, 148, 223}},
	}
	pixels: [THUMBHASH_EDGE * THUMBHASH_EDGE * 4]u8
	for v in vectors {
		w, h := thumbhash_rgba(thumbhash_parse(v.wire), &pixels)
		if !testing.expect_value(t, w, v.w) || !testing.expect_value(t, h, v.h) {continue}
		for i in 0 ..< 4 {
			testing.expect(t, abs(int(pixels[i]) - int(v.first[i])) <= 1)
			testing.expect(t, abs(int(pixels[int(w * h - 1) * 4 + i]) - int(v.last[i])) <= 1)
		}
	}
}

@(test)
thumbhash_malformed :: proc(t: ^testing.T) {
	for wire in ([]string{"", "!!!!!!!!", "AAECAw==", "o/YJPJqA", "o/YJPJqAh4dwiHiIiHeAcAj4eA=", "AAAAAAAAAAA", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}) {
		testing.expect_value(t, thumbhash_parse(wire).aspect, 0)
	}
}

@(test)
thumbhash_image_handoff :: proc(t: ^testing.T) {
	if !test_isolated("thumbhash_image_handoff") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(800, 500, "ThumbHash")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts(); load_themes(); apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {800, 500})
	defer delete(memory)
	ui: Ui_State
	ui.prefs = default_prefs(); ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; wrap_clear()}
	msg := Msg_Ui{}
	defer {message_free(msg); media_stop()}
	outcome := marmot.Media_Attachment_Outcome{}
	outcome.body.accepted.reference = {
		file_name        = "landscape.png",
		display_name     = "landscape.png",
		plaintext_sha256 = "test-image",
		media_type       = "image/png",
		dim              = "480x240",
		thumbhash        = THUMBHASH_WIDE_VECTOR,
	}
	media_attach(&msg, nil, "account", "group", &outcome, "")
	capture := os.get_env("WN_THUMBHASH_CAPTURE", context.temp_allocator)
	box: nendo.Rect
	full: rl.Texture2D
	defer rl.UnloadTexture(full)
	for ready in ([2]bool{false, true}) {
		if ready {
			// Use a differently shaped texture to catch a fallback to decoded dimensions.
			pixels := [16]u8 {
				30,
				60,
				200,
				255,
				30,
				200,
				60,
				255,
				200,
				60,
				30,
				255,
				70,
				160,
				215,
				255,
			}
			full = rl.LoadTextureFromImage({data = raw_data(pixels[:]), width = 2, height = 2})
			media_ready(&msg.attachments[0], &full)
		}
		nendo.begin()
		image_album(0, msg, 0, msg.attachments[:])
		commands := nendo.end(0)
		if !testing.expect(t, nendo.element(nendo.id("MsgImage")).found) {return}
		current := nendo.element(nendo.id("MsgImage")).rect
		if !ready {
			box = current
			testing.expect_value(t, box.width / box.height, 2)
		}
		testing.expect_value(t, current, box)
		testing.expect_value(t, nendo.element(nendo.id("ImageLoading")).found, !ready)
		texture := ready ? &full : &msg.attachments[0].thumb.tex
		painted := false
		for cmd in commands {
			if cmd.kind != .Custom {continue}
			if cmd.custom.custom != nil && (^Image_Crop)(cmd.custom.custom).tex == texture {
				painted = texture.tex != nil
			}
		}
		testing.expect(
			t,
			painted,
			"paint the blur while loading, then the original in the same box",
		)
		rl.BeginDrawing()
		render_nendo(commands)
		if capture != "" {rl.TakeScreenshot(fmt.ctprintf("%s-%v.png", capture, ready))}
		rl.EndDrawing()
	}
}
