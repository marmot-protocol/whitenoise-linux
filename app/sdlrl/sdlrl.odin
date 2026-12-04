// SDL3 platform shim with a raylib-shaped API, so the app kept its
// call sites when it migrated off raylib (which, sitting on GLFW, has
// no IME text input and no dynamic glyph baking).
//
// What lives here:
//   - window/renderer lifecycle, frame loop, input state (keys, mouse,
//     wheel), clipboard, screenshots
//   - IME: SDL text input events feed a rune queue (GetCharPressed)
//     and a preedit string (Preedit) from SDL_EVENT_TEXT_EDITING
//   - text engine: stb_truetype fonts with a per-font fallback stack
//     (Noto Sans CJK covers Japanese), glyphs rasterized on demand at
//     pixel_scale and cached as one SDL texture each
//     (ponytail: per-glyph textures; pack an atlas if draw calls hurt)
//   - geometry: rounded rects and border arcs
package sdlrl

import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

import sdl "vendor:sdl3"
import stbi "vendor:stb/image"
import stbtt "vendor:stb/truetype"

// ── Raylib-shaped public types ──────────────────────────────────────

Vector2 :: struct {
	x, y: f32,
}

Dropped_File :: struct {
	path:     string,
	position: Vector2, // this batch's completed drop position in window points
}

Color :: struct {
	r, g, b, a: u8,
}

Texture2D :: struct {
	tex:    ^sdl.Texture,
	width:  i32,
	height: i32,
}

Image :: struct {
	data:   [^]u8, // RGBA8, libc-owned
	width:  i32,
	height: i32,
}

Camera2D :: struct {
	zoom:   f32,
	offset: Vector2, // whole-frame nudge, used by the error shake
}

KeyboardKey :: enum {
	ESCAPE,
	ENTER,
	TAB,
	SPACE,
	BACKSPACE,
	DELETE,
	LEFT,
	RIGHT,
	UP,
	DOWN,
	HOME,
	END,
	INSERT,
	A,
	C,
	K,
	P,
	V,
	X,
	Y,
	Z,
	LEFT_CONTROL,
	RIGHT_CONTROL,
	LEFT_SUPER,
	RIGHT_SUPER,
	LEFT_SHIFT,
	RIGHT_SHIFT,
	EQUAL,
	MINUS,
	ZERO,
	F10,
}

MouseButton :: enum {
	LEFT,
	RIGHT,
	MIDDLE,
}

TextureFilter :: enum {
	BILINEAR,
	POINT, // nearest neighbour, for pixel art scaled up
}

// ── State ───────────────────────────────────────────────────────────

@(private)
State :: struct {
	window:         ^sdl.Window,
	renderer:       ^sdl.Renderer,
	image_helper:   cstring,
	quit:           bool,
	fullscreen:     bool,
	// per-frame input
	pressed:        [KeyboardKey]bool,
	repeated:       [KeyboardKey]bool,
	down:           [KeyboardKey]bool,
	m_pressed:      [MouseButton]bool,
	m_released:     [MouseButton]bool,
	m_down:         [MouseButton]bool,
	m_clicks:       u8, // click count of this frame's LEFT press (2 = double)
	left_press:     Vector2,
	left_release:   Vector2,
	m_click_at:     Maybe(Vector2), // stationary LEFT press and release in one poll
	wheel:          Vector2,
	dragged:        bool, // the pointer moved with a button held
	chars:          [dynamic]rune,
	preedit:        string,
	drop_active:    bool,
	drop_position:  Vector2, // SDL drop coordinates, independent of mouse motion
	drop_paths:     [dynamic]string, // incomplete batch, never exposed to callers
	dropped_files:  [dynamic]Dropped_File, // completed batches, valid for one frame
	// timing
	last_frame_ns:  u64,
	frame_dt:       f32,
	density:        f32, // output pixels per window point
	touch:          bool, // a touch screen is attached
	touch_active:   bool, // last pointer event came from a finger
	touch_position: Vector2,
	// A finger leaves no pointer behind. The frame after a touch release
	// parks it off-window, so hover states and tooltips do not stick.
	touch_lifting:  bool,
	touch_lifted:   bool,
	text_input:     bool, // text-input-v3 enabled (raises a phone's keyboard)
	// text engine
	pixel_scale:    f32, // glyph rasterization multiplier (dpi * zoom)
	fonts:          [dynamic]Font_File,
	stacks:         map[u16][]int, // font id -> indices into fonts
	font_selection: map[u16]u16, // logical id -> preloaded stack id
	glyphs:         map[u64]Glyph,
	ascents:        map[u64]f32, // (file, px) -> ascent in atlas px
	text_image:     proc(text: string) -> ^Texture2D,
}

@(private)
state: State

@(private)
callback_allocator: mem.Allocator
@(private)
live_textures: map[^sdl.Texture]bool

@(private)
track_texture :: proc(tex: ^sdl.Texture) {
	when #config(WN_RELOAD, false) {
		if tex != nil {live_textures[tex] = true}
	}
}

when #config(WN_RELOAD, false) {
	@(private)
	Dev_Dialog_Kind :: enum c.int {
		Open_One,
		Open_Many,
		Save,
	}
	foreign _ {
		// driver is an SDL renderer name; the host keeps its first renderer across reloads.
		@(private)
		wn_dev_window :: proc "c" (width, height: c.int, title: cstring, driver: cstring, renderer: ^^sdl.Renderer) -> ^sdl.Window ---
		@(private)
		wn_dev_dialog :: proc "c" (kind: Dev_Dialog_Kind, callback: sdl.DialogFileCallback, name: cstring) ---
		@(private)
		wn_dev_wait_dialogs :: proc "c" () ---
		@(private)
		wn_dev_dialogs_consumed :: proc "c" (count: c.int) ---
	}
}

@(private)
Font_File :: struct {
	path:      string,
	data:      []u8,
	info:      stbtt.fontinfo,
	ok:        bool,
	cjk_scale: f32,
}

@(private)
Glyph :: struct {
	tex:     ^sdl.Texture, // nil = whitespace or missing
	w, h:    i32,
	xoff:    i32,
	yoff:    i32,
	advance: f32, // atlas px
	file:    int, // which stack font resolved it
	icon:    bool, // laid out and centered by ink (see IconFont)
}

// Font id whose glyphs are icons, set once by the app. Icons are boxed
// by their ink so they center inside square buttons; text keeps the
// font's own advances, which is what makes a line flow correctly.
IconFont: u16 = max(u16)

@(private)
SCANCODES := [KeyboardKey]sdl.Scancode {
	.ESCAPE        = .ESCAPE,
	.ENTER         = .RETURN,
	.TAB           = .TAB,
	.SPACE         = .SPACE,
	.BACKSPACE     = .BACKSPACE,
	.DELETE        = .DELETE,
	.LEFT          = .LEFT,
	.RIGHT         = .RIGHT,
	.UP            = .UP,
	.DOWN          = .DOWN,
	.HOME          = .HOME,
	.END           = .END,
	.INSERT        = .INSERT,
	.A             = .A,
	.C             = .C,
	.K             = .K,
	.P             = .P,
	.V             = .V,
	.X             = .X,
	.Y             = .Y,
	.Z             = .Z,
	.LEFT_CONTROL  = .LCTRL,
	.RIGHT_CONTROL = .RCTRL,
	.LEFT_SUPER    = .LGUI,
	.RIGHT_SUPER   = .RGUI,
	.LEFT_SHIFT    = .LSHIFT,
	.RIGHT_SHIFT   = .RSHIFT,
	.EQUAL         = .EQUALS,
	.MINUS         = .MINUS,
	.ZERO          = ._0,
	.F10           = .F10,
}

// ── Window / frame loop ─────────────────────────────────────────────

InitWindow :: proc(
	width, height: i32,
	title: cstring,
	image_helper: string = IMAGE_HELPER_DEV,
	driver := Render_Driver.Gpu,
) {
	state.image_helper = strings.clone_to_cstring(image_helper)
	callback_allocator = context.allocator
	when #config(WN_RELOAD, false) {
		state.window = wn_dev_window(
			c.int(width),
			c.int(height),
			title,
			RENDER_DRIVER_NAMES[driver],
			&state.renderer,
		)
	} else {
		when #config(
			WN_STAGING,
			false,
		) && ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
			sdl.SetHintWithPriority("SDL_APP_ID", "dev.ipf.whitenoise.staging", .OVERRIDE)
		}
		if !sdl.Init({.VIDEO}) {
			fmt.eprintfln("sdl: init failed: %s", sdl.GetError())
			os.exit(1)
		}
		state.window = sdl.CreateWindow(
			title,
			c.int(width),
			c.int(height),
			{.RESIZABLE, .HIGH_PIXEL_DENSITY},
		)
		if state.window != nil {state.renderer = create_view_renderer(state.window, driver)}
	}
	if state.window == nil || state.renderer == nil {
		fmt.eprintfln("sdl: window failed: %s", sdl.GetError())
		os.exit(1)
	}
	// The window close request and an explicit app quit are different actions.
	sdl.SetHintWithPriority("SDL_QUIT_ON_LAST_WINDOW_CLOSE", "0", .OVERRIDE)
	// SDL inhibits the screensaver by default, as games want, which keeps
	// a laptop from dimming, locking or suspending while the app is open.
	sdl.EnableScreenSaver()
	state.density = max(sdl.GetWindowPixelDensity(state.window), 1)
	state.fullscreen = .FULLSCREEN in sdl.GetWindowFlags(state.window)
	// SDL lists emulated mouse and pen touch devices even without a touchscreen.
	state.touch = false
	n: c.int
	if devices := sdl.GetTouchDevices(&n); devices != nil {
		for id in devices[:n] {
			when ODIN_PLATFORM_SUBTARGET == .Android {
				// SDL also registers Android's virtual devices with negative IDs.
				if i64(id) < 0 {continue}
			}
			if id != sdl.MOUSE_TOUCHID && id != sdl.PEN_TOUCHID {
				state.touch = true
				break
			}
		}
		sdl.free(devices)
	}
	// Test hook: a headless display has no touch device, so harness runs
	// that drive the touch layout with devctl's finger commands say so.
	if os.get_env("WN_TEST_TOUCH", context.temp_allocator) != "" {state.touch = true}
	state.touch_active, state.touch_lifted = state.touch, state.touch
	_ = sdl.SetRenderVSync(state.renderer, 1)
	_ = sdl.SetRenderDrawBlendMode(state.renderer, {.BLEND})
	init_saturation()
	// Text input stays off until a field asks for it: on Wayland it
	// drives text-input-v3, and enabling it for the life of the window
	// keeps an on-screen keyboard (squeekboard, and friends) up over
	// the whole app.
	state.pixel_scale = 1
	state.last_frame_ns = sdl.GetTicksNS()
}

