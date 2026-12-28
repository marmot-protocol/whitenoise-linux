package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:path/filepath"
import "core:strings"

import rl "sdlrl"

@(private)
Fbx_Channel :: enum i32 {
	Base_Color,
	Metalness,
	Roughness,
	Emission,
	Specular,
	Normal,
}

@(private)
Fbx_Texture_Info :: struct {
	path:             string, // owned, validated helper reference
	uv:               [6]f32,
	tint:             [4]f32,
	clamp_u, clamp_v: i32,
}

@(private)
Fbx_Blend :: enum i32 {
	Translucent  = 0,
	Additive     = 1,
	Multiply     = 2,
	Multiply_2X  = 3,
	Over         = 4,
	Replace      = 5,
	Darken       = 7,
	Linear_Burn  = 9,
	Lighten      = 11,
	Screen       = 12,
	Linear_Dodge = 14,
	Hard_Light   = 17,
	Difference   = 22,
	Exclusion    = 23,
	Subtract     = 24,
	Overlay      = 30,
}

@(private)
FBX_MAX_LAYERS :: 8

@(private)
Fbx_Layer :: struct {
	info:  Fbx_Texture_Info,
	image: rl.Image,
	blend: Fbx_Blend,
	alpha: f32,
}

@(private)
Fbx_Texture :: struct {
	info:         Fbx_Texture_Info,
	reference:    i32, // -1 unsupported, 0 absent, 1 explicit path
	image:        rl.Image, // borrowed from Inspect.images
	layers:       [dynamic]Fbx_Layer,
	pixels:       enum {
		Color,
		Smoothness,
		Green,
		Blue,
	},
	alpha:        enum {
		From_Image,
		Opaque,
		Mask,
	},
	alpha_cutoff: f32,
}

@(private)
FBX_TEXTURE_BYTES :: 256 * 1024 * 1024 // total decoded RGBA per preview

// Paths remain virtual: even an absolute exporter path can only match ZIP entries.
@(private)
fbx_texture_path :: proc(path: string) -> string {
	slashes, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	lower := strings.to_lower(slashes, context.temp_allocator)
	clean, _ := filepath.clean(lower, context.temp_allocator)
	return clean
}

@(private)
fbx_find_texture :: proc(paths, basenames: map[string]int, model_name, reference: string) -> int {
	path := fbx_texture_path(reference)
	dir := filepath.dir(fbx_texture_path(model_name))
	relative := fbx_texture_path(fmt.tprintf("%s/%s", dir, path))
	if index, ok := paths[relative]; ok {return index}
	if index, ok := paths[path]; ok {return index}
	// Exporters often retain an author-machine path. Accept a basename only
	// when it identifies exactly one archive entry.
	if index, ok := basenames[filepath.base(path)]; ok {return index}
	return -1
}

@(private)
Fbx_Image_Load :: struct {
	archive:            ^Arc_View,
	images:             ^[dynamic]rl.Image,
	loaded:             map[int]rl.Image,
	decoded, extracted: int,
}

@(private)
fbx_archive_image :: proc(load: ^Fbx_Image_Load, index: int) -> rl.Image {
	if index < 0 {return {}}
	if image, ok := load.loaded[index]; ok {return image}
	load.loaded[index] = {} // failed decodes are not retried for each material
	if load.extracted >= FBX_TEXTURE_BYTES {return {}}
	bytes, ok := arc_entry_bytes(load.archive, index)
	if !ok {return {}}
	defer delete(bytes)
	load.extracted += len(bytes)
	image := rl.LoadImageFromMemory(
		"",
		raw_data(bytes),
		i32(len(bytes)),
		max_bytes = u32(max(0, FBX_TEXTURE_BYTES - load.decoded)),
	)
	if image.data != nil {
		load.decoded += int(image.width) * int(image.height) * 4
		append(load.images, image)
		load.loaded[index] = image
	}
	return image
}

@(private)
fbx_load_textures :: proc(insp: ^Inspect, archive: ^Arc_View, model_name: string) {
	if len(insp.material_names) == 0 || insp.uv == nil || archive == nil {return}
	paths := make(map[string]int, context.temp_allocator)
	basenames := make(map[string]int, context.temp_allocator)
	named := make(map[string]int, context.temp_allocator)
	packed := make(map[int]bool, context.temp_allocator)
	for entry in archive.entries {
		path := fbx_texture_path(entry.name)
		base := filepath.base(path)
		_, duplicate_path := paths[path]
		_, duplicate_base := basenames[base]
		paths[path] = duplicate_path ? -1 : entry.index
		basenames[base] = duplicate_base ? -1 : entry.index
		stem := strings.trim_suffix(base, filepath.ext(base))
		sep := strings.last_index_byte(stem, '_')
		if sep < 0 {continue}
		channels: []Fbx_Channel
		switch stem[sep + 1:] {
		case "albedotransparency", "albedo", "basecolor", "diffuse":
			channels = {.Base_Color}
		case "metallic", "metalness":
			channels = {.Metalness}
		case "roughness":
			channels = {.Roughness}
		case "emission", "emissive":
			channels = {.Emission}
		case "specular":
			channels = {.Specular}
		case "normal":
			channels = {.Normal}
		case "metallicsmoothness":
			channels = {.Metalness, .Roughness}
			packed[entry.index] = true
		}
		for start := 0; start <= sep; start += 1 {
			if start != 0 && stem[start - 1] != '_' {continue}
			for channel in channels {
				key := fmt.tprintf("%s/%d", stem[start:sep], channel)
				_, duplicate := named[key]
				named[key] = duplicate ? -1 : entry.index
			}
		}
	}

	load := Fbx_Image_Load {
		archive = archive,
		images  = &insp.images,
		loaded  = make(map[int]rl.Image, context.temp_allocator),
	}
	for &material, i in insp.textures {
		name := strings.to_lower(insp.material_names[i], context.temp_allocator)
		for &texture, channel in material {
			index := -1
			reference := texture.reference
			if reference < 0 {continue}
			if reference > 0 {
				index = fbx_find_texture(paths, basenames, model_name, texture.info.path)
			} else if match, ok := named[fmt.tprintf("%s/%d", name, channel)]; ok && name != "" {
				index = match
				delete(texture.info.path)
				texture.info = {
					uv   = {1, 0, 0, 0, 1, 0},
					tint = {1, 1, 1, 1},
				}
				if channel == .Roughness && packed[index] {texture.pixels = .Smoothness}
			}
			texture.image = fbx_archive_image(&load, index)
			if texture.image.data == nil {continue}
			for &layer in texture.layers {
				layer.image = fbx_archive_image(
					&load,
					fbx_find_texture(paths, basenames, model_name, layer.info.path),
				)
			}
		}
	}
}

