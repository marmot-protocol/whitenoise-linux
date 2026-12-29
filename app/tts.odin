package main

import "core:fmt"
import "core:os"
import "core:strings"
import rl "sdlrl"

@(private)
TTS_AVAILABLE :: ODIN_OS != .OpenBSD && ODIN_PLATFORM_SUBTARGET != .Android

@(private)
TTS_VOICES := [?]struct {
	id, name: string,
} {
	{"F1", N_("Calm and steady")},
	{"F2", N_("Bright and cheerful")},
	{"F3", N_("Clear announcer")},
	{"F4", N_("Crisp and confident")},
	{"F5", N_("Gentle and soothing")},
	{"M1", N_("Lively and upbeat")},
	{"M2", N_("Deep and composed")},
	{"M3", N_("Polished and authoritative")},
	{"M4", N_("Soft and friendly")},
	{"M5", N_("Warm storyteller")},
}

@(private)
TTS_MODEL_REV :: "cca5a0e6c96e1d2c720986bf7e75fcc81dee3ae4"

// Same order and byte sizes as the pinned manifest in tts_models.h.
@(private)
TTS_MODEL_SIZES := [?]i64{3700147, 36416150, 78400833, 25991073, 8253, 262144, 517168, 1070}

@(private)
TTS_MODEL_FILES := [?]string {
	"duration_predictor.int8.onnx",
	"text_encoder.int8.onnx",
	"vector_estimator.int8.onnx",
	"vocoder.int8.onnx",
	"tts.json",
	"unicode_indexer.bin",
	"voice.bin",
	"LICENSE",
}

@(private)
Tts_Reading :: struct {
	text:            string,
	voice, language: int,
}

@(private)
Tts_State :: struct {
	child:          os.Process,
	file:           ^Helper_Ipc,
	status:         u8,
	account:        string,
	model, percent: u8,
	ready:          [len(TTS_MODEL_SIZES)]bool,
	checked_at:     f64,
	download_only:  bool,
	pending:        Tts_Reading,
}

@(private)
tts_stop :: proc(ui: ^Ui_State, keep_download := false) {
	tts_clear(&ui.speech)
	tts_cancel(ui, keep_download)
}

@(private)
tts_cancel :: proc(ui: ^Ui_State, keep_download := false) {
	if ui.tts.file == nil {
		return
	}
	delete(ui.tts.pending.text)
	ui.tts.pending = {}
	if keep_download && ui.tts.download_only {return}
	_ = os.process_kill(ui.tts.child)
	_, _ = os.process_wait(ui.tts.child)
	wn_ipc_close(ui.tts.file)
	delete(ui.tts.account)
	ui.tts = {
		ready = ui.tts.ready,
	}
}

@(private)
tts_read :: proc(ui: ^Ui_State, text: string) {
	if !TTS_AVAILABLE || !ui.prefs.tts_enabled || strings.trim_space(text) == "" {
		return
	}
	if len(text) > 1024 * 1024 || strings.contains(text, "\x00") {
		toast(ui, tr("Couldn't read this message aloud. Choose a shorter text message."))
		return
	}
	tts_stop(ui, keep_download = true)
	tts_submit(ui, text)
}

@(private)
tts_submit :: proc(ui: ^Ui_State, text: string) {
	reading := Tts_Reading {
		text     = text,
		voice    = clamp(ui.prefs.tts_voice, 0, len(TTS_VOICES) - 1),
		language = tts_language(ui, text),
	}
	if ui.tts.download_only {
		delete(ui.tts.pending.text)
		reading.text = strings.clone(text)
		ui.tts.pending = reading
		return
	}
	tts_play(ui, reading)
}

@(private)
tts_download :: proc(ui: ^Ui_State) {
	if !TTS_AVAILABLE || !ui.prefs.tts_enabled || ui.tts.file != nil {return}
	if !tts_start(ui, {}) {ui.tts.status = 'E'}
}

@(private = "file")
tts_play :: proc(ui: ^Ui_State, reading: Tts_Reading) {
	stt_stop(ui)
	if !tts_start(ui, reading) {
		ui.speech.paused = ui.speech.count != 0
		toast(ui, tr("Couldn't start reading aloud. Please try again."))
	}
}

