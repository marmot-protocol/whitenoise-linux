package main

import "core:fmt"
import stbi "vendor:stb/image"
import "nendo"
import rl "sdlrl"

@(private)
profile_export_row :: proc(row, action, label, note: string) {
	if nendo.box(nendo.id(row))(
	{
		width = nendo.grow(),
		direction = single_pane() ? .Column : .Row,
		padding = {left = 16, right = 16, top = 8, bottom = 12},
		gap = 8,
		align = {y = .Center},
	},
	) {
		micro_button(action, label)
		nendo.text(note, {font = FONT_BODY, size = 12, color = TEXT_DIM})
	}
}

@(private)
Profile_Export :: enum {
	Profile,
	Invite,
}

@(private)
save_profile_export :: proc(ui: ^Ui_State, kind: Profile_Export) {
	name := kind == .Profile ? "white-noise-profile.png" : "white-noise-invite.png"
	png := profile_export_png(kind, ui.account_ref, ui.profile.npub)
	if len(png) == 0 {
		set_status(ui, fmt.aprintf(tr("Couldn't save %s. Please try again."), name), .Error)
		return
	}
	start_blob_save(name, png)
}

// Use the public fingerprint instead of a cached photo or unpublished profile
// fields. The app invite must be identical for every account.
@(private)
profile_export_png :: proc(kind: Profile_Export, account, npub: string) -> []u8 {
	DOWNLOAD :: "www.whitenoise.chat/download"
	uri := "https://" + DOWNLOAD
	caption := string(DOWNLOAD)
	if kind == .Profile {
		key := hex_npub(account)
		defer delete(key)
		if key == "" || key != npub {return nil}
		uri = profile_qr_uri(npub)
		caption = npub_tail(npub)
	}
	qr, ok := qr_image(uri)
	if !ok {return nil}

	// Fixed-size, opaque artwork, independent of theme and display scaling.
	// Leave the QR and its quiet zone untouched below the header.
	font := #load("../vendor/fonts/LiberationSans-Bold.ttf")
	header := rl.FontSpecimen(
		font, []string{"White Noise", caption}, []f32{32, 18}, {255, 255, 255, 255}, qr.width,
	)
	if header.data == nil {return nil}
	width, height := int(qr.width), int(header.height)
	defer delete(header.data[:width * height * 4])
	pixels := make([]u8, width * (height + width) * 4, context.temp_allocator)
	for i in 0 ..< width * height {
		ink := u8(24 + 231 * int(header.data[4 * i + 3]) / 255)
		pixels[4 * i + 0] = ink
		pixels[4 * i + 1] = ink
		pixels[4 * i + 2] = ink
		pixels[4 * i + 3] = 255
	}
	if kind == .Profile {
		art, side := crop_circle_pixels(account, .Square)
		defer delete(art)
		if side == 0 {return nil}
		edge := height - 32
		dst := (16 * width + width - 16 - edge) * 4
		resized := stbi.resize_uint8_srgb(
			raw_data(art), i64(side), i64(side), 0,
			raw_data(pixels[dst:]), i64(edge), i64(edge), i64(width) * 4, .RGBA,
		)
		if resized == nil {return nil}
	}
	copy(pixels[width * height * 4:], qr.data[:width * width * 4])
	return image_png({data = raw_data(pixels), width = qr.width, height = header.height + qr.height})
}