@(private)
fbx_blend_layer :: proc(under, over: [4]f32, blend: Fbx_Blend, alpha: f32) -> [4]f32 {
	d, s := under.rgb, over.rgb
	mixed := s
	hard_light :: proc(s, d: [3]f32) -> (out: [3]f32) {
		for k in 0 ..< 3 {
			out[k] = s[k] <= 0.5 ? 2 * s[k] * d[k] : 1 - 2 * (1 - s[k]) * (1 - d[k])
		}
		return
	}
	switch blend {
	case .Translucent, .Over, .Replace:
	case .Additive, .Linear_Dodge:
		mixed = s + d
	case .Multiply:
		mixed = s * d
	case .Multiply_2X:
		mixed = 2 * s * d
	case .Darken:
		mixed = linalg.min(s, d)
	case .Linear_Burn:
		mixed = s + d - 1
	case .Lighten:
		mixed = linalg.max(s, d)
	case .Screen:
		mixed = 1 - (1 - s) * (1 - d)
	case .Hard_Light:
		mixed = hard_light(s, d)
	case .Overlay:
		mixed = hard_light(d, s)
	case .Difference:
		mixed = linalg.abs(s - d)
	case .Exclusion:
		mixed = s + d - 2 * s * d
	case .Subtract:
		mixed = d - s
	}
	weight := blend == .Replace ? alpha : alpha * over.a
	out: [4]f32
	out.rgb = linalg.clamp(d + (mixed - d) * weight, 0, 1)
	out.a = under.a
	#partial switch blend {
	case .Replace:
		out.a += (over.a - under.a) * weight
	case .Over, .Translucent:
		out.a += (1 - under.a) * weight
	}
	return out
}

// UVs are in FBX space (V up); wrapping happens before the image-row flip.
@(private)
fbx_texel :: proc(image: rl.Image, info: ^Fbx_Texture_Info, uv: [2]f32) -> ([4]f32, bool) {
	m := info.uv
	u := m[0] * uv[0] + m[1] * uv[1] + m[2]
	v := m[3] * uv[0] + m[4] * uv[1] + m[5]
	if math.is_nan(u) || math.is_inf(u) || math.is_nan(v) || math.is_inf(v) {return 1, false}
	if info.clamp_u == 2 {
		u = 1 - abs(1 - (u - 2 * math.floor(u / 2)))
	} else {
		u = info.clamp_u == 1 ? clamp(u, 0, 1) : u - math.floor(u)
	}
	if info.clamp_v == 2 {
		v = 1 - abs(1 - (v - 2 * math.floor(v / 2)))
	} else {
		v = info.clamp_v == 1 ? clamp(v, 0, 1) : v - math.floor(v)
	}
	x := min(int(u * f32(image.width)), int(image.width) - 1)
	y := min(int((1 - v) * f32(image.height)), int(image.height) - 1)
	pixels := cast([^]u8)image.data
	at := (y * int(image.width) + x) * 4
	return {
			f32(pixels[at]) / 255,
			f32(pixels[at + 1]) / 255,
			f32(pixels[at + 2]) / 255,
			f32(pixels[at + 3]) / 255,
		},
		true
}

@(private)
fbx_sample_texture :: proc(texture: ^Fbx_Texture, uv: [2]f32) -> [4]f32 {
	color, ok := fbx_texel(texture.image, &texture.info, uv)
	if !ok {return color}
	for &layer in texture.layers {
		if layer.image.data == nil {continue}
		over := fbx_texel(layer.image, &layer.info, uv) or_continue
		color = fbx_blend_layer(color, over, layer.blend, layer.alpha)
	}
	if texture.pixels == .Smoothness {
		rough := 1 - color[3]
		return {rough, rough, rough, 1}
	}
	if texture.pixels == .Green {
		color = {color[1], color[1], color[1], 1}
	} else if texture.pixels == .Blue {
		color = {color[2], color[2], color[2], 1}
	}
	color *= texture.info.tint
	switch texture.alpha {
	case .Opaque:
		color[3] = 1
	case .Mask:
		color[3] = color[3] >= texture.alpha_cutoff ? 1 : 0
	case .From_Image:
	}
	return color
}