SetWindowTitle :: proc(title: cstring) {
	_ = sdl.SetWindowTitle(state.window, title)
}

// ── Pointer shape ───────────────────────────────────────────────────
// The system cursors, created on first use and kept for the process.
// Ordered by priority, so the caller can keep the highest shape raised
// during a frame and set it once at the end.

Cursor_Shape :: enum {
	Default,
	Pointer, // over something clickable
	Text, // over something selectable
	Grabbing, // dragging the view itself
	ResizeEW,
	ResizeNS,
}

@(private)
CURSOR_IDS := [Cursor_Shape]sdl.SystemCursor {
	.Default  = .DEFAULT,
	.Pointer  = .POINTER,
	.Text     = .TEXT,
	.Grabbing = .MOVE,
	.ResizeEW = .EW_RESIZE,
	.ResizeNS = .NS_RESIZE,
}

@(private)
cursors: [Cursor_Shape]^sdl.Cursor
@(private)
cursor_now := Cursor_Shape.Default

SetCursor :: proc(shape: Cursor_Shape) {
	if shape == cursor_now {
		return
	}
	if cursors[shape] == nil {
		// A shape the platform can't supply leaves the current one up
		// rather than falling back to an arrow every frame.
		if cursors[shape] = sdl.CreateSystemCursor(CURSOR_IDS[shape]); cursors[shape] == nil {
			return
		}
	}
	_ = sdl.SetCursor(cursors[shape])
	cursor_now = shape
}

// ── File dialog ─────────────────────────────────────────────────────
// SDL runs the dialog callback on its own thread, so picked paths land
// in a mutex-guarded list the frame loop drains via PickedFiles.

@(private)
picked_mutex: sync.Mutex
@(private)
picked_paths: [dynamic]string
@(private)
picked_callbacks: c.int

@(private)
picked_pending: int // outstanding opens, including callbacks not yet consumed

@(private)
picked_discard: bool

// Lock can destroy Ui_State before an outstanding native dialog returns.
// Drop its payload in the shim too, so the next session cannot attach it.
DiscardFileDialogResult :: proc() {
	sync.lock(&picked_mutex)
	defer sync.unlock(&picked_mutex)
	picked_discard = picked_pending > 0
	for path in picked_paths {delete(path)}
	delete(picked_paths); picked_paths = {}
}

FileDialogPending :: proc() -> bool {
	sync.lock(&picked_mutex)
	defer sync.unlock(&picked_mutex)
	return picked_pending > 0
}

@(private)
dialog_cb :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	context.allocator = callback_allocator
	sync.lock(&picked_mutex)
	defer sync.unlock(&picked_mutex)
	picked_callbacks += 1
	if picked_discard {return}
	if filelist == nil {
		fmt.eprintfln("sdl: file dialog failed: %s", sdl.GetError())
		return
	}
	for i := 0; filelist[i] != nil; i += 1 {
		append(&picked_paths, strings.clone(string(filelist[i])))
	}
}

// Open the native multi-select file picker (async; see PickedFiles).
OpenFileDialog :: proc(allow_many: bool) {
	sync.lock(&picked_mutex)
	picked_pending += 1
	sync.unlock(&picked_mutex)
	when ODIN_OS == .OpenBSD {
		confined_dialog(allow_many ? .Open_Many : .Open_One, nil, dialog_cb)
	} else when #config(WN_RELOAD, false) {
		wn_dev_dialog(allow_many ? .Open_Many : .Open_One, dialog_cb, nil)
	} else {
		sdl.ShowOpenFileDialog(dialog_cb, nil, state.window, nil, 0, nil, allow_many)
	}
}

// Drain the paths picked since the last call. The caller owns the
// returned array and its strings.
PickedFiles :: proc(completed: ^bool = nil) -> [dynamic]string {
	sync.lock(&picked_mutex)
	defer sync.unlock(&picked_mutex)
	if completed != nil {completed^ = picked_callbacks > 0}
	if picked_callbacks > 0 {
		picked_pending = max(0, picked_pending - int(picked_callbacks))
		if picked_pending == 0 {picked_discard = false}
	}
	out := picked_paths
	picked_paths = {}
	when #config(WN_RELOAD, false) {wn_dev_dialogs_consumed(picked_callbacks)}
	picked_callbacks = 0
	return out
}

// SDL ends a drag with DROP_COMPLETE, including leave/cancel with no files.
// This is separate from native picker results and does not follow mouse motion:
// Wayland can deliver drop positions without changing SDL's mouse position.
FileDropActive :: proc() -> bool {
	return state.drop_active
}

FileDropPosition :: proc() -> Vector2 {
	return state.drop_position
}

// Drain only completed batches. The caller owns the array and every path.
// Unconsumed results expire at the next WindowShouldClose, including on locked
// surfaces that never route dropped files to a composer.
DroppedFiles :: proc() -> [dynamic]Dropped_File {
	out := state.dropped_files
	state.dropped_files = {}
	return out
}

@(private)
clear_drop_paths :: proc(paths: ^[dynamic]string) {
	for path in paths^ {delete(path)}
	delete(paths^)
	paths^ = {}
}

@(private)
clear_dropped_files :: proc() {
	for file in state.dropped_files {delete(file.path)}
	delete(state.dropped_files)
	state.dropped_files = {}
}

// Save dialog, same async shape as the picker but its own list so a
// save can't be mistaken for a composer attachment. The native dialog
// owns the overwrite confirmation.

@(private)
saved_mutex: sync.Mutex
@(private)
saved_paths: [dynamic]string
@(private)
saved_callbacks: c.int
@(private)
save_cancelled: bool
@(private)
save_name: cstring // suggested filename; kept alive across the async dialog

@(private)
save_cb :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	context.allocator = callback_allocator
	sync.lock(&saved_mutex)
	defer sync.unlock(&saved_mutex)
	saved_callbacks += 1
	if filelist == nil || filelist[0] == nil {
		save_cancelled = true
		return // failed or cancelled
	}
	append(&saved_paths, strings.clone(string(filelist[0])))
}

SaveFileDialog :: proc(default_name: string) {
	sync.lock(&saved_mutex)
	save_cancelled = false
	sync.unlock(&saved_mutex)
	delete(save_name)
	save_name = strings.clone_to_cstring(default_name)
	when ODIN_OS == .OpenBSD {
		confined_dialog(.Save, save_name, save_cb)
	} else when #config(WN_RELOAD, false) {
		wn_dev_dialog(.Save, save_cb, save_name)
	} else {
		sdl.ShowSaveFileDialog(save_cb, nil, state.window, nil, 0, save_name)
	}
}

SaveDialogCancelled :: proc() -> bool {
	sync.lock(&saved_mutex)
	defer sync.unlock(&saved_mutex)
	return save_cancelled
}

SavedFiles :: proc() -> [dynamic]string {
	sync.lock(&saved_mutex)
	defer sync.unlock(&saved_mutex)
	out := saved_paths
	saved_paths = {}
	when #config(WN_RELOAD, false) {wn_dev_dialogs_consumed(saved_callbacks)}
	saved_callbacks = 0
	return out
}

