package main

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "nendo"
import rl "sdlrl"

// History and queue share a bounded, account-local list. Nothing from it is
// serialized; Stop, lock and account changes discard even paused readings.
@(private)
Tts_Transport :: struct {
	account:          string,
	items:            [16]string,
	count, current:   int,
	starts:           [dynamic]int,
	sentence, base:   int,
	paused, finished: bool,
}

@(private)
tts_clear :: proc(p: ^Tts_Transport) {
	for text in p.items[:p.count] {delete(text)}
	delete(p.starts)
	delete(p.account)
	p^ = {}
}

@(private)
tts_select :: proc(p: ^Tts_Transport, index: int) {
	p.current, p.sentence, p.base, p.finished = index, 0, 0, false
	clear(&p.starts)
	text := p.items[index]
	// Match the helper's punctuation heuristic, not its inference-size splits.
	start := true
	for ch, i in text {
		if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {continue}
		if start {append(&p.starts, i)}
		start = ch == '。' || ch == '！' || ch == '？'
		if (ch == '.' || ch == '?' || ch == '!') && i + 1 < len(text) {
			next := text[i + 1]
			start = next == ' ' || next == '\t' || next == '\r' || next == '\n'
		}
	}
}

@(private)
tts_resume :: proc(ui: ^Ui_State) {
	p := &ui.speech
	tts_cancel(ui, keep_download = true)
	if p.paused {return}
	p.base = p.starts[p.sentence]
	tts_submit(ui, p.items[p.current][p.base:])
}

@(private)
tts_advance :: proc(ui: ^Ui_State) {
	p := &ui.speech
	if p.current + 1 < p.count {
		tts_select(p, p.current + 1)
		tts_resume(ui)
	} else if p.count > 0 {
		p.finished, p.paused = true, true
	}
}

@(private)
tts_add :: proc(ui: ^Ui_State, raw: string, queue := false, choose := false) {
	if !TTS_AVAILABLE || !ui.prefs.tts_enabled {return}
	text := strings.trim_space(raw)
	if text == "" {return}
	if len(raw) > 1024 * 1024 || strings.contains(text, "\x00") || !utf8.valid_string(text) {
		toast(ui, tr("Couldn't read this message aloud. Choose a shorter text message."))
		return
	}
	p := &ui.speech
	if !queue || p.account != ui.account_ref {tts_stop(ui, keep_download = true)}
	if p.count == len(p.items) {
		if p.current == 0 {
			toast(ui, tr("The reading queue is full."))
			return
		}
		delete(p.items[0])
		copy(p.items[:], p.items[1:])
		p.current -= 1
		p.count -= 1
	}
	if p.count == 0 {p.account = strings.clone(ui.account_ref)}
	p.items[p.count] = strings.clone(text)
	p.count += 1
	if p.count == 1 || p.finished {
		tts_select(p, p.count - 1)
		p.paused = choose
		tts_resume(ui)
	}
}

@(private)
tts_auto :: proc(ui: ^Ui_State, group: string) -> bool {
	if !TTS_AVAILABLE ||
	   !ui.prefs.tts_enabled ||
	   group == "" ||
	   ui.account_ref == "" {return false}
	if enabled, ok := ui.prefs.tts_chats[draft_key(ui.account_ref, group)]; ok {return enabled}
	return ui.prefs.tts_auto
}

@(private)
tts_literal :: proc(text: string) -> string {
	if len(text) > 1024 * 1024 {return text}
	names := [128]string {
		'!'  = "bang",
		'"'  = "double quote",
		'#'  = "hash",
		'$'  = "dollar",
		'%'  = "percent",
		'&'  = "ampersand",
		'\'' = "quote",
		'('  = "open parenthesis",
		')'  = "close parenthesis",
		'*'  = "star",
		'+'  = "plus",
		','  = "comma",
		'-'  = "minus",
		'.'  = "dot",
		'/'  = "slash",
		':'  = "colon",
		';'  = "semicolon",
		'<'  = "less than",
		'='  = "equals",
		'>'  = "greater than",
		'?'  = "question mark",
		'@'  = "at",
		'['  = "open bracket",
		'\\' = "backslash",
		']'  = "close bracket",
		'^'  = "caret",
		'_'  = "underscore",
		'`'  = "backtick",
		'{'  = "open brace",
		'|'  = "pipe",
		'}'  = "close brace",
		'~'  = "tilde",
		'\n' = "new line.",
	}
	b := strings.builder_make(context.temp_allocator)
	for ch in text {
		if ch < 128 && names[ch] != "" {
			strings.write_string(&b, " ")
			strings.write_string(&b, names[ch])
			strings.write_string(&b, " ")
		} else {
			strings.write_rune(&b, ch)
		}
		if strings.builder_len(b) > 1024 * 1024 {break}
	}
	return strings.to_string(b)
}

