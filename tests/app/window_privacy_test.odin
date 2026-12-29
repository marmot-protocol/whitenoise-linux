package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import rl "sdlrl"

@(test)
window_privacy :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	home, err := os.make_directory_temp("", "wn-window-privacy-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	settings_test_dir, data_home = home, home
	if !testing.expect_value(t, os.make_directory_all(config_dir()), nil) {return}

	ui: Ui_State
	load_settings(&ui, .Preferences)
	testing.expect(t, !ui.prefs.hide_when_unfocused)
	ui.settings_section = .Privacy
	settings_flip(&ui, nil, "TgWindowPrivacy")
	settings_stop(&ui)
	loaded: Ui_State
	load_settings(&loaded, .Preferences)
	testing.expect(t, loaded.prefs.hide_when_unfocused)

	rl.InitWindow(64, 32, "Window privacy")
	defer rl.CloseWindow()
	path := fmt.ctprintf("%s/frame.png", home)
	loaded.settings_section = .Privacy
	cases := [?]struct {focused, enabled, covered: bool} {
		{true, true, false},
		{false, true, true},
		{true, true, false},
		{false, false, false},
	}
	for frame, i in cases {
		if frame.enabled != loaded.prefs.hide_when_unfocused {
			settings_flip(&loaded, nil, "TgWindowPrivacy")
		}
		rl.BeginDrawing()
		rl.DrawRectangleRec(0, 0, f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight()), {255, 0, 0, 255})
		cover_unfocused_window(&loaded, frame.focused)
		rl.TakeScreenshot(path)
		rl.EndDrawing()
		shot := rl.LoadImage(path)
		if !testing.expect(t, shot.data != nil) {return}
		defer rl.UnloadImage(shot)
		red: u8 = frame.covered ? 0 : 255
		for pixel in 0 ..< int(shot.width * shot.height) {
			at := pixel * 4
			if !testing.expectf(
				t,
				shot.data[at] == red && shot.data[at + 1] == 0 &&
				shot.data[at + 2] == 0 && shot.data[at + 3] == 255,
				"unexpected pixel %d in frame %d",
				pixel,
				i,
			) {return}
		}
	}
	settings_stop(&loaded)
}