@(private = "file")
tts_start :: proc(ui: ^Ui_State, reading: Tts_Reading) -> bool {
	// The helper sees only a random mapping token, never message text in argv or files.
	download_only := reading.text == ""
	payload := transmute([]u8)reading.text
	// IPC publishes the first four bytes atomically: status plus either
	// download progress or a 24-bit playback offset. Byte 4 is read-only.
	header := [5]u8 {
		0 = 'W',
		4 = TTS_RATES[clamp(ui.prefs.tts_rate, 0, len(TTS_RATES) - 1)],
	}
	file := wn_ipc_create(uint(len(header) + max(1, len(payload))))
	if file == nil {return false}
	ok := false
	defer if !ok {
		wn_ipc_close(file)
	}
	if helper_write_at(file, header[:]) != len(header) ||
	   (!download_only &&
			   helper_write_at(file, payload, len(header)) != len(payload)) {return false}
	child, start_err := os.process_start(
		{
			command = {
				helper_path("wn-tts"),
				fmt.tprintf("%s/tts/%s", data_home, TTS_MODEL_REV),
				download_only ? "download" : TTS_VOICES[reading.voice].id,
				fmt.tprintf("%d", os.get_pid()),
				TTS_LANGUAGES[reading.language].code,
				string(wn_ipc_name(file)),
				fmt.tprintf("%d", wn_ipc_size(file)),
			},
		},
	)
	if start_err != nil {return false}
	ok = true
	ui.tts = {
		child         = child,
		file          = file,
		status        = 'W',
		account       = strings.clone(ui.account_ref),
		ready         = ui.tts.ready,
		checked_at    = ui.tts.checked_at,
		download_only = download_only,
	}
	return true
}

@(private)
tts_tick :: proc(ui: ^Ui_State) {
	if ui.page == .Settings &&
	   ui.prefs.tts_enabled &&
	   (ui.tts.checked_at == 0 || rl.GetTime() - ui.tts.checked_at >= 1) {
		for size, i in TTS_MODEL_SIZES {
			name := TTS_MODEL_FILES[i]
			info, err := os.stat(
				fmt.tprintf("%s/tts/%s/%s", data_home, TTS_MODEL_REV, name),
				context.temp_allocator,
			)
			ui.tts.ready[i] = err == nil && info.type == .Regular && info.size == size
		}
		ui.tts.checked_at = rl.GetTime()
	}
	p := &ui.speech
	if p.count != 0 && (p.account != ui.account_ref || !ui.prefs.tts_enabled) {
		tts_stop(ui)
		return
	}
	if ui.tts.file == nil {return}
	if !ui.prefs.tts_enabled || ui.tts.account != ui.account_ref {
		tts_stop(ui)
		return
	}
	status: [4]u8
	if helper_read_at(ui.tts.file, status[:], 0) == len(status) {
		ui.tts.status = status[0]
		if status[0] == 'D' && int(status[1]) < len(TTS_MODEL_SIZES) && status[2] <= 100 {
			ui.tts.model, ui.tts.percent = status[1], status[2]
		}
		if status[0] == 'G' || status[0] == 'P' {
			for &ready in ui.tts.ready {ready = true}
		}
		if status[0] == 'P' && p.count > 0 && !ui.tts.download_only {
			at := p.base + (int(status[1]) | int(status[2]) << 8 | int(status[3]) << 16)
			if at < len(p.items[p.current]) {
				for p.sentence + 1 < len(p.starts) && p.starts[p.sentence + 1] <= at {
					p.sentence += 1
				}
			}
		}
	}
	state, err := os.process_wait(ui.tts.child, timeout = 0)
	if err == .Timeout {
		return
	}
	wn_ipc_close(ui.tts.file)
	delete(ui.tts.account)
	pending, download_only := ui.tts.pending, ui.tts.download_only
	defer delete(pending.text)
	ui.tts = {
		ready = ui.tts.ready,
	}
	if err != nil || state.exit_code != 0 {
		p.paused = p.count != 0
		switch state.exit_code {
		case 1:
			ui.tts.status = 'F'
			toast(
				ui,
				tr(
					"Couldn't download the speech model. Check your connection and available disk space, then try again.",
				),
			)
		case 3:
			toast(ui, tr("Couldn't play speech. Check your audio output and try again."))
		case:
			if download_only {
				ui.tts.status = 'E'
				toast(ui, tr("Couldn't start the speech model download. Please try again."))
			} else {
				toast(ui, tr("Couldn't read this message aloud. Please try again."))
			}
		}
	} else if download_only {
		for &ready in ui.tts.ready {ready = true}
		if pending.text != "" {tts_play(ui, pending)}
	} else {
		tts_advance(ui)
	}
}

@(private)
tts_status :: proc(ui: ^Ui_State) -> string {
	if ui.tts.download_only && ui.tts.status != 'D' {return tr("Preparing download...")}
	switch ui.tts.status {
	case 'D':
		return tr("Downloading speech model...")
	case 'P':
		return tr("Reading aloud...")
	case:
		return tr("Preparing speech...")
	}
}
