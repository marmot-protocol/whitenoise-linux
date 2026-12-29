package main

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "core:thread"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"
import sdl "vendor:sdl3"

@(test)
voice_review :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	if !testing.expect_value(t, os.set_env("SDL_AUDIO_DRIVER", "dummy"), nil) {return}
	rl.InitWindow(720, 700, "Voice review")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes()
	apply_theme(0, 0)
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {720, 700})
	defer delete(memory)

	// No signed-in account: Send can stage a row but cannot launch a delivery.
	ui := new(Ui_State)
	defer free(ui)
	ui^ = {
		page        = .Chats,
		focus       = .Compose,
		row_menu    = -1,
		member_menu = -1,
		account_ref = "offline",
		prefs       = default_prefs(),
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	ui.prefs.reduce_motion = true
	_ = profile_info(nil, ui.account_ref)
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "test", title = "Weekend plans"})
	g_ui, g_prefs = ui, &ui.prefs
	defer {voice_cancel(); g_ui, g_prefs = nil, nil}

	click :: proc(t: ^testing.T, ui: ^Ui_State, client: ^marmot.Client, name: string) {
		box := nendo.element(nendo.id(name))
		if !testing.expect(t, box.found, name) {return}
		r := box.rect
		nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
		forced_release = true
		defer {forced_release = false}
		handle_chat(ui, client)
	}

	client: marmot.Client
	spec := sdl.AudioSpec{format = .S16, channels = 1, freq = VOICE_RATE}
	for width in ([]i32{360, 720}) {
		rl.SetWindowSize(width, 700)
		refresh_ui_scale()
		nendo.set_dimensions({f32(width), 700})
		voice.stream = sdl.CreateAudioStream(&spec, &spec)
		if !testing.expect(t, voice.stream != nil) {return}
		voice.account = strings.clone(ui.account_ref)
		voice.group = strings.clone(composer_message_group(ui))
		resize(&voice.samples, VOICE_RATE)
		voice.samples[0] = 1234
		build_layout(ui, 0)
		testing.expect(t, !nendo.element(nendo.id("VoiceSend")).found)
		if width == 360 {
			click(t, ui, &client, "VoiceStop")
		} else {
			rl.PushKey(.ENTER, true)
			handle_chat(ui, &client)
			rl.PushKey(.ENTER, false)
		}
		if !testing.expect(t, voice.review && voice.stream == nil && len(ui.pending) == 0) {return}
		build_layout(ui, 0)
		for name in ([]string{"VoicePlay", "VoiceCancel", "VoiceSend"}) {
			box := nendo.element(nendo.id(name))
			testing.expect(t, box.found && box.rect.x >= 0 && box.rect.x + box.rect.width <= f32(width))
		}
		click(t, ui, &client, "VoicePlay")
		if !testing.expect_value(t, len(send_threads), 1) {return}
		worker := pop(&send_threads)
		thread.join(worker)
		thread.destroy(worker)
		voice_poll()
		if !testing.expect(t, voice.output != nil && voice.queued > 0) {return}
		build_layout(ui, 0)
		if width == 360 {
			click(t, ui, &client, "VoicePlay")
		} else {
			// Simulate the output consuming both half-second buffers.
			for _ in 0 ..< 2 {
				sdl.ClearAudioStream(voice.output)
				voice_poll()
			}
		}
		testing.expect(t, voice.output == nil && voice.review && len(ui.pending) == 0)
		testing.expect_value(t, voice.samples[0], i16(1234))
		build_layout(ui, 0)
		if width == 360 {
			click(t, ui, &client, "VoiceCancel")
			testing.expect(t, len(ui.pending) == 0)
		} else {
			click(t, ui, &client, "VoiceSend")
			if !testing.expect_value(t, len(ui.pending), 1) {return}
			defer free_pending(&ui.pending[0])
			testing.expect_value(t, len(send_threads), 0)
			testing.expect_value(t, ui.pending[0].atts[0].media_type, "audio/wav")
			testing.expect(t, len(ui.pending[0].atts[0].data) > 44)
		}
		testing.expect(t, !voice_active() && len(voice.samples) == 0)
	}
}
