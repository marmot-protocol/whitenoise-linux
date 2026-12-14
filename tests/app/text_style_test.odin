package main

import marmot "../marmot"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(private)
emphasis_fixture :: proc() -> [dynamic]Md_Block_Ui {
	plain := marmot.Markdown_Inline {
		tag = .TEXT,
	}
	plain.body.text.content = "Normal "
	bold := marmot.Markdown_Inline {
		tag = .TEXT,
	}
	bold.body.text.content = "bold "
	both := marmot.Markdown_Inline {
		tag = .TEXT,
	}
	both.body.text.content = "both 🌻"
	nested := marmot.Markdown_Inline {
		tag = .EMPH,
	}
	nested.body.emph = {&both, 1}
	children := [2]marmot.Markdown_Inline{bold, nested}
	strong := marmot.Markdown_Inline {
		tag = .STRONG,
	}
	strong.body.strong = {raw_data(children[:]), 2}
	italic := marmot.Markdown_Inline {
		tag = .TEXT,
	}
	italic.body.text.content = " italic"
	emph := marmot.Markdown_Inline {
		tag = .EMPH,
	}
	emph.body.emph = {&italic, 1}
	code := marmot.Markdown_Inline {
		tag = .CODE,
	}
	code.body.code.content = " *literal*"
	inlines := [4]marmot.Markdown_Inline{plain, strong, emph, code}
	block := marmot.Markdown_Block {
		tag = .PARAGRAPH,
	}
	block.body.paragraph = {raw_data(inlines[:]), len(inlines)}
	blocks: [dynamic]Md_Block_Ui
	convert_blocks(&blocks, &block, 1, false)
	return blocks
}

