package main

import "base:runtime"
import "core:crypto/legacy/sha1"
import "core:encoding/base64"
import nev_mem "core:mem"
import "core:net"
import "core:sys/posix"
import "core:testing"
import sdl "vendor:sdl3"

// Run explicitly: tests/odin.sh app -- -tests:trailing_image_grid
@(test)
trailing_image_grid :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(760, 900, "Trailing image links")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes(); apply_theme(0, 0); init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {760, 900})
	defer delete(memory)
	ui: Ui_State
	ui.prefs.link_previews = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; wrap_clear()}
	gh_cards_on = true
	defer {gh_cards_on = false; img_link_cells = nil; img_link_hover = ""; preview_close()}
	previous := nev_images
	nev_images = make(map[string]^rl.Texture2D)
	defer {delete(nev_images); nev_images = previous}
	urls := [?]string {
		"https://blossom.primal.net/26e575479ef7b355c154d372257906921c4a1756ae7793b6d6b6b658c75a9ff4.png",
		"https://blossom.primal.net/400f726c1dbe0000ebc90903efbe830e8355b3098e369ca5ae3d093d5541b8dd.png",
		"https://blossom.primal.net/46b29ab4bb114ca94fe9435e38b0d4e122e7b4ac4a357d0eef8e21c8da4e8c56.png",
		"https://blossom.primal.net/8d9a493b84254b697e203a3b5d2dad2f65c590f6ab86fcf709f6cab0592b882b.png",
	}
	textures: [len(urls)]rl.Texture2D
	for url, i in urls {
		pixels := make([]u8, 120 * 240 * 4)
		for p := 0; p < len(pixels); p += 4 {
			pixels[p], pixels[p + 1], pixels[p + 2], pixels[p + 3] = u8(60 + i * 40), 100, 160, 255
		}
		textures[i] = rl.LoadTextureFromImage({raw_data(pixels), 120, 240})
		delete(pixels)
		nev_images[url] = &textures[i]
	}
	defer {for tex in textures {rl.UnloadTexture(tex)}}
	blocks := [?]Md_Block_Ui {
		{kind = .Para, text = "New Marmot client just dropped:"},
		{kind = .Para, text = "Released Third Ear - The voice recorder for the space age"},
		{
			kind = .Para,
			text = "Web: https://jooray.github.io/third-ear/\nZapstore: https://zapstore.dev/apps/app.thirdear",
		},
		{kind = .Para, text = urls[0], blank_lines_before = 1},
		{kind = .Para, text = urls[1], blank_lines_before = 1},
		{kind = .Para, text = urls[2], blank_lines_before = 1},
		{kind = .Para, text = urls[3], blank_lines_before = 1},
	}
	layout :: proc(blocks: []Md_Block_Ui, width: f32) -> []nendo.Render_Command {
		nendo.begin()
		if nendo.box(nendo.id("ImageGridSmoke"))(
		{direction = .Column, width = nendo.fixed(width), gap = 3},
		) {md_blocks(blocks, 0, wrap_w = width)}
		return nendo.end(0)
	}
	for width in ([]f32{700, 180}) {
		for frame in 0 ..< 3 {
			commands := layout(blocks[:], width)
			if frame < 2 {continue}
			boxes: [4]nendo.Rect
			count := 0
			for cmd in commands {
				if cmd.kind != .Custom {continue}
				view := (^Image_Crop)(cmd.custom.custom)
				if view.kind != .Image_Crop {continue}
				if count < len(boxes) {boxes[count] = cmd.rect}
				count += 1
				testing.expect(
					t,
					cmd.rect.x + cmd.rect.width <= width + 0.1,
					"images fit the column",
				)
			}
			testing.expect_value(t, count, 4)
			if count == 4 {
				testing.expect_value(t, boxes[0].y, boxes[1].y)
				testing.expect(t, boxes[1].x > boxes[0].x, "images share a mosaic row")
				testing.expect_value(t, boxes[2].y, boxes[3].y)
				testing.expect(t, boxes[2].y > boxes[0].y, "four portraits use two rows")
				testing.expect_value(t, boxes[0].width, boxes[2].width)
			}
			rl.BeginDrawing(); render_nendo(commands)
			rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-trailing-images-%d.png", int(width)))
			rl.EndDrawing()
			if count == 4 {
				box := boxes[2]
				nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
				layout(blocks[:], width)
				testing.expect_value(t, img_link_hover, urls[2])
				rl.PushMouseButton(.LEFT, false)
				handle_img_click(&ui, nil)
				testing.expect(t, preview_shown && preview.kind == .Slides)
				testing.expect_value(t, len(preview.slides), 4)
				testing.expect_value(t, preview.slide, 2)
				rl.PushKey(.RIGHT, true)
				handle_preview(&ui, nil)
				testing.expect_value(t, preview.slide, 3)
				rl.PushKey(.RIGHT, false)
				preview_close()
				rl.WindowShouldClose()
			}
		}
	}
	// A missing preview retains a guarded URL instead of an attachment retry action.
	nev_images[urls[1]] = nil
	layout(blocks[:], 700)
	fallback := nendo.element(nendo.id("LinkImgFallback", 3 * 16 + 1))
	if testing.expect(t, fallback.found) {
		box := fallback.rect
		nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
		link_hover = ""
		layout(blocks[:], 700)
		testing.expect_value(t, link_hover, urls[1])
	}
	ui.prefs.link_previews = false
	commands := layout(blocks[:], 700)
	shown := strings.builder_make(context.temp_allocator)
	for cmd in commands {
		if cmd.kind == .Text {
			text := cmd.text.text
			strings.write_string(&shown, text)
		}
		testing.expect(t, cmd.kind != .Custom, "disabled previews leave links as text")
	}
	for url in urls {testing.expect(t, strings.contains(strings.to_string(shown), url))}
}