// Rasterize sample lines of an in-memory font into owned RGBA pixels (the
// .ttf attachment preview). Returns {} when stb can't parse the file.
FontSpecimen :: proc(
	data: []u8,
	lines: []string,
	sizes: []f32,
	color: Color,
	width: i32,
) -> Image {
	info: stbtt.fontinfo
	offset := stbtt.GetFontOffsetForIndex(raw_data(data), 0)
	if offset < 0 || !bool(stbtt.InitFont(&info, raw_data(data), offset)) {
		return {}
	}

	pad: f32 = 14
	total := i32(pad * 2)
	for size in sizes {
		total += i32(size * 1.5)
	}

	canvas := make([]u8, int(width) * int(total) * 4)
	y := pad
	for line, li in lines {
		size := sizes[li]
		scale := stbtt.ScaleForPixelHeight(&info, size)
		ascent, descent, gap: c.int
		stbtt.GetFontVMetrics(&info, &ascent, &descent, &gap)
		base := y + f32(ascent) * scale
		x := pad

		for r in line {
			adv, lsb: c.int
			stbtt.GetCodepointHMetrics(&info, r, &adv, &lsb)
			w, h, xoff, yoff: c.int
			bitmap := stbtt.GetCodepointBitmap(&info, scale, scale, r, &w, &h, &xoff, &yoff)
			if bitmap != nil {
				for row in 0 ..< int(h) {
					py := int(base) + int(yoff) + row
					if py < 0 || py >= int(total) {
						continue
					}
					for col in 0 ..< int(w) {
						px := int(x) + int(xoff) + col
						cov := bitmap[row * int(w) + col]
						if cov == 0 || px < 0 || px >= int(width) {
							continue
						}
						at := (py * int(width) + px) * 4
						canvas[at] = color.r
						canvas[at + 1] = color.g
						canvas[at + 2] = color.b
						canvas[at + 3] = max(canvas[at + 3], cov)
					}
				}
				stbtt.FreeBitmap(bitmap, nil)
			}
			x += f32(adv) * scale
			if x > f32(width) - pad {
				break
			}
		}
		y += size * 1.5
	}

	return {data = raw_data(canvas), width = width, height = total}
}

// ── Tray ────────────────────────────────────────────────────────────

@(private)
tray: ^sdl.Tray
@(private)
hide_on_close: bool
@(private)
tray_hidden: bool
@(private)
tray_start: Tray_Startup

Tray_Startup :: enum {
	Visible,
	Hidden,
}

@(private)
Tray_Status :: enum c.int {
	Pending,
	Unavailable,
	Ready,
}

@(private)
tray_show_cb :: proc "c" (userdata: rawptr, entry: ^sdl.TrayEntry) {
	context = runtime.default_context()
	ShowWindow()
}

@(private)
tray_quit_cb :: proc "c" (userdata: rawptr, entry: ^sdl.TrayEntry) {
	state.quit = true
}

InitTray :: proc(icon: []u8, tooltip, show_label, quit_label: cstring, start: Tray_Startup) {
	when NATIVE_TRAY {
		if native_tray_running {return}
	}
	if tray != nil {
		return
	}
	// This PNG is embedded in the app, not received from a chat.
	w, h: c.int
	pixels := stbi.load_from_memory(raw_data(icon), c.int(len(icon)), &w, &h, nil, 4)
	if pixels == nil {return}
	defer stbi.image_free(pixels)
	tray_start = start
	when NATIVE_TRAY {
		wn_tray_start(pixels, w, h, tooltip, show_label, quit_label, tray_wake)
		native_tray_running = true
		return
	}
	surface := sdl.CreateSurfaceFrom(w, h, .RGBA32, pixels, w * 4)
	if surface == nil {return}
	defer sdl.DestroySurface(surface)
	tray = sdl.CreateTray(surface, tooltip)
	if tray == nil {return}
	menu := sdl.CreateTrayMenu(tray)
	if menu == nil {
		CloseTray()
		return
	}
	show := sdl.InsertTrayEntryAt(menu, -1, show_label, sdl.TRAYENTRY_BUTTON)
	quit := sdl.InsertTrayEntryAt(menu, -1, quit_label, sdl.TRAYENTRY_BUTTON)
	if show == nil || quit == nil {
		CloseTray()
		return
	}
	sdl.SetTrayEntryCallback(show, tray_show_cb, nil)
	sdl.SetTrayEntryCallback(quit, tray_quit_cb, nil)
}

SetTrayTooltip :: proc(tooltip: cstring) {
	when NATIVE_TRAY {
		if native_tray_running {wn_tray_tooltip(tooltip)}
		return
	}
	if tray != nil {
		sdl.SetTrayTooltip(tray, tooltip)
	}
}

CloseTray :: proc() {
	when NATIVE_TRAY {
		if native_tray_running {
			wn_tray_stop()
			native_tray_running = false
		}
	}
	if tray != nil {
		sdl.DestroyTray(tray)
		tray = nil
	}
	tray_start = .Visible
	if tray_hidden && !state.quit {ShowWindow()}
	tray_hidden = false
}

@(private)
tray_status :: proc() -> Tray_Status {
	when NATIVE_TRAY {
		if native_tray_running {return wn_tray_status()}
	}
	return tray != nil ? .Ready : .Unavailable
}

@(private)
pump_tray :: proc() {
	when NATIVE_TRAY {
		if native_tray_running {
			token: cstring
			actions := wn_tray_actions(&token)
			defer {if token != nil {g_free(rawptr(token))}}
			if .Quit in actions {
				state.quit = true
				return
			}
			if .Show in actions {ShowWindow(token)}
		}
	}
	status := tray_status()
	if status == .Pending {return}
	if tray_start == .Hidden {
		tray_start = .Visible
		if status == .Ready {tray_hidden = sdl.HideWindow(state.window)}
	}
	if tray_hidden && status == .Unavailable {ShowWindow()}
}

SetHideOnClose :: proc(on: bool) {
	hide_on_close = on
}

// Main-thread application actions must not be swallowed as close-to-tray events.
RequestQuit :: proc() {
	state.quit = true
}

SetWindowSize :: proc(w, h: i32) {
	_ = sdl.SetWindowSize(state.window, c.int(w), c.int(h))
}

ShowWindow :: proc(token: cstring = nil) {
	tray_hidden = false
	tray_start = .Visible
	when NATIVE_TRAY {
		// SDL's Wayland backend consumes XDG_ACTIVATION_TOKEN on show, not raise.
		if token != nil &&
		   string(sdl.GetCurrentVideoDriver()) == "wayland" &&
		   .HIDDEN in sdl.GetWindowFlags(state.window) {
			env := sdl.GetEnvironment()
			if sdl.SetEnvironmentVariable(env, "XDG_ACTIVATION_TOKEN", token, false) {
				shown := sdl.ShowWindow(state.window)
				_ = sdl.UnsetEnvironmentVariable(env, "XDG_ACTIVATION_TOKEN")
				if shown {return}
			}
		}
	}
	_ = sdl.ShowWindow(state.window)
	if .MINIMIZED in sdl.GetWindowFlags(state.window) {_ = sdl.RestoreWindow(state.window)}
	_ = sdl.RaiseWindow(state.window)
}

CloseWindow :: proc() {
	when #config(WN_RELOAD, false) {wn_dev_wait_dialogs()}
	clear_drop_paths(&state.drop_paths)
	clear_dropped_files()
	state.drop_active = false
	state.drop_position = {}
	delete(state.image_helper)
	state.image_helper = nil
	_ = sdl.StopTextInput(state.window)
	CloseTray()
	hide_on_close = false
	for cursor in cursors {if cursor != nil {sdl.DestroyCursor(cursor)}}
	close_saturation()
	when #config(WN_RELOAD, false) {
		sdl.SetRenderTarget(state.renderer, nil)
		sdl.SetRenderClipRect(state.renderer, nil)
		sdl.SetRenderViewport(state.renderer, nil)
		sdl.SetRenderScale(state.renderer, 1, 1)
		for tex in live_textures {sdl.DestroyTexture(tex)}
	} else {
		sdl.DestroyRenderer(state.renderer)
		sdl.DestroyWindow(state.window)
		sdl.Quit()
	}
	// Renderer destruction (or the reload texture registry) owns these textures.
	chalk_grain, chalk_stroke = nil, nil
}

SetTargetFPS :: proc(fps: i32) {} 	// vsync paces the loop

// Output pixels per window point. Layout and mouse stay in points;
// the density folds into the render scale and glyph atlases so the
// back buffer runs at full pixel resolution.
GetWindowScaleDPI :: proc() -> Vector2 {
	return {state.density, state.density}
}

// Borderless fill of the current display (SDL3's default fullscreen
// mode); state tracked here so callers can toggle and reset.
SetFullscreen :: proc(on: bool) {
	if on == state.fullscreen {
		return
	}
	state.fullscreen = on
	_ = sdl.SetWindowFullscreen(state.window, on)
}

IsFullscreen :: proc() -> bool {
	return state.fullscreen
}

// Input focus, so an alert only fires for a chat the user isn't
// looking at.
IsWindowFocused :: proc() -> bool {
	return .INPUT_FOCUS in sdl.GetWindowFlags(state.window)
}

// Whether the compositor shows the window. A hidden (tray), minimized
// or occluded (Wayland's suspended state) window gets no frame
// callbacks, so a vsync present to it blocks until it shows again.
IsWindowVisible :: proc() -> bool {
	return sdl.GetWindowFlags(state.window) & {.HIDDEN, .MINIMIZED, .OCCLUDED} == {}
}

// Drops this frame's input edges: key and button transitions, the wheel,
// typed text and dropped files. WindowShouldClose does it before polling.
// The frame loop does it again before laying out a second time after its
// handlers, so that pass sees the input as consumed, the way the next
// frame would.
ClearFrameInput :: proc() {
	for key in KeyboardKey {
		state.pressed[key] = false
		state.repeated[key] = false
	}
	for button in MouseButton {
		state.m_pressed[button] = false
		state.m_released[button] = false
	}
	state.m_click_at = nil
	state.wheel = {}
	state.dragged = false
	clear(&state.chars)
	clear_dropped_files()
	if state.touch_lifting {
		state.touch_lifting, state.touch_lifted = false, true
	}
}

