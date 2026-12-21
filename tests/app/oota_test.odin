package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "nendo"
import rl "sdlrl"

@(private = "file")
SMB_REF :: "nevent1qgsxve63trnr8rlgnldyrrjz5zlj573tzvjsfhf50uq45xyhrdjygvqqyq24jp2ar7lv302n6l3d8jap0u4a49mk32d3nsfeykrq7yryv2cpye2jykg"
@(private = "file")
SMB_EVENT :: `{"id":"1559055d1fbec8bd53d7e2d3cba17f2bda97768a9b19c13925860f106462b012","pubkey":"66675158e6338fe89fda418e42a0bf2a7a2b132504dd347f015a18971b644430","created_at":1795981517,"kind":1853,"tags":[["note","83","0.5"],["note","83","1"],["note","83","1"],["note","79","0.5"],["note","83","1"],["note","86","2"],["note","74","2"],["note","79","1.5"],["note","74","1.5"],["note","71","1.5"],["note","76","1"],["note","78","1"],["note","77","0.5"],["note","76","1"],["bpm","180"],["title","SMB"],["client","Oota"],["alt","Ocarina song \"SMB\": B5 B5 B5 G5 B5 D6 D5 G5 D5 B4 E5 F#5 F5 E5"]],"content":"","sig":"5cad89634ab25ac0760b59911bca079a428e5a634f1578f0ba540a3e90a9e00f5760808afe618c3b8cda28a9a2507ae36f4b65e92749ef766eedb5226a23c9c9"}`

@(test)
oota_event_parse :: proc(t: ^testing.T) {
	if !test_available(OOTA_SUPPORTED) {return}
	_, ref := nostr_at(SMB_REF, 0)
	wire := fmt.tprintf(`["EVENT","wn",%s]`, SMB_EVENT)
	card := nev_parse(transmute([]u8)wire, .Message, ref.key)
	defer nev_card_free(&card)
	if !testing.expect(t, card.oota != nil) {return}
	song := card.oota
	testing.expect_value(t, song.title, "SMB")
	testing.expect_value(t, song.bpm, 180)
	pitches := [?]u8{83, 83, 83, 79, 83, 86, 74, 79, 74, 71, 76, 78, 77, 76}
	lengths := [len(pitches)]u8{1, 2, 2, 1, 2, 4, 4, 3, 3, 3, 2, 2, 1, 2}
	if !testing.expect_value(t, song.count, len(pitches)) {return}
	for pitch, i in pitches {
		testing.expect_value(t, song.notes[i].midi, pitch)
		testing.expect_value(t, song.notes[i].half_beats, lengths[i])
	}
}

@(test)
oota_malformed_tags :: proc(t: ^testing.T) {
	if !test_available(OOTA_SUPPORTED) {return}
	valid :: `["note","71","0.5"],["note","83","1.5"],["note","89","4"]`
	for input in ([?]struct {
			tags: string,
			bpm:  int,
		}{{valid, 100}, {valid + `,["bpm","_"]`, 100}, {valid + `,["bpm","too fast"]`, 100}, {valid + `,["bpm","300"]`, 220}, {valid + `,["bpm","9223372036854775808"]`, 220}, {valid + `,["bpm","10"]`, 40}, {valid + `,["note","90","1"]`, 0}, {valid + `,["note","74","0"]`, 0}, {valid + `,["note","74"]`, 0}, {`["note","74","1"],["note","83","1"]`, 0}}) {
		body := fmt.tprintf(`{{"kind":1853,"pubkey":"00","tags":[%s]}}`, input.tags)
		card := nev_parse(transmute([]u8)body, .Event)
		defer nev_card_free(&card)
		if input.bpm == 0 {
			testing.expect(t, card.oota == nil, input.tags)
		} else if testing.expect(t, card.oota != nil, input.tags) {
			testing.expect_value(t, card.oota.bpm, input.bpm)
		}
	}
}

