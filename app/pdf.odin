// PDF pages arrive as RGBA from the isolated wn-pdf helper. The parent
// retains only source bytes, the last page pixels and its SDL texture.
package main

import "core:c"
import "core:c/libc"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"

import rl "sdlrl"

PDF_TEX_W :: 480 // rendered page width in px; height follows the page
@(private = "file")
PDF_INPUT_MAX :: 128 << 20
@(private = "file")
PDF_DIM_MAX :: 32768

foreign import pdf_decoder {WN_BUILD_DIR + "/libwndecoder.a"}

@(private = "file", default_calling_convention = "c")
foreign pdf_decoder {
	wn_pdf_render :: proc(helper, font_dir: cstring, data: [^]u8, size: c.int, page, width, height: c.uint, pages, out_width, out_height: ^c.uint) -> [^]u8 ---
}

Pdf_View :: struct {
	data:     []u8, // owned source; reparsed only in the helper on each render
	pages:    int,
	page:     int,
	tex:      rl.Texture2D,
	pix:      []u8, // libc-owned RGBA, retained for tests/rebuilds
	w, h:     i32,
	max_size: rl.Vector2, // zero = inline width; otherwise fit these physical pixels
	failed:   bool,
}

pdf_view_make :: proc(data: []u8, phase: Media_Phase = .Present) -> ^Pdf_View {
	view := new(Pdf_View)

	if len(data) == 0 || len(data) > PDF_INPUT_MAX {
		view.failed = true
		return view
	}
	view.data = make([]u8, len(data))
	copy(view.data, data)
	pdf_render_page(view, phase)
	return view
}

// Render the current page on white at inline width or fitted to max_size.
pdf_render_page :: proc(view: ^Pdf_View, phase: Media_Phase = .Present) {
	view.failed = true
	width, height := c.uint(PDF_TEX_W), c.uint(0)
	if view.max_size.x != 0 || view.max_size.y != 0 {
		// Comparisons reject NaN/infinity before float-to-integer conversion.
		if !(view.max_size.x >= 1 &&
			   view.max_size.x <= PDF_DIM_MAX &&
			   view.max_size.y >= 1 &&
			   view.max_size.y <= PDF_DIM_MAX) {return}
		width, height = c.uint(view.max_size.x), c.uint(view.max_size.y)
	}
	if view.page < 0 || view.page >= 10000 {return}
	fonts, err := filepath.join({res_dir(), "fonts"}, context.temp_allocator)
	if err != nil {return}
	pages, w, h: c.uint
	pixels := wn_pdf_render(
		strings.clone_to_cstring(helper_path("wn-pdf"), context.temp_allocator),
		strings.clone_to_cstring(fonts, context.temp_allocator),
		raw_data(view.data),
		c.int(len(view.data)),
		c.uint(view.page),
		width,
		height,
		&pages,
		&w,
		&h,
	)
	if pixels == nil {return}
	libc.free(raw_data(view.pix))
	view.pix = pixels[:int(w) * int(h) * 4]
	view.pages = int(pages)
	view.w, view.h = i32(w), i32(h)
	view.failed = false
	if phase == .Present {
		rl.UnloadTexture(view.tex)
		view.tex = rl.LoadTextureFromImage(
			rl.Image{data = raw_data(view.pix), width = view.w, height = view.h},
		)
	}
}

pdf_view_free :: proc(view: ^Pdf_View) {
	delete(view.data)
	pdf_raster_free(view)
	free(view)
}

@(private)
pdf_raster_free :: proc(view: ^Pdf_View) {
	rl.UnloadTexture(view.tex)
	libc.free(raw_data(view.pix))
}

// Page-flip chips: hover recorded during the build, click after it. The
// page renders in the wn-pdf helper on a worker (a dense page takes
// hundreds of ms); the tile keeps its page under a busy card until the
// new one lands in pdf_flips_drain.
pdf_flip_hover: ^Pdf_View
pdf_flip_dir: int

@(private = "file")
Pdf_Flip :: struct {
	mutex:     sync.Mutex,
	// The tile. pdf_views keeps it until session_media_clear, which runs
	// after session_stop has joined the worker.
	view:      ^Pdf_View,
	next:      Pdf_View, // the page being rendered; data borrowed from view
	allocator: mem.Allocator,
	done:      bool,
}

@(private = "file")
pdf_flips: [dynamic]^Pdf_Flip

// The page a tile is turning to, or -1.
pdf_flip_target :: proc(view: ^Pdf_View) -> int {
	for job in pdf_flips {
		if job.view == view {return job.next.page}
	}
	return -1
}

handle_pdf :: proc() {
	// att_hover set = the click is on the download chip, not the nav.
	if pdf_flip_hover == nil || !mouse_released() || att_hover.msg_id != "" {
		return
	}
	view := pdf_flip_hover
	next := clamp(view.page + pdf_flip_dir, 0, view.pages - 1)
	if next == view.page || pdf_flip_target(view) >= 0 {
		return
	}
	job := new(Pdf_Flip)
	job^ = {
		view = view,
		next = {data = view.data, page = next, max_size = view.max_size},
		allocator = context.allocator,
	}
	append(&pdf_flips, job)
	append(&send_threads, thread.create_and_start_with_poly_data(job, pdf_flip_worker))
}

@(private = "file")
pdf_flip_worker :: proc(job: ^Pdf_Flip) {
	context.allocator = job.allocator
	defer free_all(context.temp_allocator)
	pdf_render_page(&job.next, .Prepare)
	sync.lock(&job.mutex)
	job.done = true
	sync.unlock(&job.mutex)
	frame_wake()
}

// Swap landed pages into their tiles.
pdf_flips_drain :: proc(ui: ^Ui_State) {
	for i := 0; i < len(pdf_flips); {
		job := pdf_flips[i]
		sync.lock(&job.mutex)
		done := job.done
		sync.unlock(&job.mutex)
		if !done {
			i += 1
			continue
		}
		unordered_remove(&pdf_flips, i)
		if job.next.failed {
			set_status(ui, tr("Couldn't show that page. Please try again."), .Error)
		} else {
			view := job.view
			pdf_raster_free(view)
			view.pix, view.w, view.h = job.next.pix, job.next.w, job.next.h
			view.page, view.pages = job.next.page, job.next.pages
			view.tex = rl.LoadTextureFromImage(
				rl.Image{data = raw_data(view.pix), width = view.w, height = view.h},
			)
		}
		free(job)
	}
}

// After session_stop has joined the workers: drop pages that never landed.
pdf_flips_stop :: proc() {
	for job in pdf_flips {
		libc.free(raw_data(job.next.pix))
		free(job)
	}
	delete(pdf_flips)
	pdf_flips = {}
}
