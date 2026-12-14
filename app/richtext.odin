package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

is_emoji_rune :: proc(r: rune) -> bool {
	switch {
	case r >= 0x1F000 && r <= 0x1FAFF:
		return true
	case r >= 0x2600 && r <= 0x27BF:
		return true
	case r == 0x2764 || r == 0x2B50 || r == 0x203C || r == 0x2049 || (r >= 0x2B00 && r <= 0x2BFF):
		return true
	}
	return false
}

// One inline text/emoji/mention segment of a body line. A mention seg
// keeps the raw token in text (composer lines render it literally) and
// the resolved pubkey in hex (body lines render the chip).
Inline_Seg :: struct {
	text:    string,
	fonts:   string,
	tex:     ^rl.Texture2D,
	hex:     string, // mentioned account, "" = not a mention
	url:     string, // "" = not a link
	policy:  Link_Policy,
	preview: bool,
	bad_ref: bool,
	evid:    string, // nevent/note event id hex, "" = not one (nevent.odin)
	hints:   []string, // the nevent's relay hints
	fx:      u8, // glyph-effect bits from {name} markup (effects.odin)
	stamp:   ^Md_Timestamp,
	place:   Link_Place, // where the url sits on its source line
}

@(private)
Inline_Link :: struct {
	start, end: int,
	url:        string,
	policy:     Link_Policy,
	stamp:      ^Md_Timestamp, // borrowed source timestamp for this render
	place:      Link_Place,
}

@(private)
link_preview_allowed :: proc(url: string, policy: Link_Policy) -> bool {
	return url != "" && !policy.in_app && policy.confirm_site == ""
}

@(private)
link_nostr_preview :: proc(url: string, policy: Link_Policy) -> (ref: Nostr_Ref) {
	if !link_preview_allowed(url, policy) {return}
	if end, decoded := nostr_at(url, 0); end == len(url) {return decoded}
	return
}

@(private)
LINK_INSET :: 2

// Where a link sits on its source line. Alone, nothing but spaces
// share the line, and a GitHub link becomes a card of its own row;
// Inline, it is part of a sentence and stays a chip in the text flow.
@(private)
Link_Place :: enum u8 {
	Inline,
	Alone,
}

@(private)
link_place :: proc(text: string, at, end: int) -> Link_Place {
	line_start := strings.last_index_byte(text[:at], '\n') + 1
	line_end := len(text)
	if nl := strings.index_byte(text[end:], '\n'); nl >= 0 {line_end = end + nl}
	if strings.trim_space(text[line_start:at]) != "" {return .Inline}
	if strings.trim_space(text[end:line_end]) != "" {return .Inline}
	return .Alone
}

// Split text into text runs and emoji clusters (VS16/ZWJ ride along;
// a cluster the sheet misses falls back per rune, then raw text).
inline_segs :: proc(
	text: string,
	fonts: string = "",
	links: []Inline_Link = nil,
	offset: int = 0,
) -> [dynamic]Inline_Seg {
	segs := make([dynamic]Inline_Seg, context.temp_allocator)
	plain_start := 0
	i := 0
	link_index := 0
	for i < len(text) {
		for link_index < len(links) && links[link_index].end <= offset + i {link_index += 1}
		if link_index < len(links) && links[link_index].start <= offset + i {
			link := links[link_index]
			end := min(len(text), link.end - offset)
			if i > plain_start {
				append(
					&segs,
					Inline_Seg {
						text = text[plain_start:i],
						fonts = text_fonts(fonts, plain_start, i),
					},
				)
			}
			seg := Inline_Seg {
				text    = text[i:end],
				url     = link.url,
				policy  = link.policy,
				preview = link.start ==
					offset +
						i && link.end == offset + end && link_preview_allowed(link.url, link.policy),
				fonts   = text_fonts(fonts, i, end),
				stamp   = link.stamp,
				place   = link.place,
			}
			if seg.preview {
				ref := link_nostr_preview(seg.url, seg.policy)
				if ref.kind == .Profile {
					seg.hex, seg.url, seg.preview = ref.key, "", false
				} else if ref.kind == .Event || ref.kind == .Address {
					seg.evid, seg.hints = ref.key, ref.relays
				}
			}
			append(&segs, seg)
			i, plain_start = end, end
			continue
		}
		if text_literal(fonts, i) {i += 1; continue}
		limit :=
			link_index < len(links) ? min(len(text), links[link_index].start - offset) : len(text)
		if end, ref := nostr_at(text[:limit], i); ref.kind != .None {
			if i >
			   plain_start {append(&segs, Inline_Seg{text = text[plain_start:i], fonts = text_fonts(fonts, plain_start, i)})}
			seg := Inline_Seg {
				text    = text[i:end],
				fonts   = text_fonts(fonts, i, end),
				bad_ref = ref.kind == .Invalid,
			}
			if ref.kind == .Profile {seg.hex = ref.key}
			if ref.kind == .Event ||
			   ref.kind == .Address {seg.evid, seg.hints = ref.key, ref.relays}
			append(&segs, seg)
			i, plain_start = end, end
			continue
		}
		r, w := utf8.decode_rune_in_string(text[i:])
		if r == 'm' || r == 'M' {
			// marmot://profile deep link becomes one mention chip too;
			// clicking it opens the profile like a mention.
			if end, hx, ok := marmot_link_at(text[:limit], i); ok {
				if i > plain_start {
					append(
						&segs,
						Inline_Seg {
							text = text[plain_start:i],
							fonts = text_fonts(fonts, plain_start, i),
						},
					)
				}
				append(
					&segs,
					Inline_Seg{text = text[i:end], hex = hx, fonts = text_fonts(fonts, i, end)},
				)
				i = end
				plain_start = end
				continue
			}
		}
		if r == '{' {
			// {name}…{/name} glyph effects: the inner text parses on its
			// own and every seg it yields carries this bit, so nesting
			// ORs the bits together.
			if bit, after, ok := fx_open_at(text, i); ok {
				inner_end, next := fx_close(text, after, bit)
				if i > plain_start {
					append(
						&segs,
						Inline_Seg {
							text = text[plain_start:i],
							fonts = text_fonts(fonts, plain_start, i),
						},
					)
				}
				for seg in inline_segs(text[after:inner_end], text_fonts(fonts, after, inner_end), links[link_index:], offset + after) {
					tagged := seg
					tagged.fx |= bit
					// Motion acts per glyph, so a moving text seg splits
					// into letters. A very long run stays whole: the
					// per-letter ids would collide.
					plain :=
						!tagged.bad_ref &&
						tagged.tex == nil &&
						len(tagged.hex) == 0 &&
						len(tagged.url) == 0 &&
						len(tagged.evid) == 0
					if tagged.fx & FX_MOTION == 0 || !plain || len(tagged.text) > FX_LETTERS_MAX {
						append(&segs, tagged)
						continue
					}
					for at := 0; at < len(tagged.text); {
						_, w := utf8.decode_rune_in_string(tagged.text[at:])
						letter := tagged
						letter.text = tagged.text[at:at + w]
						letter.fonts = text_fonts(tagged.fonts, at, at + w)
						append(&segs, letter)
						at += w
					}
				}
				i = next
				plain_start = next
				continue
			}
		}
		if r == 'h' {
			// http(s) URL becomes its own seg; bodies draw it as a link
			// that routes through the external-link guard.
			if end, link, ok := url_at(text[:limit], i); ok {
				if i > plain_start {
					append(
						&segs,
						Inline_Seg {
							text = text[plain_start:i],
							fonts = text_fonts(fonts, plain_start, i),
						},
					)
				}
				append(
					&segs,
					Inline_Seg{text = link, url = link, fonts = text_fonts(fonts, i, end)},
				)
				i = end
				plain_start = end
				continue
			}
		}
		next := i + w
		tex: ^rl.Texture2D
		switch {
		case r == ':':
			if end, custom := shortcode_at(text[:limit], i); custom != nil {
				next, tex = end, custom
			}
		case is_emoji_rune(r) || (r >= '0' && r <= '9') || r == '#' || r == '*':
			it := utf8.decode_grapheme_iterator_make(text[i:])
			cluster, _, _ := rl.grapheme_iterate(&it)
			next, tex = i + len(cluster), text_emoji(cluster)
		}
		if tex == nil {i = next; continue}
		if i > plain_start {
			append(
				&segs,
				Inline_Seg{text = text[plain_start:i], fonts = text_fonts(fonts, plain_start, i)},
			)
		}
		append(&segs, Inline_Seg{tex = tex})
		i, plain_start = next, next
	}
	if plain_start < len(text) {
		append(
			&segs,
			Inline_Seg {
				text = text[plain_start:],
				fonts = text_fonts(fonts, plain_start, len(text)),
			},
		)
	}
	return segs
}

