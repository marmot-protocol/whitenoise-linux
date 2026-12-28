// Highlighter checks: the tokenizer decides colors for every source
// preview, and a run that swallows the rest of a line (an unclosed
// string, a stuck block comment) is the failure that shows.
// Run: ODIN_ROOT=build/odin-root tests/odin.sh app
package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import "nendo"
import rl "sdlrl"

// Concatenating the runs must reproduce the line exactly, or the view
// silently drops source.
@(private = "file")
joined :: proc(view: ^Code_View, line: int) -> string {
	out := strings.builder_make(context.temp_allocator)
	for run in view.lines[line].runs {
		strings.write_string(&out, run.text)
	}
	return strings.to_string(out)
}

@(test)
jsonl_preview_scroll :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	if test_focused() {
		context.allocator = runtime.default_context().allocator
		rl.InitWindow(800, 600, "JSONL preview")
		init_fonts()
	}
	defer if test_focused() {rl.CloseWindow()}
	rl.SetPixelScale(1)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 1024, {800, 600})
	measured: int
	nendo.set_measure_text(
		proc(text: string, config: ^nendo.Text_Style, user: rawptr) -> nendo.Dimensions {
			(^int)(user)^ += 1
			return measure_text(text, config, nil)
		},
		&measured,
	)
	defer {nendo.set_context(previous); delete(memory); wrap_clear()}
	source := strings.builder_make()
	defer strings.builder_destroy(&source)
	payload := strings.repeat("abcdefghij", 100, context.temp_allocator)
	for i in 0 ..< CODE_MAX_LINES + 3 {
		fmt.sbprintf(&source, "{\"id\":%d,\"payload\":\"%s\"}\n", i, payload)
	}
	view := code_view_make("large.jsonl", strings.to_string(source))
	defer code_view_free(view)
	heights: [2]f32
	for frame in 0 ..< 6 {
		if wrap_flush {wrap_clear()}
		measured = 0
		width := frame >= 4 ? f32(320) : f32(600)
		started := time.tick_now()
		nendo.begin()
		if nendo.box(nendo.id("CodeTestScroll"))(
		{
			direction = .Column,
			width = nendo.fixed(width),
			height = nendo.fixed(300),
			padding = nendo.pad(10),
			gap = 1,
			clip = {y = true, scroll = true},
		},
		) {
			code_lines(view, nendo.id("CodeTestRows"), CODE_MAX_LINES, width - 20, 1)
		}
		commands := nendo.end(0)
		fmt.printf(
			"jsonl frame=%d measured=%d layout_ms=%.3f\n",
			frame,
			measured,
			time.duration_milliseconds(time.tick_since(started)),
		)
		testing.expect(t, measured < 100)
		testing.expect(t, !layout_overflow)
		testing.expect(t, !wrap_flush)
		data := nendo.scroll(nendo.id("CodeTestScroll"))
		row_height := 11 * rl.TextScale
		testing.expect_value(
			t,
			data.content.height,
			20 + f32(len(view.rows) + 1) * (row_height + 1) - 1,
		)
		height := &heights[frame / 4]
		if height^ == 0 {height^ = data.content.height}
		testing.expect_value(t, data.content.height, height^)
		last, footer := false, false
		texts := 0
		for command in commands {
			if command.kind != .Text {continue}
			texts += 1
			if command.text.text == "and 3 more lines" {footer = true}
			if strings.contains(command.text.text, "abcdefghij\"}") {last = true}
		}
		testing.expect(t, texts > 20 && texts < 100)
		if frame == 2 || frame == 3 {testing.expect(t, last && footer)}
		if frame == 1 {data.position.y = -data.content.height + data.viewport.height}
		if frame == 3 {data.position.y = 0}
	}
}

@(private = "file")
kind_of :: proc(view: ^Code_View, line: int, text: string) -> Code_Kind {
	for run in view.lines[line].runs {
		if run.text == text {
			return run.kind
		}
	}
	return .Plain
}

@(test)
code_tokenizes_c_like :: proc(t: ^testing.T) {
	src := "int x = 42; // trailing\nchar *s = \"hi // not a comment\";\nnope();\n"
	view := code_view_make("demo.c", src)
	testing.expect(t, view != nil)
	if view == nil {
		return
	}
	defer code_view_free(view)

	testing.expect_value(t, len(view.lines), 3)
	testing.expect_value(t, joined(view, 0), "int x = 42; // trailing")
	testing.expect_value(t, kind_of(view, 0, "int"), Code_Kind.Keyword)
	testing.expect_value(t, kind_of(view, 0, "42"), Code_Kind.Number)
	testing.expect_value(t, kind_of(view, 0, "// trailing"), Code_Kind.Comment)
	// A comment token inside a string stays part of the string.
	testing.expect_value(t, kind_of(view, 1, "\"hi // not a comment\""), Code_Kind.Str)
	testing.expect_value(t, joined(view, 2), "nope();")
}

