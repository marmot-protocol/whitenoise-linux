package main

import "base:runtime"
import "core:fmt"
import "core:sync"
import "core:testing"
import "nendo"
import rl "sdlrl"

// A GitHub link alone on its line gets a card row of its own; one
// inside a sentence stays on the sentence's line as a chip.
@(test)
gh_card_lines :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	defer wrap_clear()
	url :: "https://github.com/marmot-protocol/mdk/pull/1903"
	sentence :: "Before " + url + " after"
	paired :: url + " https://example.com"
	text := sentence + "\n" + url + "\n" + paired
	for width in ([]f32{0, 1200}) {
		lines := wrapped_lines(text, width, 14, .Cards)
		if !testing.expect_value(t, len(lines), 3) {continue}
		testing.expect_value(t, text[lines[0].start:lines[0].end], sentence)
		testing.expect_value(t, text[lines[1].start:lines[1].end], url)
		testing.expect_value(t, text[lines[2].start:lines[2].end], paired)
	}

	// Only bodies that draw cards measure the chip; previews keep the URL.
	end, _ := body_atom(sentence, 7, 14, .Cards)
	testing.expect_value(t, end, 7 + len(url))
	end, _ = body_atom(sentence, 7, 14, .Text)
	testing.expect_value(t, end, 0)
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:gh_card_layout
@(test)
gh_card_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(900, 1200, "Pull request cards")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1.5, 1.5
	load_themes()
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {600, 800})
	defer delete(memory)
	ui: Ui_State
	ui.prefs.reduce_motion = true
	ui.prefs.link_previews = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	refs := [5]Gh_Ref {
		{
			"marmot-protocol",
			"whitenoise-android",
			"2624",
			"https://github.com/marmot-protocol/whitenoise-android/pull/2624",
			true,
		},
		{
			"marmot-protocol",
			"mdk",
			"1903",
			"https://github.com/marmot-protocol/mdk/pull/1903",
			true,
		},
		{
			"marmot-protocol",
			"mdk",
			"1904",
			"https://github.com/marmot-protocol/mdk/pull/1904",
			true,
		},
		{
			"marmot-protocol",
			"mdk",
			"1905",
			"https://github.com/marmot-protocol/mdk/issues/1905",
			false,
		},
		{
			"marmot-protocol",
			"mdk",
			"1906",
			"https://github.com/marmot-protocol/mdk/pull/1906",
			true,
		},
	}
	cards := [5]Gh_Card {
		{"Reduce repeated conversation presentation work", "open", "dannym-arx", max(i64)},
		{"Report missing invitation key packages", "merged", "dannym-arx", max(i64)},
		{
			"A draft with a longer title that wraps across multiple lines",
			"draft",
			"a-long-author-name",
			max(i64),
		},
		{"Restore profile pictures after a restart", "closed", "dannym-arx", max(i64)},
		{refetch_at = max(i64)},
	}
	for ref, i in refs {gh_cards[gh_key(ref, context.allocator)] = cards[i]}
	for theme in ([]int{0, 1}) {
		apply_theme(theme, 0)
		for width in ([]f32{240, 360}) {
			for frame in 0 ..< 3 {
				nendo.set_pointer({24, 24}, .Up)
				link_hover = ""
				nendo.begin()
				if nendo.box(nendo.id("Timeline"))(
				{
					width = nendo.fixed(width + 78),
					height = nendo.grow(),
					direction = .Column,
					padding = nendo.pad(20),
					gap = 16,
					color = CARD,
				},
				) {
					for ref, i in refs {gh_card(u32(i), ref)}
				}
				commands := nendo.end(0)
				if frame < 2 {continue}
				testing.expect_value(t, link_hover, refs[0].url)
				for _, i in refs {
					box := nendo.element(nendo.id("GhCard", u32(i))).rect
					testing.expect(t, box.width <= width)
					for key in ([]string{"GhCardRepo", "GhCardFoot", "GhCardOpen"}) {
						child := nendo.element(nendo.id(key, u32(i))).rect
						testing.expect(
							t,
							child.x >= box.x && child.x + child.width <= box.x + box.width,
							key,
						)
					}
				}
				rl.BeginDrawing()
				rl.BeginMode2D({zoom = UI_ZOOM})
				render_nendo(commands)
				rl.EndMode2D()
				rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-pr-cards-%d-%d.png", theme, int(width)))
				rl.EndDrawing()
			}
		}
	}
	gh_cards_on = true
	defer {gh_cards_on = false; wrap_clear()}
	apply_theme(0, 0)
	for place in Link_Place do for width in ([]f32{240, 520}) {
		sep := place == .Alone ? "\n" : " "
		text := fmt.tprintf("Before the pull request%s%s%safter the pull request", sep, refs[0].url, sep)
		for frame in 0 ..< 3 {
			nendo.begin()
			if nendo.box(nendo.id("Timeline"))({width = nendo.fixed(width + 78), height = nendo.grow(), direction = .Column, padding = nendo.pad(20), gap = 8, color = CARD}) {
				body_text(32, text, 14, TEXT, true, width)
			}
			commands := nendo.end(0)
			if frame < 2 {continue}
			lines := wrapped_lines(text, width, 14, .Cards)
			prev: nendo.Rect
			chips, cards := 0, 0
			for line, i in lines {
				line_id := 32 * 8 + line.index
				box := nendo.element(nendo.id("BodyLine", line_id)).rect
				testing.expect(t, box.x == 20 && box.width <= width)
				if i > 0 {testing.expect(t, box.y >= prev.y + prev.height)}
				prev = box
				for k in u32(0) ..< 4 {
					if nendo.element(nendo.id("GhChip", line_id * 128 + k)).found {chips += 1}
					if nendo.element(nendo.id("GhCard", line_id * 128 + k)).found {cards += 1}
				}
			}
			testing.expect_value(t, chips, place == .Inline ? 1 : 0)
			testing.expect_value(t, cards, place == .Alone ? 1 : 0)
			rl.BeginDrawing()
			rl.BeginMode2D({zoom = UI_ZOOM})
			render_nendo(commands)
			rl.EndMode2D()
			rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-pr-body-%v-%d.png", place, int(width)))
			rl.EndDrawing()
		}
	}
}