@(private)
link_cards_enabled :: proc() -> bool {
	return gh_cards_on && (g_ui == nil || g_ui.prefs.link_previews)
}

@(private = "file")
body_wrap_mode :: proc() -> Wrap_Mode {
	if !link_cards_enabled() {
		return .Text
	}
	return nev_depth > 0 ? .Links : .Cards
}

// A URL drawn as a card of its own row rather than as a link run. A
// GitHub link is one only when it is alone on its line.
@(private)
link_card :: proc(url: string, place: Link_Place) -> bool {
	if web_viewer != "" && youtube_id(url) != "" {return true}
	_, gh := gh_ref(url)
	_, geo := geo_ref(url)
	_, call := call_link(url)
	return (gh && place == .Alone) || geo || call || hn_ref(url) != "" || nev_image_url(url)
}

// Keep the original clickable link in every state, including loading and failure.
@(private)
image_link :: proc(id: u32, url: string, size: u16, width: f32) {
	cards := gh_cards_on
	gh_cards_on = false
	defer {gh_cards_on = cards}
	inner_w := max(1, width - 20)
	if tex := nev_img(url); tex != nil && tex.width > 0 && tex.height > 0 {
		inner_w = min(inner_w, 200 * f32(tex.width) / f32(tex.height))
	}
	if nendo.box(nendo.id("ImageLink", id))(
	{
		direction = .Column,
		gap = 8,
		padding = nendo.pad(10),
		width = nendo.fixed(inner_w + 20),
		color = PLATE,
		radius = rr(10),
		border = {color = CARD_BORDER, width = bw()},
	},
	) {
		// The picture opens the lightbox; the URL goes through the link guard.
		nev_card_image(id, url, inner_w)
		if nendo.pointer_over(nendo.id("NevImage", id)) {
			img_link_hover = url
			img_link_cells = nil
			cursor_raise(.Pointer)
		}
		if nendo.box(nendo.id("ImageLinkUrl", id))(
		{border = {color = ACCENT, width = {bottom = 1}}},
		) {
			// Plain, single line: body_text would turn an npub inside the host into a mention chip.
			nendo.text(
				text_ellipsis(url, inner_w, FONT_BODY, size),
				{font = FONT_BODY, size = size, color = ACCENT, wrap = .None},
			)
			if hovered() {link_hover = url}
		}
	}
}

@(private)
search_text_match :: proc(text, query: string, at: int) -> (start, end: int) {
	for _, i in text[at:] {
		pos := at + i
		matched := true
		for wanted in query {
			if pos >= len(text) {matched = false; break}
			r, size := utf8.decode_rune_in_string(text[pos:])
			if unicode.to_lower(r) != unicode.to_lower(wanted) {matched = false; break}
			pos += size
		}
		if matched {return at + i, pos}
	}
	return -1, -1
}

// Pre-wrapped message spans can split around a match without changing
// their line breaks. The accent fill also works in monochrome themes.
@(private)
search_text :: proc(text, fonts: string, size: u16, color: nendo.Color) -> bool {
	if g_ui == nil || !g_ui.search_open || timeline_job == nil {return false}
	query := string(timeline_job.search)
	if query == "" {return false}
	start, end := search_text_match(text, query, 0)
	if start < 0 {return false}
	if nendo.box()({align = {y = .Center}}) {
		at := 0
		for start >= 0 {
			if start > at {
				styled_text(text[at:start], text_fonts(fonts, at, start), size, color)
			}
			if nendo.box()({color = ACCENT}) {
				styled_text(text[start:end], text_fonts(fonts, start, end), size, ink_on(ACCENT))
			}
			at = end
			start, end = search_text_match(text, query, at)
		}
		if at < len(text) {
			styled_text(text[at:], text_fonts(fonts, at, len(text)), size, color)
		}
	}
	return true
}

// Emit segments inline into the current parent element. Mention segs
// always draw as name plates; chips (bodies) also draws cards and
// links, and makes the plates clickable. Composer lines keep other
// tokens raw, and step over a plate whole (compose_atom).
render_segs :: proc(
	id: u32,
	segs: []Inline_Seg,
	font_size: u16,
	color: nendo.Color,
	tile_px: f32,
	chips := false,
) {
	for seg, k in segs {
		card := chips && link_cards_enabled() && seg.preview
		// Android's "Location: " caption; the location card says it.
		if chips &&
		   link_cards_enabled() &&
		   k + 1 < len(segs) &&
		   strings.trim_space(seg.text) == GEO_CAPTION {
			next := segs[k + 1]
			if next.preview {
				if _, geo := geo_ref(next.url); geo {continue}
			}
		}
		if seg.tex != nil {
			w, ratio := emoji_tile_w(seg.tex, tile_px)
			if nendo.box(nendo.id("SegEmoji", id * 128 + u32(k)))(
			{width = nendo.fixed(w), aspect = ratio, image = seg.tex},
			) {}
		} else if card && nev_image_url(seg.url) {
			image_link(id * 128 + u32(k), seg.url, font_size, max(1, att_w() - 24))
		} else if video := card && web_viewer != "" ? youtube_id(seg.url) : ""; video != "" {
			youtube_card(id * 128 + u32(k), seg.url, video)
		} else if ref, is_gh := gh_ref(seg.url); card && is_gh {
			// A GitHub PR or issue link replaces the URL run: a card
			// when it is alone on its line, a chip inside a sentence.
			if seg.place == .Alone {
				gh_card(id * 128 + u32(k), ref)
			} else {
				gh_chip(id * 128 + u32(k), ref, font_size)
			}
		} else if key := hn_ref(seg.url); card && key != "" {
			hn_card(id * 128 + u32(k), key, seg.url)
		} else if link, geo := geo_ref(seg.url); card && geo {
			geo_card(id * 128 + u32(k), seg.url, link)
		} else if call, is_call := call_link(seg.url); card && is_call {
			call_card(id * 128 + u32(k), seg.url, call)
		} else if chips && link_cards_enabled() && len(seg.evid) > 0 {
			// A referenced Nostr event is drawn as its own card, in
			// place of the token.
			nev_card(
				id * 128 + u32(k),
				seg.evid,
				strings.trim_prefix(seg.text, "nostr:"),
				seg.hints,
			)
		} else if chips && seg.bad_ref {
			nendo.text(
				tr("Invalid Nostr reference"),
				{font = FONT_BODY, size = font_size, color = DANGER, wrap = .None},
			)
		} else if chips && len(seg.url) > 0 {
			// Links only in bodies: composer lines keep the raw text so
			// caret hit-mapping stays byte-accurate.
			// A bare room link on an unknown host may be Jitsi; once the
			// host answers, the next frame draws it as a call card.
			if card {jitsi_probe(seg.url)}
			if nendo.box(nendo.id("SegLink", id * 128 + u32(k)))(
			{
				padding = {left = LINK_INSET, right = LINK_INSET},
				color = hovered() ? HOVER : {},
				radius = rr(4),
				border = {color = ACCENT, width = {bottom = 1}},
			},
			) {
				if hovered() {
					link_hover = seg.url
					link_hover_policy = {seg.url, seg.policy}
					if seg.stamp != nil {timestamp_tooltip(seg.stamp)} else {tooltip(seg.url)}
				}
				if !search_text(seg.text, seg.fonts, font_size, ACCENT) {
					styled_text(seg.text, seg.fonts, font_size, ACCENT)
				}
			}
		} else if seg.stamp != nil {
			if nendo.box(nendo.id("SegTimestamp", id * 128 + u32(k)))({}) {
				if hovered() {timestamp_tooltip(seg.stamp)}
				styled_text(seg.text, seg.fonts, font_size, color)
			}
		} else if len(seg.hex) > 0 {
			// Chip filled with the exact accent and inked black or white,
			// whichever contrasts more, so it reads on every accent slot
			// of every pack. A mention of me gets a TEXT border, which
			// stands apart from both the fill and the page. Click opens
			// the profile in bodies; in the composer it places the caret.
			me := g_ui != nil && seg.hex == g_ui.account_ref
			if nendo.box(nendo.id("SegMention", id * 128 + u32(k)))(
			{
				padding = {left = MENTION_PAD_X, right = MENTION_PAD_X, top = 1, bottom = 1},
				gap = 2,
				align = {y = .Center},
				color = ACCENT,
				radius = rr(7),
				border = me ? nendo.Border{color = TEXT, width = bw()} : {},
			},
			) {
				over := chips && hovered()
				if over {
					mention_hover = seg.hex
				}
				label := mention_label(seg.hex)
				photo: ^rl.Texture2D
				if g_ui != nil && g_ui.prefs.link_previews {
					photo = person_picture(seg.hex, profile_info(g_client, seg.hex).pic_url)
				}
				peephole_avatar(
					"MentionAvatar",
					id * 128 + u32(k),
					seg.hex,
					label,
					f32(font_size),
					photo,
					over ? .Open : .Closed,
				)
				nendo.text(
					fmt.tprintf("@%s", label),
					{
						font = FONT_TITLE,
						size = font_size,
						color = ink_on(ACCENT),
						user_data = rawptr(
							uintptr(
								len(seg.fonts) > 0 ? seg.fonts[0] & (TEXT_ADDED | TEXT_REMOVED) : 0,
							),
						),
					},
				)
			}
		} else if seg.fx != 0 {
			anim_moving += 1
			// The glyph sits in a fixed cell sized to its own text plus
			// the motion budget, and moves by padding inside it: motion
			// never disturbs the line's spacing, and (unlike the
			// floating cell this used to use) it stays inside the
			// timeline's scroll clip instead of painting over the header.
			dx, dy, size_mul, alpha_mul := fx_transform(seg.fx, k, rl.GetTime())
			size := u16(max(f32(font_size) * size_mul, 6))
			tint := color
			tint.a *= alpha_mul
			cell := rl.MeasureTextLine(FONT_BODY, size, seg.text, 0).x
			if nendo.box(nendo.id("SegFx", id * 128 + u32(k)))(
			{
				width = nendo.fixed(cell + 2 * FX_AMP),
				height = nendo.fixed(f32(size) + 2 + 2 * FX_AMP),
				padding = {
					left = u16(FX_AMP + clamp(dx, -FX_AMP, FX_AMP)),
					top = u16(FX_AMP + clamp(dy, -FX_AMP, FX_AMP)),
				},
			},
			) {
				styled_text(seg.text, seg.fonts, size, tint)
			}
		} else {
			if chips {
				if search_text(seg.text, seg.fonts, font_size, color) {continue}
			}
			if len(seg.fonts) > 0 {
				styled_text(seg.text, seg.fonts, font_size, color)
			} else {
				nendo.text(
					seg.text,
					{
						font = FONT_BODY,
						size = font_size,
						color = color,
						wrap = chips ? .Words : .None,
					},
				)
			}
		}
	}
}