// Whether this frame holds input a handler can act on: a key or button
// edge, the wheel, typed text or a drag. Pointer motion with no button
// held only moves hover, which the layout already shows. Test hooks set
// the same state, so injected input counts too.
HadUserInput :: proc() -> bool {
	if state.dragged || state.wheel != {} || len(state.chars) > 0 {return true}
	for key in KeyboardKey {
		if state.pressed[key] || state.repeated[key] {return true}
	}
	for button in MouseButton {
		if state.m_pressed[button] || state.m_released[button] {return true}
	}
	return false
}

// Pumps events and refreshes per-frame input state.
WindowShouldClose :: proc(changed: ^bool = nil) -> bool {
	if changed != nil {changed^ = false}
	ClearFrameInput()

	// The density is not fixed for the window's life: snapping to a
	// monitor with another scale changes it, and everything sized in
	// physical pixels (targets, the render scale) must follow or the
	// content stops matching the window.
	state.density = max(sdl.GetWindowPixelDensity(state.window), 1)

	pump_tray()
	left_stationary: bool
	left_device: sdl.MouseID
	left_window: sdl.WindowID
	event: sdl.Event
	for sdl.PollEvent(&event) {
		if changed != nil {changed^ = true}
		#partial switch event.type {
		case .WINDOW_CLOSE_REQUESTED:
			if event.window.windowID != sdl.GetWindowID(state.window) {continue}
			tray_hidden = hide_on_close && tray_status() == .Ready && sdl.HideWindow(state.window)
			if !tray_hidden {state.quit = true}
		case .WINDOW_RESIZED:
			if state.touch_active {state.touch_lifted = true}
			// Tiled Wayland: a later state-only configure (a focus swap
			// when a neighbor maps) carries no size, and SDL then falls
			// back to its cached floating size, which is whatever the
			// window measured before the tile. Echoing every real resize
			// into that cache keeps the fallback current, or the layout
			// flaps between the old and new size for a couple of frames.
			_ = sdl.SetWindowSize(state.window, event.window.data1, event.window.data2)
		case .QUIT:
			state.quit = true
		case .KEY_DOWN:
			for key in KeyboardKey {
				if SCANCODES[key] != event.key.scancode {
					continue
				}
				state.down[key] = true
				if event.key.repeat {
					state.repeated[key] = true
				} else {
					state.pressed[key] = true
				}
			}
		case .KEY_UP:
			for key in KeyboardKey {
				if SCANCODES[key] == event.key.scancode {
					state.down[key] = false
				}
			}
		case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
			at := Vector2{event.button.x, event.button.y}
			state.touch_active = event.button.which == sdl.TOUCH_MOUSEID
			if event.button.which == sdl.TOUCH_MOUSEID {
				state.touch = true
				state.touch_position = at
				state.touch_lifting = event.type == .MOUSE_BUTTON_UP
			}
			if event.type == .MOUSE_BUTTON_DOWN {state.touch_lifted = false}
			button: MouseButton
			switch event.button.button {
			case 1:
				button = .LEFT
			case 2:
				button = .MIDDLE
			case 3:
				button = .RIGHT
			case:
				continue
			}
			if event.type == .MOUSE_BUTTON_DOWN {
				if button == .LEFT {
					state.m_clicks = event.button.clicks
					state.left_press = at
					state.m_click_at = nil
					left_stationary =
						!state.m_pressed[button] &&
						!state.m_released[button] &&
						!state.m_down[button]
					left_device, left_window = event.button.which, event.button.windowID
				}
				state.m_pressed[button] = true
				state.m_down[button] = true
			} else {
				if button == .LEFT {
					state.left_release = at
					state.m_click_at = nil
					if left_stationary &&
					   left_device == event.button.which &&
					   left_window == event.button.windowID &&
					   state.left_press == at {
						state.m_click_at = at
					}
					left_stationary = false
				}
				state.m_released[button] = true
				state.m_down[button] = false
			}
		case .MOUSE_MOTION:
			at := Vector2{event.motion.x, event.motion.y}
			if left_stationary &&
			   left_device == event.motion.which &&
			   left_window == event.motion.windowID &&
			   state.left_press != at {
				left_stationary = false
			}
			if event.motion.state != {} {state.dragged = true}
			if event.motion.which == sdl.TOUCH_MOUSEID {
				state.touch_active = true
				state.touch_position = at
			} else if event.motion.xrel != 0 || event.motion.yrel != 0 {
				state.touch_active = false
				state.touch_lifting, state.touch_lifted = false, false
			}
		case .MOUSE_WHEEL:
			state.touch_active = false
			state.touch_lifted = false
			state.wheel.x += event.wheel.x
			state.wheel.y += event.wheel.y
		case .TEXT_INPUT:
			// IME commit or plain typing; either way, runes for the app.
			for r in string(event.text.text) {
				append(&state.chars, r)
			}
			set_preedit("")
		case .TEXT_EDITING:
			set_preedit(string(event.edit.text))
		case .DROP_BEGIN, .DROP_POSITION, .DROP_FILE, .DROP_COMPLETE:
			if event.drop.windowID != sdl.GetWindowID(state.window) {continue}
			#partial switch event.type {
			case .DROP_BEGIN:
				// A fresh begin replaces an abandoned, incomplete batch. Begin
				// has no coordinates; position/file/complete supply window points.
				clear_drop_paths(&state.drop_paths)
				state.drop_active = true
				state.drop_position = GetMousePosition()
			case .DROP_POSITION, .DROP_FILE:
				if !state.drop_active {continue}
				state.drop_position = {event.drop.x, event.drop.y}
				if event.type == .DROP_FILE && event.drop.data != nil {
					// SDL owns this temporary payload. Copy before polling again;
					// unlike SDL2, SDL3 drop data must not be SDL_free'd here.
					append(&state.drop_paths, strings.clone(string(event.drop.data)))
				}
			case .DROP_COMPLETE:
				if !state.drop_active {continue}
				state.drop_active = false
				state.drop_position = {event.drop.x, event.drop.y}
				for path in state.drop_paths {
					append(&state.dropped_files, Dropped_File{path, state.drop_position})
				}
				clear(&state.drop_paths)
			}
		}
		// Apply chat navigation before polling input for its destination.
		if event.type == .KEY_DOWN &&
		   event.key.mod & sdl.KMOD_CTRL != {} &&
		   (event.key.scancode == .TAB ||
				   event.key.mod & sdl.KMOD_SHIFT != {} &&
					   (event.key.scancode == .UP || event.key.scancode == .DOWN)) {
			break
		}
	}
	return state.quit
}

@(private)
set_preedit :: proc(text: string) {
	delete(state.preedit)
	state.preedit = strings.clone(text)
}

// In-progress IME composition, shown at the caret until committed.
Preedit :: proc() -> string {
	return state.preedit
}

BeginDrawing :: proc() {
	begin_saturation()
	sdl.SetRenderScale(state.renderer, 1, 1)
	sdl.SetRenderDrawColor(state.renderer, 0, 0, 0, 255)
	sdl.RenderClear(state.renderer)
}

BeginMode2D :: proc(camera: Camera2D) {
	scale := camera.zoom * state.density
	sdl.SetRenderScale(state.renderer, scale, scale)
	// The viewport is the cheapest whole-frame translate: it shifts the
	// origin and clips at the window edge, which is what a shake wants.
	if camera.offset != {} {
		w := f32(GetScreenWidth()) / camera.zoom // viewport rect is in scaled units
		h := f32(GetScreenHeight()) / camera.zoom
		view := sdl.Rect{i32(camera.offset.x), i32(camera.offset.y), i32(w), i32(h)}
		sdl.SetRenderViewport(state.renderer, &view)
	}
}

EndMode2D :: proc() {
	sdl.SetRenderViewport(state.renderer, nil)
	sdl.SetRenderScale(state.renderer, 1, 1)
}

EndDrawing :: proc() {
	ApplySaturation()
	sdl.RenderPresent(state.renderer)
	now := sdl.GetTicksNS()
	state.frame_dt = f32(now - state.last_frame_ns) / 1e9
	state.last_frame_ns = now
}

// ponytail: the Wayland half of this is unverified. TODO on a Linux
// phone (phosh + squeekboard): that enabling raises the keyboard and
// disabling dismisses it, and whether the compositor shrinks the window
// or lays the keyboard over it. If it overlays, the composer needs to
// lift by the keyboard's height, which nothing here does yet.
//
// Enable or disable platform text input. On Wayland this is
// text-input-v3: it drives the IME and it is what raises and dismisses
// a phone's on-screen keyboard, so it belongs to whichever field is
// taking keystrokes rather than to the window.
SetTextInput :: proc(on: bool) {
	if on == state.text_input {
		return
	}
	if on {
		state.text_input = sdl.StartTextInput(state.window)
		return
	}
	_ = sdl.StopTextInput(state.window)
	state.text_input = false
	set_preedit("") // a half-composed string has nowhere to land now
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	// Android can hide the keyboard without ending text input. Reopen it
	// on a field tap, not on every frame that the field keeps focus.
	ReopenTextInput :: proc() {
		if state.text_input && !sdl.ScreenKeyboardShown(state.window) {
			_ = sdl.StartTextInput(state.window)
		}
	}
}

