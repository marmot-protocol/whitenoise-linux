package main

import "core:slice"
import "core:sync"
import "core:testing"

import rl "sdlrl"

@(private = "file")
raster_fixture_free :: proc(view: ^Stl_View) {
	view.insp = {}
	view.tris = nil
	stl_view_free(view)
}

@(private = "file")
raster_triangle :: proc(z: f32) -> [9]f32 {
	return {-1, -1, z, 1, -1, z, 0, 1, z}
}

@(private = "file")
raster_layers :: proc(layers: [][9]f32, materials: []i32, mats: []f32) -> [4]u8 {
	view := stl_view_make(slice.reinterpret([]f32, layers))
	defer raster_fixture_free(view)
	view.insp.mode = .Base_Color
	view.insp.mat, view.insp.mats = materials, mats
	view.yaw, view.pitch = 0, 0
	stl_draw(view, {0, 0, 32, 32})
	pixel: [4]u8
	copy(pixel[:], view.pix[(16 * 32 + 16) * 4:][:4])
	return pixel
}

@(test)
model_translucent_order :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	old_scale, old_zoom := UI_SCALE, UI_ZOOM
	UI_SCALE, UI_ZOOM = 1, 1
	defer {UI_SCALE, UI_ZOOM = old_scale, old_zoom}

	mats: [3 * FBX_MAT_FLOATS]f32
	mats[0], mats[11] = 1, 0.5
	mats[FBX_MAT_FLOATS + 1], mats[FBX_MAT_FLOATS + 11] = 1, 0.5
	mats[2 * FBX_MAT_FLOATS + 2], mats[2 * FBX_MAT_FLOATS + 11] = 1, 1
	near, middle, far := raster_triangle(0.5), raster_triangle(0), raster_triangle(-0.5)

	for order in ([][3]int{{0, 1, 2}, {1, 0, 2}, {2, 1, 0}, {2, 0, 1}}) {
		source := [3][9]f32{near, middle, far}
		layers: [3][9]f32
		materials: [3]i32
		for from, i in order {
			layers[i], materials[i] = source[from], i32(from)
		}
		pixel := raster_layers(layers[:], materials[:], mats[:])
		testing.expect(t, pixel == {128, 64, 64, 255} || pixel == {128, 64, 63, 255})
	}

	hidden := [2][9]f32{far, near}
	pixel := raster_layers(hidden[:], {0, 2}, mats[:])
	testing.expect_value(t, pixel, [4]u8{0, 0, 255, 255})

	alone := [1][9]f32{near}
	pixel = raster_layers(alone[:], {0}, mats[:])
	testing.expect_value(t, pixel, [4]u8{255, 0, 0, 128})
}

@(private = "file")
checker_pixels :: proc(uv: []f32) -> []u8 {
	triangle := [1][9]f32{raster_triangle(0)}
	view := stl_view_make(slice.reinterpret([]f32, triangle[:]))
	defer raster_fixture_free(view)
	view.insp.mode, view.insp.uv = .Uv_Checker, uv
	view.yaw, view.pitch = 0, 0
	stl_draw(view, {0, 0, 128, 128})
	return slice.clone(view.pix)
}

@(test)
model_checker_tiles :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	old_scale, old_zoom := UI_SCALE, UI_ZOOM
	UI_SCALE, UI_ZOOM = 1, 1
	defer {UI_SCALE, UI_ZOOM = old_scale, old_zoom}

	base := [6]f32{0.03, 0.03, 0.27, 0.03, 0.15, 0.27}
	want := checker_pixels(base[:])
	defer delete(want)
	tones: [256]bool
	for i := 0; i < len(want); i += 4 {if want[i + 3] != 0 {tones[want[i]] = true}}
	seen := 0
	for tone in tones {if tone {seen += 1}}
	testing.expect(t, seen >= 2)
	for shift in ([]f32{1, -2}) {
		moved := base
		for &v in moved {v += shift}
		got := checker_pixels(moved[:])
		defer delete(got)
		differ := 0
		for i := 0; i < len(got); i += 4 {if got[i] != want[i] {differ += 1}}
		testing.expectf(t, differ < 8, "shift %v changed %d pixels", shift, differ)
	}
}