// Wrap to the resolved text viewport, including the current pane and zoom.
compose_wrap_w :: proc() -> f32 {
	box := nendo.element(nendo.id("ComposeClip"))
	if box.found && box.rect.width > CARET_W {return box.rect.width - CARET_W}
	width := g_ui != nil ? page_w(g_ui) - 64 - CARET_W : 480
	if g_ui != nil && g_ui.prefs.centered_chat {
		width = min(width, CHAT_WIDTH_MAX - 64 - CARET_W)
	}
	return max(width, 1)
}

@(private)
compose_cache: struct {
	text:         string,
	width, scale: f32,
	lines:        [dynamic][2]int,
	mode:         Wrap_Mode,
}

@(private)
compose_cache_forget :: proc() {
	allocator := runtime.default_context().allocator
	if compose_cache.mode == .Plain {mem.zero_slice(transmute([]u8)compose_cache.text)}
	delete(compose_cache.text, allocator)
	delete(compose_cache.lines)
	compose_cache = {}
}

// Byte ranges of the composer's visual lines: each physical '\n' line
// greedily wrapped to the pill's text width. Spaces stay in the ranges
// so every byte keeps exactly one row and caret
// hit-mapping stays byte-accurate.
compose_lines :: proc(text: string, width: f32 = 0, mode: Wrap_Mode = .Compose) -> [][2]int {
	// Only the wrap cache uses the process heap. Mention lookups inherit the
	// caller's allocator so queued profile IDs stay owned by the UI heap.
	allocator := runtime.default_context().allocator
	compose_cache.lines.allocator = allocator
	width := width > 0 ? width : compose_wrap_w()
	keep := 0
	start := 0
	if compose_cache.width == width &&
	   compose_cache.scale == UI_SCALE &&
	   compose_cache.mode == mode &&
	   len(compose_cache.lines) > 0 {
		if compose_cache.text == text {return compose_cache.lines[:]}
		prefix := 0
		for prefix < min(len(text), len(compose_cache.text)) &&
		    text[prefix] == compose_cache.text[prefix] {prefix += 1}
		// Rewrap the preceding line too: deleting a space may pull the
		// next word back onto it. Unchanged prefixes retain their breaks.
		for line, i in compose_cache.lines {
			if line[1] >= prefix {keep = max(i - 1, 0); break}
		}
		start = compose_cache.lines[keep][0]
	}
	resize(&compose_cache.lines, keep)
	for {
		end := len(text)
		if nl := strings.index_byte(text[start:], '\n'); nl >= 0 {
			end = start + nl
		}
		at := start
		for {
			cut := wrap_break(text, at, end, width, BODY_FS, mode)
			append(&compose_cache.lines, [2]int{at, cut})
			if cut >= end {
				break
			}
			at = cut
		}
		if end == len(text) {
			break
		}
		start = end + 1
	}
	if compose_cache.mode == .Plain {mem.zero_slice(transmute([]u8)compose_cache.text)}
	delete(compose_cache.text, allocator)
	compose_cache.text = strings.clone(text, allocator)
	compose_cache.width, compose_cache.scale, compose_cache.mode = width, UI_SCALE, mode
	return compose_cache.lines[:]
}

@(private = "file")
compose_span :: proc(id: u32, text: string, ink: nendo.Color, mode: Wrap_Mode) {
	if mode == .Plain {
		nendo.text(text, {font = FONT_BODY, size = BODY_FS, color = ink, wrap = .None})
		return
	}
	render_segs(id, inline_segs(text)[:], BODY_FS, ink, 18)
}

// One physical composer line [ls, le): up to three spans split at the
// selection [lo, hi) (middle span highlighted), the caret at the
// selection head, the IME preedit riding at the caret.
compose_line :: proc(i: u32, text: string, ls, le, lo, hi, head: int, mode: Wrap_Mode = .Compose) {
	if nendo.box(nendo.id("ComposeLine", i))(
	{height = nendo.fit(min = 20), align = {y = .Center}},
	) {
		a := clamp(lo, ls, le)
		b := clamp(hi, ls, le)
		at_caret :: proc(head, pos, ls, le: int) -> bool {
			return head == pos && head >= ls && head <= le
		}

		if a > ls {
			compose_span(0xE00 + i * 8, text[ls:a], TEXT, mode)
		}
		if at_caret(head, a, ls, le) {
			if preedit := rl.Preedit(); len(preedit) > 0 {
				nendo.text(preedit, {font = FONT_BODY, size = BODY_FS, color = ACCENT})
			}
			caret()
		}
		if b > a {
			if nendo.box(nendo.id("ComposeSel", i))(
			{color = ACCENT, gap = 1, align = {y = .Center}},
			) {
				compose_span(0xE00 + i * 8 + 2, text[a:b], ON_ACCENT, mode)
			}
			if at_caret(head, b, ls, le) && head > a {
				caret()
			}
		}
		if b < le {
			compose_span(0xE00 + i * 8 + 4, text[b:le], TEXT, mode)
		}
	}
}