// Where the text being edited sits, in window points. The compositor
// puts the IME candidate list (and a keyboard's own suggestions) beside
// it rather than over it.
SetTextInputArea :: proc(x, y, w, h: i32) {
	r := sdl.Rect{c.int(x), c.int(y), c.int(w), c.int(h)}
	_ = sdl.SetTextInputArea(state.window, &r, 0)
}

// True when the machine has a touch screen. Taps already arrive as
// mouse events; this is for the controls that have to be bigger and
// the gestures that have no mouse equivalent.
HasTouch :: proc() -> bool {
	return state.touch
}

TouchActive :: proc() -> bool {
	return state.touch_active
}

GetScreenWidth :: proc() -> i32 {
	w, h: c.int
	sdl.GetWindowSize(state.window, &w, &h)
	return i32(w)
}

GetScreenHeight :: proc() -> i32 {
	w, h: c.int
	sdl.GetWindowSize(state.window, &w, &h)
	return i32(h)
}

// Leave events queued for WindowShouldClose, waking immediately on input.
Wait :: proc(ms: u32) {
	_ = sdl.WaitEventTimeout(nil, i32(ms))
}

GetFrameTime :: proc() -> f32 {
	return state.frame_dt
}

GetTime :: proc() -> f64 {
	return f64(sdl.GetTicksNS()) / 1e9
}

TakeScreenshot :: proc(path: cstring) {
	ApplySaturation()
	surface := sdl.RenderReadPixels(state.renderer, nil)
	if surface == nil {
		fmt.eprintfln("sdl: screenshot failed: %s", sdl.GetError())
		return
	}
	defer sdl.DestroySurface(surface)
	rgba := sdl.ConvertSurface(surface, .RGBA32)
	if rgba == nil {
		return
	}
	defer sdl.DestroySurface(rgba)
	stbi.write_png(path, rgba.w, rgba.h, 4, rgba.pixels, rgba.pitch)
	fmt.eprintfln("sdlrl: screenshot saved to %s", path)
}

// ── Input queries ───────────────────────────────────────────────────

IsKeyPressed :: proc(key: KeyboardKey) -> bool {
	return state.pressed[key]
}

IsKeyPressedRepeat :: proc(key: KeyboardKey) -> bool {
	return state.repeated[key]
}

IsKeyDown :: proc(key: KeyboardKey) -> bool {
	return state.down[key]
}

GetCharPressed :: proc() -> rune {
	if len(state.chars) == 0 {
		return 0
	}
	r := state.chars[0]
	ordered_remove(&state.chars, 0)
	return r
}

HasTypedText :: proc() -> bool {
	for ch in state.chars {
		if ch > ' ' {return true}
	}
	return false
}

// Test hook: inject a rune as if it arrived from TEXT_INPUT, so a
// headless run can type.
PushChar :: proc(r: rune) {
	append(&state.chars, r)
}

// Test hooks: inject key, button and wheel state as if the event pump had
// seen it. WindowShouldClose clears the per-frame flags at the top of the
// next iteration, so a value set from inside the frame loop lasts exactly
// that frame, which is what a real press does.
PushKey :: proc(key: KeyboardKey, down: bool) {
	state.pressed[key] = down
	state.down[key] = down
}

PushMouseButton :: proc(button: MouseButton, down: bool) {
	UseMouse()
	if button == .LEFT {state.m_click_at = nil}
	state.m_pressed[button] = down
	state.m_released[button] = !down
	state.m_down[button] = down
}

PushWheel :: proc(delta: Vector2) {
	UseMouse()
	state.wheel = delta
}

UseMouse :: proc() {
	state.touch_active = false
	state.touch_lifting, state.touch_lifted = false, false
}

Finger_Phase :: enum {
	Down,
	Move,
	Up,
}

// Test hook: a finger at window point (x, y). It queues the events SDL
// synthesizes from a touch, so the frame
// takes the same path a real tap, hold or drag takes, including the
// pointer parking after the lift.
InjectFinger :: proc(phase: Finger_Phase, x, y: f32) {
	event: sdl.Event
	if phase == .Move {
		event.motion = {
			type     = .MOUSE_MOTION,
			windowID = sdl.GetWindowID(state.window),
			which    = sdl.TOUCH_MOUSEID,
			x        = x,
			y        = y,
		}
		_ = sdl.PushEvent(&event)
		return
	}
	event.button = {
		type     = phase == .Down ? .MOUSE_BUTTON_DOWN : .MOUSE_BUTTON_UP,
		windowID = sdl.GetWindowID(state.window),
		which    = sdl.TOUCH_MOUSEID,
		button   = 1,
		down     = phase == .Down,
		clicks   = 1,
		x        = x,
		y        = y,
	}
	_ = sdl.PushEvent(&event)
}

IsMouseButtonPressed :: proc(button: MouseButton) -> bool {
	return state.m_pressed[button]
}

IsMouseButtonReleased :: proc(button: MouseButton) -> bool {
	return state.m_released[button]
}

IsMouseButtonDown :: proc(button: MouseButton) -> bool {
	return state.m_down[button]
}

// Actual event coordinates, even if both events arrive in one poll.
GetLeftClickPoints :: proc() -> (press, release: Vector2) {
	return state.left_press, state.left_release
}

GetMousePosition :: proc() -> Vector2 {
	if state.touch_lifted {
		return {-10000, -10000}
	}
	if state.touch_active {return state.touch_position}
	x, y: f32
	_ = sdl.GetMouseState(&x, &y)
	return {x, y}
}

GetCoalescedLeftClick :: proc() -> (position: Vector2, ok: bool) {
	if at, found := state.m_click_at.?; found {return at, true}
	return {}, false
}

GetMouseWheelMoveV :: proc() -> Vector2 {
	return state.wheel
}

// Click count of this frame's LEFT press (2 = double, 3 = triple).
GetMouseClicks :: proc() -> int {
	return int(state.m_clicks)
}

GetClipboardText :: proc() -> cstring {
	return cstring(sdl.GetClipboardText())
}

SetClipboardText :: proc(text: cstring) {
	sdl.SetClipboardText(text)
}

// X11/Wayland primary selection (select-to-copy, middle-click paste).
GetPrimaryText :: proc() -> cstring {
	return cstring(sdl.GetPrimarySelectionText())
}

SetPrimaryText :: proc(text: cstring) {
	sdl.SetPrimarySelectionText(text)
}

// Clipboard payload for one MIME type ("image/png" when a screenshot
// tool copied a picture, "text/uri-list" for files copied in a file
// manager). Empty when the clipboard holds no such type.
GetClipboardBytes :: proc(mime: cstring, allocator := context.allocator) -> []u8 {
	if !sdl.HasClipboardData(mime) {
		return nil
	}
	size: uint
	p := sdl.GetClipboardData(mime, &size)
	if p == nil {
		return nil
	}
	defer sdl.free(p)
	out := make([]u8, size, allocator)
	runtime.mem_copy(raw_data(out), p, int(size))
	return out
}

// ── Textures / images ───────────────────────────────────────────────

LoadImageFromMemory :: proc(
	ext: cstring,
	data: [^]u8,
	size: i32,
	max_dimension: i32 = 32768,
	max_bytes: u32 = 256 * 1024 * 1024,
) -> Image {
	helper := state.image_helper
	if helper == nil {helper = IMAGE_HELPER_DEV}
	w, h: c.int
	pixels := wn_image_decode(helper, data, size, max_dimension, max_bytes, &w, &h)
	return {data = pixels, width = i32(w), height = i32(h)}
}

LoadImage :: proc(path: cstring) -> Image {
	data, err := os.read_entire_file(string(path), context.allocator)
	if err != nil {return {}}
	defer delete(data)
	return LoadImageFromMemory("", raw_data(data), i32(len(data)))
}

UnloadImage :: proc(image: Image) {
	if image.data != nil {
		libc.free(image.data)
	}
}

LoadTextureFromImage :: proc(image: Image) -> Texture2D {
	if image.data == nil {
		return {}
	}
	tex := sdl.CreateTexture(state.renderer, .RGBA32, .STATIC, image.width, image.height)
	track_texture(tex)
	if tex == nil {
		return {}
	}
	sdl.UpdateTexture(tex, nil, image.data, image.width * 4)
	sdl.SetTextureBlendMode(tex, {.BLEND})
	sdl.SetTextureScaleMode(tex, .LINEAR)
	return {tex = tex, width = image.width, height = image.height}
}

UnloadTexture :: proc(texture: Texture2D) {
	if texture.tex != nil {
		when #config(WN_RELOAD, false) {delete_key(&live_textures, texture.tex)}
		sdl.DestroyTexture(texture.tex)
	}
}

// Streaming texture for the video embeds. Without blending the format
// is RGBX, not RGBA: mpv's "rgb0" frames carry 0 in the padding byte,
// and BLENDMODE_NONE writes that byte through to the target the whole
// frame is composited from, punching a transparent hole where the
// video should be. An X format has no alpha to write, so the blit
// lands opaque.
CreateStreamTexture :: proc(w, h: i32, blend := false) -> Texture2D {
	tex := sdl.CreateTexture(state.renderer, blend ? .RGBA32 : .RGBX32, .STREAMING, w, h)
	track_texture(tex)
	if tex == nil {
		return {}
	}
	sdl.SetTextureBlendMode(tex, blend ? {.BLEND} : {})
	sdl.SetTextureScaleMode(tex, .LINEAR)
	return {tex = tex, width = w, height = h}
}