@(test)
preview_metadata_ownership :: proc(t: ^testing.T) {
	track: nev_mem.Tracking_Allocator
	nev_mem.tracking_allocator_init(&track, context.allocator)
	defer nev_mem.tracking_allocator_destroy(&track)
	track.bad_free_callback = nev_mem.tracking_allocator_bad_free_callback_add_to_array
	context.allocator = nev_mem.tracking_allocator(&track)
	borrowed_product := Nev_Product {
		"title",
		"summary",
		"image",
		"price",
		"availability",
		"stock",
		"location",
	}
	borrowed_cache := Nev_Geocache {
		"name",
		"image",
		"hint",
		"size",
		"mission",
		"geohash",
		2,
		3,
		42.5,
		-5.6,
	}
	for _ in 0 ..< 3 {
		product, cache := borrowed_product, borrowed_cache
		nev_product_clone(&product)
		nev_geocache_clone(&cache)
		testing.expect_value(t, product, borrowed_product)
		testing.expect_value(t, cache, borrowed_cache)
		testing.expect_value(t, len(track.allocation_map), 13)
		for field, i in nev_product_strings(&product) {
			testing.expect(
				t,
				raw_data(field^) != raw_data(nev_product_strings(&borrowed_product)[i]^),
			)
		}
		for field, i in nev_geocache_strings(&cache) {
			testing.expect(
				t,
				raw_data(field^) != raw_data(nev_geocache_strings(&borrowed_cache)[i]^),
			)
		}
		nev_product_free(&product)
		nev_geocache_free(&cache)
		testing.expect_value(t, product, Nev_Product{})
		testing.expect_value(
			t,
			cache,
			Nev_Geocache{difficulty = 2, terrain = 3, lat = 42.5, lon = -5.6},
		)
		testing.expect_value(t, len(track.allocation_map), 0)
		nev_product_free(&product)
		nev_geocache_free(&cache)
	}
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
nev_highlight_test_free :: proc(card: Nev_Card) {
	blocks_free(card.blocks)
	delete(card.patch.repository); delete(card.patch.series); delete(card.patch.lines)
	delete(card.patch.rows); delete(card.patch.offsets)
	for value in ([]string{card.raw, card.content, card.pubkey, card.stamp, card.subject, card.highlight.comment, card.highlight.surrounding}) {delete(value)}
	delete(card.highlight.fonts)
	for source in card.highlight.sources {delete(source.text); delete(source.url)}
	for author in card.highlight.authors {delete(author.pubkey); delete(author.role)}
	delete(card.highlight.sources)
	delete(card.highlight.authors)
}

@(test)
highlight_metadata :: proc(t: ^testing.T) {
	id :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	author :: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	editor :: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
	mention :: "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
	unmarked :: "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
	event := fmt.tprintf(
		`{{"kind":9802,"pubkey":"%s","content":"**literal quote**","tags":[null,{{}},[],["comment"],["comment",42],["context",{{}}],["r"],["r",42],["p",false],["comment","First commentary"],["comment","Ignored commentary"],["context","Before **literal quote** after"],["context","Ignored context"],["r","https://mention.example/","mention"],["r","https://unmarked.example/"],["r","https://source.example/","source"],["r","https://second-source.example/","source"],["r","javascript:alert(1)","source"],["r","file:///tmp/private"],["r","https://bad.example/\nunsafe"],["i","isbn:9780131103627","https://books.example/reference"],["i","doi:unsafe","javascript:alert(1)"],["a","30023:%s:chapter:one"],["a","30023:not-a-pubkey:invalid"],["a","bad:%s:invalid"],["e","%s"],["e","short"],["e",42],["p","%s","","mention"],["p","%s","","author"],["p","%s","","editor"],["p","%s"],["p","%s","","reviewer"],["p","invalid","","author"]]}}`,
		author,
		author,
		author,
		id,
		mention,
		author,
		editor,
		unmarked,
		mention,
	)
	card := nev_parse(transmute([]u8)event, .Event)
	defer nev_highlight_test_free(card)
	testing.expect_value(t, card.kind, i64(9802))
	testing.expect_value(t, card.content, "**literal quote**")
	testing.expect_value(t, card.highlight.comment, "First commentary")
	testing.expect_value(t, card.highlight.surrounding, "Before **literal quote** after")
	if testing.expect(t, len(card.highlight.sources) >= 3) {
		testing.expect_value(t, card.highlight.sources[0].url, "https://source.example/")
		testing.expect_value(t, card.highlight.sources[1].url, "https://second-source.example/")
	}
	plain_r, book, unsafe_identifier, native_event, native_address: bool
	for source in card.highlight.sources {
		testing.expect(
			t,
			source.text != "https://mention.example/",
			"A mentioned URL is not a highlight source.",
		)
		testing.expect(
			t,
			!strings.has_prefix(source.url, "javascript:") &&
			!strings.has_prefix(source.url, "file:") &&
			!strings.contains(source.url, "\n"),
			"Unsafe sources must never be clickable.",
		)
		switch source.text {
		case "https://unmarked.example/":
			plain_r = source.url == source.text
		case "isbn:9780131103627":
			book = source.url == "https://books.example/reference"
		case "doi:unsafe":
			unsafe_identifier = source.url == ""
		case:
			if strings.has_prefix(source.text, "note1") {
				_, ref := nostr_at(source.text, 0)
				if ref.kind == .Event && ref.key == id {native_event = true}
				testing.expect_value(t, source.url, "")
			} else if strings.has_prefix(source.text, "naddr1") {
				_, ref := nostr_at(source.text, 0)
				if ref.kind == .Address &&
				   ref.author == author &&
				   ref.event_kind == 30023 &&
				   ref.identifier == "chapter:one" {native_address = true}
				testing.expect_value(t, source.url, "")
			}
		}
	}
	testing.expect(
		t,
		plain_r && book && unsafe_identifier && native_event && native_address,
		"All legitimate source forms must survive parsing.",
	)
	testing.expect_value(t, len(card.highlight.authors), 3)
	found_author, found_editor, found_unmarked: bool
	for attribution in card.highlight.authors {
		testing.expect(t, attribution.pubkey != mention && attribution.pubkey != "invalid")
		switch attribution.pubkey {
		case author:
			found_author = true; testing.expect_value(t, attribution.role, "author")
		case editor:
			found_editor = true; testing.expect_value(t, attribution.role, "editor")
		case unmarked:
			found_unmarked = true; testing.expect_value(t, attribution.role, "author")
		case:
			testing.expect(
				t,
				false,
				"Only source authors and editors belong in the attribution list.",
			)
		}
	}
	testing.expect(t, found_author && found_editor && found_unmarked)
	empty := nev_parse(
		transmute([]u8)string(
			`{"kind":9802,"pubkey":"highlighter","content":"","tags":[["comment",""],["comment","Not the first comment"],["context",""],["context","Not the first context"]]}`,
		),
		.Event,
	)
	defer nev_highlight_test_free(empty)
	testing.expect_value(t, empty.kind, i64(9802))
	testing.expect_value(t, empty.content, "")
	testing.expect_value(t, empty.highlight.comment, "")
	testing.expect_value(t, empty.highlight.surrounding, "")
	invalid := nev_parse(
		transmute([]u8)string(
			`{"kind":9802,"pubkey":"highlighter","content":"quote","tags":[["a","30023:no:bad"],["a","-1:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb:x"],["e","zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"],["p","not-hex"]]}`,
		),
		.Event,
	)
	defer nev_highlight_test_free(invalid)
	for source in invalid.highlight.sources {
		testing.expect_value(t, source.url, "")
		_, ref := nostr_at(source.text, 0)
		testing.expect(
			t,
			ref.kind != .Event && ref.kind != .Address,
			"Invalid native ids cannot become navigable references.",
		)
	}
	testing.expect_value(t, len(invalid.highlight.authors), 0)
}

@(private)
nev_highlight_test_compact :: proc(text: string) -> string {
	out := strings.builder_make(context.temp_allocator)
	for ch in text {
		if ch != ' ' && ch != '\n' && ch != '\r' && ch != '\t' {strings.write_rune(&out, ch)}
	}
	return strings.to_string(out)
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:highlight_card_layout
@(test)
highlight_card_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	client, _ := temp_test_client(t)
	if client == nil {return}
	rl.InitWindow(900, 2400, "Highlight preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes()
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {900, 2400})
	defer delete(memory)
	ui: Ui_State
	ui.prefs.event_client = DEFAULT_EVENT_CLIENT
	ui.prefs.link_previews = true
	ui.prefs.reduce_motion = true
	ui.prefs.message_lines = DEFAULT_MESSAGE_LINES
	ui.nicknames["highlighter"] = "Highlighter with an extraordinarily long display name that must stay inside its card"
	author :: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	ui.nicknames[author] = "SourceAuthorWithAnExtremelyLongUnbrokenDisplayNameToExerciseNarrowCards"
	g_ui, g_prefs, g_client = &ui, &ui.prefs, client
	defer {g_ui, g_prefs, g_client = nil, nil, nil; wrap_clear(); delete(ui.nicknames)
		delete(ui.link_url)
		delete(sel_lines)
		sel_lines = nil}
	old_cards, old_fresh := nev_cards, nev_fresh
	old_previews := gh_cards_on
	gh_cards_on = true
	defer {gh_cards_on = old_previews}
	nev_cards, nev_fresh = nil, nil
	defer {delete(nev_cards); delete(nev_fresh); nev_cards, nev_fresh = old_cards, old_fresh}
	token :: "note13ze9zdt8ulg08ggc4g9ycmpen5ltscc4hvfy8seceu578zlvkyzsq77jau"
	_, key, _, valid := nevent_at(token, 0)
	if !testing.expect(t, valid) {return}
	card_id :: u32(100 * 8 * 128)
	excerpt_id :: u32(0x24000000 + card_id * 64 + 5)
	long_url := fmt.tprintf(
		"https://source.example/%s",
		strings.repeat("long-unbroken-source-", 12, context.temp_allocator),
	)
	long_quote := fmt.tprintf(
		"%sQUOTEEND",
		strings.repeat(
			"Literal quotation wraps without losing words. ",
			9,
			context.temp_allocator,
		),
	)
	long_comment := fmt.tprintf(
		"%sCOMMENTEND",
		strings.repeat(
			"Commentary also keeps its complete text when expanded. ",
			8,
			context.temp_allocator,
		),
	)
	leading_context := fmt.tprintf(
		"%s**LEADINGMARK** End of the surrounding passage.",
		strings.repeat(
			"Long leading context should not hide the selection. ",
			16,
			context.temp_allocator,
		),
	)
	for fixture, index in ([]struct {
			content, comment, surrounding: string,
		}{{"**BOLDMARK**", "Commentary above the selected passage.", "Quiet prefix **BOLDMARK** quiet suffix."}, {"", "A comment on a media-only passage.", ""}, {"QUOTEMISMATCH", "Commentary about a different context.", "CONTEXTMISMATCH describes the surrounding document, not the quotation."}, {long_quote, long_comment, ""}, {"**LEADINGMARK**", "Commentary on a selection late in its surrounding passage.", leading_context}, {long_quote, "", ""}}) {
		content_json, _ := json.marshal(fixture.content)
		comment_json, _ := json.marshal(fixture.comment)
		context_json, _ := json.marshal(fixture.surrounding)
		event := fmt.tprintf(
			`{{"kind":9802,"pubkey":"highlighter","created_at":1791417600,"content":%s,"tags":[["comment",%s],["context",%s],["r","%s","source"],["p","%s","","author"]]}}`,
			string(content_json),
			string(comment_json),
			string(context_json),
			long_url,
			author,
		)
		owned_key := strings.clone(key)
		append(&nev_fresh, struct {
			id:   string,
			card: Nev_Card,
		}{owned_key, nev_parse(transmute([]u8)event, .Event)})
		delete(content_json); delete(comment_json); delete(context_json)
		drain_nev()
		for theme in ([]int{0, 1}) {
			apply_theme(theme, 0)
			for width in ([]f32{220, 360, 460}) {
				for expanded in ([]bool{false, true}) {
					card := nev_cards[key]
					if card.excerpt.expanded !=
					   expanded {excerpt_toggle(&card.excerpt, expanded && index >= 3 ? nev_more_id : excerpt_id); nev_cards[key] = card}
					for frame in 0 ..< 3 {
						clear(&sel_lines)
						nendo.set_pointer({-100, -100}, .Up)
						if index >= 3 && frame > 0 {
							button := nendo.element(nendo.id("NevMore", card_id)).rect
							nendo.set_pointer(
								{button.x + button.width / 2, button.y + button.height / 2},
								.Up,
							)
						}
						nev_more_hover = ""
						nendo.begin()
						if nendo.box(nendo.id("Timeline"))(
						{
							direction = .Column,
							width = nendo.fixed(width + 78),
							height = nendo.grow(),
							padding = nendo.pad(16),
							color = BG,
						},
						) {
							if nendo.box(nendo.id("HighlightBubble"))(
							{
								direction = .Column,
								width = nendo.fixed(width + 32),
								padding = nendo.pad(16),
								color = CARD,
								radius = rr(14),
							},
							) {body_text(100, token, BODY_FS, TEXT, wrap_w = width)}
						}
						commands := nendo.end(0)
						if frame < 2 {continue}
						card_box := nendo.element(nendo.id("NevCard", card_id)).rect
						quote := nendo.element(nendo.id("NevHighlightQuote", card_id))
						comment := nendo.element(nendo.id("NevHighlightComment", card_id))
						selection := nendo.element(nendo.id("ExcerptBody", excerpt_id))
						attribution := nendo.element(nendo.id("NevHighlightAuthor", card_id * 64))
						testing.expect(t, card_box.width > 0 && card_box.width <= width + 0.1)
						testing.expect(t, quote.found)
						testing.expect(
							t,
							attribution.found &&
							nendo.element(nendo.id("NevHighlightSource", card_id * 64)).found,
						)
						if index >= 3 {
							testing.expect(
								t,
								nev_more_hover == key,
								"The expansion action must be reachable through the rendered card.",
							)
							testing.expect_value(t, nev_more_id, excerpt_id)
						}
						for box in ([]nendo.Rect{quote.rect, comment.rect}) {
							if box.width == 0 {continue}
							testing.expect(
								t,
								box.x >= card_box.x &&
								box.x + box.width <= card_box.x + card_box.width + 0.1 &&
								box.y >= card_box.y &&
								box.y + box.height <= card_box.y + card_box.height + 0.1,
								"Highlight panels must remain contained by the event card.",
							)
						}
						if len(fixture.comment) >
						   0 {testing.expect(t, comment.rect.y + comment.rect.height <= quote.rect.y + 0.1, "Commentary must sit above the quotation.")}
						shown := strings.builder_make(context.temp_allocator)
						quote_text := strings.builder_make(context.temp_allocator)
						selection_text := strings.builder_make(context.temp_allocator)
						comment_text := strings.builder_make(context.temp_allocator)
						bold, mismatch_muted: bool
						for command in commands {
							if command.kind != .Text {continue}
							data := command.text
							part := data.text
							box := command.rect
							strings.write_string(&shown, part)
							testing.expect(
								t,
								box.x >= card_box.x - 0.1 &&
								box.x + box.width <= card_box.x + card_box.width + 0.1,
								part,
							)
							if box.y >= quote.rect.y && box.y < quote.rect.y + quote.rect.height {
								if box.y < attribution.rect.y &&
								   data.font != FONT_ICON {strings.write_string(&quote_text, part)}
								if strings.contains(part, "BOLDMARK") ||
								   strings.contains(
									   part,
									   "LEADINGMARK",
								   ) {bold = data.font == FONT_TITLE}
								testing.expect(
									t,
									box.x >= quote.rect.x - 0.1 &&
									box.x + box.width <= quote.rect.x + quote.rect.width + 0.1 &&
									box.y + box.height <= quote.rect.y + quote.rect.height + 0.1,
									"Quote text must not escape its panel.",
								)
							}
							if selection.found &&
							   box.y >= selection.rect.y &&
							   box.y <
								   selection.rect.y +
									   selection.rect.height {strings.write_string(&selection_text, part)}
							if box.y >= comment.rect.y &&
							   box.y < comment.rect.y + comment.rect.height {
								strings.write_string(&comment_text, part)
								testing.expect(
									t,
									box.x >= comment.rect.x - 0.1 &&
									box.x + box.width <=
										comment.rect.x + comment.rect.width + 0.1 &&
									box.y + box.height <=
										comment.rect.y + comment.rect.height + 0.1,
									"Comment text must not escape its panel.",
								)
							}
							if strings.contains(
								part,
								"CONTEXTMISMATCH",
							) {mismatch_muted = data.color == TEXT_DIM || data.color == TEXT_LO}
						}
						visible := strings.to_string(shown)
						quoted := strings.to_string(quote_text)
						selected := strings.to_string(selection_text)
						commentary := strings.to_string(comment_text)
						testing.expect(
							t,
							!strings.contains(visible, "\"tags\"") &&
							!strings.contains(visible, "pubkey") &&
							!strings.contains(visible, "created_at"),
							"The highlight must not fall back to raw event JSON.",
						)
						switch index {
						case 0:
							testing.expect(
								t,
								strings.count(visible, "**BOLDMARK**") == 1,
								"Context containing the selected text must display it only once, literally.",
							)
							testing.expect(t, bold)
							testing.expect(
								t,
								strings.contains(quoted, "Quiet") &&
								strings.contains(quoted, "suffix."),
							)
						case 2:
							testing.expect_value(t, strings.count(visible, "QUOTEMISMATCH"), 1)
							testing.expect(
								t,
								strings.contains(selected, "QUOTEMISMATCH") &&
								!strings.contains(selected, "CONTEXTMISMATCH"),
							)
							testing.expect(
								t,
								strings.contains(visible, "CONTEXTMISMATCH") && mismatch_muted,
								"Unrelated context must be separate muted text, not a replacement quotation.",
							)
						case 3:
							testing.expect(t, nendo.element(nendo.id("NevMore", card_id)).found)
							if expanded {
								testing.expect(
									t,
									nev_highlight_test_compact(selected) ==
									nev_highlight_test_compact(fixture.content),
									"Expansion must preserve the entire quotation.",
								)
								testing.expect(
									t,
									nev_highlight_test_compact(commentary) ==
									nev_highlight_test_compact(fixture.comment),
									"The same expansion control must preserve the entire commentary.",
								)
							} else {
								testing.expect(
									t,
									!strings.contains(quoted, "QUOTEEND") &&
									!strings.contains(commentary, "COMMENTEND"),
									"Both long passages should be bounded before expansion.",
								)
							}
						case 4:
							testing.expect(
								t,
								strings.count(quoted, "**LEADINGMARK**") == 1,
								"The selected passage must remain visible even after long leading context.",
							)
							testing.expect(t, bold)
							testing.expect(t, nendo.element(nendo.id("NevMore", card_id)).found)
							if expanded {testing.expect(t, nev_highlight_test_compact(quoted) == nev_highlight_test_compact(fixture.surrounding), "Expansion must restore the full surrounding passage.")}
						case 5:
							testing.expect(
								t,
								nendo.element(nendo.id("NevMore", card_id)).found,
								"A highlight without commentary must remain collapsible after expansion.",
							)
							if expanded {testing.expect(t, nev_highlight_test_compact(selected) == nev_highlight_test_compact(fixture.content), "A standalone highlight must preserve its complete quotation.")}
						}
						rl.BeginDrawing()
						render_nendo(commands)
						rl.TakeScreenshot(
							fmt.ctprintf(
								"/tmp/wn-highlight-%d-%d-%d-%d.png",
								index,
								theme,
								int(width),
								expanded ? 1 : 0,
							),
						)
						rl.EndDrawing()
					}
				}
			}
		}
		nev_highlight_test_free(nev_cards[key])
		delete_key(&nev_cards, key)
		delete(owned_key)
		wrap_clear()
	}
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:git_card_layout
@(test)
git_card_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	client, _ := temp_test_client(t)
	if client == nil {return}
	rl.InitWindow(1200, 720, "Git event preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes()
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {1200, 720})
	defer delete(memory)
	ui: Ui_State
	ui.prefs.event_client = DEFAULT_EVENT_CLIENT
	ui.prefs.link_previews = true
	ui.prefs.reduce_motion = true
	ui.nicknames["author"] = "Contributor"
	g_ui, g_prefs, g_client = &ui, &ui.prefs, client
	defer {g_ui, g_prefs, g_client = nil, nil, nil; wrap_clear(); delete(ui.nicknames)}
	gh_cards_on = true
	defer {gh_cards_on = false}
	token :: "note13ze9zdt8ulg08ggc4g9ycmpen5ltscc4hvfy8seceu578zlvkyzsq77jau"
	reported :: "nevent1qqs9vsvh2tklhuxfjy3f6vjuekf7n8xkvzlpawecgn386ravz3rm6nqprpmhxue69uhhyetvv9ujucmevfjhyem40yhxv7tf06mqr7"
	_, reference := nostr_at(reported, 0)
	if !testing.expect_value(t, reference.kind, Nostr_Kind.Event) {return}
	card_id :: u32(100 * 8 * 128)
	_, key, _, _ := nevent_at(token, 0)
	for fixture, index in ([]struct {
			kind:    i64,
			subject: string,
		}{{1618, `["subject","Fix relay reconnects"]`}, {1618, `["subject"],["subject",42]`}, {1618, `["subject","Fix relay reconnects without interrupting conversations on unreliable networks"]`}, {1621, `["subject","Fix relay reconnects"]`}, {1621, `["subject"],["subject",42]`}, {1621, `["subject","Fix relay reconnects without interrupting conversations on unreliable networks"]`}, {1621, ""}, {1621, `["subject",""]`}}) {
		ui.nicknames["author"] =
			index % 3 == 2 ? "Contributor with a long display name" : "Contributor"
		event := fmt.tprintf(
			`{{"kind":%d,"pubkey":"author","created_at":1791417600,"content":"Keep **messages** flowing.\n\nfixes\n%s","tags":[%s]}}`,
			fixture.kind,
			reported,
			fixture.subject,
		)
		append(&nev_fresh, struct {
			id:   string,
			card: Nev_Card,
		}{key, nev_parse(transmute([]u8)event, .Event)})
		drain_nev()
		for theme in ([]int{0, 1}) {
			apply_theme(theme, 0)
			for width in ([]f32{240, 360, 520}) {
				for frame in 0 ..< 3 {
					nendo.begin()
					if nendo.box(nendo.id("Timeline"))(
					{
						direction = .Column,
						width = nendo.fixed(width + 78),
						height = nendo.grow(),
						padding = nendo.pad(16),
						color = BG,
					},
					) {
						if nendo.box(nendo.id("GitEventBubble"))(
						{
							direction = .Column,
							width = nendo.fixed(width + 32),
							padding = nendo.pad(16),
							gap = 10,
							color = CARD,
							radius = rr(14),
						},
						) {
							nendo.text(
								fixture.kind == 1621 ? "Shared issue" : "Shared pull request",
								{font = FONT_BODY, size = BODY_FS, color = TEXT},
							)
							body_text(100, token, BODY_FS, TEXT, wrap_w = width)
						}
					}
					commands := nendo.end(0)
					if frame < 2 {continue}
					shown := strings.builder_make(context.temp_allocator)
					bold := false
					title_bold := index % 3 != 0 || index >= 6
					box := nendo.element(nendo.id("GitEventBubble")).rect
					card_box := nendo.element(nendo.id("NevCard", card_id)).rect
					testing.expect(t, card_box.width <= width)
					if width ==
					   520 {testing.expect(t, card_box.width >= 480, "A wide chat must give the Git event enough reading room.")}
					for command in commands {
						if command.kind != .Text {continue}
						text := command.text.text
						part := text
						strings.write_string(&shown, part)
						if part == "messages" {bold = command.text.font == FONT_TITLE}
						if strings.contains(
							part,
							"Fix relay",
						) {title_bold = command.text.font == FONT_TITLE}
						testing.expect(
							t,
							command.rect.x >= box.x &&
							command.rect.x + command.rect.width <= box.x + box.width,
							part,
						)
					}
					visible := strings.to_string(shown)
					testing.expect(
						t,
						strings.contains(visible, fixture.kind == 1621 ? "ISSUE" : "PULL REQUEST"),
					)
					testing.expect(t, strings.contains(visible, "Contributor"))
					testing.expect(t, strings.contains(visible, "Keep messages flowing."))
					testing.expect(
						t,
						strings.contains(visible, reported),
						"The complete reference must remain readable after wrapping.",
					)
					testing.expect(t, bold)
					testing.expect(t, title_bold)
					testing.expect(
						t,
						!strings.contains(visible, "pubkey") && !strings.contains(visible, "**"),
					)
					if index == 0 ||
					   index ==
						   3 {testing.expect(t, strings.contains(visible, "Fix relay reconnects"))}
					rl.BeginDrawing()
					render_nendo(commands)
					rl.TakeScreenshot(
						fmt.ctprintf(
							"/tmp/wn-git-card-%d-%d-%d-%d.png",
							fixture.kind,
							index,
							theme,
							int(width),
						),
					)
					rl.EndDrawing()
				}
			}
		}
		card := nev_cards[key]
		blocks_free(card.blocks)
		delete(
			card.raw,
		); delete(card.content); delete(card.pubkey); delete(card.stamp); delete(card.subject)
		delete_key(&nev_cards, key)
	}
}

// Patches open in the chosen ngit client; other kinds keep the event client.
@(test)
patch_open_client :: proc(t: ^testing.T) {
	note :: "note13ze9zdt8ulg08ggc4g9ycmpen5ltscc4hvfy8seceu578zlvkyzsq77jau"
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	previous := g_ui
	defer {g_ui = previous}
	ui: Ui_State
	ui.prefs.event_client = DEFAULT_EVENT_CLIENT
	g_ui = &ui
	want := [Git_Client]string {
		.Committish  = "https://committish.app/" + note,
		.Gitworkshop = "https://gitworkshop.dev/" + note,
		.NostrHub    = "https://nostrhub.io/" + note,
	}
	testing.expect_value(t, nev_open_url(1617, note), want[.Committish])
	for url, git in want {
		ui.prefs.git_client = git
		testing.expect_value(t, nev_open_url(1617, "nostr:" + note), url)
		testing.expect_value(t, nev_open_url(1, note), "https://ditto.pub/" + note)
	}
	// A patch still opens when the event client template has no {id}.
	ui.prefs.event_client = ""
	testing.expect_value(t, nev_open_url(1617, note), want[.NostrHub])
	testing.expect_value(t, nev_open_url(1, note), "")
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:patch_card_layout
@(test)
patch_card_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1200, 1400, "Patch event preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes()
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {1200, 1400})
	defer delete(memory)
	ui: Ui_State
	ui.prefs.event_client = DEFAULT_EVENT_CLIENT
	ui.prefs.link_previews = true
	ui.prefs.reduce_motion = true
	ui.prefs.message_lines = DEFAULT_MESSAGE_LINES
	ui.nicknames["author"] = "yukidama"
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; wrap_clear(); delete(ui.nicknames)}
	token :: "note13ze9zdt8ulg08ggc4g9ycmpen5ltscc4hvfy8seceu578zlvkyzsq77jau"
	event :: `{"kind":1617,"pubkey":"author","created_at":1792776017,"tags":[["a","30617:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb:whitenoise-linux"]],"content":"From 0123456789abcdef Mon Sep 17 00:00:00 2001\nFrom: Contributor <dev@example.com>\nSubject: [PATCH v2 1/2] Guard missing model texture\n material assignments\n\nKeep models with missing materials readable.\n\n---\n app/mesh.odin | 3 ++-\n 1 file changed, 2 insertions(+), 1 deletion(-)\n\ndiff --git a/app/mesh.odin b/app/mesh.odin\nindex 1234567..abcdef0 100644\n--- a/app/mesh.odin\n+++ b/app/mesh.odin\n@@ -1,2 +1,3 @@\n mesh := load_model(path)\n-draw(mesh.materials[0])\n+if len(mesh.materials) > 0 {\n+    draw(mesh.materials[0])\n-- \n2.50.0\n"}`
	card := nev_parse(transmute([]u8)string(event), .Event)
	card.stamp = format_full(u64(card.created))
	nev_cards[token] = card
	defer delete_key(&nev_cards, token)
	for theme in ([]int{0, 1}) {
		apply_theme(theme, 0)
		for width in ([]f32{240, 520}) {
			for expanded in ([]bool{false, true}) {
				(&nev_cards[token]).excerpt.expanded = expanded
				for frame in 0 ..< 3 {
					nendo.begin()
					if nendo.box(nendo.id("Timeline"))(
					{
						direction = .Column,
						width = nendo.fixed(width + 78),
						padding = nendo.pad(16),
						color = BG,
					},
					) {nev_card(42, token, token, nil)}
					commands := nendo.end(0)
					if frame < 2 {continue}
					box := nendo.element(nendo.id("NevCard", 42)).rect
					testing.expect(t, box.width <= width)
					if width == 520 {testing.expect_value(t, box.width, f32(520))}
					added, removed := false, false
					for command in commands {
						if command.kind != .Text {continue}
						text := command.text.text
						part := text
						testing.expect(
							t,
							!strings.contains(part, `"kind":`) &&
							!strings.contains(part, `"content":`),
							"Patches must not render as JSON.",
						)
						testing.expect(
							t,
							command.rect.x >= box.x &&
							command.rect.x + command.rect.width <= box.x + box.width + 0.1,
							part,
						)
						if strings.contains(
							part,
							"+if len",
						) {added = command.text.color == ACCENT_DIM}
						if strings.contains(part, "-draw") {removed = command.text.color == DANGER}
					}
					if expanded {testing.expect(t, added && removed, "Expanded patches must distinguish additions and deletions.")}
					rl.BeginDrawing()
					render_nendo(commands)
					rl.TakeScreenshot(
						fmt.ctprintf("/tmp/wn-patch-%d-%d-%t.png", theme, int(width), expanded),
					)
					rl.EndDrawing()
				}
			}
		}
	}
	nev_highlight_test_free(nev_cards[token])
	// One unbroken source line must respect the same row budget as many lines.
	long_line := strings.repeat("界", 10000, context.temp_allocator)
	content := fmt.tprintf("diff --git a/long.txt b/long.txt\n@@ -0,0 +1 @@\n+%s\n", long_line)
	encoded, _ := json.marshal(content, {}, context.temp_allocator)
	bounded := nev_parse(
		transmute([]u8)fmt.tprintf(
			`{{"kind":1617,"pubkey":"author","content":%s}}`,
			string(encoded),
		),
		.Event,
	)
	bounded.excerpt.expanded = true
	nev_cards[token] = bounded
	defer nev_highlight_test_free(nev_cards[token])
	nendo.begin()
	if nendo.box(nendo.id("Timeline"))(
	{direction = .Column, width = nendo.fixed(318)},
	) {nev_card(42, token, token, nil)}
	commands := nendo.end(0)
	text_rows := 0
	for command in commands {if command.kind == .Text {text_rows += 1}}
	testing.expect(
		t,
		text_rows <= 200,
		"Long source lines must not exhaust nendo's element budget.",
	)
}