// Render a pre-wrapped line with the body's measured emoji tile size.
// `sel` is the selected byte range inside this line ({-1,-1} = none,
// bodysel.odin), drawn as a highlighted middle span like the composer.
// `boxed` wraps the line in an element hit-testing can measure; the
// caller sets it for pre-wrapped (selectable) bodies only, because an
// element around a plain Text would take nendo's own wrapping away.
body_line :: proc(
	id: u32,
	text: string,
	font_size: u16,
	color: nendo.Color,
	sel := [2]int{-1, -1},
	boxed := false,
	tile_px: f32 = 0,
	fonts: string = "",
	links: []Inline_Link = nil,
	offset: int = 0,
) {
	tile_px := tile_px > 0 ? tile_px : body_tile_size(text, font_size)
	if text == "" {
		if nendo.box(nendo.id("BodyLine", id))({height = nendo.fixed(f32(font_size))}) {}
		return
	}
	sel := sel
	if sel[0] >= 0 {
		// A selection through a card token would split it into
		// text runs and lose the card, so a line holding one draws
		// unselected; the copy still carries the token.
		for seg in inline_segs(text, fonts, links, offset) {
			if link_cards_enabled() &&
			   (len(seg.evid) > 0 || (seg.preview && link_card(seg.url, seg.place))) {
				sel = {-1, -1}
				break
			}
		}
	}
	if sel[0] >= 0 {
		if nendo.box(nendo.id("BodyLine", id))({gap = 2, align = {y = .Center}}) {
			if sel[0] > 0 {
				render_segs(
					id * 4,
					inline_segs(text[:sel[0]], text_fonts(fonts, 0, sel[0]), links, offset)[:],
					font_size,
					color,
					tile_px,
					true,
				)
			}
			if nendo.box(nendo.id("BodySel", id))(
			{gap = 2, align = {y = .Center}, color = ACCENT},
			) {
				// chips inside the highlight too: a link that turned
				// into a card must not fall back to its URL the moment
				// a selection covers it.
				render_segs(
					id * 4 + 1,
					inline_segs(
						text[sel[0]:sel[1]],
						text_fonts(fonts, sel[0], sel[1]),
						links,
						offset + sel[0],
					)[:],
					font_size,
					ON_ACCENT,
					tile_px,
					true,
				)
			}
			if sel[1] < len(text) {
				render_segs(
					id * 4 + 2,
					inline_segs(
						text[sel[1]:],
						text_fonts(fonts, sel[1], len(text)),
						links,
						offset + sel[1],
					)[:],
					font_size,
					color,
					tile_px,
					true,
				)
			}
		}
		return
	}

	segs := inline_segs(text, fonts, links, offset)
	if len(fonts) == 0 &&
	   len(segs) == 1 &&
	   segs[0].tex == nil &&
	   len(segs[0].hex) == 0 &&
	   len(segs[0].url) == 0 &&
	   !segs[0].bad_ref &&
	   len(segs[0].evid) == 0 &&
	   len(segs[0].text) == len(text) {
		// No emoji or mention at all: plain Text keeps nendo's wrapping.
		if !boxed {
			nendo.text(text, {font = FONT_BODY, size = font_size, color = color})
			return
		}
		if nendo.box(nendo.id("BodyLine", id))({align = {y = .Center}}) {
			if !search_text(text, fonts, font_size, color) {
				nendo.text(text, {font = FONT_BODY, size = font_size, color = color})
			}
		}
		return
	}

	if nendo.box(nendo.id("BodyLine", id))({gap = 2, align = {y = .Center}}) {
		render_segs(id, segs[:], font_size, color, tile_px, true)
	}
}

// Multi-line wrapper: one body_line per physical line.
// Markdown block list, shared by message bodies, .md/.txt tiles, and

// Content-sized columns share the available width and retain source alignment.
MD_TABLE_COL_MAX :: 140
MD_TABLE_PAD :: 7

// Source of the code plate whose copy button is under the pointer this
// frame, rebound every build; the click copies it after layout.
md_code_hover: string

@(private)
md_hover :: proc(depth: u16, rest: nendo.Color = {}) -> nendo.Color {
	if !nendo.hovered() {return rest}
	// Composite once so translucent theme colors cannot stack into a bright wash.
	base := mix_color(CARD, HOVER, HOVER.a / 255)
	shade := mix_color(base, TEXT, 0.06 * f32(depth) / (f32(depth) + 2))
	shade.a = 255
	return shade
}

md_table :: proc(
	id: u32,
	cells: [][]string,
	cell_fonts: [][]string = nil,
	alignments: []marmot.Markdown_Alignment = nil,
	width: f32 = 480,
	depth: u16 = 0,
	cell_links: [][][dynamic]Inline_Link = nil,
	ink: nendo.Color = {},
) {
	if len(cells) == 0 {
		return
	}
	cols := 0
	for row in cells {
		cols = max(cols, len(row))
	}
	if cols == 0 {
		return
	}

	widths := make([]f32, cols, context.temp_allocator)
	for row, r in cells {
		for cell, c in row {
			fonts := r < len(cell_fonts) && c < len(cell_fonts[r]) ? cell_fonts[r][c] : ""
			width: f32
			it := utf8.decode_grapheme_iterator_make(cell)
			for cluster, g in rl.grapheme_iterate(&it) {width += rl.MeasureTextLine(len(fonts) > 0 ? text_font(fonts, g.byte_index) : (r == 0 ? FONT_TITLE : FONT_BODY), 13, cluster, 0).x}
			widths[c] = max(widths[c], width)
		}
	}
	total: f32
	for &w in widths {
		w = min(min(w, MD_TABLE_COL_MAX) + MD_TABLE_PAD * 2, width / f32(cols))
		total += w
	}
	for &w in widths {
		w *= width / total
	}

	if nendo.box(nendo.id("MsgTable", id))(
	{
		direction = .Column,
		color = md_hover(depth),
		border = {color = FIELD_BORDER, width = bw()},
		radius = rr(4),
	},
	) {
		for row, r in cells {
			if nendo.box(nendo.id("MsgTableRow", id + u32(r) * 64))(
			{color = md_hover(depth + 1, r == 0 ? PLATE : {})},
			) {
				row_fill := md_hover(depth + 1, r == 0 ? PLATE : {})
				for c in 0 ..< cols {
					text := c < len(row) ? row[c] : ""
					pad := u16(min(f32(MD_TABLE_PAD), widths[c] / 4))
					align := c < len(alignments) ? alignments[c] : marmot.Markdown_Alignment.None
					inner_w := max(f32(1), widths[c] - f32(pad) * 2)
					if nendo.box(nendo.id("MsgTableCell", id + u32(r) * 64 + u32(c)))(
					{
						direction = .Column,
						width = nendo.fixed(widths[c]),
						height = nendo.grow(),
						padding = nendo.pad(pad),
						color = md_hover(depth + 2),
						border = {
							color = FIELD_BORDER,
							width = {0, c < cols - 1 ? 1 : 0, 0, r < len(cells) - 1 ? 1 : 0, 0},
						},
					},
					) {
						color := ink.a == 0 ? TEXT : ink
						if ink.a != 0 {
							fill := md_hover(depth + 2, row_fill)
							if fill.a != 0 {
								color = readable_ink(
									ink,
									mix_color(CARD, fill, fill.a / 255),
									high_contrast_enabled(g_prefs) ? 7 : 4.5,
								)
							}
						}
						fonts :=
							r < len(cell_fonts) && c < len(cell_fonts[r]) ? cell_fonts[r][c] : ""
						if r == 0 && len(fonts) == 0 {
							font := [1]u8{FONT_TITLE}
							fonts = strings.repeat(
								string(font[:]),
								len(text),
								context.temp_allocator,
							)
						}
						links :=
							r < len(cell_links) && c < len(cell_links[r]) ? cell_links[r][c][:] : nil
						tile_px := body_tile_size(text, 13, fonts = fonts, links = links)
						mode := body_wrap_mode()
						runs := body_link_runs(text, fonts, links, 0, mode)
						labels := wrap_labels(text, runs, mode)
						first := 0
						for line in wrapped_lines(text, inner_w, 13, mode, fonts, tile_px, labels) {
							for first < len(runs) && runs[first].end <= line.start {first += 1}
							last := first
							for last < len(runs) && runs[last].start < line.end {last += 1}
							if nendo.box()(
							{
								width = nendo.fixed(inner_w),
								align = {
									x = align == .Right ? .Right : (align == .Center ? .Center : .Left),
								},
							},
							) {
								body_line(
									(id + u32(r) * 64 + u32(c)) * 128 + line.index,
									text[line.start:line.end],
									13,
									color,
									tile_px = tile_px,
									fonts = text_fonts(fonts, line.start, line.end),
									links = runs[first:last],
									offset = line.start,
								)
							}
						}
					}
				}
			}
		}
	}
}
// Borrow only an image-only suffix; prose, labels and literal code stay in the body.
@(private)
md_image_tail :: proc(blocks: []Md_Block_Ui) -> (first: int, cells: []Att_Slot) {
	first = len(blocks)
	out := make([dynamic]Att_Slot, context.temp_allocator)
	for i := len(blocks) - 1; i >= 0; i -= 1 {
		block := blocks[i]
		if block.kind != .Para && block.kind != .Image ||
		   block.quote_depth > 0 ||
		   block.indent > 0 {break}
		if block.kind == .Image {
			append(&out, Att_Slot{kind = .Image, key = block.text})
			first = i
			continue
		}
		images := nev_image_links(block.text, block.fonts, block.links[:])
		if len(images) == 0 {break}
		keep := len(out)
		end := len(block.text)
		for j := len(images) - 1; j >= 0; j -= 1 {
			image := images[j]
			if strings.trim_space(block.text[image.end:end]) != "" {break}
			append(&out, Att_Slot{kind = .Image, key = image.url})
			end = image.start
		}
		if len(out) - keep != len(images) || strings.trim_space(block.text[:end]) != "" {
			resize(&out, keep)
			break
		}
		first = i
	}
	if len(out) < 2 {return len(blocks), nil}
	for i := 0;
	    i < len(out) / 2;
	    i += 1 {out[i], out[len(out) - 1 - i] = out[len(out) - 1 - i], out[i]}
	return first, out[:]
}

