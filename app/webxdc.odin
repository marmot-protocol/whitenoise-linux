// Webxdc apps (NIP-DC): a .xdc attachment is a zip holding index.html,
// manifest.toml and an icon. Linux runs these in the embedded WebKit helper;
// other platforms keep the attachment downloadable without offering a launch.
package main

import "core:strings"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

XDC_ICON_PX :: 48

Xdc_View :: struct {
	arc:        ^Arc_View, // the unpacked zip, owns the bytes
	name:       string, // manifest name, else the file name
	icon:       rl.Texture2D,
	icon_image: rl.Image, // worker pixels until the UI uploads them
	has_icon:   bool,
}

is_xdc_name :: proc(lower: string) -> bool {
	return strings.has_suffix(lower, ".xdc")
}

// `name = "My App"` out of manifest.toml. Everything else in the
// manifest (source_code_url, request_integration) is unused here.
xdc_manifest_name :: proc(manifest: string) -> string {
	rest := manifest
	for line in strings.split_lines_iterator(&rest) {
		key, _, value := strings.partition(strings.trim_space(line), "=")
		if strings.trim_space(key) != "name" {
			continue
		}
		return strings.trim(strings.trim_space(value), "\"'")
	}
	return ""
}

@(private)
xdc_archive_open :: proc(data: []u8) -> ^Arc_View {
	arc := arc_view_make(data)
	if arc == nil {return nil}
	for entry in arc.entries {
		if strings.equal_fold(entry.name, "index.html") {return arc}
	}
	arc.data = nil
	arc_view_free(arc)
	return nil
}

// data ownership transfers to the view. nil = not a webxdc app, and
// the caller falls back to the plain file chip.
xdc_view_make :: proc(data: []u8, file_name: string, phase: Media_Phase = .Present) -> ^Xdc_View {
	arc := xdc_archive_open(data)
	if arc == nil {return nil}

	manifest_at, icon_at := -1, -1
	for entry in arc.entries {
		switch strings.to_lower(entry.name, context.temp_allocator) {
		case "manifest.toml":
			manifest_at = entry.index
		case "icon.png", "icon.jpg", "icon.jpeg":
			if icon_at < 0 {
				icon_at = entry.index
			}
		}
	}

	view := new(Xdc_View)
	view.arc = arc
	view.name = strings.clone(file_name)

	if manifest_at >= 0 {
		if bytes, ok := arc_entry_bytes(arc, manifest_at); ok {
			defer delete(bytes)
			if name := xdc_manifest_name(string(bytes)); name != "" {
				delete(view.name)
				view.name = strings.clone(name)
			}
		}
	}

	if icon_at >= 0 {
		if bytes, ok := arc_entry_bytes(arc, icon_at); ok {
			defer delete(bytes)
			// stbi sniffs the format; the ext hint is unused.
			image := rl.LoadImageFromMemory(".png", raw_data(bytes), i32(len(bytes)))
			if image.data != nil {
				if phase == .Present {
					view.icon = rl.LoadTextureFromImage(image)
					rl.UnloadImage(image)
				} else {
					view.icon_image = image
				}
				view.has_icon = true
			}
		}
	}
	return view
}

// Icon, app name, and the note. Sized and plated like the other
// attachment tiles.
// The Open button under the pointer, rebound every build like
// arc_hover.
Xdc_Hover :: struct {
	view:   ^Xdc_View,
	msg_id: string,
	group:  string,
}
xdc_hover: Xdc_Hover

// The webxdc session is identified by the message that shared the app,
// so every member of the group derives the same one without an imeta
// tag (NIP-DC's `webxdc` param, which marmot-c cannot write).
handle_xdc_click :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if !WEBXDC_SUPPORTED || !mouse_released() || xdc_hover.view == nil || ui.selected < 0 {
		return
	}
	if group := message_group(ui, xdc_hover.group); group != "" {
		xdc_launch(ui, client, xdc_hover.view, xdc_hover.msg_id, group)
	}
}

xdc_tile :: proc(view: ^Xdc_View, id: u32, msg_id: string, att: int, file_name, group: string) {
	if nendo.box(nendo.id("MsgXdc", id))(
	{
		width = nendo.fixed(min(320, att_w())),
		padding = nendo.pad(10),
		gap = 10,
		align = {y = .Center},
		color = PLATE,
		radius = rr(8),
	},
	) {
		att_dl_button("DlXdc", id, msg_id, att, file_name, group)
		if view.has_icon {
			if nendo.box(nendo.id("MsgXdcIcon", id))(
			{
				width = nendo.fixed(XDC_ICON_PX),
				height = nendo.fixed(XDC_ICON_PX),
				image = &view.icon,
				radius = rr(10),
			},
			) {}
		}
		if nendo.box(nendo.id("MsgXdcText", id))(
		{direction = .Column, width = nendo.grow(), gap = 2},
		) {
			nendo.text(view.name, {font = FONT_TITLE, size = 13, color = TEXT})
			label :=
				WEBXDC_SUPPORTED ? tr("Webxdc app") : tr("Webxdc apps are only supported on Linux.")
			nendo.text(label, {font = FONT_BODY, size = 11, color = TEXT_DIM})
		}
		if WEBXDC_SUPPORTED &&
		   nendo.box(nendo.id("MsgXdcOpen", id))(
		   {
			   height = nendo.fit(min = tap_size() ? tap_min() : 0),
			   padding = {left = 12, right = 12, top = 6, bottom = 6},
			   align = {y = .Center},
			   color = hovered() ? ACCENT : ROW_BG,
			   radius = rr(6),
		   },
		   ) {
			if hovered() {
				xdc_hover = {view, msg_id, group}
			}
			nendo.text(tr("Open"), {font = FONT_TITLE, size = 12, color = TEXT})
		}
	}
}