// Isolated layout fixtures seed the session-only image cache without a network request.
@(private)
nev_test_image :: proc(url: string, tex: ^rl.Texture2D) {
	if tex == nil {delete_key(&nev_images, url)} else {nev_images[url] = tex}
}

@(private)
nev_test_image_requested :: proc(url: string) -> bool {
	_, seen := nev_images[url]
	return seen
}

// Place /tmp/wn-robocoin.webp before running to include the real product photo.
// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:product_card_layout
@(test)
product_card_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(800, 700, "Product preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {800, 700})
	defer delete(memory)
	ui: Ui_State
	g_ui = &ui
	defer {g_ui = nil; wrap_clear(); preview_close()}
	card := nev_parse(transmute([]u8)string(TEST_PRODUCT_JSON), .Event)
	nev_cards[TEST_PRODUCT] = card
	image := rl.LoadImage("/tmp/wn-robocoin.webp")
	texture := rl.LoadTextureFromImage(image)
	rl.UnloadImage(image)
	defer rl.UnloadTexture(texture)
	// Register even a missing image to prevent a network request in the test.
	nev_images[card.product.image] = &texture
	for width in ([]f32{200, 360}) {
		nendo.begin()
		if nendo.box(nendo.id("ProductTest"))(
		{
			direction = .Column,
			width = nendo.fixed(width + 24),
			padding = nendo.pad(12),
			gap = 6,
			color = PLATE,
		},
		) {
			nev_product_card(100, TEST_PRODUCT, card, width)
		}
		commands := nendo.end(0)
		box := nendo.element(nendo.id("ProductTest")).rect
		testing.expect(t, box.width <= width + 24.1)
		testing.expect(t, box.height < 520) // Image, metadata, and a six-line excerpt.
		testing.expect(t, nendo.element(nendo.id("NevMore", 100)).found)
		for command in commands {
			if command.kind == .Text {
				testing.expect(t, command.rect.x + command.rect.width <= width + 24.1)
			}
		}
		rl.BeginDrawing()
		render_nendo(commands)
		rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-product-%.0f.png", width))
		rl.EndDrawing()
	}
	preview_message(card.content, card.blocks[:])
	testing.expect_value(t, string(preview.bytes), card.content)
	testing.expect_value(t, preview.kind, Preview_Kind.Message)
}