// id_base namespaces the nendo ids per call site. wrap_w pre-wraps event cards;
// zero leaves wrapping to nendo or, when selectable, the timeline measure.
md_blocks :: proc(
	blocks: []Md_Block_Ui,
	id_base: u32,
	selectable := false,
	wrap_w: f32 = 0,
	max_lines: int = max(int),
	quote_level: u16 = 0,
	indent_base: u16 = 0,
	lines_used: ^int = nil,
	emoji := Emoji_Scale.Inline,
	ink: nendo.Color = {},
) -> bool {
	body_ink := ink.a == 0 ? TEXT : ink
	remaining := max_lines
	defer {if lines_used != nil {lines_used^ = max_lines - remaining}}
	tail := len(blocks)
	cells: []Att_Slot
	if link_cards_enabled() && quote_level == 0 {tail, cells = md_image_tail(blocks)}
	for j := 0; j < len(blocks); j += 1 {
		if remaining <= 0 {return true}
		block := blocks[j]
		block_id := id_base + u32(j) * 16
		gap_lines := int(block.blank_lines_before)
		if j == 0 && quote_level > 0 {gap_lines = 0}
		// Keep lists close to their introduction; preserve any extra blank lines.
		if block.kind == .List_Item {
			gap_lines = max(gap_lines - 1, 0)
		}
		if gap_lines > 0 {
			// Paragraph spacing is half a line and does not consume the text excerpt.
			gap := f32(gap_lines) * f32(BODY_FS) / 2
			if nendo.box(nendo.id("MdGap", block_id))({height = nendo.fixed(gap)}) {}
		}
		used := 1
		available := wrap_w > 0 ? wrap_w : body_wrap_w()
		if j == tail {
			image_album(block_id, {}, 0, cells, .Links, available)
			remaining -= 1
			break
		}
		indent := min(f32(max(int(block.indent) - int(indent_base), 0)), available / 2)
		depth := max(block.quote_depth, block.kind == .Quote ? u16(1) : 0)
		if depth > quote_level && available - indent > 24 {
			end := j + 1
			for end < len(blocks) {
				next := blocks[end]
				next_depth := max(next.quote_depth, next.kind == .Quote ? u16(1) : 0)
				if next_depth <= quote_level ||
				   next.quote_starts >= next_depth - quote_level {break}
				end += 1
			}
			cropped := false
			if nendo.box(nendo.id("MsgQuoteGroup", block_id * 128 + u32(quote_level)))(
			{
				width = nendo.fixed(available),
				padding = {left = u16(indent)},
				gap = 8,
				color = md_hover(quote_level + block.indent / 24),
				radius = rr(3),
			},
			) {
				if nendo.box(
					quote_level == 0 ? nendo.id("MsgQuoteBar", block_id) : nendo.id("MsgQuoteInner", block_id * 128 + u32(quote_level)),
				)(
				{
					width = nendo.fixed(3),
					height = nendo.grow(),
					color = mix_color(ACCENT, TEXT_DIM, min(f32(quote_level) * 0.3, 0.8)),
					radius = rr(2),
				},
				) {}
				if nendo.box()({direction = .Column, width = nendo.grow(), gap = 3}) {
					cropped = md_blocks(
						blocks[j:end],
						block_id,
						selectable,
						available - indent - 11,
						remaining,
						quote_level + 1,
						max(indent_base, block.indent),
						&used,
						ink = ink,
					)
				}
			}
			remaining -= used
			if cropped {return true}
			j = end - 1
			continue
		}
		width := max(f32(1), available - indent)
		if len(block.timestamps) >
		   0 {block = timestamp_block(block, time.time_to_unix(time.now()))}
		if nendo.box(nendo.id("MdBlock", block_id))(
		{direction = .Column, width = nendo.fixed(available), padding = {left = u16(indent)}},
		) {
			switch block.kind {
			case .Para, .Quote:
				used = body_text(
					block_id + 1,
					block.text,
					BODY_FS,
					block.kind == .Quote && ink.a == 0 ? TEXT_DIM : body_ink,
					selectable,
					width,
					remaining,
					block.fonts,
					// Jumbo only when this paragraph is the whole body.
					len(blocks) == 1 && block.kind == .Para ? emoji : .Inline,
					block.links[:],
				)
			case .Heading:
				size := u16(max(24 - block.level * 2, 15))
				marks := strings.repeat("#", clamp(block.level, 1, 6), context.temp_allocator)
				fonts := block.fonts
				font := [1]u8{FONT_TITLE}
				if len(fonts) ==
				   0 {fonts = strings.repeat(string(font[:]), len(block.text), context.temp_allocator)}
				if nendo.box(nendo.id("MdHeading", block_id))({width = nendo.grow()}) {
					show_marks := nendo.pointer_over(nendo.id("MdHeading", block_id))
					reveal := anim_to(
						nendo.id("MdHeadingMarks", block_id).id,
						show_marks ? 1 : 0,
						HOVER_RATE,
					)
					full_gutter := rl.MeasureTextLine(FONT_MONO, size, marks, 0).x + 6
					gutter := full_gutter * reveal
					if reveal > 0 {
						if nendo.box(nendo.id("MdHeadingMarks", block_id))(
						{
							width = nendo.fixed(gutter),
							height = nendo.fixed(f32(size)),
							align = {y = .Center},
							clip = {x = true, offset = {gutter - full_gutter, 0}},
						},
						) {nendo.text(marks, {font = FONT_MONO, size = size, color = fade(TEXT_LO, reveal), wrap = .None})}
					}
					if nendo.box(nendo.id("MdHeadingText", block_id))({direction = .Column}) {
						used = body_text(
							block_id + 1,
							block.text,
							size,
							body_ink,
							selectable,
							max(f32(1), width - gutter),
							remaining,
							fonts,
							links = block.links[:],
						)
					}
				}
			case .Math:
				// Typeset when Bragi accepts it, centered like display
				// math; otherwise fall through to the source on the plate.
				if tex := math_texture(block.text); tex != nil {
					if nendo.box(nendo.id("MsgMath", block_id))(
					{
						width = nendo.grow(),
						padding = nendo.pad(10),
						align = {x = .Center},
						color = CODE_PLATE,
						radius = rr(6),
						border = {color = FIELD_BORDER, width = {1, 1, 1, 1, 0}},
					},
					) {
						// Wider than the bubble: scale down rather than clip.
						w := min(f32(tex.width) / UI_SCALE, max(f32(1), width - 20))
						if nendo.box()(
						{
							width = nendo.fixed(w),
							aspect = f32(tex.width) / f32(tex.height),
							image = tex,
						},
						) {}
					}
					break
				}
				fallthrough
			case .Code:
				text := block.kind == .Math ? strings.trim_right(block.text, "\n") : block.text
				// Lines on the left, copy button in the top-right corner:
				//   +-----------------------------+
				//   | 1  fn main() {         [cp] |
				//   | 2      run()                |
				//   +-----------------------------+
				// The 7px rim plus the 3px line inset keeps text 10px from the
				// edge, and a one-line plate stays as tall as the 19px button.
				if nendo.box(nendo.id("MsgCode", block_id))(
				{
					width = nendo.grow(),
					padding = {left = 10, right = 7, top = 7, bottom = 7},
					gap = 6,
					color = CODE_PLATE,
					radius = rr(6),
					border = {color = FIELD_BORDER, width = {1, 1, 1, 1, 0}},
				},
				) {
					if nendo.box(nendo.id("MsgCodeLines", block_id))(
					{
						direction = .Column,
						width = nendo.grow(),
						padding = {top = 3, bottom = 3},
						gap = 3,
					},
					) {
						font := [1]u8{FONT_MONO | (block.kind == .Math ? TEXT_MATH : TEXT_CODE)}
						fonts := strings.repeat(string(font[:]), len(text), context.temp_allocator)
						gutter :=
							block.kind == .Code ? rl.MeasureTextLine(FONT_MONO, 11, fmt.tprintf("%d", strings.count(block.text, "\n") + 1), 0).x + 10 : 0
						// Plate rim (10 + 7), copy button (19) and its gap (6).
						lines := wrapped_lines(
							text,
							max(f32(1), width - 42 - gutter),
							13,
							fonts = fonts,
						)
						used = len(lines)
						number, scanned := 1, 0
						for line in lines[:min(used, remaining)] {
							for scanned < line.start {
								if block.text[scanned] == '\n' {number += 1}
								scanned += 1
							}
							if nendo.box()({height = nendo.fixed(13)}) {
								if block.kind == .Code {
									if nendo.box()(
									{
										width = nendo.fixed(gutter),
										padding = {right = 10},
										align = {x = .Right},
									},
									) {
										if line.start == 0 ||
										   block.text[line.start - 1] ==
											   '\n' {nendo.text(fmt.tprintf("%d", number), {font = FONT_MONO, size = 11, color = TEXT_LO})}
									}
								}
								md_code_text(
									block.text[line.start:line.end],
									text_fonts(block.code_kinds, line.start, line.end),
									13,
									text_fonts(block.fonts, line.start, line.end),
								)
							}
						}
					}
					if nendo.box(nendo.id("MsgCodeCopy", block_id))(
					{
						width = nendo.fixed(19),
						height = nendo.fixed(19),
						align = {x = .Center, y = .Center},
						color = hovered() ? HOVER : {},
						radius = rr(4),
					},
					) {
						copy_color := TEXT_LO
						if hovered() {
							md_code_hover = text
							copy_color = TEXT
							tooltip(tr("Copy"))
						}
						nendo.text(ICON_COPY, {font = FONT_ICON, size = 11, color = copy_color})
					}
				}
			case .List_Item:
				marker := block.text[:block.marker_len]
				task := marker == "[ ] " || marker == "[x] "
				marker_w := max(f32(12), rl.MeasureTextLine(FONT_BODY, BODY_FS, marker, 0).x)
				if task {marker_w = 18}
				if nendo.box(nendo.id("MsgListItem", block_id))(
				{
					width = nendo.grow(),
					padding = {left = 12},
					color = md_hover(quote_level + block.indent / 24),
					radius = rr(3),
				},
				) {
					if nendo.box(nendo.id("MsgListMarker", block_id))(
					{
						width = nendo.fixed(marker_w),
						height = nendo.fixed(f32(BODY_FS)),
						align = {y = .Center},
					},
					) {
						if task {
							if nendo.box(nendo.id("MdTask", block_id))(
							{
								width = nendo.fixed(12),
								height = nendo.fixed(12),
								align = {x = .Center, y = .Center},
								border = {
									color = marker == "[x] " ? ACCENT : TEXT_DIM,
									width = {1, 1, 1, 1, 0},
								},
								color = marker == "[x] " ? SELECTED : {},
								radius = rr(2),
							},
							) {
								if marker ==
								   "[x] " {nendo.text(ICON_CHECK, {font = FONT_ICON, size = 12, color = ACCENT})}
							}
						} else {nendo.text(
								marker,
								{font = FONT_BODY, size = BODY_FS, color = body_ink},
							)}
					}
					if nendo.box(nendo.id("MsgListBody", block_id))({direction = .Column}) {
						used = body_text(
							block_id + 2,
							block.text[block.marker_len:],
							BODY_FS,
							body_ink,
							selectable,
							width > 0 ? max(f32(1), width - 12 - marker_w) : 0,
							remaining,
							text_fonts(block.fonts, block.marker_len, len(block.text)),
							links = block.links[:],
							link_offset = block.marker_len,
						)
					}
				}
			case .Image:
				image_link(block_id, block.text, 11, min(width > 0 ? width : att_w(), att_w()))
			case .Rule:
				if nendo.box(nendo.id("MsgRule", block_id))(
				{width = nendo.fixed(width), height = nendo.fixed(1), color = TEXT_DIM},
				) {}
			case .Table:
				used = len(block.cells)
				md_table(
					block_id,
					block.cells[:min(used, remaining)],
					block.cell_fonts,
					block.alignments,
					width,
					quote_level + block.indent / 24,
					block.cell_links,
					ink,
				)
			}
		}
		cropped := used > remaining
		remaining -= min(used, remaining)
		if cropped {return true}
	}
	return false
}

