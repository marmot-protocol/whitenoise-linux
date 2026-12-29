package main

import "core:encoding/endian"
import "core:mem"
import "core:sync"
import rl "sdlrl"

@(private = "file")
Avatar_Loop :: struct {
	strip:   rl.Image,
	texture: ^rl.Texture2D,
	index:   i32,
	next:    f64,
	frame:   u32,
}

@(private = "file")
avatar_loops: map[^rl.Texture2D]^Avatar_Loop

// Include queued results in the session budget, not just installed textures.
@(private = "file")
avatar_strip_bytes: int
@(private = "file")
AVATAR_STRIP_LIMIT :: 32 << 20

@(private)
avatar_strip_decode :: proc(data: []u8) -> rl.Image {
	if len(data) < 6 || (string(data[:6]) != "GIF89a" && string(data[:6]) != "GIF87a") ||
	   !gif_valid(data) || sync.atomic_load(&avatar_strip_bytes) >= AVATAR_STRIP_LIMIT {return {}}
	strip := rl.LoadAvatarStrip(data)
	if strip.data == nil {return {}}
	n, h := strip.width, strip.height
	if n < 1 || n > 128 || h % (n + 1) != 0 || h / (n + 1) < 2 || h / (n + 1) > 128 {
		rl.UnloadImage(strip)
		return {}
	}
	bytes := int(n * h * 4)
	if sync.atomic_add(&avatar_strip_bytes, bytes) + bytes > AVATAR_STRIP_LIMIT {
		avatar_strip_free(strip)
		return {}
	}
	return strip
}

@(private)
avatar_strip_free :: proc(strip: rl.Image) {
	if strip.data == nil {return}
	bytes := int(strip.width * strip.height * 4)
	mem.zero_slice(strip.data[:bytes])
	rl.UnloadImage(strip)
	sync.atomic_add(&avatar_strip_bytes, -bytes)
}

@(private)
avatar_loop_install :: proc(tex: ^rl.Texture2D, strip: rl.Image) {
	if strip.data == nil {return}
	loop := new(Avatar_Loop)
	loop.strip = strip
	avatar_loops[tex] = loop
}

@(private)
avatar_loop_forget :: proc(tex: ^rl.Texture2D) {
	if loop, ok := avatar_loops[tex]; ok {
		delete_key(&avatar_loops, tex)
		if loop.texture != nil {
			forget_avatar(loop.texture)
			rl.UnloadTexture(loop.texture^)
			free(loop.texture)
		}
		avatar_strip_free(loop.strip)
		free(loop)
	}
}

// Advance once per layout, even when several rows share a picture. Offscreen
// loops need no timer. Keep only the current frame and its mask variants.
@(private)
avatar_frame :: proc(still: ^rl.Texture2D, at: f64 = -1) -> ^rl.Texture2D {
	loop := avatar_loops[still]
	if loop == nil || !motion_on() {return still}
	now := at < 0 ? rl.GetTime() : at
	if loop.texture == nil || (loop.frame != anim_frame && now >= loop.next) {
		n := loop.strip.width
		if loop.texture != nil {
			loop.index = (loop.index + 1) % (loop.strip.height / (n + 1))
		}
		start := loop.index * n * (n + 1) * 4
		delay, _ := endian.get_u32(loop.strip.data[start:start + 4], .Little)
		loop.next = now + (delay < 20 ? 0.1 : f64(delay) / 1000)
		start += n * 4
		frame := loop.strip.data[start:start + n * n * 4]
		if loop.texture == nil {
			pixels := make([]u8, len(frame))
			copy(pixels, frame)
			loop.texture = photo_install(pixels, n)
		} else {
			avatar_update(loop.texture, frame)
		}
		loop.frame = anim_frame
	}
	frame_deadline = min(frame_deadline, loop.next)
	return loop.texture.tex == nil ? still : loop.texture
}