// Explicit network check using an empty cache and only the default fetch relays.
@(test)
nostr_live_lookup :: proc(t: ^testing.T) {
	if !test_isolated(.Live) {return}
	context.allocator = reload_allocator()
	path, err := os.make_directory_temp("/tmp", "wn-nostr-live-*", context.allocator)
	testing.expect(t, err == nil)
	if err != nil {return}
	old_home := data_home
	data_home = path
	defer {data_home = old_home; delete(path)}
	for token in ([]string{TEST_PRODUCT, TEST_GEOCACHE, "naddr1qvzqqqrcvypzppscgyy746fhmrt0nq955z6xmf80pkvrat0yq0hpknqtd00z8z68qqgkwet0vdskx6rfdenj6etkv4h8guc6gs5y5"}) {
		_, ref := nostr_at(token, 0)
		testing.expect_value(t, ref.kind, Nostr_Kind.Address)
		job_id := strings.clone(ref.key)
		nev_enqueue(job_id, ref.author, DEFAULT_FETCH_RELAYS, nil)
		nev_join()
		card: Nev_Card
		for fresh in nev_fresh {if fresh.id == job_id && len(fresh.card.raw) > 0 {card = fresh.card}}
		testing.expect(
			t,
			len(card.raw) > 0,
			fmt.tprintf("kind %d from %s", ref.event_kind, ref.author),
		)
		testing.expect_value(t, card.kind, i64(ref.event_kind))
		if token == TEST_PRODUCT {testing.expect_value(t, card.product.title, "Lightning Piggy")}
		_ = os.write_entire_file(
			fmt.tprintf("/tmp/wn-live-%d.json", ref.event_kind),
			transmute([]u8)card.raw,
		)
	}
}