// Resolve destinations before wrapping so each fragment keeps the full URL.
@(private)
body_link_runs :: proc(
	text, fonts: string,
	links: []Inline_Link,
	link_offset: int,
	mode: Wrap_Mode,
) -> []Inline_Link {
	runs := make([dynamic]Inline_Link, context.temp_allocator)
	link_index := 0
	for at := 0; at < len(text); {
		for link_index < len(links) && links[link_index].end <= at + link_offset {link_index += 1}
		if link_index < len(links) && links[link_index].start <= at + link_offset {
			link := links[link_index]
			link.start -= link_offset
			link.end -= link_offset
			// A link may start before this slice or run past it.
			link.place = link_place(text, max(link.start, 0), min(link.end, len(text)))
			append(&runs, link)
			at = link.end
			continue
		}
		end :=
			link_index < len(links) ? min(len(text), links[link_index].start - link_offset) : len(text)
		if text_literal(fonts, at) {at += 1; continue}
		// Keep the full token's byte range before splitting it into lines.
		// Empty destinations draw plain text, not invalid partial references.
		if next, ref := nostr_at(text[:end], at); ref.kind != .None {
			if mode != .Cards && (ref.kind == .Event || ref.kind == .Address) {
				start := text[at] == '@' ? at + 1 : at
				url := text[start] == 'h' ? text[start:next] : ""
				append(&runs, Inline_Link{start = at, end = next, url = url})
			}
			at = next
			continue
		}
		if end, url, ok := url_at(text[:end], at); ok {
			append(
				&runs,
				Inline_Link{start = at, end = end, url = url, place = link_place(text, at, end)},
			)
			at = end
		} else {at += 1}
	}
	return runs[:]
}

// One body_line per physical line. `selectable` registers the lines
// with bodysel.odin, which needs each line's byte range inside `text`;
// the walk therefore slices `text` itself instead of split_lines, whose
// copies carry no offsets. Selectable bodies are also wrapped here
// rather than by nendo: a selection highlight splits a line into three
// spans, and nendo only wraps a whole Text element. Break points come
// from measured widths.
// `wrap_w` forces wrapping at that width for non-selectable bodies
// whose container nendo can't wrap into (reply previews, edit history).
body_text :: proc(
	id: u32,
	text: string,
	font_size: u16,
	color: nendo.Color,
	selectable := false,
	wrap_w: f32 = 0,
	max_lines: int = max(int),
	fonts: string = "",
	emoji := Emoji_Scale.Inline,
	links: []Inline_Link = nil,
	link_offset: int = 0,
) -> int {
	wrap := wrap_w > 0 ? wrap_w : (selectable ? body_wrap_w() : 0)
	tile_px := body_tile_size(text, font_size, emoji, fonts, links, link_offset)
	mode := body_wrap_mode()
	runs := body_link_runs(text, fonts, links, link_offset, mode)
	labels := wrap_labels(text, runs, mode)
	lines := wrapped_lines(text, wrap, font_size, mode, fonts, tile_px, labels)
	count := len(lines)
	lines = lines[:min(len(lines), max_lines)]
	first, label_index := 0, 0
	for line in lines {
		for first < len(runs) && runs[first].end <= line.start {first += 1}
		last := first
		for last < len(runs) && runs[last].start < line.end {last += 1}
		line_id := id * 8 + line.index
		if selectable {
			for label_index < len(labels) &&
			    labels[label_index].end <= line.start {label_index += 1}
			sel_register(
				line_id,
				id,
				line.start,
				text[line.start:line.end],
				text,
				font_size,
				tile_px,
				text_fonts(fonts, line.start, line.end),
				mode,
				labels[label_index:],
			)
			body_line(
				line_id,
				text[line.start:line.end],
				font_size,
				color,
				sel_range(id, line.start, line.end - line.start),
				true,
				tile_px,
				text_fonts(fonts, line.start, line.end),
				runs[first:last],
				line.start,
			)
		} else {
			body_line(
				line_id,
				text[line.start:line.end],
				font_size,
				color,
				tile_px = tile_px,
				fonts = text_fonts(fonts, line.start, line.end),
				links = runs[first:last],
				offset = line.start,
			)
		}
	}
	return count
}

