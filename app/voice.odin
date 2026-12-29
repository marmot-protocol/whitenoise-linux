// Capture and review share one in-memory PCM draft. Only Send encodes
// it as a WAV and hands it off to the attachment worker.
package main

import "core:encoding/endian"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "nendo"
import sdl "vendor:sdl3"

import marmot "../marmot"

VOICE_RATE :: 48000 // Hz, 16-bit PCM mono

Voice_Rec :: struct {
	starting:                  ^Voice_Start,
	review:                    bool,
	output:                    ^sdl.AudioStream,
	queued:                    int, // samples submitted to the output stream
	account, group, thread_id: string,
	stream:                    ^sdl.AudioStream, // nil = not recording
	samples:                   [dynamic]i16,
	level:                     f32, // live input peak, 0..1, decays per frame
}

@(private = "file")
Voice_Start :: struct {
	mutex:           sync.Mutex,
	done, cancelled: bool,
	playback:        bool,
	stream:          ^sdl.AudioStream,
}

voice: Voice_Rec

@(private)
voice_active :: proc() -> bool {
	return voice.starting != nil || voice.stream != nil || voice.review
}

@(private = "file")
voice_close :: proc(stream: ^sdl.AudioStream) {
	if stream == nil {
		return
	}
	sdl.DestroyAudioStream(stream) // also closes its device
	sdl.QuitSubSystem({.AUDIO})
}

@(private = "file")
voice_worker :: proc(job: ^Voice_Start) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	sync.lock(&job.mutex)
	cancelled := job.cancelled
	sync.unlock(&job.mutex)
	if cancelled {
		free(job)
		return
	}
	// Init and device discovery can block indefinitely without a capture service.
	// Only this worker owns the stream until the frame loop adopts its result.
	stream: ^sdl.AudioStream
	if sdl.InitSubSystem({.AUDIO}) {
		spec := sdl.AudioSpec {
			format   = .S16,
			channels = 1,
			freq     = VOICE_RATE,
		}
		device := job.playback ? sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK : sdl.AUDIO_DEVICE_DEFAULT_RECORDING
		stream = sdl.OpenAudioDeviceStream(device, &spec, nil, nil)
		if stream == nil {
			sdl.QuitSubSystem({.AUDIO})
		} else if !sdl.ResumeAudioStreamDevice(stream) {
			voice_close(stream)
			stream = nil
		}
	}
	sync.lock(&job.mutex)
	if !job.cancelled {
		job.stream = stream
		job.done = true
		sync.unlock(&job.mutex)
		return
	}
	sync.unlock(&job.mutex)
	// Cancel detached this job. A late success must never start a new recording.
	voice_close(stream)
	free(job)
}

voice_start :: proc(ui: ^Ui_State) {
	if voice_active() {
		return
	}
	voice.account = strings.clone(ui.account_ref)
	voice.group = strings.clone(composer_message_group(ui))
	voice.thread_id = strings.clone(thread_cur(ui))
	voice_open()
}

@(private = "file")
voice_open :: proc() {
	voice.starting = new(Voice_Start)
	voice.starting.playback = voice.review
	append(&send_threads, thread.create_and_start_with_poly_data(voice.starting, voice_worker))
}

@(private = "file")
voice_stop :: proc() {
	if job := voice.starting; job != nil {
		voice.starting = nil
		sync.lock(&job.mutex)
		job.cancelled = true
		done, stream := job.done, job.stream
		sync.unlock(&job.mutex)
		if done {
			voice_close(stream)
			free(job)
		}
		// Otherwise the worker will free the detached job and its eventual stream.
	}
	if voice.stream != nil {
		voice_close(voice.stream)
		voice.stream = nil
	}
	if voice.output != nil {
		voice_close(voice.output)
		voice.output = nil
		voice.queued = 0
	}
}

voice_cancel :: proc() {
	voice_stop()
	delete(voice.samples)
	delete(voice.account)
	delete(voice.group)
	delete(voice.thread_id)
	voice = {}
}

@(private)
voice_finish :: proc() {
	if voice.stream == nil {return}
	voice_poll()
	voice_stop()
	if len(voice.samples) == 0 {
		voice_cancel()
		return
	}
	voice.review = true
}

@(private)
voice_toggle_playback :: proc() {
	if !voice.review {return}
	if voice.output != nil || voice.starting != nil {
		voice_stop()
	} else {
		voice_open()
	}
}

@(private = "file")
voice_playback_error :: proc() {
	voice_stop()
	toast(g_ui, tr("Couldn't play the recording. Check your audio output and try again."))
}