UpdateTexturePixels :: proc(texture: ^Texture2D, rgba: [^]u8) {
	if texture.tex == nil {
		return
	}
	// A rejected upload leaves the texture at whatever it held before
	// (black, for a fresh one), which is invisible without this.
	if !sdl.UpdateTexture(texture.tex, nil, rgba, texture.width * 4) {
		fmt.eprintfln(
			"sdlrl: UpdateTexture %dx%d failed: %s",
			texture.width,
			texture.height,
			sdl.GetError(),
		)
	}
}

SetTextureFilter :: proc(texture: Texture2D, filter: TextureFilter) {
	if texture.tex == nil {
		return
	}
	sdl.SetTextureScaleMode(texture.tex, filter == .POINT ? .NEAREST : .LINEAR)
}

// Vertex-colored triangle soup for the STL viewer, in layout coords
// (the render scale applies). Clips to the given rect intersected
// with the active nendo scissor, and restores that scissor after, so
// a zoomed model can't paint over neighboring timeline rows.
Vertex :: sdl.Vertex
FColor :: sdl.FColor

// A texture, when given, is sampled with each vertex's tex_coord and
// modulated by its color (the inspector's UV-checker view).
DrawTrianglesClipped :: proc(vertices: []Vertex, x, y, w, h: f32, texture: ^Texture2D = nil) {
	prev: sdl.Rect
	had_prev :=
		sdl.RenderClipEnabled(state.renderer) && sdl.GetRenderClipRect(state.renderer, &prev)

	clip := sdl.Rect{c.int(x), c.int(y), c.int(w), c.int(h)}
	if had_prev && !sdl.GetRectIntersection(prev, clip, &clip) {
		return // tile fully scrolled out of the scissor
	}
	sdl.SetRenderClipRect(state.renderer, &clip)
	tex := texture != nil ? texture.tex : nil
	sdl.RenderGeometry(state.renderer, tex, raw_data(vertices), c.int(len(vertices)), nil, 0)
	sdl.SetRenderClipRect(state.renderer, had_prev ? &prev : nil)
}

// ── Drawing (called by the nendo renderer) ───────────────────────────

@(private)
set_color :: proc(color: Color) {
	sdl.SetRenderDrawColor(state.renderer, color.r, color.g, color.b, color.a)
}

DrawRectangleRec :: proc(x, y, w, h: f32, color: Color) {
	if ChalkDrawn {
		if w <= 0 || h <= 0 || color.a == 0 {return}
		if min(w, h) <= 4 {
			if w >= h {
				chalk_line(x, y + h / 2, x + w, y + h / 2, h, color)
			} else {
				chalk_line(x + w / 2, y, x + w / 2, y + h, w, color)
			}
		} else {
			chalk_surface(x, y, w, h, 0, color)
		}
		return
	}
	set_color(color)
	rect := sdl.FRect{x, y, w, h}
	sdl.RenderFillRect(state.renderer, &rect)
}

// A rectangle fading from `left` to `right`: two triangles with
// per-vertex color, so the GPU interpolates the whole span at once.
DrawRectangleGradientH :: proc(x, y, w, h: f32, left, right: Color) {
	fcolor :: proc(c: Color) -> sdl.FColor {
		return {f32(c.r) / 255, f32(c.g) / 255, f32(c.b) / 255, f32(c.a) / 255}
	}
	l, r := fcolor(left), fcolor(right)
	vertices := [4]sdl.Vertex {
		{position = {x, y}, color = l},
		{position = {x + w, y}, color = r},
		{position = {x + w, y + h}, color = r},
		{position = {x, y + h}, color = l},
	}
	indices := [6]c.int{0, 1, 2, 0, 2, 3}
	sdl.RenderGeometry(state.renderer, nil, raw_data(vertices[:]), 4, raw_data(indices[:]), 6)
}

// A texture without an SDL texture yet (still decoding) draws nothing.
DrawTextureRect :: proc(texture: ^Texture2D, x, y, w, h: f32, tint: Color) {
	if texture.tex == nil {return}
	sdl.SetTextureColorMod(texture.tex, tint.r, tint.g, tint.b)
	sdl.SetTextureAlphaMod(texture.tex, tint.a)
	dest := sdl.FRect{x, y, w, h}
	sdl.RenderTexture(state.renderer, texture.tex, nil, &dest)
}

@(private)
Clip_State :: struct {
	rect:    sdl.Rect,
	enabled: bool,
}

@(private)
clip_stack: [dynamic]Clip_State

BeginScissorMode :: proc(x, y, w, h: i32) {
	// Nested text clips must preserve the enclosing scroll viewport.
	prev: sdl.Rect
	enabled := sdl.RenderClipEnabled(state.renderer)
	if enabled {
		sdl.GetRenderClipRect(state.renderer, &prev)
	}
	append(&clip_stack, Clip_State{prev, enabled})
	rect := sdl.Rect{c.int(x), c.int(y), c.int(w), c.int(h)}
	if enabled && !sdl.GetRectIntersection(prev, rect, &rect) {
		rect = {}
	}
	sdl.SetRenderClipRect(state.renderer, &rect)
}

EndScissorMode :: proc() {
	prev := pop(&clip_stack)
	sdl.SetRenderClipRect(state.renderer, prev.enabled ? &prev.rect : nil)
}

@(private = "file")
CURVE_STEPS :: 64

@(private = "file")
curve_sampling :: proc(radius, sweep: f32) -> (steps: int, half_fringe: f32) {
	scale: f32
	sdl.GetRenderScale(state.renderer, &scale, nil)
	// SDL's CPU renderer truncates vertex positions to whole pixels.
	// A 1.5-pixel ramp keeps the two edges of a diagonal fringe apart.
	return clamp(int(radius * sweep * scale / 4), 8, CURVE_STEPS), 0.75 / scale
}

// Filled rounded rectangle with an alpha fringe around each corner.
DrawRectangleRoundedPx :: proc(x, y, w, h, corner_radius: f32, color: Color) {
	if ChalkDrawn {
		chalk_surface(x, y, w, h, corner_radius, color)
		return
	}
	if w <= 0 || h <= 0 || color.a == 0 {return}
	radius := min(corner_radius, min(w, h) / 2)
	if radius <= 0 {
		DrawRectangleRec(x, y, w, h, color)
		return
	}

	fcolor := sdl.FColor {
		f32(color.r) / 255,
		f32(color.g) / 255,
		f32(color.b) / 255,
		f32(color.a) / 255,
	}
	clear := fcolor
	clear.a = 0
	centers := [4]sdl.FPoint {
		{x + radius, y + radius},
		{x + w - radius, y + radius},
		{x + w - radius, y + h - radius},
		{x + radius, y + h - radius},
	}
	steps, half_fringe := curve_sampling(radius, math.PI / 2)
	stride := steps + 1
	count := 4 * stride
	step := (math.PI / 2) / f32(steps)
	vertices: [1 + 8 * (CURVE_STEPS + 1)]sdl.Vertex = ---
	indices: [4 * (CURVE_STEPS + 1)][9]c.int = ---
	vertices[0] = {
		position = {x + w / 2, y + h / 2},
		color    = fcolor,
	}
	for i in 0 ..= steps {
		sin, cos: f32
		switch i {
		case 0:
			sin, cos = 0, 1
		case steps:
			sin, cos = 1, 0
		case:
			sin, cos = math.sincos(f32(i) * step)
		}
		// Taper to zero at the tangents so straight edges stay sharp.
		fringe := min(half_fringe, radius * min(sin, cos))
		// Coincident vertices need matching alpha when the fringe collapses.
		outer_color := fringe == 0 ? fcolor : clear
		directions := [4]sdl.FPoint{{-cos, -sin}, {sin, -cos}, {cos, sin}, {-sin, cos}}
		for dir, corner in directions {
			cx, cy := centers[corner].x, centers[corner].y
			p := corner * stride + i
			a := c.int(1 + p * 2)
			b := c.int(1 + (p + 1) % count * 2)
			vertices[a] = {
				position = {cx + dir.x * (radius - fringe), cy + dir.y * (radius - fringe)},
				color    = fcolor,
			}
			vertices[a + 1] = {
				position = {cx + dir.x * (radius + fringe), cy + dir.y * (radius + fringe)},
				color    = outer_color,
			}
			indices[p] = {0, a, b, a, a + 1, b, b, a + 1, b + 1}
		}
	}
	sdl.RenderGeometry(
		state.renderer,
		nil,
		&vertices[0],
		c.int(1 + count * 2),
		&indices[0][0],
		c.int(count * 9),
	)
}