@(test)
oota_player :: proc(t: ^testing.T) {
	if !test_isolated(available = OOTA_SUPPORTED) {return}
	context.allocator = runtime.default_context().allocator
	if os.get_env("SDL_AUDIO_DRIVER", context.temp_allocator) == "" {
		os.set_env("SDL_AUDIO_DRIVER", "dummy")
	}
	rl.InitWindow(520, 420, "Ocarina card")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes(); apply_theme(0, 0); init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {520, 420})
	defer delete(memory)
	ui := Ui_State {
		page     = .Chats,
		selected = 0,
	}
	ui.prefs.event_client = DEFAULT_EVENT_CLIENT
	ui.prefs.link_previews = true
	g_ui, g_prefs, gh_cards_on = &ui, &ui.prefs, true
	defer {g_ui, g_prefs, gh_cards_on = nil, nil, false}

	_, ref := nostr_at(SMB_REF, 0)
	card := nev_parse(transmute([]u8)string(SMB_EVENT), .Event, ref.key)
	defer nev_card_free(&card)
	nev_cards[ref.key] = card
	defer delete_key(&nev_cards, ref.key)
	defer oota_cancel()
	owned_segs := inline_segs(SMB_REF)
	defer delete(owned_segs)
	segs := owned_segs[:]

	layout :: proc(
		segs: []Inline_Seg,
		shot: cstring = nil,
	) -> (
		title, play, stop, starting: bool,
	) {
		oota_hover = {}
		nendo.begin()
		if nendo.box(nendo.id("OotaTest"))({direction = .Column, width = nendo.fixed(520)}) {
			render_segs(0, segs, 13, TEXT, 16, true)
			if shot == nil {render_segs(1, segs, 13, TEXT, 16, true)}
		}
		commands := nendo.end(0)
		for cmd in commands {
			if cmd.kind != .Text {continue}
			switch cmd.text.text {
			case "SMB":
				title = true
			case "\uf04b":
				play = true
			case "\uf04d":
				stop = true
			case "Starting playback…":
				starting = true
			}
		}
		rl.BeginDrawing()
		rl.DrawRectangleRec(0, 0, 520, 420, nendo_color(BG))
		render_nendo(commands)
		if shot != nil {rl.TakeScreenshot(shot)}
		rl.EndDrawing()
		oota_present()
		return
	}
	click :: proc(
		t: ^testing.T,
		segs: []Inline_Seg,
		mode: Oota_Input,
		release_index: u32 = 0,
	) -> bool {
		button := nendo.element(nendo.id("OotaPlay", nendo.id(segs[0].evid, 0).id))
		if !testing.expect(t, button.found) {return false}
		nendo.set_pointer(
			{button.rect.x + button.rect.width / 2, button.rect.y + button.rect.height / 2},
			.Down,
		)
		layout(segs)
		if !testing.expect(t, oota_hover.song != nil) {return false}
		forced_press = true
		oota_pointer(.Available)
		forced_press = false
		button = nendo.element(
			nendo.id("OotaPlay", nendo.id(segs[0].evid, release_index * 128).id),
		)
		if !testing.expect(t, button.found) {return false}
		nendo.set_pointer(
			{button.rect.x + button.rect.width / 2, button.rect.y + button.rect.height / 2},
			.Up,
		)
		layout(segs)
		forced_release = true
		oota_pointer(mode)
		forced_release = false
		return true
	}
	title, play, _, _ := layout(segs)
	testing.expect(t, title && play, "SMB must be playable without autoplay")
	wide_staff := nendo.element(nendo.id("OotaStaff", 0))
	if !testing.expect(t, wide_staff.found, "Notes are visible before playback") {return}
	nendo.begin()
	if nendo.box(nendo.id("OotaNarrow"))({direction = .Column, width = nendo.fixed(175)}) {
		oota_card(0, ref.key, card.oota, 175)
	}
	nendo.end(0)
	narrow_staff := nendo.element(nendo.id("OotaStaff", 0))
	testing.expect(
		t,
		narrow_staff.found &&
		narrow_staff.rect.width <= 175 &&
		narrow_staff.rect.height > wide_staff.rect.height,
		"Narrow staves wrap instead of clipping notes",
	)
	layout(segs)
	if !click(t, segs, .Blocked) {return}
	_, play, _, _ = layout(segs)
	testing.expect(t, play, "A release consumed by a menu cannot start playback")
	if !click(t, segs, .Available, 1) {return}
	_, play, _, _ = layout(segs)
	testing.expect(t, play, "Releasing on a different card cannot start playback")
	point := nendo.pointer().position
	rl.InjectFinger(.Down, point.x, point.y)
	rl.InjectFinger(.Up, 1, 1)
	rl.WindowShouldClose()
	if !testing.expect(
		t,
		rl.IsMouseButtonPressed(.LEFT) && rl.IsMouseButtonReleased(.LEFT),
	) {return}
	oota_pointer(.Available)
	_, play, _, _ = layout(segs)
	testing.expect(t, play, "A native release outside the button cannot start playback")
	rl.WindowShouldClose()
	for run in 0 ..< 2 {
		if !click(t, segs, .Available) {return}
		stop, starting: bool
		_, play, stop, starting = layout(segs)
		testing.expect(t, !play && stop && starting, "Play shows startup before opening audio")

		start := time.tick_now()
		for starting && time.tick_since(start) < 2 * time.Second {
			oota_tick(&ui)
			_, _, stop, starting = layout(segs)
			time.sleep(10 * time.Millisecond)
		}
		if !testing.expect(t, stop && !starting, "SDL started playback") {return}
		testing.expect_value(t, oota_current_note(card.oota), u8(1))
		if run == 0 {
			if !click(t, segs, .Available) {return}
			_, play, _, _ = layout(segs)
			testing.expect(t, play, "Stop immediately restores Play")
			testing.expect_value(t, oota_current_note(card.oota), u8(0))
			continue
		}
		shot := strings.clone_to_cstring(
			os.get_env("WN_OOTA_TEST_SHOT", context.temp_allocator),
			context.temp_allocator,
		)
		captured := len(shot) == 0
		highlighted: [17]bool
		highlighted[1] = true
		for !play && time.tick_since(start) < 8 * time.Second {
			oota_tick(&ui)
			highlighted[oota_current_note(card.oota)] = true
			if !captured && time.tick_since(start) > time.Second {
				_, play, _, _ = layout(segs, shot)
				captured = true
			} else {
				_, play, _, _ = layout(segs)
			}
			time.sleep(25 * time.Millisecond)
		}
		testing.expect(t, play && ui.client_status == "", "Replay completes and restores Play")
		for note in 1 ..= card.oota.count {
			testing.expect(t, highlighted[note], fmt.tprintf("Note %d was highlighted", note))
		}
		testing.expect_value(t, oota_current_note(card.oota), u8(0))
		point = nendo.pointer().position
		rl.InjectFinger(.Down, point.x, point.y)
		rl.InjectFinger(.Up, point.x, point.y)
		rl.WindowShouldClose()
		if !testing.expect(
			t,
			rl.IsMouseButtonPressed(.LEFT) && rl.IsMouseButtonReleased(.LEFT),
		) {return}
		oota_pointer(.Available)
		_, play, stop, _ = layout(segs)
		testing.expect(t, play && !stop, "A coalesced Stop click cannot replay a finished song")
	}
}
