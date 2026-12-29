#+feature dynamic-literals
// Theme engine: themes/*.toml packs, embedded at compile time and
// parsed into the color globals a frame reads.
package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

import "nendo"

import marmot "../marmot"
import rl "sdlrl"

@(private)
Theme_Collection :: enum {
	White_Noise,
	Sidecar,
	Custom,
	System,
}

@(private)
Theme_Tone :: enum {
	Dark,
	Light,
}

// Keep the original indices stable; collection headers change presentation only.
@(private)
THEME_SOURCES := []struct {
	name, mode, source: string,
	collection:         Theme_Collection,
} {
	{"Dark", "dark", #load("../themes/dark.toml", string), .White_Noise},
	{"Light", "light", #load("../themes/light.toml", string), .White_Noise},
	{"AMOLED", "amoled", #load("../themes/amoled.toml", string), .White_Noise},
	{"16-Bit", "16bit", #load("../themes/16bit.toml", string), .White_Noise},
	{N_("Terminal"), "terminal", #load("../themes/terminal.toml", string), .White_Noise},
	{"Crayon", "crayon", #load("../themes/crayon.toml", string), .White_Noise},
	{"Synthwave", "synthwave", #load("../themes/synthwave.toml", string), .White_Noise},
	{"Chalkboard", "chalkboard", #load("../themes/chalkboard.toml", string), .White_Noise},
	{"Speakeasy", "speakeasy", #load("../themes/speakeasy.toml", string), .Sidecar},
	{"Film Noir", "filmnoir", #load("../themes/filmnoir.toml", string), .Sidecar},
	{"Brownstone", "brownstone", #load("../themes/brownstone.toml", string), .Sidecar},
	{"Nixie", "nixie", #load("../themes/nixie.toml", string), .Sidecar},
	{"Metropolis", "metropolis", #load("../themes/metropolis.toml", string), .Sidecar},
	{"Art Deco", "industria", #load("../themes/industria.toml", string), .Sidecar},
	{"Aegean", "aegean", #load("../themes/aegean.toml", string), .Sidecar},
	{"Par Avion", "paravion", #load("../themes/paravion.toml", string), .Sidecar},
	{"Luna", "luna", #load("../themes/luna.toml", string), .White_Noise},
	{"Luna Dark", "lunadark", #load("../themes/lunadark.toml", string), .White_Noise},
	{"Bauhaus", "bauhaus", #load("../themes/bauhaus.toml", string), .Sidecar},
	{"Ben Day", "benday", #load("../themes/benday.toml", string), .Sidecar},
	{"Cast Iron", "castiron", #load("../themes/castiron.toml", string), .Sidecar},
	{"Constellation", "constellation", #load("../themes/constellation.toml", string), .Sidecar},
	{"Departures", "departures", #load("../themes/departures.toml", string), .Sidecar},
	{"Jazz Age", "jazzage", #load("../themes/jazzage.toml", string), .Sidecar},
	{"Mycelium", "mycelium", #load("../themes/mycelium.toml", string), .Sidecar},
	{"Populuxe", "populuxe", #load("../themes/populuxe.toml", string), .Sidecar},
	{"Sleepy Hollow", "sleepyhollow", #load("../themes/sleepyhollow.toml", string), .Sidecar},
	{"Turnstile", "turnstile", #load("../themes/turnstile.toml", string), .Sidecar},
	{"Ukiyo-e", "ukiyoe", #load("../themes/ukiyoe.toml", string), .Sidecar},
	{"Wabi-sabi", "wabisabi", #load("../themes/wabisabi.toml", string), .Sidecar},
	{"Werkstätte", "werkstatte", #load("../themes/werkstatte.toml", string), .Sidecar},
	{"Royale", "royale", #load("../themes/royale.toml", string), .White_Noise},
	{"Royale Dark", "royaledark", #load("../themes/royaledark.toml", string), .White_Noise},
	{"Memphis", "memphis", #load("../themes/memphis.toml", string), .White_Noise},
	{"Memphis Dark", "memphisdark", #load("../themes/memphisdark.toml", string), .White_Noise},
}

// A pack is written as seeds plus overrides: anything a pack does not
// name is derived from what it does (derive_pack), so a new theme is a
// dozen lines rather than ninety. A pack that names a `base` inherits
// instead, which is what every built-in does.
Theme_Pack :: struct {
	source:                                                 string, // the toml it was parsed from, for sharing and editing
	name:                                                   string,
	mode:                                                   string, // lowercase key `base` refers to
	bg, panel, panel_2, rail, elevated, card_border:        nendo.Color,
	status_bar, banner, canvas_top:                         nendo.Color,
	text_hi, text_mid, text_lo, text_vlo:                   nendo.Color,
	sidebar_text, card_text, header_text, popover_text:     nendo.Color,
	field, field_hover, field_border, hover, plate:         nendo.Color,
	control:                                                nendo.Color, // button face, distinct from a text field
	tooltip:                                                nendo.Color,
	plate_inset, code_plate, card_well, divider:            nendo.Color,
	on_accent:                                              [5]nendo.Color,
	on_accent_explicit:                                     bool, // scalar override inherited by every accent slot
	elevated_border, border_2:                              nendo.Color,
	danger, danger_soft, danger_border:                     nendo.Color,
	warning, warning_soft, warning_border:                  nendo.Color,
	// Depth: the overlay behind a modal, the four shadow tints, and the
	// two bevel edges a raised surface is lit and shaded with.
	overlay, overlay_strong, vignette:                      nendo.Color,
	shadow_soft, shadow_card, shadow_popover, shadow_float: nendo.Color,
	bevel_hi, bevel_lo, top_glint, avatar_ring:             nendo.Color,
	// Media chrome: the chips and controls that float over a picture,
	// which cannot take their colors from the page behind them.
	media_backdrop, media_chip_bg, media_chip_fg:           nendo.Color,
	media_chip_outline, media_control_bg:                   nendo.Color,
	accent_base, accent_hi, accent_dim:                     [5]nendo.Color,
	accent_surface, accent_glow:                            [5]nendo.Color,
	accent_names:                                           [5]string,
	// [style] structural metrics, the capability flags this renderer
	// honours, and the motion durations.
	r_scale, border_w, glow_r, shadow_y, bubble_r:          f32,
	font_scale:                                             f32,
	saturation:                                             f32,
	nav_leading, nav_inset:                                bool,
	nav_title, nav_detail, nav_arrow, nav_gap, nav_radius: f32,
	hover_dur, transition_dur:                              f32,
	pixel_metrics, synth_grid, paper_doodles, scanlines:    bool,
	chalk_drawn:                                            bool,
	avatar_erase:                                           bool,
	noir:                                                   bool,
	hard_shadow, focus_glow, bevel, outline_surfaces:       bool,
	relief, title_wash, sharp_backdrop:                     bool,
	selected_inverts_text, bracket_labels, motion_fast:     bool,
	font:                                                   string, // family name, "" = the default stack
	font_title:                                             string, // display family, "" = the default bold stack
	backdrop:                                               string, // named scene behind the conversation, "" = none
	custom:                                                 bool, // from <data-dir>/themes, so it can be deleted
	collection:                                             Theme_Collection,
	tone:                                                   Theme_Tone,
	wallpaper:                                              ^rl.Texture2D, // borrowed from the preloaded decor array
	preview_font:                                           u16,
	bg_2:                                                   nendo.Color, // second stop of the page wash, a == 0 = flat
}

@(private)
Theme_Token :: enum {
	Name,
	Font,
	Font_Title,
	Backdrop,
	Accent_Name_1,
	Accent_Name_2,
	Accent_Name_3,
	Accent_Name_4,
	Accent_Name_5,
	Bg,
	Bg_2,
	Panel,
	Panel_2,
	Rail,
	Elevated,
	Card_Border,
	Elevated_Border,
	Border_2,
	Status_Bar,
	Banner,
	Canvas_Top,
	Text_Hi,
	Text_Mid,
	Text_Lo,
	Text_Vlo,
	Sidebar_Text,
	Card_Text,
	Header_Text,
	Popover_Text,
	Field,
	Field_Hover,
	Control,
	Tooltip,
	Field_Border,
	Hover,
	Plate,
	Plate_Inset,
	Code_Plate,
	Card_Well,
	Divider,
	Danger,
	Danger_Soft,
	Danger_Border,
	Warning,
	Warning_Soft,
	Warning_Border,
	Overlay,
	Overlay_Strong,
	Vignette,
	Shadow_Soft,
	Shadow_Card,
	Shadow_Popover,
	Shadow_Float,
	Bevel_Hi,
	Bevel_Lo,
	Top_Glint,
	Avatar_Ring,
	Media_Backdrop,
	Media_Chip_Bg,
	Media_Chip_Fg,
	Media_Chip_Outline,
	Media_Control_Bg,
	On_Accent,
	Accent_Base,
	Accent_Hi,
	Accent_Dim,
	Accent_Surface,
	Accent_Glow,
	R_Scale,
	Font_Scale,
	Saturation,
	Border_W,
	Glow_R,
	Shadow_Y,
	Bubble_R,
	Nav_Leading,
	Nav_Inset,
	Nav_Title,
	Nav_Detail,
	Nav_Arrow,
	Nav_Gap,
	Nav_Radius,
	Hover_Dur,
	Transition_Dur,
	Pixel_Metrics,
	Synth_Grid,
	Paper_Doodles,
	Scanlines,
	Hard_Shadow,
	Focus_Glow,
	Bevel,
	Relief,
	Title_Wash,
	Sharp_Backdrop,
	Outline_Surfaces,
	Selected_Inverts_Text,
	Bracket_Labels,
	Motion_Fast,
	Chalk_Drawn,
	Avatar_Erase,
	Noir,
}

@(private)
Theme_Token_Kind :: enum {
	Color,
	Colors,
	Ink,
	Number,
	Flag,
	Text,
}

@(private)
Theme_Token_Descriptor :: struct {
	key:    string,
	kind:   Theme_Token_Kind,
	offset: uintptr,
}

// One key-to-storage contract for parsing and the editor. Offsets are
// compile-time constants; the kind determines the pointed-to type.
@(private)
THEME_TOKENS := [Theme_Token]Theme_Token_Descriptor {
	.Name                  = {"name", .Text, offset_of(Theme_Pack, name)},
	.Font                  = {"font", .Text, offset_of(Theme_Pack, font)},
	.Font_Title            = {"font-title", .Text, offset_of(Theme_Pack, font_title)},
	.Backdrop              = {"backdrop", .Text, offset_of(Theme_Pack, backdrop)},
	.Accent_Name_1         = {"accent-name-1", .Text, offset_of(Theme_Pack, accent_names)},
	.Accent_Name_2         = {
		"accent-name-2",
		.Text,
		offset_of(Theme_Pack, accent_names) + size_of(string),
	},
	.Accent_Name_3         = {
		"accent-name-3",
		.Text,
		offset_of(Theme_Pack, accent_names) + 2 * size_of(string),
	},
	.Accent_Name_4         = {
		"accent-name-4",
		.Text,
		offset_of(Theme_Pack, accent_names) + 3 * size_of(string),
	},
	.Accent_Name_5         = {
		"accent-name-5",
		.Text,
		offset_of(Theme_Pack, accent_names) + 4 * size_of(string),
	},
	.Bg                    = {"bg", .Color, offset_of(Theme_Pack, bg)},
	.Bg_2                  = {"bg-2", .Color, offset_of(Theme_Pack, bg_2)},
	.Panel                 = {"panel", .Color, offset_of(Theme_Pack, panel)},
	.Panel_2               = {"panel-2", .Color, offset_of(Theme_Pack, panel_2)},
	.Rail                  = {"rail", .Color, offset_of(Theme_Pack, rail)},
	.Elevated              = {"elevated", .Color, offset_of(Theme_Pack, elevated)},
	.Card_Border           = {"card-border", .Color, offset_of(Theme_Pack, card_border)},
	.Elevated_Border       = {"elevated-border", .Color, offset_of(Theme_Pack, elevated_border)},
	.Border_2              = {"border-2", .Color, offset_of(Theme_Pack, border_2)},
	.Status_Bar            = {"status-bar", .Color, offset_of(Theme_Pack, status_bar)},
	.Banner                = {"banner", .Color, offset_of(Theme_Pack, banner)},
	.Canvas_Top            = {"canvas-top", .Color, offset_of(Theme_Pack, canvas_top)},
	.Text_Hi               = {"text-hi", .Color, offset_of(Theme_Pack, text_hi)},
	.Text_Mid              = {"text-mid", .Color, offset_of(Theme_Pack, text_mid)},
	.Text_Lo               = {"text-lo", .Color, offset_of(Theme_Pack, text_lo)},
	.Text_Vlo              = {"text-vlo", .Color, offset_of(Theme_Pack, text_vlo)},
	.Sidebar_Text          = {"sidebar-text", .Color, offset_of(Theme_Pack, sidebar_text)},
	.Card_Text             = {"card-text", .Color, offset_of(Theme_Pack, card_text)},
	.Header_Text           = {"header-text", .Color, offset_of(Theme_Pack, header_text)},
	.Popover_Text          = {"popover-text", .Color, offset_of(Theme_Pack, popover_text)},
	.Field                 = {"field", .Color, offset_of(Theme_Pack, field)},
	.Field_Hover           = {"field-hover", .Color, offset_of(Theme_Pack, field_hover)},
	.Control               = {"control", .Color, offset_of(Theme_Pack, control)},
	.Tooltip               = {"tooltip", .Color, offset_of(Theme_Pack, tooltip)},
	.Field_Border          = {"field-border", .Color, offset_of(Theme_Pack, field_border)},
	.Hover                 = {"hover", .Color, offset_of(Theme_Pack, hover)},
	.Plate                 = {"plate", .Color, offset_of(Theme_Pack, plate)},
	.Plate_Inset           = {"plate-inset", .Color, offset_of(Theme_Pack, plate_inset)},
	.Code_Plate            = {"code-plate", .Color, offset_of(Theme_Pack, code_plate)},
	.Card_Well             = {"card-well", .Color, offset_of(Theme_Pack, card_well)},
	.Divider               = {"divider", .Color, offset_of(Theme_Pack, divider)},
	.On_Accent             = {"on-accent", .Ink, offset_of(Theme_Pack, on_accent)},
	.Danger                = {"danger", .Color, offset_of(Theme_Pack, danger)},
	.Danger_Soft           = {"danger-soft", .Color, offset_of(Theme_Pack, danger_soft)},
	.Danger_Border         = {"danger-border", .Color, offset_of(Theme_Pack, danger_border)},
	.Warning               = {"warning", .Color, offset_of(Theme_Pack, warning)},
	.Warning_Soft          = {"warning-soft", .Color, offset_of(Theme_Pack, warning_soft)},
	.Warning_Border        = {"warning-border", .Color, offset_of(Theme_Pack, warning_border)},
	.Overlay               = {"overlay", .Color, offset_of(Theme_Pack, overlay)},
	.Overlay_Strong        = {"overlay-strong", .Color, offset_of(Theme_Pack, overlay_strong)},
	.Vignette              = {"vignette", .Color, offset_of(Theme_Pack, vignette)},
	.Shadow_Soft           = {"shadow-soft", .Color, offset_of(Theme_Pack, shadow_soft)},
	.Shadow_Card           = {"shadow-card", .Color, offset_of(Theme_Pack, shadow_card)},
	.Shadow_Popover        = {"shadow-popover", .Color, offset_of(Theme_Pack, shadow_popover)},
	.Shadow_Float          = {"shadow-float", .Color, offset_of(Theme_Pack, shadow_float)},
	.Bevel_Hi              = {"bevel-hi", .Color, offset_of(Theme_Pack, bevel_hi)},
	.Bevel_Lo              = {"bevel-lo", .Color, offset_of(Theme_Pack, bevel_lo)},
	.Top_Glint             = {"top-glint", .Color, offset_of(Theme_Pack, top_glint)},
	.Avatar_Ring           = {"avatar-ring", .Color, offset_of(Theme_Pack, avatar_ring)},
	.Media_Backdrop        = {"media-backdrop", .Color, offset_of(Theme_Pack, media_backdrop)},
	.Media_Chip_Bg         = {"media-chip-bg", .Color, offset_of(Theme_Pack, media_chip_bg)},
	.Media_Chip_Fg         = {"media-chip-fg", .Color, offset_of(Theme_Pack, media_chip_fg)},
	.Media_Chip_Outline    = {
		"media-chip-outline",
		.Color,
		offset_of(Theme_Pack, media_chip_outline),
	},
	.Media_Control_Bg      = {"media-control-bg", .Color, offset_of(Theme_Pack, media_control_bg)},
	.Accent_Base           = {"accent-base", .Colors, offset_of(Theme_Pack, accent_base)},
	.Accent_Hi             = {"accent-hi", .Colors, offset_of(Theme_Pack, accent_hi)},
	.Accent_Dim            = {"accent-dim", .Colors, offset_of(Theme_Pack, accent_dim)},
	.Accent_Surface        = {"accent-surface", .Colors, offset_of(Theme_Pack, accent_surface)},
	.Accent_Glow           = {"accent-glow", .Colors, offset_of(Theme_Pack, accent_glow)},
	.R_Scale               = {"r-scale", .Number, offset_of(Theme_Pack, r_scale)},
	.Font_Scale            = {"font-scale", .Number, offset_of(Theme_Pack, font_scale)},
	.Saturation            = {"saturation", .Number, offset_of(Theme_Pack, saturation)},
	.Border_W              = {"border-w", .Number, offset_of(Theme_Pack, border_w)},
	.Glow_R                = {"glow-r", .Number, offset_of(Theme_Pack, glow_r)},
	.Shadow_Y              = {"shadow-y", .Number, offset_of(Theme_Pack, shadow_y)},
	.Bubble_R              = {"bubble-r", .Number, offset_of(Theme_Pack, bubble_r)},
	.Nav_Leading           = {"nav-leading", .Flag, offset_of(Theme_Pack, nav_leading)},
	.Nav_Inset             = {"nav-inset", .Flag, offset_of(Theme_Pack, nav_inset)},
	.Nav_Title             = {"nav-title", .Number, offset_of(Theme_Pack, nav_title)},
	.Nav_Detail            = {"nav-detail", .Number, offset_of(Theme_Pack, nav_detail)},
	.Nav_Arrow             = {"nav-arrow", .Number, offset_of(Theme_Pack, nav_arrow)},
	.Nav_Gap               = {"nav-gap", .Number, offset_of(Theme_Pack, nav_gap)},
	.Nav_Radius            = {"nav-radius", .Number, offset_of(Theme_Pack, nav_radius)},
	.Hover_Dur             = {"hover-dur", .Number, offset_of(Theme_Pack, hover_dur)},
	.Transition_Dur        = {"transition-dur", .Number, offset_of(Theme_Pack, transition_dur)},
	.Pixel_Metrics         = {"pixel-metrics", .Flag, offset_of(Theme_Pack, pixel_metrics)},
	.Synth_Grid            = {"synth-grid", .Flag, offset_of(Theme_Pack, synth_grid)},
	.Paper_Doodles         = {"paper-doodles", .Flag, offset_of(Theme_Pack, paper_doodles)},
	.Chalk_Drawn           = {"chalk-drawn", .Flag, offset_of(Theme_Pack, chalk_drawn)},
	.Avatar_Erase          = {"avatar-erase", .Flag, offset_of(Theme_Pack, avatar_erase)},
	.Noir                  = {"noir", .Flag, offset_of(Theme_Pack, noir)},
	.Scanlines             = {"scanlines", .Flag, offset_of(Theme_Pack, scanlines)},
	.Hard_Shadow           = {"hard-shadow", .Flag, offset_of(Theme_Pack, hard_shadow)},
	.Focus_Glow            = {"focus-glow", .Flag, offset_of(Theme_Pack, focus_glow)},
	.Bevel                 = {"bevel", .Flag, offset_of(Theme_Pack, bevel)},
	.Relief                = {"relief", .Flag, offset_of(Theme_Pack, relief)},
	.Title_Wash            = {"title-wash", .Flag, offset_of(Theme_Pack, title_wash)},
	.Sharp_Backdrop        = {"sharp-backdrop", .Flag, offset_of(Theme_Pack, sharp_backdrop)},
	.Outline_Surfaces      = {"outline-surfaces", .Flag, offset_of(Theme_Pack, outline_surfaces)},
	.Selected_Inverts_Text = {
		"selected-inverts-text",
		.Flag,
		offset_of(Theme_Pack, selected_inverts_text),
	},
	.Bracket_Labels        = {"bracket-labels", .Flag, offset_of(Theme_Pack, bracket_labels)},
	.Motion_Fast           = {"motion-fast", .Flag, offset_of(Theme_Pack, motion_fast)},
}

@(private)
theme_token_pointer :: proc(pack: ^Theme_Pack, token: Theme_Token) -> rawptr {
	return rawptr(uintptr(pack) + THEME_TOKENS[token].offset)
}

theme_packs: [dynamic]Theme_Pack

// Structural metrics of the active pack, set by apply_theme. rr/bw
// route every corner radius and hairline border through them so 16-Bit
// can square corners and thicken borders without per-site branches.
R_SCALE: f32 = 1
BORDER_W: u16 = 1
SYNTH_GRID := false // the synthwave chat backdrop, a capability flag
PAPER_DECOR := false // drifting motes and hand-drawn boiling borders
CHALK_DRAWN := false // board-grain surfaces and chalk marks throughout the UI
AVATAR_ERASE := false // erase a photo cover instead of swivelling it
SCANLINES := false // CRT scanlines and roll behind the conversation
BACKDROP := "" // the named scene behind the conversation (decor.odin)
BG_2 := nendo.Color{} // second stop of the page wash, a == 0 means flat
HARD_SHADOW := false // an offset solid shadow instead of a soft one
FOCUS_GLOW := false // a soft ring around the focused field
BEVEL := false // raised surfaces get a lit top and a shaded bottom
RELIEF := false // structural borders draw as 3D edges (renderer.odin, relief_border)
TITLE_WASH := false // title bands fade from the accent to its light tone (TITLE_BAND)
SHARP_BACKDROP := false // the page behind a modal stays sharp instead of blurring
OUTLINE_SURFACES := false // every surface takes a hairline, not just cards
SELECTED_INVERTS_TEXT := false // the selected row flips its ink
BRACKET_LABELS := false // captions render as [LABEL]
MOTION_FAST := false // shorter, snappier transitions
THEME_FONT := "" // family the pack asks for, "" = the default stack
THEME_FONT_TITLE := "" // display family, "" = the default bold stack

// Depth and motion geometry, in px and ms.
GLOW_R: f32 = 3
SHADOW_Y: f32 = 2
BUBBLE_R: f32 = 10
HOVER_DUR: f32 = 110
TRANSITION_DUR: f32 = 140

// The border a focused field takes. A glowing theme widens it into a
// ring in the accent's own glow tint; a flat one keeps the hairline.
focus_border :: proc(active: bool) -> nendo.Border {
	if !active {
		return {}
	}
	if !FOCUS_GLOW {
		return {color = ACCENT, width = bw()}
	}
	w := u16(max(GLOW_R, 1))
	return {color = ACCENT_GLOW, width = {w, w, w, w, 0}}
}

// A raised surface on a bevelled theme is lit from the top: nendo gives
// one color per element, so the lit edge is the whole border and the
// shading is left to the surface under it.
bevel_border :: proc() -> nendo.Border {
	if !BEVEL {
		return {}
	}
	return {color = BEVEL_HI, width = {1, 1, 1, 0, 0}}
}

rr :: proc(radius: f32) -> nendo.Radius {
	return nendo.radius(radius * R_SCALE)
}

bw :: proc() -> nendo.Border_Width {
	return {BORDER_W, BORDER_W, BORDER_W, BORDER_W, 0}
}

parse_hex_color :: proc(value: string) -> nendo.Color {
	hex := strings.trim_prefix(strings.trim(value, "\" "), "#")
	channel :: proc(s: string) -> f32 {
		v, _ := strconv.parse_int(s, 16)
		return f32(v)
	}
	if len(hex) < 6 {
		return {255, 0, 255, 255}
	}
	color := nendo.Color{channel(hex[0:2]), channel(hex[2:4]), channel(hex[4:6]), 255}
	if len(hex) >= 8 {
		color.a = channel(hex[6:8])
	}
	return color
}

// A pack with the neutral structural metrics, the start for any theme
// that names no base.
default_pack :: proc() -> Theme_Pack {
	return {
		preview_font = FONT_GALLERY_TITLE,
		accent_names = {"Accent 1", "Accent 2", "Accent 3", "Accent 4", "Accent 5"},
		r_scale = 1,
		font_scale = 1,
		saturation = 1,
		border_w = 1,
		glow_r = 3,
		shadow_y = 2,
		bubble_r = 10,
		nav_title = 13,
		nav_detail = 11,
		nav_arrow = 18,
		nav_gap = 10,
		nav_radius = 5,
		hover_dur = 110,
		transition_dur = 140,
	}
}

// ── Color math, for deriving what a pack leaves unsaid ───────────────

@(private = "file")
mix :: proc(a, b: nendo.Color, t: f32) -> nendo.Color {
	return {
		a.r + (b.r - a.r) * t,
		a.g + (b.g - a.g) * t,
		a.b + (b.b - a.b) * t,
		a.a + (b.a - a.a) * t,
	}
}

@(private = "file")
alpha :: proc(c: nendo.Color, a: f32) -> nendo.Color {
	return {c.r, c.g, c.b, a}
}

// Rec. 601 luma, enough to decide whether ink on this color should be
// black or white.
@(private = "file")
luma :: proc(c: nendo.Color) -> f32 {
	return (c.r * 0.299 + c.g * 0.587 + c.b * 0.114) / 255
}

BLACK :: nendo.Color{0, 0, 0, 255}
WHITE :: nendo.Color{255, 255, 255, 255}

@(private)
theme_luminance :: proc(color: nendo.Color) -> f32 {
	linear :: proc(c: f32) -> f32 {
		c := c / 255
		return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
}

@(private)
theme_contrast :: proc(a, b: nendo.Color) -> f32 {
	x, y := theme_luminance(a), theme_luminance(b)
	return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

@(private)
readable_ink :: proc(preferred, fill: nendo.Color, minimum: f32 = 4.5) -> nendo.Color {
	if theme_contrast(mix(fill, preferred, preferred.a / 255), fill) >= minimum {
		return preferred
	}
	return ink_on(fill)
}

@(private)
surface_ink :: proc(surface, fallback, fill: nendo.Color, contrast: bool) -> nendo.Color {
	preferred := surface.a == 0 ? fallback : surface
	return(
		surface.a == 0 && !contrast ? preferred : readable_ink(preferred, fill, contrast ? 7 : 4.5) \
	)
}

@(private)
surface_dim_ink :: proc(surface, fallback, fill: nendo.Color, contrast: bool) -> nendo.Color {
	if surface.a == 0 || contrast {return surface_ink(surface, fallback, fill, contrast)}
	dim := mix(surface, fill, 0.22)
	if theme_contrast(dim, fill) >= 4.5 {return dim}
	return readable_ink(surface, fill)
}

// Black or white, whichever has the higher WCAG contrast on fill. The
// two tie at relative luminance 0.179, where (L + 0.05)^2 = 0.05 * 1.05,
// so the winner always reaches at least 4.58:1 (amber gets black, navy
// gets white).
@(private)
ink_on :: proc(fill: nendo.Color) -> nendo.Color {
	lum := theme_luminance(fill)
	black_contrast := (lum + 0.05) / 0.05
	white_contrast := 1.05 / (lum + 0.05)
	return black_contrast >= white_contrast ? BLACK : WHITE
}

// Toward the page's own extreme: on a dark theme "up" is lighter, on a
// light one it is darker, so one derivation rule serves both.
@(private = "file")
lift :: proc(c: nendo.Color, ink: nendo.Color, t: f32) -> nendo.Color {
	return mix(c, ink, t)
}

// Fill everything the pack did not name, from the few tokens it did.
// Seeds are `bg`, `text-hi`, `danger` and `accent-base`; every other
// token has a rule here, so a twelve-line pack renders completely.
//
//   bg ────► panel ─► elevated ─► hover      (steps toward the ink)
//   text-hi ─► text-mid ─► text-lo ─► text-vlo
//   accent-base ─► hi / dim / surface / glow
//
// `present` holds the keys the source actually set, so an explicit
// value always wins over its rule.
derive_pack :: proc(p: ^Theme_Pack, present: map[string]bool) {
	has :: proc(present: map[string]bool, key: string) -> bool {
		return present[key]
	}
	// The ink is whichever extreme the text sits at: this is what makes
	// one set of rules work for a light pack and a dark one.
	ink := p.text_hi
	if !has(present, "text-hi") {
		ink = luma(p.bg) > 0.5 ? BLACK : WHITE
		p.text_hi = ink
	}
	if !has(present, "text-mid") {p.text_mid = mix(p.text_hi, p.bg, 0.30)}
	if !has(present, "text-lo") {p.text_lo = mix(p.text_hi, p.bg, 0.50)}
	if !has(present, "text-vlo") {p.text_vlo = mix(p.text_hi, p.bg, 0.68)}

	// Surfaces step away from the page a little at a time.
	if !has(present, "panel") {p.panel = lift(p.bg, ink, 0.05)}
	if !has(present, "panel-2") {p.panel_2 = lift(p.bg, ink, 0.09)}
	if !has(present, "rail") {p.rail = lift(p.bg, luma(p.bg) > 0.5 ? WHITE : BLACK, 0.35)}
	if !has(present, "elevated") {p.elevated = lift(p.bg, ink, 0.07)}
	if !has(present, "status-bar") {p.status_bar = p.panel}
	if !has(present, "banner") {p.banner = p.panel}
	if !has(present, "canvas-top") {p.canvas_top = p.bg}
	if !has(present, "plate") {p.plate = lift(p.bg, ink, 0.06)}
	if !has(present, "plate-inset") {p.plate_inset = alpha(ink, 18)}
	if !has(present, "code-plate") {p.code_plate = alpha(ink, 16)}
	if !has(present, "card-well") {p.card_well = lift(p.bg, ink, 0.09)}
	if !has(present, "field") {p.field = lift(p.bg, ink, 0.04)}
	if !has(present, "field-hover") {p.field_hover = lift(p.bg, ink, 0.10)}
	if !has(present, "control") {p.control = p.field}
	if !has(present, "tooltip") {p.tooltip = p.elevated}
	if !has(present, "hover") {p.hover = alpha(ink, 20)}

	// Lines: one hairline tint, reused at three strengths.
	if !has(present, "divider") {p.divider = alpha(ink, 28)}
	if !has(present, "field-border") {p.field_border = alpha(ink, 40)}
	if !has(present, "card-border") {p.card_border = alpha(ink, 34)}
	if !has(present, "elevated-border") {p.elevated_border = p.card_border}
	if !has(present, "border-2") {p.border_2 = alpha(ink, 22)}
	if !has(present, "avatar-ring") {p.avatar_ring = alpha(ink, 32)}
	if !has(present, "top-glint") {p.top_glint = alpha(ink, 10)}

	// Accents. A pack that names only accent-base gets the other four
	// ramps for free.
	for i in 0 ..< 5 {
		base := p.accent_base[i]
		if !has(present, "accent-hi") {p.accent_hi[i] = mix(base, WHITE, 0.25)}
		if !has(present, "accent-dim") {p.accent_dim[i] = mix(base, BLACK, 0.30)}
		if !has(present, "accent-surface") {p.accent_surface[i] = mix(p.bg, base, 0.18)}
		if !has(present, "accent-glow") {p.accent_glow[i] = alpha(base, 51)}
	}

	// Status colors keep their hue and take their soft/border pair from
	// it, so a pack only ever names the solid one.
	if !has(present, "danger") {p.danger = {230, 80, 90, 255}}
	if !has(present, "danger-soft") {p.danger_soft = alpha(p.danger, 38)}
	if !has(present, "danger-border") {p.danger_border = alpha(p.danger, 110)}
	if !has(present, "warning") {p.warning = {235, 180, 70, 255}}
	if !has(present, "warning-soft") {p.warning_soft = alpha(p.warning, 38)}
	if !has(present, "warning-border") {p.warning_border = alpha(p.warning, 110)}

	// Depth. Shadows are the page's own dark, not pure black, so a
	// light theme does not get a bruise under every card.
	shade := luma(p.bg) > 0.5 ? mix(p.bg, BLACK, 0.55) : BLACK
	if !has(present, "overlay") {p.overlay = alpha(shade, 115)}
	if !has(present, "overlay-strong") {p.overlay_strong = alpha(shade, 230)}
	if !has(present, "vignette") {p.vignette = alpha(shade, 128)}
	if !has(present, "shadow-soft") {p.shadow_soft = alpha(shade, 160)}
	if !has(present, "shadow-card") {p.shadow_card = alpha(shade, 208)}
	if !has(present, "shadow-popover") {p.shadow_popover = alpha(shade, 102)}
	if !has(present, "shadow-float") {p.shadow_float = alpha(shade, 64)}
	if !has(present, "bevel-hi") {p.bevel_hi = alpha(WHITE, 40)}
	if !has(present, "bevel-lo") {p.bevel_lo = alpha(BLACK, 90)}

	// Media chrome floats over a picture, so it is fixed light-on-dark
	// whatever the page does.
	if !has(present, "media-backdrop") {p.media_backdrop = mix(p.bg, BLACK, 0.5)}
	if !has(present, "media-chip-bg") {p.media_chip_bg = alpha(BLACK, 184)}
	if !has(present, "media-chip-fg") {p.media_chip_fg = WHITE}
	if !has(present, "media-chip-outline") {p.media_chip_outline = alpha(WHITE, 102)}
	if !has(present, "media-control-bg") {p.media_control_bg = alpha(WHITE, 34)}
}

// ── Sharing ─────────────────────────────────────────────────────────
//
// A theme travels as one custom event into a group: the toml is the
// content, the tags name it. The kind and tag shape are NIP-33
// addressable, so the same payload publishes to public relays
// unchanged if that export ever lands.
//
//   kind 30078, tags [["d","theme:<slug>"],["title","<name>"]]
//
// Anything arriving that way is untrusted: it is parsed, validated and
// shown as an offer, never applied on its own.
THEME_EVENT_KIND :: 30078
THEME_D_PREFIX :: "theme:"

// A pack's toml is bounded because it is hand-written text; a bigger
// payload is not a theme and is dropped before parsing.
THEME_MAX_BYTES :: 16 * 1024

// Filename- and key-safe form of a theme name: lowercase, letters and
// digits only. "" when nothing survives, which rejects the pack.
theme_slug :: proc(name: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for r in name {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			strings.write_rune(&b, r)
		case r >= 'A' && r <= 'Z':
			strings.write_rune(&b, r + 32)
		}
		if strings.builder_len(b) >= 24 {
			break
		}
	}
	return strings.to_string(b)
}

// Validate an incoming pack: size, a usable name, and at least the two
// seeds a theme cannot be derived without. Returns the display name,
// or "" when the payload is not a theme worth offering.
theme_offer_name :: proc(toml: string) -> string {
	if len(toml) == 0 || len(toml) > THEME_MAX_BYTES {
		return ""
	}
	name := toml_str_key(toml, "name")
	if len(theme_slug(name, context.temp_allocator)) == 0 {
		return ""
	}
	// bg is the seed every derivation rule starts from; without it the
	// pack would render as the default metrics over nothing.
	if !strings.contains(toml, "bg =") && !strings.contains(toml, "bg=") {
		return ""
	}
	return name
}

// Adopt a received pack: write it under the data dir so it survives a
// restart, parse it, and return its index in theme_packs (-1 on
// failure). A slug already taken is overwritten, which is what makes
// re-sharing an edited theme land.
adopt_theme :: proc(toml: string) -> int {
	name := theme_offer_name(toml)
	if len(name) == 0 {
		return -1
	}
	slug := theme_slug(name)

	dir := fmt.tprintf("%s/themes", data_home)
	os.make_directory(dir)
	path := fmt.tprintf("%s/%s.toml", dir, slug)
	if write_err := os.write_entire_file(path, transmute([]u8)toml); write_err != nil {
		delete(slug)
		return -1
	}

	pack := parse_theme(
		strings.clone(name),
		slug,
		strings.clone(toml),
		resolve_base(toml_str_key(toml, "base")),
	)
	pack.source = strings.clone(toml)
	pack.custom = true
	pack.collection = .Custom
	for existing, i in theme_packs {
		if existing.mode == slug {
			theme_packs[i] = pack
			return i
		}
	}
	append(&theme_packs, pack)
	return len(theme_packs) - 1
}

// Top-level string key lookup (`name`, `base`), quotes stripped.
toml_str_key :: proc(source: string, key: string) -> string {
	it := source
	for line in strings.split_lines_iterator(&it) {
		trimmed := strings.trim_space(line)
		eq := strings.index(trimmed, "=")
		if eq < 0 || strings.trim_space(trimmed[:eq]) != key {
			continue
		}
		return strings.trim(strings.trim_space(trimmed[eq + 1:]), "\"")
	}
	return ""
}

// Flat parser for the theme toml schema: `key = "#hex"` scalars,
// `key = [ "#hex", ... ]` five-entry accent tables, plus the [style]
// numbers/bools this renderer honours. Starts from `base` so a user
// theme with `base = "dark"` only lists its overrides.
parse_theme :: proc(name: string, mode: string, source: string, base: Theme_Pack) -> Theme_Pack {
	pack := base
	pack.name = name
	pack.mode = mode
	inherits := len(toml_str_key(source, "base")) > 0
	if !inherits {pack.on_accent_explicit = false}


	// Which keys the source actually set; everything else is derived.
	present := make(map[string]bool, allocator = context.temp_allocator)

	table: ^[5]nendo.Color
	table_index := 0

	lines := strings.split_lines(source, context.temp_allocator)
	for line in lines {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 ||
		   trimmed[0] == '#' ||
		   trimmed[0] == '[' && table == nil && !strings.contains(trimmed, "\"") {
			// section headers like [colors]/[style] fall through here
			if table == nil {
				continue
			}
		}

		if table != nil {
			if strings.has_prefix(trimmed, "]") {
				table = nil
				continue
			}
			if strings.contains(trimmed, "#") && table_index < 5 {
				table[table_index] = parse_hex_color(strings.trim_suffix(trimmed, ","))
				table_index += 1
			}
			continue
		}

		eq := strings.index(trimmed, "=")
		if eq < 0 {
			continue
		}
		key := strings.trim_space(trimmed[:eq])
		value := strings.trim_space(trimmed[eq + 1:])

		for descriptor, token in THEME_TOKENS {
			if descriptor.key != key || token == .Name {continue}
			entry := theme_token_pointer(&pack, token)
			switch descriptor.kind {
			case .Colors:
				table = cast(^[5]nendo.Color)entry
				table_index = 0
			case .Color:
				(cast(^nendo.Color)entry)^ = parse_hex_color(value)
			case .Ink:
				ink := parse_hex_color(value)
				for &slot in (cast(^[5]nendo.Color)entry)^ {slot = ink}
				pack.on_accent_explicit = true
			case .Number:
				v, ok := strconv.parse_f32(value)
				if !ok {continue}
				(cast(^f32)entry)^ = v
			case .Flag:
				(cast(^bool)entry)^ = value == "true"
			case .Text:
				(cast(^string)entry)^ = strings.clone(strings.trim(value, "\""))
			}
			present[key] = true
			break
		}
	}

	// A pack that names a base inherits the rest from it; one that
	// names none derives, which is what lets a theme be a dozen lines.
	if !inherits {
		derive_pack(&pack, present)
	}
	// An inherited scalar override stays explicit. Otherwise changing an
	// accent, even in a child pack, must pick its own maximum-contrast ink.
	if !pack.on_accent_explicit {
		for fill, i in pack.accent_base {
			pack.on_accent[i] = ink_on(fill)
		}
	}
	// Compute browsing metadata once; inherited background/font overrides count too.
	pack.tone = ink_on(pack.bg) == BLACK ? .Light : .Dark
	pack.wallpaper = decor_texture(pack.backdrop)
	font := theme_font_stack(pack.font_title, .Title)
	pack.preview_font = font == FONT_TITLE ? FONT_GALLERY_TITLE : font
	return pack
}

// The active theme's index and pack, clamped. Layout reads the pack
// every frame while the index is written from menus, adoption and
// deletion, so an index that outlives its slot must not panic.
active_theme :: proc(ui: ^Ui_State) -> int {
	return clamp(ui.theme, 0, max(len(theme_packs) - 1, 0))
}

active_pack :: proc(ui: ^Ui_State) -> Theme_Pack {
	if len(theme_packs) == 0 {
		return default_pack()
	}
	return theme_packs[active_theme(ui)]
}

// The pack `base` names, or the neutral defaults when it names none
// (built-ins are complete definitions and name none).
resolve_base :: proc(base: string) -> Theme_Pack {
	for pack in theme_packs {
		if pack.mode == base {
			return pack
		}
	}
	return default_pack()
}

// Built-ins first (index = the settings' historical theme int), then
// any user themes from <data_home>/themes/*.toml, sorted by filename
// so ids stay stable across restarts. A user file may set
// `base = "<mode>"` to inherit an earlier pack and override a few
// keys. Bad files degrade to a default-metric pack, never block boot.
load_themes :: proc() {
	// Idempotent: a second call reloads rather than appending a second
	// copy of every pack.
	if system_theme_index >= 0 {delete(theme_packs[system_theme_index].source)}
	clear(&theme_packs)
	for source in THEME_SOURCES {
		base := resolve_base(toml_str_key(source.source, "base"))
		pack := parse_theme(source.name, source.mode, source.source, base)
		pack.source = source.source
		pack.collection = source.collection
		append(&theme_packs, pack)
	}

	load_system_theme()
	dir := fmt.tprintf("%s/themes", data_home)
	files, read_err := os.read_directory_by_path(dir, -1, context.temp_allocator)
	if read_err != nil {
		return
	}
	slice.sort_by(files, proc(a, b: os.File_Info) -> bool {return a.name < b.name})

	for file in files {
		if file.type == .Directory || !strings.has_suffix(file.name, ".toml") {
			continue
		}
		mode := strings.clone(strings.trim_suffix(file.name, ".toml"))
		if collides := resolve_base(mode); collides.mode == mode {
			continue // mode name already taken by a built-in or earlier file
		}
		source, file_err := os.read_entire_file(file.fullpath, context.temp_allocator)
		if file_err != nil {
			continue
		}
		text := string(source)
		name := toml_str_key(text, "name")
		if len(name) == 0 {
			name = mode
		}
		base := resolve_base(toml_str_key(text, "base"))
		pack := parse_theme(strings.clone(name), mode, text, base)
		pack.source = strings.clone(text)
		pack.custom = true
		pack.collection = .Custom
		append(&theme_packs, pack)
	}
}

// Send the active pack into the picked chat as a theme event. The
// recipient sees an offer card, never an applied theme.
share_theme :: proc(ui: ^Ui_State, client: ^marmot.Client, dest: int) {
	if client == nil || dest < 0 || dest >= len(ui.chats) {
		return
	}
	pack := theme_packs[clamp(ui.theme, 0, len(theme_packs) - 1)]
	if len(pack.source) == 0 {
		set_status(ui, strings.clone(tr("Couldn't share the theme. Please try again.")), .Error)
		return
	}

	// Two tag rows: the addressable id, and the name a client shows
	// without parsing the body.
	d_values := [2]cstring {
		"d",
		strings.clone_to_cstring(
			fmt.tprintf("%s%s", THEME_D_PREFIX, pack.mode),
			context.temp_allocator,
		),
	}
	title_values := [2]cstring {
		"title",
		strings.clone_to_cstring(pack.name, context.temp_allocator),
	}
	tags := [2]marmot.Message_Tag {
		{values = raw_data(d_values[:]), values_len = 2},
		{values = raw_data(title_values[:]), values_len = 2},
	}

	summary: ^marmot.Send_Summary
	account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
	group := strings.clone_to_cstring(ui.chats[dest].group_id, context.temp_allocator)
	content := strings.clone_to_cstring(pack.source, context.temp_allocator)
	if marmot.send_custom_event(
		   client,
		   account,
		   group,
		   THEME_EVENT_KIND,
		   raw_data(tags[:]),
		   2,
		   content,
		   &summary,
	   ) !=
	   .OK {
		set_status(
			ui,
			fmt.aprintf(tr("Couldn't share the theme. Please try again. %s"), marmot.last_error()),
			.Error,
		)
		return
	}
	marmot.send_summary_free(summary)
	toast(ui, fmt.tprintf(tr("Theme shared with %s"), ui.chats[dest].title))
}

// The strip a shared theme shows: the real derived pack, so the offer
// previews what taking it would do. Parsed once when the row loads,
// never in layout.
theme_swatches :: proc(name: string, toml: string) -> [THEME_SWATCHES]nendo.Color {
	pack := parse_theme(name, "preview", toml, default_pack())
	return {
		pack.bg,
		pack.panel,
		pack.text_hi,
		pack.accent_base[0],
		pack.accent_base[2],
		pack.danger,
	}
}

// Remove a theme this device owns: its file, then its slot. Built-ins
// are compiled in and cannot go. The caller lands on the first theme,
// which is always a built-in.
delete_theme :: proc(ui: ^Ui_State, index: int) {
	if index < 0 || index >= len(theme_packs) || !theme_packs[index].custom {
		return
	}
	path := fmt.tprintf("%s/themes/%s.toml", data_home, theme_packs[index].mode)
	if err := os.remove(path); err != nil {
		set_status(
			ui,
			fmt.aprintf(tr("Couldn't delete %s. Please try again."), theme_packs[index].name),
			.Error,
		)
		return
	}

	ordered_remove(&theme_packs, index)
	ui.theme = 0
	apply_theme(ui.theme, ui.accent)
	save_settings(ui)
	toast(ui, tr("Theme deleted"))
}