// Border corner arc with coverage at both curved edges.
DrawArc :: proc(cx, cy, radius, start_deg, end_deg, thickness: f32, color: Color) {
	if ChalkDrawn {
		chalk_arc(cx, cy, radius, start_deg, end_deg, thickness, color)
		return
	}
	if radius <= 0 || color.a == 0 || start_deg == end_deg {return}
	fcolor := sdl.FColor {
		f32(color.r) / 255,
		f32(color.g) / 255,
		f32(color.b) / 255,
		f32(color.a) / 255,
	}
	inner := max(radius - max(thickness, 1), 0)
	sweep := end_deg - start_deg
	steps, half_fringe := curve_sampling(radius, abs(sweep) * math.PI / 180)
	step := sweep / f32(steps)
	vertices: [4 * (CURVE_STEPS + 1)]sdl.Vertex = ---
	indices: [CURVE_STEPS][3][6]c.int = ---
	for i in 0 ..= steps {
		angle := i == steps ? end_deg : start_deg + f32(i) * step
		sin, cos: f32
		switch angle {
		case 0, 360:
			sin, cos = 0, 1
		case 90:
			sin, cos = 1, 0
		case 180:
			sin, cos = 0, -1
		case 270:
			sin, cos = -1, 0
		case:
			sin, cos = math.sincos(angle * math.PI / 180)
		}
		fringe := min(half_fringe, radius * abs(step) * (math.PI / 180) * f32(min(i, steps - i)))
		outer_band := radius - fringe
		inner_band := inner > 0 ? inner + fringe : 0
		peak := fcolor.a
		// For a stroke thinner than the ramp, preserve its area instead of drawing two overlapping ramps.
		if outer_band < inner_band {
			peak *= (radius - inner) / (2 * fringe)
			outer_band, inner_band = inner_band, outer_band
		}
		radii := [4]f32{radius + fringe, outer_band, inner_band, max(inner - fringe, 0)}
		// Both sides of a collapsed fringe must meet the solid straight stroke.
		edge_alpha := fringe == 0 ? peak : 0
		alphas := [4]f32{edge_alpha, peak, peak, inner > 0 ? edge_alpha : peak}
		for r, j in radii {
			fc := fcolor
			fc.a = alphas[j]
			vertices[i * 4 + j] = {
				position = {cx + cos * r, cy + sin * r},
				color    = fc,
			}
		}
		if i == steps {break}
		for j in 0 ..< 3 {
			a := c.int(i * 4 + j)
			indices[i][j] = {a, a + 1, a + 4, a + 4, a + 1, a + 5}
		}
	}
	sdl.RenderGeometry(
		state.renderer,
		nil,
		&vertices[0],
		c.int(4 * (steps + 1)),
		&indices[0][0][0],
		c.int(18 * steps),
	)
}

// ── Text engine ─────────────────────────────────────────────────────

// dpi * zoom factor glyphs rasterize at; drawing divides it back out
// so the render scale re-magnifies to exact pixels.
SetPixelScale :: proc(scale: f32) {
	state.pixel_scale = max(scale, 0.1)
}

// Register a font id as an ordered fallback stack of files (first hit
// per glyph wins). Missing files are skipped. The optional image resolver
// shares the app's emoji cache between text measurement and drawing.
LoadFontStack :: proc(
	font_id: u16,
	paths: []cstring,
	text_image: proc(text: string) -> ^Texture2D = nil,
) {
	if text_image != nil {
		state.text_image = text_image
	}
	indices := make([dynamic]int)
	for path in paths {
		if !os.exists(string(path)) {
			continue
		}
		found := -1
		for file, i in state.fonts {
			if file.path == string(path) {
				found = i
				break
			}
		}
		if found < 0 {
			data, err := os.read_entire_file(string(path), context.allocator)
			if err != nil {
				continue
			}
			file := Font_File {
				path = strings.clone(string(path)),
				data = data,
			}
			offset := stbtt.GetFontOffsetForIndex(raw_data(data), 0)
			file.ok = bool(stbtt.InitFont(&file.info, raw_data(data), offset))
			if file.ok && stbtt.FindGlyphIndex(&file.info, '田') != 0 {
				x0, y0, x1, y1: c.int
				stbtt.GetCodepointBox(&file.info, '田', &x0, &y0, &x1, &y1)
				ink := f32(y1 - y0) * stbtt.ScaleForPixelHeight(&file.info, 1)
				if ink > 0 {file.cjk_scale = 0.8 / ink}
			}
			append(&state.fonts, file)
			found = len(state.fonts) - 1
		}
		if state.fonts[found].ok {
			append(&indices, found)
		}
	}
	delete(state.stacks[font_id])
	state.stacks[font_id] = indices[:]
	state.font_selection[font_id] = font_id
}

// Select a logical role without loading files or touching glyph
// ownership. Selection is one level deep; physical stacks never alias.
SelectFontStack :: proc(font_id, stack_id: u16) -> bool {
	if _, loaded := state.stacks[stack_id]; !loaded {return false}
	if current, registered := state.font_selection[font_id];
	   registered && current == stack_id {return false}
	state.font_selection[font_id] = stack_id
	return true
}

@(private)
selected_font_stack :: proc(font_id: u16) -> u16 {
	if selected, ok := state.font_selection[font_id]; ok {return selected}
	return font_id
}

@(private)
glyph_key :: proc(file: int, px: u16, r: rune) -> u64 {
	return u64(file) << 56 | u64(px) << 40 | u64(u32(r))
}

@(private)
font_ascent :: proc(file: int, px: u16) -> f32 {
	key := u64(file) << 16 | u64(px)
	if cached, ok := state.ascents[key]; ok {
		return cached
	}
	info := &state.fonts[file].info
	ascent, descent, gap: c.int
	stbtt.GetFontVMetrics(info, &ascent, &descent, &gap)
	scale := stbtt.ScaleForPixelHeight(info, f32(px))
	value := f32(ascent) * scale
	state.ascents[key] = value
	return value
}

// Resolve one rune through the font id's stack, rasterizing on first
// use. Returns a whitespace/missing glyph with just an advance when no
// stack font covers it.
@(private)
get_glyph :: proc(font_id: u16, px: u16, r: rune) -> (Glyph, int) {
	stack, ok := state.stacks[font_id]
	if !ok || len(stack) == 0 {
		return {advance = f32(px) / 2}, 0
	}

	// Private-use text follows the bundled Nerd Font convention. Theme
	// faces can assign these same codepoints to unrelated glyphs (Kalam).
	file := -1
	if font_id != IconFont &&
	   (r >= 0xE000 && r <= 0xF8FF ||
			   r >= 0xF0000 && r <= 0xFFFFD ||
			   r >= 0x100000 && r <= 0x10FFFD) {
		for candidate in state.stacks[IconFont] {
			if stbtt.FindGlyphIndex(&state.fonts[candidate].info, r) != 0 {
				file = candidate
				break
			}
		}
	}
	if file < 0 {
		file = stack[0]
		for candidate in stack {
			if stbtt.FindGlyphIndex(&state.fonts[candidate].info, r) != 0 {
				file = candidate
				break
			}
		}
	}

	// Separate cached chalk coverage from the untouched face. Switching back
	// to any other theme restores its original glyph textures immediately.
	key := glyph_key(file, px, r) | (ChalkDrawn ? u64(1) << 39 : 0)
	glyph, hit := state.glyphs[key]
	if !hit {

		info := &state.fonts[file].info
		scale := stbtt.ScaleForPixelHeight(info, f32(px))
		if state.fonts[file].cjk_scale > 0 {scale *= state.fonts[file].cjk_scale}
		advance, lsb: c.int
		stbtt.GetCodepointHMetrics(info, r, &advance, &lsb)

		glyph = Glyph {
			advance = f32(advance) * scale,
			file    = file,
		}
		w, h, xoff, yoff: c.int
		bitmap := stbtt.GetCodepointBitmap(info, scale, scale, r, &w, &h, &xoff, &yoff)
		if bitmap != nil && w > 0 && h > 0 {
			defer stbtt.FreeBitmap(bitmap, nil)
			rgba := make([]u8, int(w) * int(h) * 4, context.temp_allocator)
			for i in 0 ..< int(w) * int(h) {
				rgba[i * 4 + 0] = 255
				rgba[i * 4 + 1] = 255
				rgba[i * 4 + 2] = 255
				rgba[i * 4 + 3] = bitmap[i]
				if ChalkDrawn {
					grain := chalk_hash(u32(i) ~ u32(r))
					// Small static pores, not missing strokes: body text remains
					// readable at 11 px, and icons keep their recognizable silhouette.
					rgba[i * 4 + 3] = u8(
						u32(bitmap[i]) * (grain % 19 == 0 ? 145 : 218 + grain % 38) / 255,
					)
				}
			}
			tex := sdl.CreateTexture(state.renderer, .RGBA32, .STATIC, i32(w), i32(h))
			track_texture(tex)
			if tex != nil {
				sdl.UpdateTexture(tex, nil, raw_data(rgba), w * 4)
				sdl.SetTextureBlendMode(tex, {.BLEND})
				sdl.SetTextureScaleMode(tex, .LINEAR)
				glyph.tex = tex
				glyph.w = i32(w)
				glyph.h = i32(h)
				glyph.xoff = i32(xoff)
				glyph.yoff = i32(yoff)
			}
		}
		state.glyphs[key] = glyph
	}
	// Share the raster, but keep button centering out of cached text metrics.
	// The same Nerd Font glyph can appear inline and in an icon button.
	if font_id == IconFont && glyph.tex != nil {
		pad := f32(px) / 8
		glyph.advance = f32(glyph.w) + 2 * pad
		glyph.xoff = i32(pad)
		glyph.icon = true
	}
	return glyph, file
}