// Optional real assets: /tmp/wn-geocache.jpg and /tmp/wn-osm.png.
@(test)
geocache_card_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(800, 900, "Geocache preview")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {800, 900})
	defer delete(memory)
	ui: Ui_State
	g_ui = &ui
	defer {g_ui = nil; wrap_clear(); preview_close()}
	card := nev_parse(transmute([]u8)string(TEST_GEOCACHE_JSON), .Event, TEST_GEOCACHE)
	textures: [2]rl.Texture2D
	for path, i in ([]string{"/tmp/wn-geocache.jpg", "/tmp/wn-osm.png"}) {
		image := rl.LoadImage(strings.clone_to_cstring(path, context.temp_allocator))
		textures[i] = rl.LoadTextureFromImage(image)
		rl.UnloadImage(image)
	}
	defer {for texture in textures {rl.UnloadTexture(texture)}}
	nev_images[card.geocache.image] = &textures[0]
	nev_images["https://tile.openstreetmap.org/15/29106/12901.png"] = &textures[1]
	for width in ([]f32{200, 360}) {
		for _ in 0 ..< 2 {
			nendo.begin()
			if nendo.box(nendo.id("GeocacheTest"))(
			{
				direction = .Column,
				width = nendo.fixed(width + 24),
				padding = nendo.pad(12),
				gap = 6,
				color = PLATE,
			},
			) {
				nev_geocache_card(101, TEST_GEOCACHE, card, width)
			}
			commands := nendo.end(0)
			box := nendo.element(nendo.id("GeocacheTest")).rect
			testing.expect(t, box.width <= width + 24.1 && box.height < 800)
			testing.expect(t, nendo.element(nendo.id("NevHint", 101)).found)
			map_box := nendo.element(nendo.id("NevMap", 101)).rect
			pin := nendo.element(nendo.id("NevMapPin", 101)).rect
			testing.expect(
				t,
				pin.x >= map_box.x &&
				pin.y >= map_box.y &&
				pin.x + pin.width <= map_box.x + map_box.width &&
				pin.y + pin.height <= map_box.y + map_box.height,
			)
			for command in commands {
				if command.kind ==
				   .Text {testing.expect(t, command.rect.x + command.rect.width <= width + 24.1)}
			}
			rl.BeginDrawing()
			render_nendo(commands)
			rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-geocache-%.0f.png", width))
			rl.EndDrawing()
		}
	}
	preview_message(card.geocache.hint)
	testing.expect_value(t, string(preview.bytes), card.geocache.hint)
}

