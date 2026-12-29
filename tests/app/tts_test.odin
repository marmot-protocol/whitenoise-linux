package main

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:testing"

// Keep a real helper process alive until the test closes its stdin. No sleeps
// or shell-dependent timing are needed to exercise cancellation and completion.
speech_test_process :: proc() -> (os.Process, ^os.File, bool) {
	reader, writer, pipe_err := os.pipe()
	if pipe_err != nil {return {}, nil, false}
	defer os.close(reader)
	command: []string
	when ODIN_OS == .Windows {
		command = []string {
			"powershell",
			"-NoProfile",
			"-NonInteractive",
			"-Command",
			"[Console]::In.ReadToEnd() | Out-Null",
		}
	} else {
		command = []string{"cat"}
	}
	child, err := os.process_start({command = command, stdin = reader})
	if err != nil {
		os.close(writer)
		return {}, nil, false
	}
	return child, writer, true
}

@(test)
tts_controls :: proc(t: ^testing.T) {
	if !test_available(TTS_AVAILABLE) {return}
	prefs: Prefs
	testing.expect(
		t,
		json.unmarshal(
			transmute([]u8)string(`{"tts_enabled":true,"tts_voice":7,"tts_language":"de"}`),
			&prefs,
		) ==
		nil,
	)
	testing.expect(t, prefs.tts_enabled && prefs.tts_voice == 7)

	ui: Ui_State
	tts_read(&ui, "Disabled speech must not spawn a helper.")
	testing.expect(t, ui.tts.file == nil)
	ui.prefs.tts_enabled = true
	tts_read(&ui, " \n\t")
	testing.expect(t, ui.tts.file == nil)

	file := wn_ipc_create(4)
	testing.expect(t, file != nil)
	if file == nil {return}
	child, pipe, started := speech_test_process()
	testing.expect(t, started)
	if !started {
		wn_ipc_close(file)
		return
	}
	defer os.close(pipe)
	ui.tts = {
		child         = child,
		file          = file,
		account       = strings.clone("previous-account"),
		download_only = true,
	}
	defer tts_stop(&ui)
	ui.account_ref = "previous-account"
	tts_download(&ui)
	testing.expect(t, ui.tts.file == file && ui.tts.child.pid == child.pid)
	ui.prefs.tts_voice = 7
	tts_read(&ui, "Preview while the model downloads.")
	testing.expect(t, ui.tts.file == file && ui.tts.child.pid == child.pid)
	testing.expect_value(t, ui.tts.pending.voice, 7)
	tts_stop(&ui, keep_download = true)
	testing.expect(t, ui.tts.file == file && ui.tts.pending.text == "")
	testing.expect_value(t, helper_write_string(file, "D\x02\x32"), 3)
	tts_tick(&ui)
	testing.expect(t, ui.tts.status == 'D' && ui.tts.model == 2 && ui.tts.percent == 50)
	testing.expect_value(t, helper_write_string(file, "G\x00\x00"), 3)
	tts_tick(&ui)
	for ready in ui.tts.ready {testing.expect(t, ready)}
	tts_read(&ui, "Do not carry this to another account.")
	testing.expect(t, ui.tts.pending.text != "")
	ui.account_ref = "next-account"
	// Account changes must kill and reap work, even when no result is ready.
	tts_tick(&ui)
	testing.expect(t, ui.tts.file == nil)
	testing.expect(t, ui.tts.child.pid == 0)
	tts_stop(&ui) // Stopping twice is harmless.
}

@(test)
tts_reading_language :: proc(t: ^testing.T) {
	ui: Ui_State
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "こんにちは")].code, "ja")
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "Hello こんにちは")].code, "ja")
	ui.prefs.locale = "it"
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "Ciao")].code, "it")
	ui.prefs.locale = "ja"
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "東京")].code, "ja")
	ui.prefs.locale = "de"
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "Hallo")].code, "de")
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "こんにちは")].code, "ja")
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "ｺﾝﾆﾁﾊ")].code, "ja")
	ui.prefs.locale = "unknown"
	testing.expect_value(t, TTS_LANGUAGES[tts_language(&ui, "Hello")].code, "en")
}

@(test)
tts_transport :: proc(t: ^testing.T) {
	if !test_available(TTS_AVAILABLE) {return}
	ui: Ui_State
	ui.account_ref = "a"
	ui.prefs.tts_enabled = true
	defer tts_stop(&ui)
	tts_add(&ui, "First. 第二！Last?", choose = true)
	p := &ui.speech
	testing.expect(t, p.paused && ui.tts.file == nil)
	testing.expect_value(t, len(p.starts), 3)
	testing.expect_value(t, p.items[0][p.starts[1]:p.starts[2]], "第二！")
	tts_add(&ui, "Queued.", queue = true)
	testing.expect_value(t, p.count, 2)
	testing.expect_value(t, p.current, 0)
	tts_advance(&ui)
	testing.expect_value(t, p.current, 1)
	testing.expect_value(t, p.items[p.current], "Queued.")
	tts_advance(&ui)
	testing.expect(t, p.finished && p.paused)
	tts_select(p, 0)
	testing.expect(t, !p.finished && p.sentence == 0)
	testing.expect_value(t, tts_literal("a_b=2;"), "a underscore b equals 2 semicolon ")
	ui.account_ref = "b"
	tts_tick(&ui)
	testing.expect(t, p.count == 0 && p.account == "" && p.starts == nil)
}

@(test)
tts_auto_read :: proc(t: ^testing.T) {
	if !test_available(TTS_AVAILABLE) {return}
	ui: Ui_State
	ui.prefs.tts_enabled = true
	ui.account_ref = "a"
	testing.expect(t, !tts_auto(&ui, "room"))
	ui.prefs.tts_chats["a:room"] = true
	ui.prefs.tts_chats["b:room"] = false
	defer delete(ui.prefs.tts_chats)
	testing.expect(t, tts_auto(&ui, "room"))
	testing.expect(t, !tts_auto(&ui, "other"))
	ui.settings_section = .Language
	settings_flip(&ui, nil, "TgTtsAuto")
	testing.expect(t, ui.settings_dirty && ui.prefs.tts_auto)
	ui.account_ref = "b"
	testing.expect(t, !tts_auto(&ui, "room"))
	testing.expect(t, tts_auto(&ui, "other"))
	ui.prefs.tts_enabled = false
	testing.expect(t, !tts_auto(&ui, "other"))
}

@(test)
tts_transport_progress :: proc(t: ^testing.T) {
	if !test_available(TTS_AVAILABLE) {return}
	ui: Ui_State
	ui.prefs.tts_enabled = true
	tts_add(&ui, "A. B! C?", choose = true)
	defer tts_stop(&ui)
	file := wn_ipc_create(8)
	testing.expect(t, file != nil)
	if file == nil {return}
	child, pipe, started := speech_test_process()
	testing.expect(t, started)
	if !started {wn_ipc_close(file); return}
	defer os.close(pipe)
	ui.tts = {
		file          = file,
		child         = child,
		download_only = true,
	}
	p := &ui.speech
	p.sentence, p.paused = 1, false
	tts_resume(&ui)
	testing.expect_value(t, ui.tts.pending.text, "B! C?")
	ui.tts.download_only = false
	testing.expect_value(t, helper_write_string(file, "P\x03\x00\x00"), 4)
	tts_tick(&ui)
	testing.expect_value(t, p.sentence, 2)
	p.paused = true
	tts_resume(&ui)
	testing.expect(t, ui.tts.file == nil && p.count == 1 && p.sentence == 2)
	tts_stop(&ui)
	testing.expect(t, p.count == 0)
}
