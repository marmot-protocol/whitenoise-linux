// ThumbHash decoder, derived from https://github.com/evanw/thumbhash.
// Copyright (c) 2023 Evan Wallace
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
package main

import "core:encoding/base64"
import "core:math"
import rl "sdlrl"

@(private)
Thumbhash :: struct {
	bytes:  [25]u8,
	aspect: f32,
}

@(private)
Thumbhash_Preview :: struct {
	hash: Thumbhash,
	tex:  rl.Texture2D,
	tried: bool,
}

@(private)
thumbhash_parse :: proc(encoded: string) -> (hash: Thumbhash) {
	// iOS pads standard base64; Android omits padding. A 7×7 luma
	// channel and two 3×3 chroma channels fit in 25 bytes with the header.
	if len(encoded) < 7 || len(encoded) > 36 {return {}}
	options: base64.Decode_Options = {.Strict}
	if encoded[len(encoded) - 1] != '=' {options += {.No_Padding}}
	raw, err := base64.decode_into_buf(hash.bytes[:], encoded, options = options)
	if err != nil || len(raw) < 5 {return {}}
	alpha := raw[2] & 128 != 0
	long, short := alpha ? 5 : 7, int(raw[3] & 7)
	if short < 1 || short > long {return {}}
	// The samples occupy a triangle in frequency space, excluding DC.
	// One nibble per sample, low nibble first, rounded up to whole bytes.
	coefficients := thumbhash_terms(long, max(3, short)) + 2 * thumbhash_terms(3, 3)
	header := 5
	if alpha {header += 1; coefficients += thumbhash_terms(5, 5)}
	if len(raw) != header + (coefficients + 1) / 2 {return {}}
	hash.aspect = raw[4] & 128 != 0 ? f32(long) / f32(short) : f32(short) / f32(long)
	return
}

@(private = "file")
thumbhash_terms :: proc(nx, ny: int) -> int {
	count := 0
	for y in 0 ..< ny {count += (nx * (ny - y) + ny - 1) / ny}
	return count - 1
}

@(private)
THUMBHASH_EDGE :: 32

@(private)
thumbhash_rgba :: proc(hash: Thumbhash, rgba: ^[THUMBHASH_EDGE * THUMBHASH_EDGE * 4]u8) -> (w, h: i32) {
	if hash.aspect == 0 {return 0, 0}
	b := hash.bytes
	h24 := u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16
	h16 := u32(b[3]) | u32(b[4]) << 8
	alpha := h24 >> 23 != 0
	long, short := alpha ? 5 : 7, max(3, int(h16 & 7))
	landscape := h16 >> 15 != 0
	lx, ly := landscape ? long : short, landscape ? short : long
	dc := [4]f64{
		f64(h24 & 63) / 63,
		f64(h24 >> 6 & 63) / 31.5 - 1,
		f64(h24 >> 12 & 63) / 31.5 - 1,
		alpha ? f64(b[5] & 15) / 15 : 1,
	}
	scales := [4]f64{
		f64(h24 >> 18 & 31) / 31,
		1.25 * f64(h16 >> 3 & 63) / 63,
		1.25 * f64(h16 >> 9 & 63) / 63,
		f64(b[5] >> 4) / 15,
	}
	Term :: struct {channel, x, y: int, value: f64}
	terms: [40]Term
	n := 0
	start := alpha ? 6 : 5
	for channel in 0 ..< (alpha ? 4 : 3) {
		nx := channel == 0 ? lx : (channel == 3 ? 5 : 3)
		ny := channel == 0 ? ly : (channel == 3 ? 5 : 3)
		for y in 0 ..< ny {
			x := y == 0 ? 1 : 0
			for x * ny < nx * (ny - y) {
				packed := b[start + n / 2] >> uint((n % 2) * 4) & 15
				terms[n] = {channel, x, y, (f64(packed) / 7.5 - 1) * 2 * scales[channel]}
				n += 1
				x += 1
			}
		}
	}
	w = i32(math.round(THUMBHASH_EDGE * min(1.0, f64(hash.aspect))))
	h = i32(math.round(THUMBHASH_EDGE * min(1.0, 1.0 / f64(hash.aspect))))
	fx, fy: [THUMBHASH_EDGE][7]f64
	for x in 0 ..< int(w) {
		for k in 0 ..< 7 {fx[x][k] = math.cos(math.PI * (f64(x) + 0.5) * f64(k) / f64(w))}
	}
	for y in 0 ..< int(h) {
		for k in 0 ..< 7 {fy[y][k] = math.cos(math.PI * (f64(y) + 0.5) * f64(k) / f64(h))}
		for x in 0 ..< int(w) {
			color := dc
			for term in terms[:n] {color[term.channel] += term.value * fx[x][term.x] * fy[y][term.y]}
			l, p, q, a := color[0], color[1], color[2], color[3]
			blue := l - 2.0 / 3.0 * p
			red := (3 * l - blue + q) / 2
			i := (y * int(w) + x) * 4
			pixel := [4]f64{red, red - q, blue, a}
			for c, j in pixel {rgba[i + j] = u8(clamp(c, 0, 1) * 255)}
		}
	}
	return
}

@(private)
thumbhash_texture :: proc(preview: ^Thumbhash_Preview) -> ^rl.Texture2D {
	if preview == nil {return nil}
	if !preview.tried {
		preview.tried = true
		pixels: [THUMBHASH_EDGE * THUMBHASH_EDGE * 4]u8
		w, h := thumbhash_rgba(preview.hash, &pixels)
		preview.tex = rl.LoadTextureFromImage({data = raw_data(pixels[:]), width = w, height = h})
	}
	return preview.tex.tex != nil ? &preview.tex : nil
}
