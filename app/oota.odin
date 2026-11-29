package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

import "nendo"
import rl "sdlrl"

@(private)
NEV_OOTA_KIND :: 1853
@(private)
OOTA_SUPPORTED :: ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android

@(private)
Oota_Song :: struct {
	kind:  Model_Kind,
	title: string,
	bpm:   int,
	count: int,
	notes: [16]struct {
		midi, half_beats: u8,
	},
}

@(private)
oota_parse :: proc(tags: json.Array) -> ^Oota_Song {
	song := Oota_Song {
		kind = .Oota_Staff,
		bpm  = 100,
	}
	seen_bpm, seen_title := false, false
	for tag in tags {
		fields, ok := tag.(json.Array)
		if !ok || len(fields) == 0 {continue}
		switch string(fields[0].(json.String) or_else "") {
		case "bpm":
			if seen_bpm || len(fields) < 2 {continue}
			seen_bpm = true
			digits := string(fields[1].(json.String) or_else "")
			negative := len(digits) > 0 && digits[0] == '-'
			if len(digits) > 0 && (digits[0] == '+' || digits[0] == '-') {digits = digits[1:]}
			if digits == "" {continue}
			bpm := 0
			for digit in transmute([]u8)digits {
				if digit < '0' || digit > '9' {bpm = -1; break}
				bpm = min(220, bpm * 10 + int(digit - '0'))
			}
			if bpm >= 0 {
				song.bpm = negative ? 40 : max(bpm, 40)
			}
		case "title":
			if seen_title || len(fields) < 2 {continue}
			seen_title = true
			song.title = strings.trim_space(string(fields[1].(json.String) or_else ""))
		case "note":
			if len(fields) < 3 || song.count == len(song.notes) {return nil}
			pitch := string(fields[1].(json.String) or_else "")
			midi, valid := strconv.parse_int(pitch, 10)
			if !valid || len(pitch) != 2 || midi < 71 || midi > 89 {return nil}
			half_beats: u8
			switch string(fields[2].(json.String) or_else "") {
			case "0.5":
				half_beats = 1
			case "1":
				half_beats = 2
			case "1.5":
				half_beats = 3
			case "2":
				half_beats = 4
			case "3":
				half_beats = 6
			case "4":
				half_beats = 8
			case:
				return nil
			}
			song.notes[song.count] = {u8(midi), half_beats}
			song.count += 1
		}
	}
	if song.count < 3 {return nil}

	chars := 0
	for _, byte_index in song.title {
		if chars == 40 {
			song.title = song.title[:byte_index]
			break
		}
		chars += 1
	}
	song.title = strings.clone(song.title)
	owned := new(Oota_Song)
	owned^ = song
	return owned
}

@(private = "file")
Oota_Player :: struct {
	song:   ^Oota_Song,
	child:  os.Process,
	file:   ^Helper_Ipc,
	launch: time.Tick,
	limit:  time.Duration,
	note:   u8, // one-based; zero until the helper starts playback
}

@(private = "file")
oota_player: Oota_Player
@(private)
Oota_Button :: struct {
	song: ^Oota_Song,
	id:   u32,
	stop: bool,
}
@(private = "file")
oota_press: Oota_Button
@(private)
oota_hover: Oota_Button
@(private = "file")
oota_prev_shown, oota_shown: ^Oota_Song

@(private = "file")
OOTA_START_LIMIT :: 5 * time.Second

@(private = "file")
oota_start :: proc(player: ^Oota_Player) -> bool {
	// ocarina.c reads current note, BPM, count, then MIDI/half-beat pairs.
	song := player.song
	score: [3 + 2 * len(song.notes)]u8
	score[1], score[2] = u8(song.bpm), u8(song.count)
	half_beats := time.Duration(0)
	for note, i in song.notes[:song.count] {
		score[3 + 2 * i], score[4 + 2 * i] = note.midi, note.half_beats
		half_beats += time.Duration(note.half_beats)
	}
	file := wn_ipc_create(len(score))
	if file == nil {return false}
	if helper_write_at(file, score[:]) != len(score) {
		wn_ipc_close(file)
		return false
	}
	child, err := os.process_start(
		{
			command = {
				helper_path("wn-ocarina"),
				fmt.tprintf("%d", os.get_pid()),
				string(wn_ipc_name(file)),
			},
		},
	)
	if err != nil {
		wn_ipc_close(file)
		return false
	}
	player.child, player.file, player.launch = child, file, time.tick_now()
	player.limit = half_beats * 30 * time.Second / time.Duration(song.bpm) + 2 * OOTA_START_LIMIT
	return true
}