// A block comment spans lines, and the line after the closer must go
// back to normal coloring.
@(test)
code_block_comment_spans :: proc(t: ^testing.T) {
	src := "a = 1;\n/* one\ntwo */ b = 2;\nc = 3;\n"
	view := code_view_make("demo.rs", src)
	testing.expect(t, view != nil)
	if view == nil {
		return
	}
	defer code_view_free(view)

	testing.expect_value(t, len(view.lines), 4)
	testing.expect_value(t, kind_of(view, 2, "2"), Code_Kind.Number)
	testing.expect_value(t, joined(view, 3), "c = 3;")
	for line in 0 ..< len(view.lines) {
		testing.expect(t, len(view.lines[line].runs) > 0 || len(joined(view, line)) == 0)
	}
}

// An unterminated string must end at the line, not eat the file.
@(test)
code_unterminated_string :: proc(t: ^testing.T) {
	src := "s = \"oops\nnext = 1\n"
	view := code_view_make("demo.py", src)
	testing.expect(t, view != nil)
	if view == nil {
		return
	}
	defer code_view_free(view)

	testing.expect_value(t, len(view.lines), 2)
	testing.expect_value(t, joined(view, 1), "next = 1")
	testing.expect_value(t, kind_of(view, 1, "1"), Code_Kind.Number)
}

@(test)
code_keywords_follow_language :: proc(t: ^testing.T) {
	for sample in ([]struct {
			name, word: string,
			kind:       Code_Kind,
		}{{"a.py", "elif", .Keyword}, {"a.rs", "elif", .Plain}, {"a.rs", "impl", .Keyword}, {"a.c", "impl", .Plain}, {"a.go", "chan", .Keyword}, {"a.java", "chan", .Plain}, {"a.cpp", "class", .Keyword}, {"a.c", "class", .Plain}, {"a.ts", "interface", .Keyword}, {"a.js", "interface", .Plain}, {"a.sql", "SELECT", .Keyword}, {"a.odin", "distinct", .Keyword}, {"a.go", "Func", .Plain}, {"a.json", "true", .Plain}}) {
		view := code_view_make(sample.name, sample.word)
		if !testing.expect(t, view != nil, sample.name) {continue}
		defer code_view_free(view)
		testing.expectf(
			t,
			kind_of(view, 0, sample.word) == sample.kind,
			"%s in %s",
			sample.word,
			sample.name,
		)
	}
}

@(test)
code_block_comments_keep_their_delimiters :: proc(t: ^testing.T) {
	for sample in ([][2]string{{"a.c", "a /* one */ b\n/*\ntwo */ c"}, {"a.lua", "a --[[ one\ntwo ]] b"}, {"a.py", "a = \"\"\"one\ntwo\"\"\" + b"}}) {
		view := code_view_make(sample[0], sample[1])
		if !testing.expect(t, view != nil) {continue}
		defer code_view_free(view)
		for line, i in view.lines {testing.expect_value(t, joined(view, i), line.text)}
		last := view.lines[len(view.lines) - 1].runs
		testing.expect_value(t, last[0].kind, Code_Kind.Comment)
		testing.expect_value(t, last[1].kind, Code_Kind.Plain)
	}
}

@(test)
code_mixed_runs_wrap_in_full :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(800, 600, "Code wrapping")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes()
	apply_theme(0, 0)
	init_fonts()
	memory: []u8
	init_layout(&memory, 4096, {800, 600})
	defer delete(memory)
	source := "    if (count == 42) { return \"a string\"; } else { call(count, 1000, \"another string\"); } // done"
	view := code_view_make(
		"a.c",
		strings.concatenate({source, "\n\nreturn 0;"}, context.temp_allocator),
	)
	defer code_view_free(view)
	for width in ([]f32{120, 200, 330}) {
		nendo.begin()
		if nendo.box(nendo.id("CodeWrap"))(
		{direction = .Column, width = nendo.fixed(width), height = nendo.fixed(600)},
		) {code_lines(view, nendo.id("CodeWrapRows"), CODE_MAX_LINES, width, 0)}
		commands := nendo.end(0)
		gutter := rl.MeasureTextLine(FONT_MONO, 11, "0000 ", 0).x
		shown := strings.builder_make(context.temp_allocator)
		keywords, numbered := 0, 0
		for command in commands {
			if command.kind != .Text {continue}
			text := command.text.text
			if command.rect.x == 0 {
				if len(strings.trim_space(text)) > 0 {numbered += 1}
				continue
			}
			testing.expect(t, command.rect.x >= gutter - 0.1)
			testing.expect(t, command.rect.x + command.rect.width <= width + 0.1, text)
			if command.text.color == ACCENT {keywords += 1}
			strings.write_string(&shown, text)
		}
		compact :: proc(text: string) -> string {
			out, _ := strings.remove_all(text, " ", context.temp_allocator)
			return out
		}
		want := strings.concatenate({source, "return 0;"}, context.temp_allocator)
		testing.expect_value(t, compact(strings.to_string(shown)), compact(want))
		testing.expect_value(t, numbered, 3)
		testing.expect_value(t, keywords, 4)
	}
}

