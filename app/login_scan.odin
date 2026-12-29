package main

import "core:c"
import "core:crypto"
import "core:dynlib"
import "core:mem"
import "core:reflect"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import sdl "vendor:sdl3"

@(private)
Login_Scan :: struct {
	worker: ^thread.Thread,
	cancel: bool,
	error:  string,
	key:    [63]u8,
}

// Optional Linux runtime dependency. Only the QR decoder is enabled; never
// use ZBar's video, preview, result cache or command-line tools.
@(private)
Scan_Library :: struct {
	__handle:                dynlib.Library,
	image_scanner_create:    proc "c" () -> rawptr,
	image_scanner_destroy:   proc "c" (rawptr),
	image_scanner_set_config: proc "c" (rawptr, i32, i32, i32) -> i32,
	image_create:            proc "c" () -> rawptr,
	image_destroy:           proc "c" (rawptr),
	image_set_format:        proc "c" (rawptr, c.ulong),
	image_set_size:          proc "c" (rawptr, u32, u32),
	image_set_data:          proc "c" (rawptr, rawptr, c.ulong, rawptr),
	scan_image:              proc "c" (rawptr, rawptr) -> i32,
	image_first_symbol:      proc "c" (rawptr) -> rawptr,
	symbol_get_data_length:  proc "c" (rawptr) -> u32,
	symbol_get_data:         proc "c" (rawptr) -> [^]u8,
}

@(private)
scan_library_open :: proc(z: ^Scan_Library) -> bool {
	count, _ := dynlib.initialize_symbols(z, "libzbar.so.0", "zbar_")
	if count == reflect.struct_field_count(Scan_Library) - 1 {return true}
	if z.__handle != nil {dynlib.unload_library(z.__handle)}
	return false
}

@(private)
scan_key_valid :: proc(payload: []u8) -> bool {
	if len(payload) != 63 {return false}
	for b in payload {if b < 33 || b > 126 {return false}}
	scratch: [4096]u8
	defer crypto.zero_explicit(&scratch, len(scratch))
	arena: mem.Arena
	mem.arena_init(&arena, scratch[:])
	context.temp_allocator = mem.arena_allocator(&arena)
	hrp, key, ok := bech32_decode(string(payload))
	return ok && hrp == "nsec" && len(key) == 32
}

@(private)
scan_luma :: proc(job: ^Login_Scan, z: ^Scan_Library, pixels: []u8, w, h: int) -> (done: bool) {
	job.error = N_("Could not read the QR code. Try again or paste your key.")
	if w <= 0 || h <= 0 || w > 640 || h > 480 || len(pixels) != w * h {return true}
	scanner := z.image_scanner_create()
	if scanner == nil {return true}
	defer z.image_scanner_destroy(scanner)
	QR_CODE :: 64
	ENABLE :: 0
	BINARY :: 4
	if z.image_scanner_set_config(scanner, 0, ENABLE, 0) != 0 ||
	   z.image_scanner_set_config(scanner, QR_CODE, ENABLE, 1) != 0 ||
	   z.image_scanner_set_config(scanner, QR_CODE, BINARY, 1) != 0 {return true}
	image := z.image_create()
	if image == nil {return true}
	defer z.image_destroy(image)
	z.image_set_format(image, 0x30303859) // Y800
	z.image_set_size(image, u32(w), u32(h))
	z.image_set_data(image, raw_data(pixels), c.ulong(len(pixels)), nil)
	count := z.scan_image(scanner, image)
	if count <= 0 {return count < 0}
	symbol := z.image_first_symbol(image)
	if count == 1 && symbol != nil && z.symbol_get_data_length(symbol) == len(job.key) {
		data := z.symbol_get_data(symbol)[:len(job.key)]
		if scan_key_valid(data) {
			copy(job.key[:], data)
			job.error = ""
			return true
		}
	}
	job.error = N_("Scan one QR code containing only an nsec.")
	return true
}

@(private = "file")
login_scan_worker :: proc(t: ^thread.Thread) {
	defer free_all(context.temp_allocator)
	defer frame_wake()
	job := (^Login_Scan)(t.data)
	z: Scan_Library
	if !scan_library_open(&z) {
		job.error = N_("Scanning needs libzbar.so.0. Install ZBar or paste your key.")
		return
	}
	defer dynlib.unload_library(z.__handle)
	count: i32
	ids := sdl.GetCameras(&count)
	if ids == nil {return}
	defer sdl.free(ids)
	if count < 1 || sync.atomic_load(&job.cancel) {return}
	W, H :: 640, 480
	spec := sdl.CameraSpec {
		width = W, height = H, format = .IYUV, colorspace = .BT601_LIMITED,
		framerate_numerator = 15, framerate_denominator = 1,
	}
	camera := sdl.OpenCamera(ids[0], &spec)
	if camera == nil {return}
	defer sdl.CloseCamera(camera)
	pixels := make([]u8, W * H)
	defer delete(pixels)
	defer crypto.zero_explicit(raw_data(pixels), len(pixels))
	start := time.tick_now()
	for !sync.atomic_load(&job.cancel) && time.tick_since(start) < 30 * time.Second {
		if sdl.GetCameraPermissionState(camera) == .DENIED {return}
		time.sleep(80 * time.Millisecond)
		frame := sdl.AcquireCameraFrame(camera, nil)
		if frame == nil {continue}
		defer sdl.ReleaseCameraFrame(camera, frame)
		if frame.format != .IYUV || frame.w != W || frame.h != H || frame.pitch < W || frame.pixels == nil {return}
		// Only copy the Y plane, excluding any row padding.
		for y in 0 ..< H {
			offset := y * int(frame.pitch)
			copy(pixels[y * W:][:W], ([^]u8)(frame.pixels)[offset:][:W])
		}
		if scan_luma(job, &z, pixels, W, H) {return}
	}
	job.error = N_("No QR code found. Try again or paste your key.")
}

@(private)
login_scan_start :: proc(ui: ^Ui_State) {
	login_show = false
	kb_focus = ""
	error := N_("Camera unavailable. Check camera access or paste your key.")
	if !sdl.InitSubSystem(sdl.INIT_CAMERA) {
		delete(ui.login_error)
		ui.login_error = strings.clone(tr(error))
		login_input_error = true
		return
	}
	job := new(Login_Scan)
	job.error = error
	job.worker = thread.create(login_scan_worker)
	job.worker.data = job
	ui.login_scan = job
	thread.start(job.worker)
}

@(private)
login_scan_finish :: proc(ui: ^Ui_State, job: ^Login_Scan, accept: bool) {
	defer crypto.zero_explicit(&job.key, len(job.key))
	if !accept || ui.login_method != .Import {return}
	if job.error != "" {
		delete(ui.login_error)
		ui.login_error = strings.clone(tr(job.error))
		login_input_error = true
		return
	}
	login_clear_form(ui)
	append(&ui.login_input, ..job.key[:])
	login_reveal_frames = 2
}

@(private)
login_scan_stop :: proc(ui: ^Ui_State, accept := false) {
	job := ui.login_scan
	if job == nil {return}
	sync.atomic_store(&job.cancel, true)
	thread.join(job.worker)
	thread.destroy(job.worker)
	sdl.QuitSubSystem(sdl.INIT_CAMERA)
	login_scan_finish(ui, job, accept)
	free(job)
	ui.login_scan = nil
}