@(private)
oota_cancel :: proc() {
	if oota_player.file != nil {
		_ = os.process_kill(oota_player.child)
		_, _ = os.process_wait(oota_player.child)
		wn_ipc_close(oota_player.file)
	}
	oota_player = {}
	oota_press = {}
}

@(private)
Oota_Input :: enum {
	Available,
	Blocked,
}

// Input was collected while the previous frame was still on screen.
@(private)
oota_present :: proc() {
	oota_prev_shown, oota_shown = oota_shown, oota_player.song
}

@(private)
oota_pointer :: proc(mode: Oota_Input) {
	if mode == .Blocked {
		oota_press = {}
		return
	}
	native_release := rl.IsMouseButtonReleased(.LEFT) && !forced_release && !test_pointer_on
	if mouse_pressed() {
		oota_press = oota_hover
		if oota_press.song != nil && !forced_press && !test_pointer_on {
			oota_press.stop = oota_prev_shown == oota_press.song
			press, _ := rl.GetLeftClickPoints()
			position := nendo.pointer().position
			nendo.set_pointer(transmute(nendo.Vector2)press / UI_ZOOM, .Down)
			if !nendo.pointer_over({id = oota_press.id}) {oota_press = {}}
			nendo.set_pointer(position, native_release ? .Up : .Down)
		}
	}
	if !mouse_released() {return}
	pressed := oota_press
	oota_press = {}
	if pressed.song == nil || pressed != oota_hover {return}
	if native_release {
		_, release := rl.GetLeftClickPoints()
		position := nendo.pointer().position
		nendo.set_pointer(transmute(nendo.Vector2)release / UI_ZOOM, .Up)
		over := nendo.pointer_over({id = pressed.id})
		nendo.set_pointer(position, .Up)
		if !over {return}
	}
	oota_cancel()
	if !pressed.stop {oota_player.song = pressed.song}
	frame_wake()
}

@(private)
oota_tick :: proc(ui: ^Ui_State) {
	if oota_player.song == nil {return}
	if ui.page != .Chats || ui.selected < 0 || ui.add_account_open || ui.new_chat_open {
		oota_cancel()
		return
	}
	if oota_player.file == nil {
		if oota_start(&oota_player) {return}
	} else {
		state, err := os.process_wait(oota_player.child, timeout = 0)
		if err == .Timeout {
			status: [1]u8
			if helper_read_at(oota_player.file, status[:], 0) == 1 &&
			   int(status[0]) <= oota_player.song.count {
				oota_player.note = status[0]
			}
			limit := oota_player.note != 0 ? oota_player.limit : OOTA_START_LIMIT
			if time.tick_since(oota_player.launch) < limit {return}
		} else {
			wn_ipc_close(oota_player.file)
			oota_player = {}
			if err == nil && state.exit_code == 0 {return}
		}
	}
	oota_cancel()
	set_status(ui, tr("Couldn't play this ocarina song. Please try again."), .Error)
}

@(private)
oota_current_note :: proc(song: ^Oota_Song) -> u8 {
	return oota_player.song == song ? oota_player.note : 0
}

@(private)
oota_card :: proc(id: u32, key: string, song: ^Oota_Song, width: f32) {
	if song == nil {
		nendo.text(
			tr("This ocarina song has invalid notes."),
			{font = FONT_BODY, size = 13, color = TEXT_DIM},
		)
		return
	}
	active := oota_player.song == song
	target := nendo.id("OotaPlay", nendo.id(key, id).id)
	button_size := tap_size() ? tap_min() : 44
	if nendo.box(nendo.id("OotaControls", id))(
	{width = nendo.fixed(width), gap = 10, align = {y = .Center}},
	) {
		if nendo.box(target)(
		{
			width = nendo.fixed(button_size),
			height = nendo.fixed(button_size),
			align = {x = .Center, y = .Center},
			color = hovered() ? fade(ACCENT, 0.8) : ACCENT,
			radius = nendo.radius(button_size / 2),
		},
		) {
			if hovered() {
				tooltip(active ? tr("Stop") : tr("Play"), .Above)
			}
			nendo.text(
				active ? "\uf04d" : "\uf04b",
				{font = FONT_ICON, size = 16, color = ON_ACCENT},
			)
		}
		if title_w := width - button_size - 10; song.title != "" && title_w > 0 {
			nendo.text(
				text_ellipsis(song.title, title_w, FONT_TITLE, 17),
				{font = FONT_TITLE, size = 17, color = TEXT, wrap = .None},
			)
		}
	}
	if nendo.pointer_over(target) {
		oota_hover = {song, target.id, active}
		cursor_raise(.Pointer)
	}
	if active && oota_current_note(song) == 0 {
		nendo.text(tr("Starting playback…"), {font = FONT_BODY, size = 12, color = TEXT_DIM})
		busy_bar(fmt.tprintf("OotaBusy%d", id), width)
	}
	columns := oota_staff_columns(song.count, width)
	rows := (song.count + columns - 1) / columns
	if nendo.box(nendo.id("OotaStaff", id))(
	{
		width = nendo.fixed(width),
		height = nendo.fixed(f32(rows) * OOTA_STAFF_HEIGHT),
		inert = true,
		custom = song,
	},
	) {}
}

