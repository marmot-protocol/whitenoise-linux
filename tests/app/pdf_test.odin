// Poppler pipeline check on minimal handcrafted PDFs.
// Run: ODIN_ROOT=build/odin-root tests/odin.sh app
package main

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// One page per MediaBox, xref offsets computed as we build.
@(private = "file")
pdf_fixture :: proc(b: ^strings.Builder, boxes: ..string) {
	offsets := make([dynamic]int, context.temp_allocator)
	obj :: proc(b: ^strings.Builder, offsets: ^[dynamic]int, body: string) {
		append(offsets, strings.builder_len(b^))
		fmt.sbprintf(b, "%d 0 obj\n%s\nendobj\n", len(offsets), body)
	}

	strings.write_string(b, "%PDF-1.4\n")
	obj(b, &offsets, "<< /Type /Catalog /Pages 2 0 R >>")
	kids := strings.builder_make(context.temp_allocator)
	for _, i in boxes {fmt.sbprintf(&kids, "%d 0 R ", i + 3)}
	obj(
		b,
		&offsets,
		fmt.tprintf("<< /Type /Pages /Kids [%s] /Count %d >>", strings.to_string(kids), len(boxes)),
	)
	for box in boxes {
		obj(b, &offsets, fmt.tprintf("<< /Type /Page /Parent 2 0 R /MediaBox [%s] >>", box))
	}

	xref := strings.builder_len(b^)
	fmt.sbprintf(b, "xref\n0 %d\n0000000000 65535 f \n", len(offsets) + 1)
	for off in offsets {
		fmt.sbprintf(b, "%010d 00000 n \n", off)
	}
	fmt.sbprintf(
		b,
		"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n",
		len(offsets) + 1,
		xref,
	)
}

@(test)
pdf_render :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	pdf_fixture(&b, "0 0 200 100")

	view := pdf_view_make(b.buf[:])
	defer pdf_view_free(view)
	testing.expect(t, !view.failed)
	testing.expect_value(t, view.pages, 1)
	testing.expect_value(t, view.w, i32(PDF_TEX_W))
	testing.expect_value(t, view.h, i32(PDF_TEX_W / 2)) // 200x100pt page

	// Blank page renders as the white background.
	testing.expect(t, len(view.pix) > 0 && view.pix[0] == 255 && view.pix[3] == 255)

	view.max_size = {1600, 900}
	pdf_render_page(view)
	testing.expect_value(t, view.w, i32(1600))
	testing.expect_value(t, view.h, i32(800))

	view.max_size = {1, 1}
	pdf_render_page(view)
	testing.expect_value(t, view.w, i32(1))
	testing.expect_value(t, view.h, i32(1))

	view.max_size = {}
	pdf_render_page(view)
	testing.expect_value(t, view.w, i32(PDF_TEX_W))
	testing.expect_value(t, view.h, i32(PDF_TEX_W / 2))
}

// A timeline tile's next-page click returns at once; the page lands on
// a later frame, and further clicks wait for it.
@(test)
pdf_flip_lands_later :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	pdf_fixture(&b, "0 0 200 100", "0 0 100 200")
	view := pdf_view_make(b.buf[:])
	defer pdf_view_free(view)
	testing.expect_value(t, view.pages, 2)

	// send_threads is swapped out so other tests' workers are left alone.
	sync.lock(&test_home_lock)
	old_threads := send_threads
	send_threads = {}
	ui: Ui_State
	pdf_flip_hover, pdf_flip_dir = view, 1
	forced_release = true
	handle_pdf()
	handle_pdf()
	forced_release = false
	pdf_flip_hover = nil
	testing.expect_value(t, len(send_threads), 1)
	testing.expect_value(t, pdf_flip_target(view), 1)
	testing.expect_value(t, view.page, 0)
	for pdf_flip_target(view) >= 0 {
		time.sleep(time.Millisecond)
		pdf_flips_drain(&ui)
	}
	pdf_flips_stop()
	for worker in send_threads {
		thread.join(worker)
		thread.destroy(worker)
	}
	delete(send_threads)
	send_threads = old_threads
	sync.unlock(&test_home_lock)

	testing.expect_value(t, view.page, 1)
	testing.expect_value(t, view.w, i32(PDF_TEX_W))
	testing.expect_value(t, view.h, i32(PDF_TEX_W * 2)) // 100x200pt page
	testing.expect_value(t, ui.client_status, "")
}