Relay_Fixture :: struct {
	listener: net.TCP_Socket,
	url:      string,
	event:    string,
	outbox:   string,
	stalled:  bool,
	stopping: bool,
	hung_up:  bool,
	asked:    sync.Sema,
	after:    ^Relay_Fixture,
	worker:   ^thread.Thread,
}

relay_fixture_read :: proc(client: net.TCP_Socket, bytes: []u8) -> bool {
	at := 0
	for at < len(bytes) {
		n, err := net.recv_tcp(client, bytes[at:])
		if err != nil || n == 0 {return false}
		at += n
	}
	return true
}

relay_fixture_answer :: proc(relay: ^Relay_Fixture, client: net.TCP_Socket) {
	head: [dynamic]u8
	defer delete(head)
	for !strings.has_suffix(string(head[:]), "\r\n\r\n") {
		byte: [1]u8
		if !relay_fixture_read(client, byte[:]) {return}
		append(&head, byte[0])
	}
	if relay.stalled {
		sync.sema_post(&relay.asked)
		byte: [1]u8
		relay_fixture_read(client, byte[:])
		sync.atomic_store(&relay.hung_up, true)
		return
	}
	if relay.after != nil {sync.sema_wait(&relay.after.asked)}
	name :: "Sec-WebSocket-Key: "
	key := string(head[strings.index(string(head[:]), name) + len(name):])[:24]
	ctx: sha1.Context
	digest: [sha1.DIGEST_SIZE]u8
	sha1.init(&ctx)
	sha1.update(&ctx, transmute([]u8)key)
	sha1.update(&ctx, transmute([]u8)string("258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
	sha1.final(&ctx, digest[:])
	accept, _ := base64.encode(digest[:], allocator = context.temp_allocator)
	net.send_tcp(
		client,
		transmute([]u8)fmt.tprintf(
			"HTTP/1.1 101 Switching Protocols\r\nsec-websocket-accept: %s\r\n\r\n",
			accept,
		),
	)
	header: [2]u8
	if !relay_fixture_read(client, header[:]) {return}
	size := int(header[1] & 0x7f)
	if size == 126 {
		extended: [2]u8
		if !relay_fixture_read(client, extended[:]) {return}
		size = int(extended[0]) << 8 | int(extended[1])
	}
	request := make([]u8, size + 4, context.temp_allocator)
	if !relay_fixture_read(client, request) {return}
	for &byte, i in request[4:] {byte ~= request[i & 3]}
	reply := `["EOSE","wn"]`
	event := strings.contains(string(request[4:]), "10002") ? relay.outbox : relay.event
	if event != "" {reply = fmt.tprintf(`["EVENT","wn",%s]`, event)}
	frame := [4]u8{0x81, 126, u8(len(reply) >> 8), u8(len(reply))}
	net.send_tcp(client, frame[:])
	net.send_tcp(client, transmute([]u8)reply)
	relay_fixture_read(client, header[:1])
}

relay_fixture_worker :: proc(relay: ^Relay_Fixture) {
	for {
		client, _, err := net.accept_tcp(relay.listener)
		if err != nil {return}
		if !sync.atomic_load(&relay.stopping) {relay_fixture_answer(relay, client)}
		net.close(client)
		if sync.atomic_load(&relay.stopping) {return}
	}
}

relay_fixture_start :: proc(relay: ^Relay_Fixture) -> bool {
	err: net.Network_Error
	relay.listener, err = net.listen_tcp({net.IP4_Loopback, 0})
	if err != nil {return false}
	endpoint, _ := net.bound_endpoint(relay.listener)
	relay.url = fmt.aprintf("ws://127.0.0.1:%d", endpoint.port)
	relay.worker = thread.create_and_start_with_poly_data(relay, relay_fixture_worker)
	return true
}

relay_fixture_stop :: proc(relay: ^Relay_Fixture) {
	sync.atomic_store(&relay.stopping, true)
	endpoint, _ := net.bound_endpoint(relay.listener)
	if wake, err := net.dial_tcp(endpoint); err == nil {net.close(wake)}
	thread.join(relay.worker)
	thread.destroy(relay.worker)
	net.close(relay.listener)
	delete(relay.url)
}

nev_fixture_fetch :: proc(
	t: ^testing.T,
	key, author: string,
	relays: []Relay_Fixture,
) -> (
	raw: string,
	elapsed: time.Duration,
) {
	for &relay in relays {if !testing.expect(t, relay_fixture_start(&relay)) {return}}
	defer {for &relay in relays {relay_fixture_stop(&relay)}}
	urls := make([]string, len(relays), context.temp_allocator)
	for &relay, i in relays {urls[i] = relay.url}
	started := time.tick_now()
	nev_enqueue(strings.clone(key), author, urls, nil)
	nev_join()
	elapsed = time.tick_since(started)
	drain_nev()
	card := nev_cards[key]
	testing.expect(t, card.done)
	return card.raw, elapsed
}

nev_fixture_forget :: proc(key: string) {
	os.remove(nev_cache_path(key))
	for owned, card in nev_cards {
		if owned != key {continue}
		old := card
		delete_key(&nev_cards, key)
		nev_card_free(&old)
		delete(owned)
		break
	}
}

nev_fixture_outbox :: proc(relay: string) -> string {
	event := Sticker_Event {
		pubkey     = "f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9",
		kind       = 10002,
		created_at = 1,
		tags       = {{"r", relay, "write"}},
	}
	canonical := fmt.tprintf(`[0,"%s",1,10002,[["r","%s","write"]],""]`, event.pubkey, relay)
	digest := hash.hash_string(.SHA256, canonical, context.temp_allocator)
	event.id = string(hex.encode(digest, context.temp_allocator))
	secret: [32]u8
	secret[31] = 3
	pair: [96]u8
	signature: [64]u8
	ctx := context_create(1)
	defer context_destroy(ctx)
	assert(keypair_create(ctx, &pair, raw_data(secret[:])) == 1)
	assert(schnorrsig_sign32(ctx, &signature, raw_data(digest), &pair, nil) == 1)
	event.sig = string(hex.encode(signature[:], context.temp_allocator))
	encoded, _ := json.marshal(event)
	return string(encoded)
}

@(test)
nostr_relay_race :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	home, home_err := os.make_directory_temp("", "wn-nostr-race-*", context.allocator)
	if !testing.expect(t, home_err == nil) {return}
	old_home := data_home
	data_home = home
	defer {os.remove_all(home); data_home = old_home; delete(home)}

	older, newer := emoji_test_event("race", "Older", 100), emoji_test_event("race", "Newer", 200)
	encode :: proc(event: Sticker_Event) -> string {
		bytes, _ := json.marshal(event)
		return string(bytes)
	}
	old_json, new_json := encode(older), encode(newer)
	forged, _ := strings.replace_all(new_json, "Newer", "Faked")
	wrong_sig := newer
	wrong_sig.sig = older.sig
	unsigned := encode(wrong_sig)

	payload: [dynamic]u8
	append(&payload, 0, 4, 'r', 'a', 'c', 'e', 2, 32)
	author, _ := hex.decode(transmute([]u8)newer.pubkey)
	append(&payload, ..author)
	append(&payload, 3, 4, 0, 0, 0x75, 0x4e)
	address := bech32_encode("naddr", payload[:])

	slow := [?]Relay_Fixture{{stalled = true}, {event = new_json}}
	slow[1].after = &slow[0]
	raw, elapsed := nev_fixture_fetch(t, newer.id, "", slow[:])
	testing.expect_value(t, raw, new_json)
	testing.expect(t, elapsed < 3 * time.Second, "A stalled relay must not hold back a fast one.")
	testing.expect(t, slow[0].hung_up, "The losing relay must be disconnected.")
	nev_fixture_forget(newer.id)

	for lie in ([]string{forged, unsigned, old_json}) {
		liar := [?]Relay_Fixture{{event = lie}}
		raw, _ = nev_fixture_fetch(t, newer.id, "", liar[:])
		testing.expect_value(t, raw, "")
		testing.expect(t, !os.exists(nev_cache_path(newer.id)))
		nev_fixture_forget(newer.id)
	}
	mixed := [?]Relay_Fixture{{event = forged}, {event = new_json}}
	raw, _ = nev_fixture_fetch(t, newer.id, "", mixed[:])
	testing.expect_value(t, raw, new_json)
	nev_fixture_forget(newer.id)

	for pair in ([][2]string{{old_json, new_json}, {new_json, old_json}}) {
		versions := [?]Relay_Fixture{{event = pair[0]}, {event = pair[1]}}
		raw, _ = nev_fixture_fetch(t, address, newer.pubkey, versions[:])
		testing.expect_value(t, raw, new_json)
		nev_fixture_forget(address)
	}

	home_relay := Relay_Fixture {
		event = new_json,
	}
	if !testing.expect(t, relay_fixture_start(&home_relay)) {return}
	outbox := nev_fixture_outbox(home_relay.url)
	hinted := [?]Relay_Fixture{{outbox = outbox}, {stalled = true}}
	raw, elapsed = nev_fixture_fetch(t, newer.id, newer.pubkey, hinted[:])
	testing.expect_value(t, raw, new_json)
	testing.expect(t, elapsed < 3 * time.Second, "Discovery must not wait for a stalled relay.")
	nev_fixture_forget(newer.id)
	tampered, _ := strings.replace_all(outbox, `"created_at":1`, `"created_at":2`)
	misled := [?]Relay_Fixture{{outbox = tampered}}
	raw, _ = nev_fixture_fetch(t, newer.id, newer.pubkey, misled[:])
	testing.expect_value(t, raw, "")
	nev_fixture_forget(newer.id)
	relay_fixture_stop(&home_relay)

	fresh := [?]Relay_Fixture{{event = new_json}}
	raw, _ = nev_fixture_fetch(t, address, newer.pubkey, fresh[:])
	testing.expect_value(t, raw, new_json)
	stale := [?]Relay_Fixture{{event = old_json}}
	raw, _ = nev_fixture_fetch(t, address, newer.pubkey, stale[:])
	testing.expect_value(t, raw, new_json)
	nev_fixture_forget(address)

	_ = os.write_entire_file(nev_cache_path(newer.id), transmute([]u8)forged)
	raw, _ = nev_fixture_fetch(t, newer.id, "", nil)
	testing.expect_value(t, raw, "")
	nev_fixture_forget(newer.id)
}

@(test)
nostr_lookup_after_relay_change :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	home, home_err := os.make_directory_temp("", "wn-nostr-retry-*", context.allocator)
	if !testing.expect(t, home_err == nil) {return}
	old_home, old_ui := data_home, g_ui
	ui: Ui_State
	data_home, g_ui = home, &ui
	defer {os.remove_all(home); data_home, g_ui = old_home, old_ui; delete(home)}

	settle :: proc() {
		nev_join()
		drain_nev()
	}
	event := emoji_test_event("retry", "Retry", 100)
	encoded, _ := json.marshal(event)

	nev_lookup(event.id, "")
	settle()
	card := nev_lookup(event.id, "")
	testing.expect(t, card.done && card.raw == "")
	testing.expect_value(t, len(nev_threads), 0)

	relay := Relay_Fixture {
		event = string(encoded),
	}
	if !testing.expect(t, relay_fixture_start(&relay)) {return}
	defer relay_fixture_stop(&relay)
	append(&ui.prefs.fetch_relays, relay.url)
	defer delete(ui.prefs.fetch_relays)
	card = nev_lookup(event.id, "")
	testing.expect(t, !card.done, "A failed card must show it is loading again.")
	settle()
	testing.expect_value(t, nev_lookup(event.id, "").raw, string(encoded))
	clear(&ui.prefs.fetch_relays)
	testing.expect_value(t, nev_lookup(event.id, "").raw, string(encoded))
	testing.expect_value(t, len(nev_threads), 0)
	nev_fixture_forget(event.id)
}