// Keep at most half a second queued, even for a long draft.
@(private = "file")
voice_feed :: proc() {
	pending := sdl.GetAudioStreamQueued(voice.output)
	if pending < 0 {
		voice_playback_error()
		return
	}
	if voice.queued == len(voice.samples) {
		if pending == 0 {voice_stop()}
		return
	}
	count := min(len(voice.samples) - voice.queued, VOICE_RATE / 2 - int(pending) / size_of(i16))
	if count <= 0 {return}
	if !sdl.PutAudioStreamData(voice.output, &voice.samples[voice.queued], i32(count * size_of(i16))) {
		voice_playback_error()
		return
	}
	voice.queued += count
	if voice.queued == len(voice.samples) && !sdl.FlushAudioStream(voice.output) {
		voice_playback_error()
	}
}

// Per frame: adopt completed startup on the UI thread, then move captured
// samples out of the SDL stream and track their peak as the live meter.
voice_poll :: proc() {
	if voice_active() && g_ui != nil && !voice_matches(g_ui) {
		voice_cancel()
		return
	}
	if job := voice.starting; job != nil {
		sync.lock(&job.mutex)
		done, stream := job.done, job.stream
		sync.unlock(&job.mutex)
		if !done {
			return
		}
		voice.starting = nil
		free(job)
		if voice.review {
			voice.output = stream
			if stream == nil {voice_playback_error()}
		} else if stream != nil {
			voice.stream = stream
		} else {
			voice_cancel()
			set_status(
				g_ui,
				strings.clone(tr("Couldn't open the microphone. Please try again.")),
				.Error,
			)
		}
	}
	if voice.output != nil {voice_feed()}
	if voice.stream == nil {
		return
	}
	peak: f32
	buf: [4096]i16
	for {
		got := sdl.GetAudioStreamData(voice.stream, &buf, size_of(buf))
		if got <= 0 {
			break
		}
		chunk := buf[:int(got) / 2]
		append(&voice.samples, ..chunk)
		for s in chunk {
			peak = max(peak, abs(f32(s)) / 32768)
		}
	}
	voice.level = max(peak, voice.level * 0.85)
}

// A chat refresh or thread change must not redirect a recording.
@(private = "file")
voice_matches :: proc(ui: ^Ui_State) -> bool {
	return voice.account == ui.account_ref && voice.group == composer_message_group(ui) &&
	       voice.thread_id == thread_cur(ui)
}

voice_send :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if !voice.review || !voice_matches(ui) || new_send_paused(ui) || thread_send_paused(ui) {
		return
	}
	voice_stop()
	defer voice_cancel()
	if len(voice.samples) == 0 {
		return
	}
	name := fmt.aprintf("voice-%d.wav", time.time_to_unix(time.now()))
	info := profile_info(client, ui.account_ref)

	send_ticket += 1
	p := Pending_Send {
		ticket      = send_ticket,
		account_ref = strings.clone(ui.account_ref),
		group_id    = strings.clone(composer_message_group(ui)),
		sender      = strings.clone(len(info.name) > 0 ? info.name : "you"),
		body        = strings.clone(name),
		thread      = strings.clone(thread_cur(ui)),
		reply_to    = strings.clone(thread_cur(ui) == "" ? ui.replying : ""),
	}
	append(
		&p.atts,
		Pending_Att{name = name, media_type = "audio/wav", data = wav_encode(voice.samples[:])},
	)
	append(&ui.pending, p)
	spawn_send(ui, client, &ui.pending[len(ui.pending) - 1])

	ui.scroll_pending = true
}

// 44-byte canonical PCM WAV header + the samples, little-endian.
wav_encode :: proc(samples: []i16) -> []u8 {
	data_len := len(samples) * size_of(i16)
	out := make([]u8, 44 + data_len)
	copy(out, "RIFF")
	endian.put_u32(out[4:], .Little, u32(36 + data_len))
	copy(out[8:], "WAVEfmt ")
	endian.put_u32(out[16:], .Little, 16) // fmt chunk size
	endian.put_u16(out[20:], .Little, 1) // PCM
	endian.put_u16(out[22:], .Little, 1) // mono
	endian.put_u32(out[24:], .Little, VOICE_RATE)
	endian.put_u32(out[28:], .Little, VOICE_RATE * 2) // byte rate
	endian.put_u16(out[32:], .Little, 2) // block align
	endian.put_u16(out[34:], .Little, 16) // bits per sample
	copy(out[36:], "data")
	endian.put_u32(out[40:], .Little, u32(data_len))
	copy(out[44:], slice.to_bytes(samples))
	return out
}

