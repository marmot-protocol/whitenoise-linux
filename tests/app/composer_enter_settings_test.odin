package main

import "base:runtime"
import "core:os"
import "core:testing"

@(test)
composer_enter_settings_round_trip :: proc(t: ^testing.T) {
	if !test_isolated("composer_enter_settings_round_trip") {return}
	context.allocator = runtime.default_context().allocator
	home, err := os.make_directory_temp("", "wn-composer-settings-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	settings_test_dir, data_home = home, home
	if !testing.expect_value(t, os.make_directory_all(config_dir()), nil) {return}
	legacy := `{"prefs":{"zoom_pct":100}}`
	if !testing.expect_value(
		t,
		os.write_entire_file(settings_path(), transmute([]u8)legacy),
		nil,
	) {return}

	ui: Ui_State
	load_settings(&ui, .Preferences)
	testing.expect(t, !ui.prefs.enter_inserts_newline)
	settings_flip(&ui, nil, "TgEnterNewline")
	settings_stop(&ui)
	loaded: Ui_State
	load_settings(&loaded, .Preferences)
	testing.expect(t, loaded.prefs.enter_inserts_newline)

	plain, ok := backup_pack()
	if !testing.expect(t, ok) {return}
	settings_flip(&loaded, nil, "TgEnterNewline")
	settings_stop(&loaded)
	load_settings(&loaded, .Preferences)
	testing.expect(t, !loaded.prefs.enter_inserts_newline)
	written, restored := backup_restore(plain)
	if !testing.expect(t, restored && written == 1) {return}
	load_settings(&loaded, .Preferences)
	testing.expect(t, loaded.prefs.enter_inserts_newline)
}
