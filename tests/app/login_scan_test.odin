package main

import "core:dynlib"
import "core:strings"
import "core:testing"

@(test)
login_scan_accepts_only_nsec :: proc(t: ^testing.T) {
	fixture: [32]u8
	for &b, i in fixture {b = u8(i)}
	valid := bech32_encode("nsec", fixture[:])
	defer delete(valid)
	testing.expect(t, scan_key_valid(transmute([]u8)valid))
	public := bech32_encode("npub", fixture[:])
	defer delete(public)
	short := bech32_encode("nsec", fixture[:31])
	defer delete(short)
	for rejected in ([]string{public, short, "bunker://example", "marmot://profile/", ""}) {
		testing.expect(t, !scan_key_valid(transmute([]u8)rejected))
	}
	damaged := transmute([]u8)valid
	damaged[6] = damaged[6] == 'q' ? 'p' : 'q'
	testing.expect(t, !scan_key_valid(damaged))
}

@(test)
login_scan_synthetic_frame :: proc(t: ^testing.T) {
	when !LOGIN_SCAN_AVAILABLE {return}
	z: Scan_Library
	loaded := scan_library_open(&z)
	defer {if loaded {dynlib.unload_library(z.__handle)}}
	if !test_isolated(available = loaded) {return}
	fixture: [32]u8
	fixture[0] = 42
	blank: [64 * 64]u8
	empty: Login_Scan
	testing.expect(t, !scan_luma(&empty, &z, blank[:], 64, 64))
	for prefix in ([]string{"npub", "nsec"}) {
		payload := bech32_encode(prefix, fixture[:])
		defer delete(payload)
		mods, size, ok := qr_encode(payload, context.temp_allocator)
		if !testing.expect(t, ok) {return}
		side := (size + 8) * 6
		pixels := make([]u8, side * side, context.temp_allocator)
		for &pixel, i in pixels {
			x, y := i % side / 6 - 4, i / side / 6 - 4
			if x < 0 || y < 0 || x >= size || y >= size || mods[y * size + x] == 0 {
				pixel = 255
			}
		}
		job := Login_Scan{error = "pending"}
		if !testing.expect(t, scan_luma(&job, &z, pixels, side, side)) {return}
		ui := Ui_State{login_method = .Import}
		append(&ui.login_input, "draft")
		defer session_buffer_forget(&ui.login_input)
		login_scan_finish(&ui, &job, true)
		testing.expect(t, job.key == {})
		defer delete(ui.login_error)
		if prefix == "nsec" {
			testing.expect(t, string(ui.login_input[:]) == payload)
			testing.expect(t, !login_show && ui.login_error == "")
		} else {
			testing.expect(t, string(ui.login_input[:]) == "draft")
			testing.expect(t, ui.login_error != "" && !strings.contains(ui.login_error, payload))
		}
	}
}

@(test)
login_scan_discards_late_result :: proc(t: ^testing.T) {
	ui := Ui_State{login_method = .Import}
	append(&ui.login_input, "draft")
	defer session_buffer_forget(&ui.login_input)
	for accept in ([]bool{false, true}) {
		job: Login_Scan
		job.key[0] = 42
		if accept {ui.login_method = .Bunker}
		login_scan_finish(&ui, &job, accept)
		testing.expect(t, job.key == {} && string(ui.login_input[:]) == "draft")
	}
}

@(test)
login_scan_permission_focus :: proc(t: ^testing.T) {
	job: Login_Scan
	testing.expect(t, !login_scan_focus_lost(&job, false), "permission prompt may take focus")
	job.approved = true
	testing.expect(t, !login_scan_focus_lost(&job, true))
	testing.expect(t, login_scan_focus_lost(&job, false))
}

@(test)
login_scan_cancel_order :: proc(t: ^testing.T) {
	ui := Ui_State{login_method = .Import}
	append(&ui.login_input, "draft")
	defer session_buffer_forget(&ui.login_input)
	for worker_first in ([]bool{false, true}) {
		job := new(Login_Scan)
		job.key[0] = 42
		ui.login_scan = job
		if worker_first {
			login_scan_complete(job)
			testing.expect(t, login_scan_done(job))
		}
		login_scan_stop(&ui)
		testing.expect(t, ui.login_scan == nil)
		if !worker_first {
			testing.expect(t, job.state == .Cancelled)
			login_scan_complete(job)
		}
		testing.expect(t, string(ui.login_input[:]) == "draft")
	}
}