Stalled_Relays :: struct {
	listener: net.TCP_Socket,
	mutex:    sync.Mutex,
	arrived:  sync.Cond,
	clients:  [dynamic]net.TCP_Socket,
	worker:   ^thread.Thread,
}

stalled_relays_worker :: proc(relays: ^Stalled_Relays) {
	for {
		client, _, err := net.accept_tcp(relays.listener)
		if err != nil {return}
		first: [1]u8
		if !relay_fixture_read(client, first[:]) {
			net.close(client)
			return
		}
		sync.lock(&relays.mutex)
		append(&relays.clients, client)
		sync.cond_signal(&relays.arrived)
		sync.unlock(&relays.mutex)
	}
}

stalled_relays_wait :: proc(relays: ^Stalled_Relays, count: int) -> bool {
	started := time.tick_now()
	sync.lock(&relays.mutex)
	defer sync.unlock(&relays.mutex)
	for len(relays.clients) < count {
		left := 5 * time.Second - time.tick_since(started)
		if left <= 0 {return false}
		sync.cond_wait_with_timeout(&relays.arrived, &relays.mutex, left)
	}
	return true
}

process_entries :: proc(path: string) -> int {
	entries, _ := os.read_all_directory_by_path(path, context.temp_allocator)
	return len(entries)
}