@(private)
DEFAULT_MESSAGE_LINES :: 6

@(private)
EXCERPT_DURATION :: 100 * time.Millisecond

@(private)
Excerpt :: struct {
	expanded:                   bool,
	changed:                    time.Tick,
	from_height, closed_height: f32,
}

@(private)
Excerpt_Source :: enum {
	Message,
	Cover,
	Embed,
}

@(private)
message_line_limit :: proc() -> int {
	if g_prefs == nil {return DEFAULT_MESSAGE_LINES}
	return g_prefs.message_lines > 0 ? g_prefs.message_lines : max(int)
}

@(private)
excerpt_toggle :: proc(state: ^Excerpt, id: u32) {
	state.from_height = nendo.element(nendo.id("ExcerptClip", id)).rect.height
	if !state.expanded &&
	   (state.changed == {} || time.tick_since(state.changed) >= EXCERPT_DURATION) {
		state.closed_height = state.from_height
	}
	state.expanded = !state.expanded
	state.changed = time.tick_now()
}

@(private)
excerpt_body :: proc(
	id: u32,
	text: string,
	blocks: []Md_Block_Ui,
	state: Excerpt,
	width: f32,
	color: nendo.Color,
	source: Excerpt_Source = .Message,
	emoji := Emoji_Scale.Inline,
) -> bool {
	if len(text) == 0 && len(blocks) == 0 {return false}
	threshold := message_line_limit()
	progress :=
		state.changed == {} || !motion_on() ? f32(1) : clamp(f32(time.tick_since(state.changed)) / f32(EXCERPT_DURATION), 0, 1)
	moving := threshold < max(int) && progress < 1
	limit := state.expanded || moving ? max(int) : threshold
	height := nendo.fit()
	if moving {
		full := nendo.element(nendo.id("ExcerptBody", id)).rect.height
		target := state.expanded ? full : state.closed_height
		eased := progress * progress * (3 - 2 * progress)
		height = nendo.fixed(state.from_height + (target - state.from_height) * eased)
		anim_moving += 1
	}
	more := state.expanded || moving
	if nendo.box(nendo.id("ExcerptClip", id))(
	{width = nendo.fixed(width), height = height, clip = {y = moving}},
	) {
		if nendo.box(nendo.id("ExcerptBody", id))(
		{direction = .Column, width = nendo.fixed(width), gap = 3},
		) {
			if len(blocks) > 0 {
				lines: int
				more =
					md_blocks(
						blocks,
						id,
						source == .Message,
						width,
						limit,
						lines_used = &lines,
						emoji = emoji,
						ink = source != .Embed && MESSAGE_SURFACE_TEXT ? color : {},
					) ||
					more
				more ||= lines > threshold
			} else {
				more =
					body_text(
						id,
						text,
						BODY_FS,
						color,
						source == .Message,
						width,
						limit,
						emoji = emoji,
					) >
						threshold ||
					more
			}
		}
	}
	return threshold < max(int) && more
}

// Plain fallback for pending messages and records without parsed blocks.
@(private)
message_excerpt :: proc(
	id: u32,
	text: string,
	color: nendo.Color,
	state: Excerpt = {},
	emoji := Emoji_Scale.Inline,
) -> bool {
	threshold := message_line_limit()
	if threshold == max(int) {return false}
	width := body_wrap_w()
	tile_px := body_tile_size(text, BODY_FS, emoji)
	runs := body_link_runs(text, "", nil, 0, .Text)
	labels := wrap_labels(text, runs, .Text)
	if len(wrapped_lines(text, width, BODY_FS, tile_px = tile_px, labels = labels)) <=
	   threshold {return false}
	cards := gh_cards_on
	gh_cards_on = false
	excerpt_body(id, text, nil, state, width, color, emoji = emoji)
	gh_cards_on = cards
	message_more(id, state)
	return true
}

@(private)
message_more :: proc(id: u32, state: Excerpt = {}) {
	if message_line_limit() == max(int) {return}
	if nendo.box(nendo.id("MessageMore", id))(
	{
		padding = {top = 4, bottom = 4},
		width = nendo.grow(),
		height = nendo.fit(min = tap_size() ? tap_min() : 0),
		align = {y = .Center},
		color = hovered() ? HOVER : {},
		radius = rr(4),
	},
	) {
		nendo.text(
			state.expanded ? tr("Show less") : tr("Read more"),
			{font = FONT_BODY, size = 12, color = ACCENT},
		)
	}
}

// Text width available to a message body: the timeline column from the
// previous frame, minus the row padding, the avatar and its gap. The
// pre-layout default is a readable measure, corrected on frame two.
// The box is capped by what the window can hold: it is one frame
// behind and inflated by its own over-long lines, so after a shrink
// the rewrap otherwise crawls toward the new width a word per frame.
body_wrap_w :: proc() -> f32 {
	tl := nendo.element(nendo.id("Timeline"))
	if !tl.found {
		return 480
	}
	chrome := f32(16 + 16 + 8) // paddings and wrap slack
	notes :=
		g_ui.selected >= 0 &&
		g_ui.selected < len(g_ui.chats) &&
		g_ui.chats[g_ui.selected].group_id == g_ui.notes_primary
	if !notes {chrome += (tap_size() ? tap_min() : 28) + 10}
	avail := page_w(g_ui)
	if g_ui.prefs.centered_chat {
		avail = min(avail, CHAT_WIDTH_MAX)
	}
	return max(min(tl.rect.width, avail) - chrome, 120)
}

// Widest an attachment tile draws: its design width, or the message
// column when that is narrower. A 320px tile in a 300px column is the
// same clipped edge a fixed-width modal gives a narrow window.
att_w :: proc(w: f32 = 320) -> f32 {
	return min(w, body_wrap_w())
}

// How a body of at most six Unicode emoji, or one standalone custom
// :shortcode: emoji, draws its tiles. Inline (quotes, previews, rows)
// uses 28px for Unicode emoji and inline size for custom emoji; Jumbo
// (a message body) uses the art's native EMOJI_SIDE physical pixels,
// ~85 logical at 1.5x.
@(private)
Emoji_Scale :: enum {
	Inline,
	Jumbo,
}

@(private)
jumbo_emoji_size :: proc() -> f32 {
	// A phone runs at UI_SCALE 1, where native pixels make 128px tiles
	// that fill half a screen row; cap them near the desktop's size.
	jumbo := f32(EMOJI_SIDE) / UI_SCALE
	if single_pane() {
		jumbo = min(jumbo, 64)
	}
	return jumbo
}

// Drawn width and aspect ratio of an emoji tile bounded by `tile_px` on
// both sides. Square art stays tile_px x tile_px; non-square custom
// emoji keep their proportions instead of stretching.
@(private)
emoji_tile_w :: proc(tex: ^rl.Texture2D, tile_px: f32) -> (w, ratio: f32) {
	if tex == nil || tex.width <= 0 || tex.height <= 0 {
		return tile_px, 1
	}
	ratio = f32(tex.width) / f32(tex.height)
	return min(tile_px, tile_px * ratio), ratio
}

// The single resolvable :shortcode: texture when `text` contains only
// that shortcode and optional whitespace, outside literal code/math and
// markdown link spans.
@(private)
standalone_custom_emoji :: proc(
	text: string,
	fonts: string = "",
	links: []Inline_Link = nil,
	link_offset: int = 0,
) -> ^rl.Texture2D {
	trimmed_left := strings.trim_left_space(text)
	start := len(text) - len(trimmed_left)
	trimmed := strings.trim_right_space(trimmed_left)
	if len(trimmed) == 0 || trimmed[0] != ':' {
		return nil
	}
	end, tex := shortcode_at(trimmed, 0)
	if tex == nil || end != len(trimmed) {
		return nil
	}
	if len(fonts) > 0 {
		for i in start ..< start + end {
			if text_literal(fonts, i) {
				return nil
			}
		}
	}
	for link in links {
		if link.end > link_offset + start && link.start < link_offset + start + end {
			return nil
		}
	}
	return tex
}

