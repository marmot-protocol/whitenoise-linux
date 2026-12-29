package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
tts_layout :: proc(t: ^testing.T) {
	if !test_isolated(available = TTS_AVAILABLE) {return}
	// Renderer caches have process lifetime, not the test allocator's lifetime.
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(720, 1100, "Voice rows")
	defer rl.CloseWindow()
	UI_ZOOM = 1
	UI_SCALE = 1
	load_themes()
	apply_theme(0, 0)
	init_fonts()
	previous := nendo.current_context()
	memory := make([]u8, int(nendo.min_memory_size()))
	defer {nendo.set_context(previous); delete(memory)}
	nendo.init(memory, {720, 1100}, {})
	nendo.set_measure_text(measure_text, nil)
	ui: Ui_State
	ui.prefs.tts_enabled = true
	ui.prefs.stt_enabled = true
	ui.prefs.stt_model = "small"
	ui.stt.ready[0] = true
	ui.stt.purpose = .Download
	ui.stt.status, ui.stt.model, ui.stt.percent = 'D', 1, 42
	ui.stt.file = wn_ipc_create(4)
	testing.expect(t, ui.stt.file != nil)
	if ui.stt.file == nil {return}
	defer wn_ipc_close(ui.stt.file)
	tts_file := wn_ipc_create(4)
	testing.expect(t, tts_file != nil)
	if tts_file == nil {return}
	defer wn_ipc_close(tts_file)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	for width in ([]f32{420, 720}) {
		rl.SetWindowSize(i32(width), 1100)
		nendo.set_dimensions({width, 1100})
		for anchor, i in ([]string{"TranscriptionGroup", "TtsVoices"}) {
			settings_open(&ui, nil, .Language, anchor)
			commands := settings_test_frame(&ui)
			if anchor == "TranscriptionGroup" {
				for _, i in STT_MODELS {
					box := nendo.element(nendo.id("SttModel", u32(i)))
					testing.expect(
						t,
						box.found && box.rect.x >= 0 && box.rect.x + box.rect.width <= width,
					)
				}
			} else {
				for heading in ([2]string{tr("Female voices"), tr("Male voices")}) {
					shown := false
					for command in commands {
						if command.kind == .Text && command.text.text == heading {shown = true}
					}
					testing.expectf(t, shown, "Speech settings must show the %s group", heading)
				}
				for _, i in TTS_VOICES {
					box := nendo.element(nendo.id("TtsVoice", u32(i)))
					testing.expect(
						t,
						box.found && box.rect.x >= 0 && box.rect.x + box.rect.width <= width,
					)
					preview := nendo.element(nendo.id(fmt.tprintf("TtsPreview%d", i)))
					testing.expect(
						t,
						preview.found &&
						preview.rect.x >= 0 &&
						preview.rect.x + preview.rect.width <= width,
					)
				}
			}
			rl.BeginDrawing()
			draw_frame(commands)
			rl.EndDrawing()
		}
		settings_open(&ui, nil, .Language, "TtsModel")
		tts_layout_model(t, &ui, tts_file, width)
		tts_add(&ui, "One. Two. Three.", choose = true)
		tts_add(&ui, "Next message.", queue = true)
		nendo.begin()
		tts_bar(&ui)
		commands := nendo.end(0)
		for id in ([]string{"TtsToggle", "TtsSpeed", "TtsNext", "TtsForward", "TtsSeek"}) {
			testing.expectf(t, nendo.element(nendo.id(id)).found, "Missing %s", id)
		}
		shown := false
		for command in commands {
			if command.kind == .Text && strings.contains(command.text.text, "One.") {
				shown = true
				testing.expect(t, !strings.contains(command.text.text, "Two."))
			}
		}
		testing.expect(t, shown)
		tts_stop(&ui)
	}
}

@(private)
tts_layout_model :: proc(t: ^testing.T, ui: ^Ui_State, file: ^Helper_Ipc, width: f32) {
	for status, i in ([8]u8{0, 'W', 'D', 'F', 'D', 'F', 'E', 0}) {
		ui.tts.status = status
		ui.tts.download_only = status == 'W' || status == 'D'
		ui.tts.file = ui.tts.download_only ? file : nil
		ui.tts.model, ui.tts.percent = 2, 42
		commands := settings_test_frame(ui)
		button := nendo.element(nendo.id("TtsDownload"))
		ready := ui.tts.ready[len(TTS_MODEL_SIZES) - 1]
		want_button := !ui.tts.download_only && (!ready || status == 'F' || status == 'E')
		testing.expect_value(t, button.found, want_button)
		testing.expect_value(
			t,
			nendo.element(nendo.id("TtsCancelDownload")).found,
			ui.tts.download_only,
		)
		if want_button {
			testing.expect(t, button.rect.x >= 0 && button.rect.x + button.rect.width <= width)
		}
		if status == 'D' {
			cancel := nendo.id("TtsCancelDownload")
			settings_test_point(cancel)
			if i == 4 {
				rect := nendo.element(cancel).rect
				x, y := rect.x + rect.width / 2, rect.y + rect.height / 2
				rl.InjectFinger(.Down, x, y)
				rl.InjectFinger(.Up, x, y)
				rl.WindowShouldClose()
				testing.expect(
					t,
					rl.IsMouseButtonPressed(.LEFT) && rl.IsMouseButtonReleased(.LEFT),
				)
			} else {
				forced_press = true
			}
			speech_model_sample_press()
			forced_press = false
			testing.expect_value(t, speech_model_press, "TtsCancelDownload")
		} else if status == 'F' {
			settings_test_point(nendo.id("TtsDownload"))
			testing.expect(t, nendo.pointer_over(nendo.id("TtsDownload")))
			settings_test_release(ui)
			if i == 5 {rl.WindowShouldClose(); rl.UseMouse()}
			if !testing.expect(
				t,
				ui.tts.status == 'F' && ui.tts.file == nil,
				"Releasing a held Cancel over Retry must not start another download",
			) {
				tts_stop(ui)
			}
		}
		label := ""
		switch status {
		case 0:
			label = ready ? tr("Downloaded") : tr("Download model")
		case 'W':
			label = tr("Preparing download...")
		case 'D':
			label = fmt.tprintf(tr("Downloading: %d%%"), 50)
		case 'E', 'F':
			label = tr("Retry download")
		}
		shown := false
		for command in commands {
			if command.kind == .Text && strings.has_prefix(command.text.text, label) {shown = true}
		}
		testing.expectf(t, shown, "Speech model card must show %s", label)
		if status == 'E' {
			for &present in ui.tts.ready {present = true}
		}
	}
	ui.tts = {}
}