// Only known extensions highlight; everything else keeps the plain
// text path (or the hex fallback).
@(test)
code_extension_gate :: proc(t: ^testing.T) {
	testing.expect(t, is_code_name("main.odin"))
	testing.expect(t, is_code_name("build.sh"))
	testing.expect(t, is_code_name("config.toml"))
	testing.expect(t, is_code_name("notes.txt"))
	testing.expect(t, !is_code_name("photo.png"))

	view := code_view_make("photo.png", "not source")
	testing.expect(t, view == nil)
}

@(test)
text_attachment_layout :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	if test_focused() {
		rl.InitWindow(800, 800, "Text attachments")
		load_themes()
		apply_theme(0, 0)
		init_fonts()
	}
	defer {
		if test_focused() {rl.CloseWindow()}
	}
	src := "type: logcat\r\n\r\n  # not a heading\r\n09-11 14:46:31 4853 I focus=true\r\n"
	for name in ([]string{"logcat.txt", "debug.LOG"}) {
		testing.expect_value(t, media_kind(name, "text/plain"), Media_Kind.Code)
		view := code_view_make(name, src)
		testing.expect(t, view != nil)
		if view == nil {return}
		testing.expect_value(t, len(view.lines), 4)
		testing.expect_value(t, joined(view, 1), "")
		testing.expect_value(t, joined(view, 2), "  # not a heading")
		testing.expect_value(t, joined(view, 3), "09-11 14:46:31 4853 I focus=true")
		for line in view.lines {
			testing.expect_value(t, len(line.runs), 1)
			testing.expect_value(t, line.runs[0].kind, Code_Kind.Plain)
		}
		code_view_free(view)
	}
	testing.expect_value(t, media_kind("notes.md", "text/plain"), Media_Kind.Text)
	for name in ([]string{"audit.jsonl", "audit.JSONL", "records.ndjson", "record.json"}) {
		testing.expect_value(t, media_kind(name, "application/octet-stream"), Media_Kind.Code)
		json := "{\"action\":\"reveal_nsec\"}\r\n[1,true,null]\n"
		preview_show_wait(name, transmute([]u8)strings.clone(json))
		testing.expect_value(t, preview.kind, Preview_Kind.Code)
		if preview.code == nil {preview_close(); return}
		testing.expect_value(t, len(preview.code.lines), 2)
		testing.expect_value(t, joined(preview.code, 0), "{\"action\":\"reveal_nsec\"}")
		testing.expect_value(t, joined(preview.code, 1), "[1,true,null]")
		testing.expect_value(t, string(preview.bytes), json)
		preview_close()
	}

	// A single enormous paragraph must not escape the attachment plate.
	long := strings.repeat("09-11 14:46:31 I viewroot_draw_event: window=MainActivity ", 1000)
	defer delete(long)
	compact := strings.repeat(
		"{\"action\":\"reveal_nsec\",\"format\":\"nsec1_bech32\"}",
		100,
		context.temp_allocator,
	)
	code := code_view_make("audit.jsonl", compact)
	defer code_view_free(code)
	markdown := txt_view_make(long)
	defer txt_view_free(markdown)
	msg := Msg_Ui {
		sender = strings.clone("Max"),
	}
	defer message_free(msg)
	append(
		&msg.attachments,
		Att_Slot{name = strings.clone("audit.jsonl"), kind = .Code, state = .Ready, view = code},
		Att_Slot{name = strings.clone("notes.md"), kind = .Text, state = .Ready, view = markdown},
	)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {800, 800})
	defer {
		nendo.set_context(previous)
		delete(memory)
		wrap_clear()
	}
	rl.SetPixelScale(1)
	nendo.begin()
	message_row(0, msg)
	commands := nendo.end(0)
	for id, i in ([]nendo.Id{nendo.id("MsgCode", 0), nendo.id("MsgTxt", 1)}) {
		box := nendo.element(id).rect
		testing.expect_value(t, box.width, i == 0 ? f32(480) : f32(320))
		testing.expect(t, box.height <= 320)
		testing.expect(t, nendo.scroll(id).found)
	}
	plate := nendo.element(nendo.id("MsgCode", 0)).rect
	testing.expect(t, nendo.element(nendo.id("MsgCodeRows", 0)).rect.height > 11)
	for command in commands {
		if command.kind == .Text && command.rect.y >= plate.y {
			testing.expect(t, command.rect.x + command.rect.width <= plate.x + plate.width)
		}
	}
	if test_focused() {
		rl.BeginDrawing()
		draw_frame(commands)
		rl.TakeScreenshot("/tmp/text-attachments.png")
		rl.EndDrawing()
	}
}