@(test)
model_posed_stand_in :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	old_scale, old_zoom := UI_SCALE, UI_ZOOM
	UI_SCALE, UI_ZOOM = 1, 1
	defer {UI_SCALE, UI_ZOOM = old_scale, old_zoom}

	side :: 300
	tris := make([]f32, side * side * 18)
	corners := [6][2]int{{0, 0}, {1, 0}, {0, 1}, {0, 1}, {1, 0}, {1, 1}}
	for y in 0 ..< side {
		for x in 0 ..< side {
			for corner, k in corners {
				at := ((y * side + x) * 6 + k) * 3
				tris[at] = f32(x + corner.x) / side - 0.5
				tris[at + 1] = f32(y + corner.y) / side - 0.5
			}
		}
	}
	view := stl_view_make(tris)
	defer stl_view_free(view)
	testing.expect(t, len(view.proxy.src) > 0)
	view.insp.vnrm = make([]f32, len(tris))
	view.insp.anim = 0
	pose := make([]u8, 8 + len(tris) * 8)
	defer delete(pose)
	copy(pose, "FBP1")
	fbx_put_u32(pose[4:], u32(len(tris) / 9))
	for v, i in tris {
		moved := i % 3 == 2 ? v + 0.25 : v
		fbx_put_u32(pose[8 + i * 4:], transmute(u32)moved)
		normal := f32(i % 3 == 2 ? 1 : 0)
		fbx_put_u32(pose[8 + (len(tris) + i) * 4:], transmute(u32)normal)
	}
	testing.expect(t, fbx_apply_pose(view, pose))
	for i := 0; i < len(view.proxy.pos); i += 3 {
		if view.proxy.pos[i + 2] != 0.25 || view.proxy.nrm[i + 2] != 1 {
			testing.fail_now(t, "stand-in kept its rest pose")
		}
	}
	view.yaw, view.pitch = 0, 0
	stl_draw(view, {0, 0, 128, 128})
	testing.expect(t, !view.refined)
	for _ in 0 ..< 1000 {
		if view.refined {break}
		refine_test_frame()
		stl_draw(view, {0, 0, 128, 128})
	}
	testing.expect(t, view.refined)
	testing.expect_value(t, view.pix[(64 * 128 + 64) * 4 + 3], u8(255))
}

@(private = "file")
refine_test_frame :: proc() {anim_frame += 1}

@(test)
fbx_layered_texture_blend :: proc(t: ^testing.T) {
	bottom, top := [4]u8{200, 100, 0, 255}, [4]u8{0, 0, 255, 255}
	identity := [6]f32{1, 0, 0, 0, 1, 0}
	texture := Fbx_Texture {
		info = {uv = identity, tint = 1},
		image = rl.Image{data = raw_data(bottom[:]), width = 1, height = 1},
	}
	defer delete(texture.layers)
	append(
		&texture.layers,
		Fbx_Layer {
			info = {uv = identity, tint = 1},
			image = {data = raw_data(top[:]), width = 1, height = 1},
			blend = .Over,
			alpha = 0.5,
		},
	)
	near :: proc(a, b: [4]f32) -> bool {
		for k in 0 ..< 4 {if abs(a[k] - b[k]) > 0.002 {return false}}
		return true
	}
	r, g := f32(200.0 / 255.0), f32(100.0 / 255.0)
	testing.expect(t, near(fbx_sample_texture(&texture, 0), {r / 2, g / 2, 0.5, 1}))
	texture.layers[0].blend = .Multiply
	testing.expect(t, near(fbx_sample_texture(&texture, 0), {r / 2, g / 2, 0, 1}))
	texture.layers[0].blend = .Additive
	testing.expect(t, near(fbx_sample_texture(&texture, 0), {r, g, 0.5, 1}))
	top.a = 0
	texture.layers[0].blend = .Over
	testing.expect(t, near(fbx_sample_texture(&texture, 0), {r, g, 0, 1}))
}