@(private = "file")
OOTA_STAFF_HEIGHT :: 104
@(private = "file")
OOTA_BEND_SIZE :: u16(10)

@(private = "file")
oota_staff_columns :: proc(count: int, width: f32) -> int {
	flat := rl.MeasureTextLine(FONT_BODY, OOTA_BEND_SIZE, OOTA_BENDS[0], 0).x
	sharp := rl.MeasureTextLine(FONT_BODY, OOTA_BEND_SIZE, OOTA_BENDS[6], 0).x
	return clamp(int(width / max(27, max(flat, sharp) + 2)), 1, count)
}

// MIDI 71–89: use the nearest hole (D5, F5, A5, B5, D6). Ties bend the lower hole up.
@(private = "file")
OOTA_FINGERING := [19][2]i8 {
	{0, -3},
	{0, -2},
	{0, -1},
	{0, 0},
	{0, 1},
	{1, -1},
	{1, 0},
	{1, 1},
	{1, 2},
	{2, -1},
	{2, 0},
	{2, 1},
	{3, 0},
	{3, 1},
	{4, -1},
	{4, 0},
	{4, 1},
	{4, 2},
	{4, 3},
}

@(private = "file")
OOTA_ARROWS := [4][2]f32{{0, 1}, {1, 0}, {-1, 0}, {0, -1}}
@(private = "file")
OOTA_BENDS := [7]string{"♭♭♭", "♭♭", "♭", "", "♯", "♯♯", "♯♯♯"}

@(private)
oota_draw_staff :: proc(song: ^Oota_Song, bounds: nendo.Rect) {
	columns := oota_staff_columns(song.count, bounds.width)
	cell := bounds.width / f32(columns)
	current := int(oota_current_note(song))
	if oota_player.song == song {
		frame_deadline = min(frame_deadline, rl.GetTime() + 1.0 / 60)
	}
	line := nendo_color(fade(DANGER, 0.52))
	mark := nendo_color(DANGER)
	triangles: [16 * 3]rl.Vertex
	used := 0
	for note, i in song.notes[:song.count] {
		top := bounds.y + f32(i / columns) * OOTA_STAFF_HEIGHT + 24
		if i % columns == 0 {
			for step in 0 ..< 5 {
				rl.DrawRectangleRec(bounds.x, top + f32(step * 16), bounds.width, 1, line)
			}
		}
		step, bend := OOTA_FINGERING[note.midi - 71][0], OOTA_FINGERING[note.midi - 71][1]
		x, y := bounds.x + (f32(i % columns) + 0.5) * cell, top + f32((4 - step) * 16)
		radius := i + 1 == current ? f32(11.5) : 9
		fill := step == 0 ? rl.Color{37, 99, 235, 255} : rl.Color{250, 204, 21, 255}
		rl.DrawRectangleRoundedPx(x - radius, y - radius, radius * 2, radius * 2, radius, fill)
		if step == 0 {
			letter := rl.MeasureTextLine(FONT_BODY, 11, "A", 0)
			rl.DrawTextLine(
				FONT_BODY,
				11,
				"A",
				x - letter.x / 2,
				y - letter.y / 2,
				0,
				{255, 255, 255, 255},
			)
		} else {
			direction := OOTA_ARROWS[step - 1]
			across := [2]f32{-direction.y, direction.x}
			size := radius * 0.56
			for p, j in ([3][2]f32{direction, -direction * 0.72 + across, -direction * 0.72 - across}) {
				triangles[used + j] = {
					position = {x + p.x * size, y + p.y * size},
					color    = {0.21, 0.12, 0.03, 1},
				}
			}
			used += 3
		}
		if bend != 0 {
			accidental := OOTA_BENDS[bend + 3]
			extent := rl.MeasureTextLine(FONT_BODY, OOTA_BEND_SIZE, accidental, 0)
			left := min(x + radius * 0.55, x + cell / 2 - extent.x)
			rl.DrawTextLine(
				FONT_BODY,
				OOTA_BEND_SIZE,
				accidental,
				left,
				y - radius - extent.y,
				0,
				mark,
			)
		}
	}
	if used !=
	   0 {rl.DrawTrianglesClipped(triangles[:used], bounds.x, bounds.y, bounds.width, bounds.height)}
}