@(test)
nostr_lookup_flood :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	if !testing.expect(t, sdl.Init({.EVENTS})) {return}
	defer sdl.Quit()
	home, home_err := os.make_directory_temp("", "wn-nostr-flood-*", context.allocator)
	if !testing.expect(t, home_err == nil) {return}
	old_home, old_ui := data_home, g_ui
	ui: Ui_State
	data_home, g_ui = home, &ui
	defer {os.remove_all(home); data_home, g_ui = old_home, old_ui; delete(home)}

	stalled: Stalled_Relays
	err: net.Network_Error
	stalled.listener, err = net.listen_tcp({net.IP4_Loopback, 0})
	if !testing.expect(t, err == nil) {return}
	endpoint, _ := net.bound_endpoint(stalled.listener)
	stalled.worker = thread.create_and_start_with_poly_data(&stalled, stalled_relays_worker)
	hints: [8]string
	for &hint, i in hints {hint = fmt.aprintf("ws://127.0.0.1:%d/%d", endpoint.port, i)}

	event := emoji_test_event("flood", "Flood", 100)
	encoded, _ := json.marshal(event)
	good := Relay_Fixture {
		event = string(encoded),
	}
	if !testing.expect(t, relay_fixture_start(&good)) {return}

	threads, files := process_entries("/proc/self/task"), process_entries("/proc/self/fd")
	ids: [60]string
	for &id, i in ids {
		id = fmt.aprintf("%064x", i + 1)
		nev_lookup(id, "", hints[:])
	}
	testing.expect(t, stalled_relays_wait(&stalled, NEV_UNTRUSTED_LANES))
	append(&ui.prefs.fetch_relays, good.url)
	started := time.tick_now()
	nev_lookup(event.id, "", hints[:])
	for !nev_cards[event.id].done && time.tick_since(started) < 5 * time.Second {
		_ = sdl.WaitEventTimeout(nil, 1000)
		sdl.FlushEvent(.USER)
		drain_nev()
	}
	testing.expect_value(t, nev_cards[event.id].raw, string(encoded))
	testing.expect(
		t,
		time.tick_since(started) < 3 * time.Second,
		"Stalled hints must leave lanes for your own relays.",
	)
	testing.expect(t, !nev_cards[ids[len(ids) - 1]].done, "A queued card must keep loading.")
	when ODIN_OS == .Linux {
		testing.expect(t, process_entries("/proc/self/task") - threads <= NEV_LANES + 1)
		testing.expect(t, process_entries("/proc/self/fd") - files <= 8 * NEV_LANES)
	}
	started = time.tick_now()
	nev_stop()
	testing.expect(t, time.tick_since(started) < time.Second, "Stopping must not wait for relays.")
	testing.expect_value(t, len(nev_threads) + len(nev_jobs) + nev_lanes + nev_untrusted_lanes, 0)
	drain_nev()

	clear(&ui.prefs.fetch_relays)
	append(&ui.prefs.fetch_relays, ..hints[:4])
	for id in ids {
		testing.expect(t, !nev_lookup(id, "", hints[:]).done, "Stopping must not fail a card.")
	}
	testing.expect(t, stalled_relays_wait(&stalled, NEV_UNTRUSTED_LANES + NEV_LANES))
	started = time.tick_now()
	nev_stop()
	testing.expect(t, time.tick_since(started) < time.Second, "Stopping must not wait for relays.")

	if wake, dial_err := net.dial_tcp(endpoint); dial_err == nil {net.close(wake)}
	thread.join(stalled.worker)
	thread.destroy(stalled.worker)
	testing.expect_value(t, len(stalled.clients), NEV_UNTRUSTED_LANES + NEV_LANES)
	for client in stalled.clients {net.close(client)}
	net.close(stalled.listener)
	relay_fixture_stop(&good)
}

foreign _ {
	fcntl :: proc "c" (fd: posix.FD, command: c.int, #c_vararg args: ..any) -> c.int ---
	gettid :: proc "c" () -> c.int ---
}

@(test)
nostr_stop_during_cache_read :: proc(t: ^testing.T) {
	if !test_isolated(available = ODIN_OS == .Linux) {return}
	F_SETSIG, F_SETOWN_EX, F_SETLEASE :: 10, 15, 1024
	F_OWNER_TID :: 0
	context.allocator = runtime.default_context().allocator
	testing.set_fail_timeout(t, 20 * time.Second)
	home, home_err := os.make_directory_temp("", "wn-nostr-stop-*", context.allocator)
	if !testing.expect(t, home_err == nil) {return}
	old_home, old_ui := data_home, g_ui
	ui: Ui_State
	data_home, g_ui = home, &ui
	defer {os.remove_all(home); data_home, g_ui = old_home, old_ui; delete(home)}
	os.make_directory(fmt.tprintf("%s/events", home))
	held, raced := strings.repeat("a", 64), strings.repeat("b", 64)
	path := strings.clone_to_cstring(nev_cache_path(held))
	testing.expect(t, os.write_entire_file(string(path), "{}") == nil)

	stalled: Stalled_Relays
	err: net.Network_Error
	stalled.listener, err = net.listen_tcp({net.IP4_Loopback, 0})
	if !testing.expect(t, err == nil) {return}
	endpoint, _ := net.bound_endpoint(stalled.listener)
	stalled.worker = thread.create_and_start_with_poly_data(&stalled, stalled_relays_worker)
	nev_lookup(raced, "", {fmt.tprintf("ws://127.0.0.1:%d", endpoint.port)})
	if !testing.expect(t, stalled_relays_wait(&stalled, 1)) {return}
	sync.lock(&nev_mutex)
	lane := pop(&nev_threads)
	sync.unlock(&nev_mutex)

	signals: posix.sigset_t
	posix.sigemptyset(&signals)
	posix.sigaddset(&signals, .SIGUSR1)
	posix.pthread_sigmask(.BLOCK, &signals, nil)
	lease := posix.open(path, {.RDWR})
	owner := [2]c.int{F_OWNER_TID, gettid()}
	fcntl(lease, F_SETSIG, c.int(posix.Signal.SIGUSR1))
	fcntl(lease, F_SETOWN_EX, &owner)
	if !testing.expect_value(t, fcntl(lease, F_SETLEASE, c.int(posix.Lock_Type.WRLCK)), 0) {return}
	nev_lookup(held, "")
	received: posix.Signal
	posix.sigwait(&signals, &received)

	stopper := thread.create_and_start(nev_stop)
	thread.join(lane)
	thread.destroy(lane)
	sync.lock(&nev_mutex)
	pinned := false
	for job in nev_jobs {if job.id == held {pinned = true}}
	sync.unlock(&nev_mutex)
	testing.expect(t, pinned, "A job must outlive the cache read that is using it.")

	started := time.tick_now()
	posix.close(lease)
	thread.join(stopper)
	thread.destroy(stopper)
	testing.expect(t, time.tick_since(started) < time.Second)
	testing.expect_value(t, len(nev_threads) + len(nev_jobs) + nev_lanes + nev_untrusted_lanes, 0)
	drain_nev()
	for id in ([]string{held, raced}) {
		testing.expect(t, nev_cards[id].done && nev_cards[id].asked == NEV_ASK_AGAIN)
	}

	if wake, dial_err := net.dial_tcp(endpoint); dial_err == nil {net.close(wake)}
	thread.join(stalled.worker)
	thread.destroy(stalled.worker)
	for client in stalled.clients {net.close(client)}
	net.close(stalled.listener)
}

@(test)
nostr_cache_path_not_a_file :: proc(t: ^testing.T) {
	if !test_isolated(available = ODIN_OS != .Windows) {return}
	context.allocator = runtime.default_context().allocator
	testing.set_fail_timeout(t, 10 * time.Second)
	home, home_err := os.make_directory_temp("", "wn-nostr-fifo-*", context.allocator)
	if !testing.expect(t, home_err == nil) {return}
	old_home := data_home
	data_home = home
	defer {os.remove_all(home); data_home = old_home; delete(home)}
	os.make_directory(fmt.tprintf("%s/events", home))
	id := strings.repeat("c", 64)
	path := strings.clone_to_cstring(nev_cache_path(id))
	testing.expect(t, posix.mkfifo(path, {.IRUSR, .IWUSR}) == .OK)
	nev_lookup(id, "")
	nev_join()
	drain_nev()
	testing.expect(t, nev_cards[id].done)
}