@(private)
TTS_RATES := [?]u8{100, 125, 150, 175, 200, 75}

@(private)
tts_controls_click :: proc(ui: ^Ui_State) {
	p := &ui.speech
	if clicked("TtsStopGlobal") {
		tts_stop(ui)
		return
	}
	if p.count == 0 {return}
	if clicked("TtsToggle") {
		if p.finished {tts_select(p, p.current)}
		p.paused = !p.paused
	} else if clicked("TtsSpeed") {
		ui.prefs.tts_rate = (clamp(ui.prefs.tts_rate, 0, len(TTS_RATES) - 1) + 1) % len(TTS_RATES)
		save_settings(ui)
		if p.paused {return}
	} else if clicked("TtsBack") && p.current > 0 {
		p.paused = p.paused && !p.finished
		tts_select(p, p.current - 1)
	} else if clicked("TtsForward") && p.current + 1 < p.count {
		tts_select(p, p.current + 1)
	} else if clicked("TtsSeek") {
		bar := nendo.element(nendo.id("TtsSeek")).rect
		if bar.width <= 0 {return}
		fraction := (rl.GetMousePosition().x / UI_ZOOM - bar.x) / bar.width
		p.sentence = clamp(int(fraction * f32(len(p.starts))), 0, len(p.starts) - 1)
		p.finished = false
	} else if clicked("TtsPrev") || clicked("TtsNext") {
		p.sentence = clamp(p.sentence + (clicked("TtsNext") ? 1 : -1), 0, len(p.starts) - 1)
		p.finished = false
	} else {
		return
	}
	tts_resume(ui)
}

@(private)
tts_bar :: proc(ui: ^Ui_State) {
	p := &ui.speech
	if nendo.box(nendo.id("TtsBar"))(
	{
		width = nendo.grow(),
		direction = .Column,
		padding = nendo.pad(6),
		gap = 4,
		color = STATUS_BAR,
	},
	) {
		if nendo.box(nendo.id("TtsActions"))(
		{width = nendo.grow(), gap = 4, align = {y = .Center}, clip = {x = true, scroll = true}},
		) {
			micro_button(
				"TtsStopGlobal",
				ui.tts.download_only ? tr("Cancel download") : tr("Stop reading"),
			)
			if p.count > 0 {
				micro_button(
					"TtsToggle",
					p.finished ? tr("Replay") : p.paused ? tr("Play") : tr("Pause"),
				)
				if p.sentence > 0 {micro_button("TtsPrev", tr("Previous sentence"))}
				if p.sentence + 1 < len(p.starts) {micro_button("TtsNext", tr("Next sentence"))}
				rate := TTS_RATES[clamp(ui.prefs.tts_rate, 0, len(TTS_RATES) - 1)]
				micro_button("TtsSpeed", fmt.tprintf("%d%%", rate))
				if p.current > 0 {micro_button("TtsBack", tr("Previous message"))}
				if p.current + 1 < p.count {micro_button("TtsForward", tr("Next message"))}
			}
			if ui.tts.file != nil {
				nendo.text(tts_status(ui), {font = FONT_BODY, size = 12, color = TEXT_DIM})
			}
		}
		if p.count > 0 {
			text := p.items[p.current]
			end := p.sentence + 1 < len(p.starts) ? p.starts[p.sentence + 1] : len(text)
			excerpt := cap_preview(text[p.starts[p.sentence]:end])
			excerpt, _ = strings.replace_all(excerpt, "\n", " ", context.temp_allocator)
			excerpt, _ = strings.replace_all(excerpt, "\r", " ", context.temp_allocator)
			line := fmt.tprintf(
				tr("Message %d/%d · Sentence %d/%d · %s"),
				p.current + 1,
				p.count,
				p.sentence + 1,
				len(p.starts),
				strings.trim_space(excerpt),
			)
			nendo.text(
				text_ellipsis(line, f32(rl.GetScreenWidth()) / UI_ZOOM - 24, FONT_BODY, 12),
				{font = FONT_BODY, size = 12, color = ACCENT},
			)
			if len(p.starts) > 1 {
				if nendo.box(nendo.id("TtsSeek"))(
				{
					width = nendo.grow(),
					height = nendo.fixed(14),
					align = {y = .Center},
					color = hovered() ? HOVER : ROW_BG,
					radius = rr(5),
				},
				) {
					if nendo.box()(
					{
						width = nendo.percent(f32(p.sentence + 1) / f32(len(p.starts))),
						height = nendo.fixed(5),
						color = ACCENT,
						radius = rr(3),
					},
					) {}
				}
			}
		}
	}
}