@(private = "file")
voice_review_bar :: proc() {
	if nendo.box(nendo.id("VoiceBar"))(
	{
		width = nendo.grow(),
		direction = .Column,
		padding = nendo.pad(10),
		gap = 6,
		color = ROW_BG,
		radius = rr(16),
	},
	) {
		if nendo.box(nendo.id("VoiceActions"))(
		{width = nendo.grow(), align = {y = .Center}, gap = 8},
		) {
			action_chip("VoiceCancel", 0, tr("Discard"))
			if nendo.box(nendo.id("VoiceReviewGap"))({width = nendo.grow()}) {}
			action_chip("VoiceSend", 0, tr("Send"))
		}
		if nendo.box(nendo.id("VoicePreview"))(
		{width = nendo.grow(), align = {y = .Center}, gap = 8},
		) {
			playing := voice.output != nil || voice.starting != nil
			action_chip("VoicePlay", 0, playing ? tr("Stop") : tr("Play"))
			if voice.starting != nil {
				nendo.text(tr("Starting playback…"), {font = FONT_BODY, size = 12, color = TEXT_DIM})
			} else {
				duration := fmt_clock(f64(len(voice.samples)) / VOICE_RATE)
				if voice.output != nil {
					pending := max(0, int(sdl.GetAudioStreamQueued(voice.output)))
					elapsed := voice.queued - pending / size_of(i16)
					duration = fmt.tprintf("%s / %s", fmt_clock(f64(elapsed) / VOICE_RATE), duration)
				}
				nendo.text(duration, {font = FONT_MONO, size = 12, color = TEXT})
			}
		}
		if voice.starting != nil {busy_bar("VoicePlaybackBusy")}
	}
}

// Starting keeps Cancel reachable while SDL opens the microphone.
// Once recording, the meter yields width to the elapsed time and actions.
VOICE_METER_W :: 120

voice_bar :: proc() {
	if voice.review {
		voice_review_bar()
		return
	}
	starting := voice.starting != nil
	phone := single_pane()
	if nendo.box(nendo.id("VoiceBar"))(
	{
		width = nendo.grow(),
		height = nendo.fit(min = 44),
		padding = {left = phone ? 12 : 16, right = phone ? 12 : 16, top = 8, bottom = 8},
		gap = phone ? 6 : 10,
		direction = starting ? .Column : .Row,
		align = {y = .Center},
		color = ROW_BG,
		radius = rr(22),
		border = {color = DANGER, width = bw()},
	},
	) {
		if starting {
			if nendo.box(nendo.id("VoiceStartingRow"))(
			{width = nendo.grow(), gap = 8, align = {y = .Center}},
			) {
				if nendo.box(nendo.id("VoiceStartingLabel"))({width = nendo.grow()}) {
					nendo.text(
						tr("Starting microphone…"),
						{font = FONT_BODY, size = 13, color = TEXT},
					)
				}
				action_chip("VoiceCancel", 0, tr("Cancel"))
			}
			busy_bar("VoiceStartBusy")
			return
		}
		if nendo.box(nendo.id("VoiceDot"))(
		{width = nendo.fixed(10), height = nendo.fixed(10), color = DANGER, radius = rr(5)},
		) {}
		if !phone {
			nendo.text(tr("Recording"), {font = FONT_TITLE, size = 13, color = TEXT})
		}
		nendo.text(
			fmt_clock(f64(len(voice.samples)) / VOICE_RATE),
			{font = FONT_MONO, size = 12, color = TEXT_DIM},
		)
		if nendo.box(nendo.id("VoiceMeter"))(
		{
			width = nendo.grow(max = VOICE_METER_W),
			height = nendo.fixed(8),
			padding = {left = 1, right = 1},
			align = {y = .Center},
			color = PLATE,
			radius = rr(4),
		},
		) {
			if nendo.box(nendo.id("VoiceMeterFill"))(
			{
				width = nendo.percent(max(0.02, voice.level)),
				height = nendo.fixed(6),
				color = ACCENT,
				radius = rr(3),
			},
			) {}
		}
		if !phone {
			if nendo.box(nendo.id("VoiceGap"))({width = nendo.grow()}) {}
		}
		action_chip("VoiceCancel", 0, tr("Cancel"))
		action_chip("VoiceStop", 0, tr("Stop"))
	}
}