@(test)
markdown_emphasis :: proc(t: ^testing.T) {
	blocks := emphasis_fixture()
	defer blocks_free(blocks)
	text, fonts := blocks[0].text, blocks[0].fonts
	testing.expect_value(t, text, "Normal bold both 🌻 italic *literal*")
	testing.expect_value(t, len(fonts), len(text))
	expected_fonts := []u8 {
		FONT_BODY,
		FONT_TITLE,
		FONT_BOLD_ITALIC,
		FONT_ITALIC,
		FONT_MONO | TEXT_CODE,
	}
	for part, i in ([]string{"Normal", "bold", "both 🌻", "italic", "*literal*"}) {
		start := strings.index(text, part)
		expected := expected_fonts[i]
		for at in start ..< start + len(part) {testing.expect_value(t, fonts[at], expected)}
	}
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -define:ODIN_TEST_NAMES=rich_text_layout
@(test)
rich_text_layout :: proc(t: ^testing.T) {
	if #config(ODIN_TEST_NAMES, "") != "rich_text_layout" {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(700, 900, "Rich text")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes()
	apply_theme(0, 0)
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {700, 900})
	defer delete(memory)
	ui: Ui_State
	g_ui = &ui
	defer {g_ui = nil; preview_close(); wrap_clear(); delete(sel_lines); sel_lines = nil
		delete(ui.link_url)}
	blocks := emphasis_fixture()
	defer blocks_free(blocks)
	for width in ([]f32{140, 460}) {
		for frame in 0 ..< 3 {
			clear(&sel_lines)
			nendo.begin()
			if nendo.box(nendo.id("StyledTest"))(
			{
				direction = .Column,
				width = nendo.fixed(width),
				height = nendo.grow(),
				gap = 8,
				color = CARD,
			},
			) {
				md_blocks(blocks[:], 16, true, width)
			}
			commands := nendo.end(0)
			if frame < 2 {continue}
			images := 0
			seen: [6]bool
			for cmd in commands {
				if cmd.kind == .Text {
					data := cmd.text
					seen[data.font] = true
					part := data.text
					start := strings.index(blocks[0].text, part)
					for line in sel_lines {
						if start < line.start || start >= line.start + len(line.text) {continue}
						box := nendo.element(nendo.id("BodyLine", line.id)).rect
						x :=
							cmd.rect.x +
							0.25 * rl.MeasureTextLine(data.font, data.size, part[:1], 0).x -
							box.x
						testing.expect_value(
							t,
							line.start +
							hit_plain(line.text, x, line.size, line.tile_px, line.fonts),
							start,
						)
					}
				}
				if cmd.kind == .Image {
					images += 1
					testing.expect(t, cmd.rect.width > 0 && cmd.rect.height > 0)
				}
			}
			testing.expect_value(t, images, 1)
			for font in ([]int{FONT_BODY, FONT_TITLE, FONT_MONO, FONT_ITALIC, FONT_BOLD_ITALIC}) {testing.expect(t, seen[font])}
			for line in sel_lines {
				box := nendo.element(nendo.id("BodyLine", line.id)).rect
				testing.expect(t, box.width <= width + 0.1)
				if len(line.text) > 0 {testing.expect(t, len(line.fonts) == len(line.text))}
			}
			rl.BeginDrawing()
			render_nendo(commands)
			rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-emphasis-%d.png", int(width)))
			rl.EndDrawing()
		}
	}
	preview_message(blocks[0].text, blocks[:])
	testing.expect_value(t, preview.message_blocks[0].fonts, blocks[0].fonts)
	testing.expect(t, raw_data(preview.message_blocks[0].fonts) != raw_data(blocks[0].fonts))
	preview_close()

	url := fmt.tprintf(
		"https://imgs.example/%s/end.gif?x=1&y=2",
		strings.repeat("long/path/", 30, context.temp_allocator),
	)
	text := fmt.tprintf("Before %s after", url)
	draw :: proc(text: string) {
		clear(&sel_lines)
		link_hover = ""
		nendo.begin()
		if nendo.box(nendo.id("LinkTest"))(
		{direction = .Column, width = nendo.fixed(240)},
		) {body_text(99, text, 14, TEXT, true, 232)}
		nendo.end(0)
	}
	draw(text)
	boxes := make([dynamic]nendo.Rect, context.temp_allocator)
	for line in sel_lines {
		for k in 0 ..< 3 {
			box := nendo.element(nendo.id("SegLink", line.id * 128 + u32(k)))
			if box.found {append(&boxes, box.rect)}
		}
	}
	testing.expect(t, len(boxes) > 2)
	forced_release = true
	defer {forced_release = false; link_hover = ""}
	for box in boxes {
		nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
		draw(text)
		testing.expect_value(t, link_hover, url)
		handle_link_click(&ui, nil)
		testing.expect_value(t, ui.link_url, url)
	}
}

@(test)
markdown_inline_styles :: proc(t: ^testing.T) {
	leaf := marmot.Markdown_Inline {
		tag = .TEXT,
	}
	leaf.body.text.content = "removed"
	strong := marmot.Markdown_Inline {
		tag = .STRONG,
	}
	strong.body.strong = {&leaf, 1}
	strike := marmot.Markdown_Inline {
		tag = .STRIKETHROUGH,
	}
	strike.body.strikethrough = {&strong, 1}
	formula := marmot.Markdown_Inline {
		tag = .MATH,
	}
	formula.body.math.content = "x^2"
	code := marmot.Markdown_Inline {
		tag = .CODE,
	}
	code.body.code.content = "🌻https://github.com/a/b/issues/1"
	inlines := [4]marmot.Markdown_Inline{strike, {tag = .HARD_BREAK}, formula, code}
	fonts: string
	text := inline_text(raw_data(inlines[:]), len(inlines), &fonts)
	defer delete(text)
	defer delete(fonts)
	testing.expect_value(t, text, "removed\nx^2🌻https://github.com/a/b/issues/1")
	testing.expect_value(t, fonts[0], u8(FONT_TITLE | TEXT_STRIKE))
	testing.expect_value(t, fonts[8], u8(FONT_MONO | TEXT_MATH))
	testing.expect_value(t, text_font(fonts, 8), u16(FONT_MONO))
	segments := inline_segs(text[11:], fonts[11:])
	testing.expect_value(t, len(segments), 1)
	testing.expect(t, segments[0].tex == nil && segments[0].url == "", "code remains literal")
}