// Grapheme clusters as the emoji sets draw them, a drop-in for
// utf8.decode_grapheme_iterate. UAX #29 joins a ZWJ sequence only when
// its base is Extended_Pictographic, so OpenMoji's hexagon + orange
// square (U+2B21 U+FE0F U+200D U+1F7E7) splits after the ZWJ. While a
// cluster ends in ZWJ, absorb the next one, so the whole sequence
// reaches a single tile lookup and moves the caret as one unit.
grapheme_iterate :: proc(
	it: ^utf8.Grapheme_Iterator,
) -> (
	text: string,
	grapheme: utf8.Grapheme,
	ok: bool,
) {
	text, grapheme, ok = utf8.decode_grapheme_iterate(it)
	for ok && strings.has_suffix(text, "\u200D") {
		next, _, more := utf8.decode_grapheme_iterate(it)
		if !more {
			break
		}
		text = it.str[grapheme.byte_index:grapheme.byte_index + len(text) + len(next)]
	}
	grapheme.text = text
	return
}

// Width/height of one line at the given logical size, matching what
// DrawTextLine paints. Height is the font size, nendo's convention.
TextScale: f32 = 1

MeasureTextLine :: proc(font_id: u16, size: u16, text: string, letter_spacing: f32) -> Vector2 {
	logical_size := f32(size) * (font_id == IconFont ? 1 : TextScale)
	stack_id := selected_font_stack(font_id)
	px := u16(logical_size * state.pixel_scale + 0.5)
	width: f32 = 0
	it := utf8.decode_grapheme_iterator_make(text)
	for cluster, _ in grapheme_iterate(&it) {
		if font_id != IconFont && state.text_image != nil && state.text_image(cluster) != nil {
			width += logical_size + letter_spacing
			continue
		}
		for r in cluster {
			if r == 0xFE0E || r == 0xFE0F || r == 0x200D {continue}
			glyph, _ := get_glyph(stack_id, px, r)
			width += glyph.advance / state.pixel_scale + letter_spacing
		}
	}
	return {width, logical_size}
}

// Draw one line of text with per-rune font fallback. Coordinates are
// in the scaled drawing space; glyphs are baked pixel_scale denser so
// the render scale lands them 1:1 on output pixels.
DrawTextLine :: proc(
	font_id: u16,
	size: u16,
	text: string,
	x, y: f32,
	letter_spacing: f32,
	color: Color,
) {
	logical_size := f32(size) * (font_id == IconFont ? 1 : TextScale)
	stack_id := selected_font_stack(font_id)
	px := u16(logical_size * state.pixel_scale + 0.5)
	pen := x
	it := utf8.decode_grapheme_iterator_make(text)
	for cluster, _ in grapheme_iterate(&it) {
		if font_id != IconFont && state.text_image != nil {
			if tex := state.text_image(cluster); tex != nil {
				DrawTextureRect(tex, pen, y, logical_size, logical_size, {255, 255, 255, color.a})
				pen += logical_size + letter_spacing
				continue
			}
		}
		for r in cluster {
			if r == 0xFE0E || r == 0xFE0F || r == 0x200D {continue}
			glyph, file := get_glyph(stack_id, px, r)
			if glyph.tex != nil {
				sdl.SetTextureColorMod(glyph.tex, color.r, color.g, color.b)
				sdl.SetTextureAlphaMod(glyph.tex, color.a)
				ascent := font_ascent(file, px)
				// Snap to the output pixel grid so 1:1 glyphs never sample
				// between pixels.
				ps := state.pixel_scale
				// Text sits on the baseline; an icon is centered in the
				// line box instead, so a square button holds it dead center.
				top := y + (ascent + f32(glyph.yoff)) / ps
				if state.fonts[file].cjk_scale > 0 {
					top = y + (logical_size - f32(glyph.h) / ps) / 2
				}
				if glyph.icon {
					top = y + (logical_size - f32(glyph.h) / ps) / 2
				}
				dest := sdl.FRect {
					math.round((pen + f32(glyph.xoff) / ps) * ps) / ps,
					math.round(top * ps) / ps,
					f32(glyph.w) / ps,
					f32(glyph.h) / ps,
				}
				if ChalkDrawn {
					sdl.SetTextureAlphaMod(glyph.tex, u8(u32(color.a) * 22 / 100))
					dust := dest
					dust.x -= 0.35 / ps
					dust.y += 0.35 / ps
					sdl.RenderTexture(state.renderer, glyph.tex, nil, &dust)
					sdl.SetTextureAlphaMod(glyph.tex, color.a)
				}
				sdl.RenderTexture(state.renderer, glyph.tex, nil, &dest)
			}
			pen += glyph.advance / state.pixel_scale + letter_spacing
		}
	}
}

// ── Additive light (the soft sprite) ────────────────────────────────
//
// SDL_Renderer has no shaders, so every "glow" in the app is one
// pre-blurred sprite drawn with additive blending. The sprite is a
// rounded box whose alpha falls off over SOFT_PAD pixels; 9-slicing it
// stretches the flat middle and keeps the falloff, so any rectangle
// gets a halo without a blur pass.
//
//   ┌──┬────┬──┐   corners: SOFT_PAD*2 of sprite, drawn at spread*2
//   ├──┼────┼──┤   edges:   stretched along one axis
//   └──┴────┴──┘   middle:  the flat core

SOFT_PX :: 96
SOFT_PAD :: 16 // falloff width in sprite pixels; the 9-slice inset is 2x it,
// which leaves SOFT_PX - SOFT_PAD*4 for the stretched middle band

@(private)
soft_tex: ^sdl.Texture

// Alpha = squared falloff from the inner box, so the halo reads as
// light rather than as a second rectangle.
@(private)
soft_sprite :: proc() -> ^sdl.Texture {
	if soft_tex != nil {
		return soft_tex
	}
	pixels: [SOFT_PX * SOFT_PX * 4]u8
	for y in 0 ..< SOFT_PX {
		for x in 0 ..< SOFT_PX {
			dx := max(f32(SOFT_PAD - x), f32(x - (SOFT_PX - SOFT_PAD - 1)), 0)
			dy := max(f32(SOFT_PAD - y), f32(y - (SOFT_PX - SOFT_PAD - 1)), 0)
			d := math.sqrt(dx * dx + dy * dy) / SOFT_PAD
			a := clamp(1 - d, 0, 1)
			i := (y * SOFT_PX + x) * 4
			pixels[i], pixels[i + 1], pixels[i + 2] = 255, 255, 255
			pixels[i + 3] = u8(a * a * 255)
		}
	}
	soft_tex = sdl.CreateTexture(state.renderer, .RGBA32, .STATIC, SOFT_PX, SOFT_PX)
	track_texture(soft_tex)
	if soft_tex == nil {
		return nil
	}
	sdl.UpdateTexture(soft_tex, nil, &pixels[0], SOFT_PX * 4)
	sdl.SetTextureBlendMode(soft_tex, {.ADD})
	sdl.SetTextureScaleMode(soft_tex, .LINEAR)
	return soft_tex
}

// A halo `spread` px wide around the given box.
DrawGlow :: proc(x, y, w, h, spread: f32, color: Color) {
	tex := soft_sprite()
	if tex == nil || w <= 0 || h <= 0 {
		return
	}
	sdl.SetTextureColorMod(tex, color.r, color.g, color.b)
	sdl.SetTextureAlphaMod(tex, color.a)

	// The sprite's corner quadrant is SOFT_PAD*2 wide, half falloff and
	// half core, so a spread of s draws it at 2s and the stretched
	// middle covers whatever is left of the box.
	s := max(min(spread, w / 2, h / 2), 1)
	src_c := f32(SOFT_PAD * 2)
	src_m := f32(SOFT_PX - SOFT_PAD * 4)
	x0, y0 := x - s, y - s
	mid_w := w + s * 2 - s * 4
	mid_h := h + s * 2 - s * 4
	cols := [3]f32{x0, x0 + s * 2, x0 + s * 2 + mid_w}
	rows := [3]f32{y0, y0 + s * 2, y0 + s * 2 + mid_h}
	ws := [3]f32{s * 2, mid_w, s * 2}
	hs := [3]f32{s * 2, mid_h, s * 2}
	src_x := [3]f32{0, src_c, src_c + src_m}
	src_w := [3]f32{src_c, src_m, src_c}

	for r in 0 ..< 3 {
		for c in 0 ..< 3 {
			// The middle cell is the element itself: light belongs
			// around it, not washed over its content.
			if (r == 1 && c == 1) || ws[c] <= 0 || hs[r] <= 0 {
				continue
			}
			src := sdl.FRect{src_x[c], src_x[r], src_w[c], src_w[r]}
			dest := sdl.FRect{cols[c], rows[r], ws[c], hs[r]}
			sdl.RenderTexture(state.renderer, tex, &src, &dest)
		}
	}
}

// The current backbuffer as a texture. One GPU→CPU→GPU round trip, so
// this is for one-shot transitions (the theme reveal), not per frame.
CaptureFrame :: proc() -> Texture2D {
	surface := sdl.RenderReadPixels(state.renderer, nil)
	if surface == nil {
		return {}
	}
	defer sdl.DestroySurface(surface)
	tex := sdl.CreateTextureFromSurface(state.renderer, surface)
	track_texture(tex)
	if tex == nil {
		return {}
	}
	sdl.SetTextureBlendMode(tex, {.BLEND})
	sdl.SetTextureScaleMode(tex, .LINEAR)
	return {tex = tex, width = surface.w, height = surface.h}
}