// Pick emoji size for the whole body, so a short wrapped tail does
// not grow larger than the tiles used to measure its line.
@(private)
body_tile_size :: proc(
	text: string,
	font_size: u16,
	scale := Emoji_Scale.Inline,
	fonts: string = "",
	links: []Inline_Link = nil,
	link_offset: int = 0,
) -> f32 {
	text_px := f32(font_size) + 4
	if scale == .Jumbo && standalone_custom_emoji(text, fonts, links, link_offset) != nil {
		return max(jumbo_emoji_size(), text_px)
	}
	// Fast path: if the first non-whitespace byte is plain ASCII (not a keycap base),
	// the body contains non-emoji text and uses inline emoji sizing.
	for i := 0; i < len(text); i += 1 {
		b := text[i]
		if b == ' ' || b == '\t' || b == '\n' || b == '\r' {continue}
		if b < 0x80 && b != '#' && b != '*' && (b < '0' || b > '9') {
			return text_px
		}
		break
	}
	tiles := 0
	it := utf8.decode_grapheme_iterator_make(text)
	for cluster, g in rl.grapheme_iterate(&it) {
		if !text_literal(fonts, g.byte_index) && text_emoji(cluster) != nil {
			tiles += 1
			if tiles > 6 {
				return text_px
			}
		} else if len(strings.trim_space(cluster)) > 0 {
			return text_px
		}
	}
	if tiles == 0 {
		return text_px
	}
	return scale == .Jumbo ? max(jumbo_emoji_size(), text_px) : 28
}

@(private)
wrap_cjk_rune :: proc(r: rune) -> bool {
	return(
		(r >= 0x2E80 && r <= 0xA4CF) ||
		(r >= 0xAC00 && r <= 0xD7AF) ||
		(r >= 0xF900 && r <= 0xFAFF) ||
		(r >= 0xFF66 && r <= 0xFF9D) ||
		(r >= 0x20000 && r <= 0x323AF) \
	)
}

@(private)
wrap_cjk_break :: proc(before, after: rune) -> bool {
	if !wrap_cjk_rune(before) && !wrap_cjk_rune(after) {return false}
	// Keep opening punctuation with what follows, and closing marks
	// with what precedes them. Boundaries are still whole graphemes.
	return(
		!strings.contains_rune("([{（［｛〈《「『【〔〖〘〚‘“", before) &&
		!strings.contains_rune(
				")]},.!?:;、。，．！？：；）］｝〉》」』】〕〗〙〛’”ー々",
				after,
			) \
	)
}

// Greedy break at words or CJK characters, keeping graphemes intact.
wrap_break :: proc(
	text: string,
	at, end: int,
	width: f32,
	font_size: u16,
	mode: Wrap_Mode = .Text,
	tile_px: f32 = 0,
	fonts: string = "",
	plain_font: u16 = FONT_BODY,
	labels: []Wrap_Label = nil,
) -> int {
	// Only measure the current line. Measuring the whole next word
	// rescans a long unbroken suffix once per line (quadratic work).
	cjk_cut := at
	fit := rune_fit(
		text,
		at,
		end,
		width,
		font_size,
		mode,
		tile_px,
		fonts,
		&cjk_cut,
		plain_font,
		labels,
	)
	if fit == end || text[fit] == ' ' {
		return fit
	}
	cut := fit
	for cut > at && text[cut - 1] != ' ' {
		cut -= 1
	}
	for cut > at && text[cut - 1] == ' ' {
		cut -= 1
	}
	if cjk_cut > cut {return cjk_cut}
	if cut > at {
		if mode == .Compose {
			for cut < fit && text[cut] == ' ' {cut += 1}
		}
		return cut
	}
	// An event token stays whole because its card replaces the text.
	word := at
	for word < fit && text[word] == ' ' {
		word += 1
	}
	if mode == .Cards && !text_literal(fonts, word) {
		remaining := labels
		label, _ := wrap_label_at(&remaining, word)
		if word < label.start || word >= label.end {
			limit := word < label.start ? min(end, label.start) : end
			if tok_end, _, _, is_event := nevent_at(text[:limit], word); is_event {return tok_end}
		}
	}
	return fit
}

// Longest prefix of [at, end) that fits `width`, keeping emoji
// graphemes intact and returning at least one cluster.
rune_fit :: proc(
	text: string,
	at, end: int,
	width: f32,
	font_size: u16,
	mode: Wrap_Mode = .Text,
	tile_px: f32 = 0,
	fonts: string = "",
	cjk_cut: ^int = nil,
	plain_font: u16 = FONT_BODY,
	labels: []Wrap_Label = nil,
) -> int {
	labels := labels
	pen: f32 = 0
	previous_emoji := false
	previous: rune
	for i := at; i < end; {
		b := text[i]
		// Pure ASCII byte followed by ASCII or end-of-slice cannot combine with
		// VS16, ZWJ, keycap, or combining marks, so it is a single grapheme.
		if b < 0x80 && (i + 1 >= end || text[i + 1] < 0x80) {
			if cjk_cut != nil {
				if i > at && previous >= 0x2E80 && wrap_cjk_break(previous, rune(b)) {cjk_cut^ = i}
				previous = rune(b)
			}
			label, boundary := wrap_label_at(&labels, i)
			linked := label.start <= i && i < label.end
			literal := linked || mode == .Plain || text_literal(fonts, i)
			next, atom_width := 0, f32(0)
			if !literal &&
			   (b == 'h' || b == 'n' || b == 'N' || b == 'm' || b == 'M' || b == '@' || b == ':') {
				limit := i < label.start ? min(end, label.start) : end
				if mode == .Compose {
					if b != ':' && b != 'h' {next, atom_width = compose_atom(text[:end], i)}
				} else {
					if b != ':' {next, atom_width = body_atom(text[:limit], i, font_size, mode)}
					if next == 0 && b == ':' {
						if sc_end, tex := shortcode_at(text[:limit], i); tex != nil {
							tile := tile_px > 0 ? tile_px : f32(font_size) + 4
							w, _ := emoji_tile_w(tex, tile)
							next, atom_width = sc_end, w
						}
					}
					if next > i && i > at {atom_width += 2}
				}
			}
			if next > i {
				if i > at && pen + atom_width > width {return i}
				pen += atom_width
				i, previous_emoji, previous = next, true, 0
				continue
			}
			font := mode == .Plain && len(fonts) == 0 ? plain_font : text_font(fonts, i)
			adv := rl.MeasureAsciiAdvance(font, font_size, b)
			if linked && (i == at || i == label.start) {adv += 2 * f32(label.inset)}
			if mode != .Compose && i > at && (previous_emoji || boundary) {adv += 2}
			if i > at && pen + adv > width {return i}
			pen += adv
			previous_emoji = false
			i += 1
			continue
		}
		it := utf8.decode_grapheme_iterator_make(text[i:end])
		cluster, _, ok := rl.grapheme_iterate(&it)
		if !ok {break}
		if cjk_cut != nil {
			r, _ := utf8.decode_rune_in_string(cluster)
			if i > at && wrap_cjk_break(previous, r) {cjk_cut^ = i}
			previous = r
		}
		label, boundary := wrap_label_at(&labels, i)
		linked := label.start <= i && i < label.end
		literal := linked || mode == .Plain || text_literal(fonts, i)
		limit := i < label.start ? min(end, label.start) : end
		// Chips are atoms; composer segments sit flush, bodies 2px apart.
		next, atom_width := 0, f32(0)
		switch {
		case literal:
		case mode == .Compose:
			next, atom_width = compose_atom(text[:end], i)
		case:
			next, atom_width = body_atom(text[:limit], i, font_size, mode)
			if next == 0 && b == ':' {
				if sc_end, tex := shortcode_at(text[:limit], i); tex != nil {
					tile := tile_px > 0 ? tile_px : f32(font_size) + 4
					w, _ := emoji_tile_w(tex, tile)
					next, atom_width = sc_end, w
				}
			}
			if next > i && i > at {
				atom_width += 2
			}
		}
		if next > i {
			if i > at && pen + atom_width > width {return i}
			pen += atom_width
			i, previous_emoji, previous = next, true, 0
			continue
		}
		font := mode == .Plain && len(fonts) == 0 ? plain_font : text_font(fonts, i)
		adv := rl.MeasureTextLine(font, font_size, cluster, 0).x
		emoji := !literal && text_emoji(cluster) != nil
		if emoji {adv = mode == .Compose ? 18 : (tile_px > 0 ? tile_px : f32(font_size) + 4)}
		if linked && (i == at || i == label.start) {adv += 2 * f32(label.inset)}
		// Body segments have a 2px gap; plain graphemes share one run.
		if mode != .Compose && i > at && (emoji || previous_emoji || boundary) {adv += 2}
		if i > at && pen + adv > width {
			return i
		}
		pen += adv
		previous_emoji = emoji
		i += len(cluster)
	}
	return end
}
