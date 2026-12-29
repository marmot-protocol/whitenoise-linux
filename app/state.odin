package main

import "core:strings"
import "core:text/edit"
import "core:time"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

@(private)
DEVICE_PLATFORM ::
	"Linux" when ODIN_OS ==
	.Linux else "Windows" when ODIN_OS ==
	.Windows else "macOS" when ODIN_OS ==
	.Darwin else "OpenBSD" when ODIN_OS ==
	.OpenBSD else ""

// Palette globals, filled from the active Theme_Pack (themes/*.toml
// packs, embedded and parsed in theme.odin).
BG := nendo.Color{6, 7, 8, 255}
CARD := nendo.Color{15, 19, 24, 255}
CARD_BORDER := nendo.Color{20, 24, 29, 255}
STATUS_BAR := nendo.Color{11, 13, 15, 255}
RAIL_BG := nendo.Color{15, 19, 24, 255} // in-card strips; blends with CARD
ROW_BG := nendo.Color{10, 13, 17, 255} // fields, chips
CONTROL := nendo.Color{10, 13, 17, 255} // header toolbar button faces
TOOLTIP := nendo.Color{20, 26, 33, 255}
FIELD_BORDER := nendo.Color{31, 36, 42, 255}
HOVER := nendo.Color{13, 17, 20, 255}
SELECTED := nendo.Color{18, 40, 32, 255}
PLATE := nendo.Color{20, 26, 33, 255}
DIVIDER := nendo.Color{26, 31, 37, 255}
ELEVATED_BORDER := nendo.Color{36, 42, 49, 255}
BORDER_2 := nendo.Color{20, 24, 29, 255}
ON_ACCENT := nendo.Color{10, 20, 16, 255}
ACCENT := nendo.Color{114, 240, 176, 255}
ACCENT_DIM := nendo.Color{61, 214, 138, 255}
TEXT := nendo.Color{228, 231, 236, 255}
TEXT_DIM := nendo.Color{156, 163, 175, 255}
TEXT_LO := nendo.Color{107, 114, 128, 255}
SIDEBAR_TEXT, SIDEBAR_DIM, CARD_TEXT, CARD_DIM, HEADER_TEXT, HEADER_DIM, POPOVER_TEXT: nendo.Color
SIDEBAR_SURFACE_TEXT, MESSAGE_SURFACE_TEXT: bool
DANGER := nendo.Color{255, 90, 90, 255}
DANGER_SOFT := nendo.Color{255, 90, 90, 38}
DANGER_BORDER := nendo.Color{255, 90, 90, 110}
WARNING := nendo.Color{235, 180, 70, 255}
WARNING_SOFT := nendo.Color{235, 180, 70, 38}
WARNING_BORDER := nendo.Color{235, 180, 70, 110}
TEXT_VLO := nendo.Color{75, 82, 96, 255}
PANEL := nendo.Color{15, 19, 24, 255}
FIELD_HOVER := nendo.Color{18, 23, 28, 255}
CODE_PLATE := nendo.Color{255, 255, 255, 16}
CARD_WELL := nendo.Color{20, 26, 33, 255}
TOP_GLINT := nendo.Color{255, 255, 255, 10}
AVATAR_RING := nendo.Color{255, 255, 255, 32}
ACCENT_GLOW := nendo.Color{114, 240, 176, 51}
ACCENT_HI := nendo.Color{150, 245, 195, 255}

// Depth: the scrim behind a modal, the tint a raised surface drops,
// and the two edges a bevelled one is lit and shaded with.
OVERLAY := nendo.Color{0, 0, 0, 115}
OVERLAY_STRONG := nendo.Color{0, 0, 0, 230}
VIGNETTE := nendo.Color{0, 0, 0, 128}
SHADOW_CARD := nendo.Color{0, 0, 0, 208}
SHADOW_POPOVER := nendo.Color{0, 0, 0, 102}
BEVEL_HI := nendo.Color{255, 255, 255, 40}
BEVEL_LO := nendo.Color{0, 0, 0, 90}

// Chrome that floats over a picture, so it cannot take its colors
// from the page behind it.
MEDIA_BACKDROP := nendo.Color{3, 4, 4, 255}
MEDIA_CHIP_BG := nendo.Color{0, 0, 0, 184}
MEDIA_CHIP_FG := nendo.Color{255, 255, 255, 255}
MEDIA_CHIP_OUTLINE := nendo.Color{255, 255, 255, 102}
MEDIA_CONTROL_BG := nendo.Color{255, 255, 255, 34}

@(private)
THEME_WALLPAPER: ^rl.Texture2D

apply_theme :: proc(theme: int, accent: int) {
	if len(theme_packs) == 0 {
		return
	}
	pack := &theme_packs[clamp(theme, 0, len(theme_packs) - 1)]
	slot := clamp(accent, 0, 4)

	BG = pack.bg
	CARD = pack.elevated
	CARD_BORDER = pack.card_border
	STATUS_BAR = pack.status_bar
	RAIL_BG = pack.elevated
	ROW_BG = pack.field
	CONTROL = pack.control
	TOOLTIP = pack.tooltip
	FIELD_BORDER = pack.field_border
	HOVER = pack.hover
	SELECTED = pack.accent_surface[slot]
	PLATE = pack.plate
	DIVIDER = pack.divider
	ELEVATED_BORDER = pack.elevated_border
	BORDER_2 = pack.border_2
	ON_ACCENT = pack.on_accent[slot]
	ACCENT = pack.accent_base[slot]
	ACCENT_DIM = pack.accent_dim[slot]
	TEXT = pack.text_hi
	TEXT_DIM = pack.text_mid
	TEXT_LO = pack.text_lo
	DANGER = pack.danger
	DANGER_SOFT = pack.danger_soft
	DANGER_BORDER = pack.danger_border
	WARNING = pack.warning
	WARNING_SOFT = pack.warning_soft
	WARNING_BORDER = pack.warning_border
	TEXT_VLO = pack.text_vlo
	PANEL = pack.panel
	FIELD_HOVER = pack.field_hover
	CODE_PLATE = pack.code_plate
	CARD_WELL = pack.card_well
	TOP_GLINT = pack.top_glint
	AVATAR_RING = pack.avatar_ring
	ACCENT_HI = pack.accent_hi[slot]
	ACCENT_GLOW = pack.accent_glow[slot]
	contrast := high_contrast_enabled(g_prefs)
	active_navigation = compile_navigation(pack, slot, contrast)
	if contrast {
		TEXT = readable_ink(TEXT, BG, 7)
		TEXT_DIM, TEXT_LO, TEXT_VLO = TEXT, TEXT, TEXT
		CARD_BORDER = readable_ink(CARD_BORDER, CARD, 3)
		ELEVATED_BORDER = CARD_BORDER
		FIELD_BORDER = readable_ink(FIELD_BORDER, ROW_BG, 3)
		DIVIDER = readable_ink(DIVIDER, BG, 3)
		ON_ACCENT = readable_ink(ON_ACCENT, ACCENT, 7)
	}
	SIDEBAR_TEXT = surface_ink(pack.sidebar_text, TEXT, PANEL, contrast)
	SIDEBAR_DIM = surface_dim_ink(pack.sidebar_text, TEXT_LO, PANEL, contrast)
	CARD_TEXT = surface_ink(pack.card_text, TEXT, CARD, contrast)
	CARD_DIM = surface_dim_ink(pack.card_text, TEXT_LO, CARD, contrast)
	HEADER_TEXT = surface_ink(pack.header_text, TEXT, STATUS_BAR, contrast)
	HEADER_DIM = surface_dim_ink(pack.header_text, TEXT_LO, STATUS_BAR, contrast)
	POPOVER_TEXT = surface_ink(pack.popover_text, TEXT, TOOLTIP, contrast)
	SIDEBAR_SURFACE_TEXT = pack.sidebar_text.a != 0 || contrast
	MESSAGE_SURFACE_TEXT = pack.card_text.a != 0 || contrast

	OVERLAY = pack.overlay
	OVERLAY_STRONG = pack.overlay_strong
	VIGNETTE = pack.vignette
	SHADOW_CARD = pack.shadow_card
	SHADOW_POPOVER = pack.shadow_popover
	BEVEL_HI = pack.bevel_hi
	BEVEL_LO = pack.bevel_lo

	MEDIA_BACKDROP = pack.media_backdrop
	MEDIA_CHIP_BG = pack.media_chip_bg
	MEDIA_CHIP_FG = pack.media_chip_fg
	MEDIA_CHIP_OUTLINE = pack.media_chip_outline
	MEDIA_CONTROL_BG = pack.media_control_bg

	// Structural metrics + capability flags (16-Bit squares corners and
	// doubles borders; synthwave mounts the grid backdrop).
	R_SCALE = pack.r_scale
	BORDER_W = u16(max(pack.border_w, 1))
	GLOW_R = pack.glow_r
	SHADOW_Y = pack.shadow_y
	BUBBLE_R = pack.bubble_r
	HOVER_DUR = pack.hover_dur
	TRANSITION_DUR = pack.transition_dur
	SYNTH_GRID = pack.synth_grid
	PAPER_DECOR = pack.paper_doodles
	CHALK_DRAWN = pack.chalk_drawn && (g_prefs == nil || !g_prefs.hand_drawn_disabled)
	rl.ChalkDrawn = CHALK_DRAWN
	rl.TextScale = pack.font_scale
	rl.Saturation = pack.saturation
	rl.Noir = pack.noir
	AVATAR_ERASE = pack.avatar_erase
	SCANLINES = pack.scanlines
	HARD_SHADOW = pack.hard_shadow
	FOCUS_GLOW = pack.focus_glow
	BEVEL = pack.bevel
	RELIEF = pack.relief
	TITLE_WASH = pack.title_wash
	SHARP_BACKDROP = pack.sharp_backdrop
	OUTLINE_SURFACES = pack.outline_surfaces
	SELECTED_INVERTS_TEXT = pack.selected_inverts_text
	BRACKET_LABELS = pack.bracket_labels
	MOTION_FAST = pack.motion_fast
	// A pack's own typeface is optional; the default stacks stand in
	// when the user turns it off.
	own_face := g_prefs == nil || !g_prefs.theme_font_disabled
	THEME_FONT = own_face ? pack.font : ""
	THEME_FONT_TITLE = own_face ? pack.font_title : ""
	apply_theme_fonts()
	BACKDROP = pack.backdrop
	BG_2 = pack.bg_2
	THEME_WALLPAPER = pack.wallpaper

	// The legacy per-scene flags still name a backdrop, so the packs
	// written before the token keep their scene.
	if len(BACKDROP) == 0 {
		switch {
		case pack.synth_grid:
			BACKDROP = "synth"
		case pack.paper_doodles:
			BACKDROP = "dust"
		case pack.scanlines:
			BACKDROP = "scan"
		}
	}
}

// A proportional sans for body text with bold titles; mono stays for
// code plates and eyebrow-style captions. Each stack is tried in order
// and misses are skipped, so a packaged build finds its own bundled
// copy first and a source build falls through to the system font. The
// system paths cover the three common layouts: Arch (flat, by family),
// Debian/Ubuntu (truetype/<family>), and Fedora (<family>-<style>).
FONT_CANDIDATES := []cstring {
	"/usr/share/fonts/liberation/LiberationSans-Regular.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
	"/usr/share/fonts/liberation-sans/LiberationSans-Regular.ttf",
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
}
TITLE_CANDIDATES := []cstring {
	"/usr/share/fonts/liberation/LiberationSans-Bold.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
	"/usr/share/fonts/liberation-sans/LiberationSans-Bold.ttf",
	"/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
	"/usr/share/fonts/dejavu-sans-fonts/DejaVuSans-Bold.ttf",
}
MONO_CANDIDATES := []cstring {
	"/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf",
	"/usr/share/fonts/liberation/LiberationMono-Regular.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
	"/usr/share/fonts/liberation-mono/LiberationMono-Regular.ttf",
	"/usr/share/fonts/TTF/DejaVuSansMono.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
}

Chat_Row_Ui :: struct {
	group_id:            string, // group_id_hex, the chat's stable key
	conversation_kind:   marmot.Chat_Conversation_Kind, // resolved at snapshot adoption, never inferred from title
	disband:             Disband_State,
	group_read_activity: bool, // native chat-list eligibility for membership/admin rows
	peer_hex:            string, // accepted DM counterparty; owned independently of avatar selection
	title:               string,
	preview:             string,
	preview_icon:        Chat_Preview_Icon,
	at:                  string, // last activity: clock today, "Yesterday", else the date
	activity_at:         u64, // activity_sort_at, so `at` can be reformatted
	unread:              u64,
	archived:            bool,
	pending:             bool, // invite awaiting accept/decline
	departed:            bool,
	reinitialized:       bool,
	accepted:            bool,
	unread_mention:      bool,
	unread_mentions:     u64, // native unread mention count; a rise alerts an Only mentions chat
	pending_send:        bool,
	stable:              bool, // MLS lifecycle stable (session established)
	tick:                marmot.Delivery_State,
	first_unread:        string, // first unread message id, "" = none
	last_read:           string, // native cumulative read cursor message id
	avatar_url:          string, // chat picture URL, "" = none
	avatar_key:          string, // peer public key for a DM, otherwise group id
	image_hash:          string, // encrypted-Blossom avatar hash, "" = none
	native_muted:        bool, // marmot's per-chat mute; Nothing until a mode is chosen (chat_notify_mode)
	has_muted_until:     bool,
	muted_until:         i64,
	last_id:             string, // latest message id, "" = none (notification dedupe)
	last_kind:           u64, // latest message's event kind
	last_mine:           bool, // latest message is an own send
	last_blocked:        bool, // latest message is from someone you blocked (no preview, no alert)
	search_only:         bool, // archived search destination, hidden from the active rail
}

// One picked-but-unsent attachment, shown as a chip above the composer.
// Images carry a decoded thumbnail that
// also provides the send's "WxH" dim.
Staged_File :: struct {
	name:       string,
	media_type: string, // static literal from media_type_for, never freed
	data:       []u8,
	tex:        ^rl.Texture2D, // nil for non-images
	load:       ^Stage_Load, // pending file read/decode; never passed to a send
}

Reaction_Ui :: struct {
	label:   string, // text fallback when no emoji tile, e.g. "👍 2"
	emoji:   string,
	count:   string,
	mine:    bool, // clicking toggles: unreact when mine, react otherwise
	ghost:   bool, // optimistic: the op is still in flight, drawn faded
	senders: []string, // owned IDs of confirmed reactors
}

@(private)
Timeline_Control :: struct {
	id:    nendo.Id,
	strip: nendo.Id, // zero for a pending-send Retry control
}

@(private)
Timeline_Press :: struct {
	id:           u32,
	allow_scroll: bool,
}

// A react/unreact still on the wire, overlaid onto the timeline so the
// chip appears the instant it is clicked. Dropped by drain_ops on the
// ack; a reload in between re-applies whatever is still pending.
Pending_React :: struct {
	ticket: int,
	msg_id: string,
	group:  string,
	emoji:  string,
	remove: bool, // an unreact: fade the existing chip instead of adding one
}

// One entry of an edited message's history: the original, then each
// applied edit in order (last = current text).
Edit_Version :: struct {
	at:     string, // HH:MM
	text:   string,
	blocks: [dynamic]Md_Block_Ui,
}

// Which input box receives typed characters.
Focus :: enum {
	Compose,
	Search,
	Invite,
	Rename,
	Desc, // group hero description editor
	Ov, // Openverse image-search query box
	NC_Member,
	NC_Name,
	NC_Description,
	NC_Retention,
	NC_Search,
	Filter, // sidebar chat filter
	Picker, // emoji-picker search box
	Name, // profile display name
	About, // profile about box
	Nip05, // profile NIP-05 box
	Lud16, // profile lightning-address box
	Relay, // profile add-relay box
	Nick, // group member nickname box
	ContactNick,
	ContactNote,
	Fwd, // forward-picker filter box
	GSearch, // global-search modal box
	GSearch_Sender,
	GSearch_Since,
	GSearch_Until,
	KP, // KP-inspector pubkey box
	Inbox, // settings inbox-relay box
	Fetch, // settings event-fetch-relay box
	Client, // settings event web-client box
	Socks5, // settings SOCKS5 endpoint box
	Socks5User,
	Socks5Password,
	Gm, // settings GM-message box
	ExportPw, // export-ncryptsec password box
	BackupPw, // backup create/import password box
	EmojiName, // custom-emoji shortcode box
	EmojiSetsQuery, // emoji-set browser local search
	Folder, // folder-modal name box
	FolderColor, // custom folder RGB input
	FolderRule, // folder-editor rule box, index in ui.folder_rule_focus
	FolderDescription,
	FolderIncludeSearch,
	Pal, // command-palette query box
	PollQ, // question in the composer
	PollOpt, // poll option box, index in ui.poll_focus
	ThemeSeed, // theme-editor seed box, index in ui.theme_edit_idx
	SettingsSearch, // control-panel search, separate from chat drafts and filters
	NC_Remove,
	Device_Name,
	Device_Own_Name,
	Timestamp,
	Profile_Disclosure,
	Profile_Publish,
}

// The create-poll modal grows one option row at a time up to this cap
// (Discord's), starting from two.
POLL_OPTS_CAP :: 10
POLL_OPTS_MIN :: 2

// One rendered block of a message body, converted out of the FFI
// markdown tree into UI-owned strings at load time.
Md_Kind :: enum {
	Para,
	Heading,
	Code,
	Quote,
	List_Item,
	Rule,
	Table,
	Image, // text = image url; only event cards (nevent.odin) mint these
	Math,
}

Md_Block_Ui :: struct {
	kind:               Md_Kind,
	text:               string,
	timestamps:         [dynamic]Md_Timestamp, // canonical token ranges, formatted only for display
	blank_lines_before: u8,
	fonts:              string, // owned font id and style flags per UTF-8 byte
	links:              [dynamic]Inline_Link, // owned destinations over visible text byte ranges
	level:              int, // heading level
	marker_len:         int, // list marker bytes, including the trailing space
	indent:             u16,
	quote_depth:        u16,
	quote_starts:       u16, // quote containers beginning at this row
	alignments:         []marmot.Markdown_Alignment,
	code_kinds:         string, // owned token kind per UTF-8 byte
	cells:              [][]string, // table rows, row 0 = header
	cell_fonts:         [][]string,
	cell_links:         [][][dynamic]Inline_Link,
}

@(private)
Md_Timestamp :: struct {
	start, end: int,
	seconds:    i64,
	style:      marmot.Markdown_Timestamp_Style,
	row, cell:  int, // row -1 = block text; otherwise table coordinates
}

// One message attachment at its source imeta position. Rejected and
// loading attachments keep their slots, so a slot's index is the index
// save, download and forward hand back to marmot. Views are borrowed:
// the kind's session cache (media_textures, video_views, ...) owns them.
//
//   imeta 0      1      2         3      4
//         .File  .Image .Image    .Pdf   .Image
//         Ready  Ready  Rejected  Failed Loading
@(private)
Att_Slot :: struct {
	name:         string, // owned display name, "" when rejected
	key:          string, // owned cache key (plaintext sha256), "" when rejected
	rejection:    string, // static translatable text while .Rejected
	view:         Att_View, // set while .Ready, except for kinds with nothing to decode
	image_aspect: f32, // stable tile aspect from dim or ThumbHash
	image_size:   [2]f32,
	thumb:        ^Thumbhash_Preview, // owned; its texture is created on first draw
	kind:         Media_Kind,
	state:        Att_State,
}

@(private)
Att_State :: enum u8 {
	Loading, // download queued; media_drain resolves it
	Ready, // view set, or a kind with no inline renderer (.File, .Emoji)
	Failed, // the cache holds a nil view: the download or decode failed
	Rejected, // marmot refused the imeta tag
}

// Media_Kind picks the variant in media_ready, the only assignment.
// .Video, .Loop and .Audio share ^Video_View; .Image and .Sticker
// share ^rl.Texture2D.
@(private)
Att_View :: union {
	^rl.Texture2D,
	^Stl_View,
	^Gcode_View,
	^Video_View,
	^Pdf_View,
	^Arc_View,
	^Tor_View,
	^Txt_View,
	^Code_View,
	^Ttf_View,
	^Nes_View,
}

Message_Origin :: struct {
	kind:        enum {
		None,
		Device,
		Backup,
	},
	slot, label: string,
}

@(private)
Delivery_Detail :: enum u8 {
	None,
	Unknown,
	Recipient_Confirmed,
}

Msg_Ui :: struct {
	excerpt:             Excerpt,
	sticker:             Sticker_Ref,
	row_height, row_top: f32,
	row_inset:           f32,
	row_shape:           Timeline_Shape,
	// Clear the metrics to remeasure without losing the last height.
	row_measure:         [4]f32, // width, pixel scale, corner scale, action height
	body_lines:          int,
	body_lines_w:        f32,
	body_lines_scale:    f32,
	body_lines_rev:      u32,
	body_lines_ptr:      rawptr,
	body_lines_len:      int,
	visible_since:       time.Tick, // live observation until first presented row
	arrived_at:          f64,
	attention:           bool,
	id:                  string, // message_id_hex
	group:               string, // native group, even in a merged timeline
	kind:                u64, // event kind; a thread reply names its root's kind
	sender:              string, // display label: kind-0 name, else short hex / "you"
	sender_id:           string, // account hex
	pic_url:             string, // sender's kind-0 picture, "" = none
	shared_urls:         [dynamic]string, // borrows destinations from body and blocks
	shared_urls_ready:   bool,
	body:                string, // plaintext fallback when blocks is empty
	secrets:             [dynamic]Secret_Ui, // decoded layers, each revealed separately
	blocks:              [dynamic]Md_Block_Ui,
	reactions:           [dynamic]Reaction_Ui,
	reply_from:          string, // sender of the replied-to message, "" = not a reply
	reply_from_id:       string, // its account hex, so a blocked parent quotes as blocked
	reply_text:          string,
	reply_image:         string, // first parent image's session cache key
	reply_sticker:       Sticker_Ref, // parent's MDK sticker, drawn when it has no image
	reply_id:            string, // parent message id, the preview's jump target
	attachments:         [dynamic]Att_Slot, // one per imeta tag; position = source attachment index
	at:                  string, // HH:MM
	at_full:             string, // full date + time, the stamp's hover tooltip
	day:                 string, // "Today" or the date, for day markers
	sort_at:             u64, // record timeline_at, the render order key
	edited_at:           u64,
	mls_order:           int, // position in the marmot page, the read cursor's order
	read_markable:       bool, // row qualifies by kind and tags; system rows also need a group
	mine:                bool,
	delivery:            marmot.Delivery_State,
	delivery_detail:     Delivery_Detail,
	sent_time_missing:   bool,
	origin:              Message_Origin,
	system:              bool, // kind-1210 group-system line; body holds the sentence
	membership_change:   bool,
	sys_text:            string, // system sentence with profile references for mention chips
	sys_added_hex:       string, // member_added row: subject hex, "" = not an add
	theme_name:          string, // a shared theme's name, "" = not a theme offer
	theme_toml:          string, // its pack source, applied only on the tap
	theme_swatch:        [THEME_SWATCHES]nendo.Color, // parsed once at load, drawn every frame
	unsupported:         bool,
	event_summary:       Event_Summary,
	deleted:             bool, // tombstone: placeholder row, no body/actions
	edited:              bool, // MDK applied an accepted edit; body holds the latest
	effect:              int, // ["effect", key] burst id from the event tags, 0 = none
	poll_opts:           [dynamic]Poll_Opt_Ui, // MDK projection options; empty = not a poll
	poll_multi:          bool,
	poll_total:          u64, // authenticated participants, including votes outside this page
	poll_open:           bool, // MDK's projected voting state
	thread_of:           string, // direct parent id; "" = main timeline
	thread_replies:      int, // thread messages under this root
}

// Native polls are projected by MDK; thread messages are NIP-22 comments.
KIND_POLL :: 1068
KIND_POLL_VOTE :: 1018
KIND_THREAD :: 1111
KIND_DELETE :: 5
KIND_REACTION :: 7
KIND_VIDEO :: 21
KIND_SHORT_VIDEO :: 22
KIND_VIDEO_ADDRESS :: 34235
KIND_SHORT_VIDEO_ADDRESS :: 34236
KIND_EDIT :: 1009
KIND_GROUP_SYSTEM :: 1210

Poll_Opt_Ui :: struct {
	id:     string, // MDK option id, preserved when casting a selection
	label:  string,
	blocks: [dynamic]Md_Block_Ui, // label parsed as markdown; empty = render label plain
	count:  u64, // authenticated projected votes for this option
	mine:   bool, // own latest vote includes this option
}

Page :: enum {
	Chats,
	Contacts,
	Archived,
	Settings,
	Profile,
}

Member_Ui :: struct {
	id_hex:   string,
	npub:     string, // bech32 of id_hex, the row's subline
	name:     string,
	pic_url:  string, // kind-0 picture, "" = none
	is_admin: bool,
	is_self:  bool,
}

// One chat shared with a contact, for the GROUPS IN COMMON section.
Common_Group :: struct {
	id:      string,
	title:   string,
	members: int,
}

Contact_Ui :: struct {
	id_hex:  string,
	name:    string, // display name or truncated id
	pic_url: string, // kind-0 picture, "" = none
	npub:    string,
	groups:  [dynamic]Common_Group, // chats shared with this contact
}

// One account-switcher row, in the runtime's account-list order.
Account_Row_Ui :: struct {
	id_hex:   string,
	name:     string, // kind-0 name, else truncated hex
	npub:     string, // the switcher sublabel; "" if the hex didn't encode
	pic_url:  string, // kind-0 picture, "" = none
	local:    bool, // signs with a key held by this client
	external: bool, // signs through a NIP-46 remote signer
}

Profile_Ui :: struct {
	npub:            string,
	name:            string, // display name
	about:           string, // kind-0 `about`
	username:        string, // kind-0 `name` handle
	nip05:           string,
	lud16:           string,
	pic_set:         bool, // kind-0 has a picture URL
	nip65:           [dynamic]string,
	inbox:           [dynamic]string,
	nsec:            string, // revealed on demand, "" otherwise
	loaded:          bool,
	editing:         bool, // profile page shows the edit form
	disclosure_seen: bool,
	qr:              ^rl.Texture2D, // own marmot:// deep link, page-inline
}

// Where an emoji picker pick lands.
Picker_Mode :: enum {
	Message, // the composer, or a reaction when picker_target is set
	Quick_Reaction, // settings one-tap reactions
	Group_Image, // ui.gemoji, for an emoji group image (emoji_mix.odin)
}

@(private)
Folder_Edit_Page :: enum {
	Form,
	Chats,
	Rules,
	Appearance,
}

Ui_State :: struct {
	lock_requested:                        bool,
	vault_setup:                           Vault_Setup,
	gif_tab, gif_saved, gif_loaded:        bool,
	gif_hits, gif_library:                 [dynamic]Gif_Item,
	gif_job:                               ^Gif_Job,
	gif_view:                              ^Video_View,
	gif_selected:                          Gif_Item,
	gif_error:                             string,
	gif_focus:                             int,
	gif_reveal:                            bool,
	gif_focus_span:                        nendo.Vector2, // content top and height for a pending reveal
	gif_page:                              int,
	gif_more:                              bool,
	gif_filter:                            string,
	gif_due:                               f64,
	gif_hover:                             int,
	gif_hover_at:                          f64,
	stickers:                              [dynamic]Sticker_Item, // personal stickers, then installed packs' stickers
	sticker_packs:                         [dynamic]Sticker_Pack, // installed packs, from MDK in install order
	sticker_unmoved:                       [dynamic]Sticker_Pack, // library.bin packs MDK could not install yet
	sticker_account:                       string, // account whose installed list is loaded
	sticker_recent:                        [dynamic]string,
	sticker_preview:                       [dynamic]Sticker_Item,
	sticker_pack:                          Sticker_Pack,
	sticker_selected:                      Sticker_Ref,
	sticker_input:                         [dynamic]u8,
	sticker_name:                          [dynamic]u8,
	sticker_filter:                        string, // "", "recent", "personal" or a pack coordinate
	sticker_error:                         string,
	sticker_open:                          bool,
	sticker_tab:                           bool,
	sticker_loaded:                        bool,
	picking_sticker:                       bool,
	sticker_focus:                         int,
	sticker_reveal:                        bool,
	sticker_scroll_reset:                  bool,
	sticker_page:                          Sticker_Page,
	timeline_metric:                       [4]f32,
	timeline_entries:                      []Timeline_Entry, // only live from declaration to measurement
	timeline_root:                         int, // pinned row index for the same build, -1 if absent
	messages_group, messages_account:      string,
	messages_hold_media:                   bool,
	account_ref:                           string, // active account's full hex; "" when logged out
	accounts:                              [dynamic]Account_Row_Ui, // switcher rows; non-empty means signed in
	signed_out_accounts:                   [dynamic]Account_Row_Ui, // signed out, key still in the vault; offered for sign-in
	accounts_revision:                     u64,
	devices:                               Devices_State,
	activation:                            Chat_Activation,
	accounts_open:                         bool, // the Accounts switcher modal
	peer_open:                             bool, // peer-profile popup (any avatar click)
	peer_hex:                              string,
	peer_name:                             string,
	peer_pic:                              string, // kind-0 picture URL, "" = none
	peer_npub:                             string, // derived from peer_hex, "" if malformed
	profile_contact:                       Contact_Ui, // viewed profile outside the saved contacts list
	add_account_open:                      bool, // show the login pane to add another account
	scroll_pending:                        bool, // jump timeline scroll to newest after reload
	jump_unread:                           int, // live messages since leaving the bottom
	scroll_settle:                         int, // bounded passes while virtual rows acquire real heights
	selected_contact:                      int, // index into contacts, -1 = none
	name_input:                            [dynamic]u8, // profile display name draft
	about_input:                           [dynamic]u8, // profile about draft
	nip05_input:                           [dynamic]u8, // profile NIP-05 draft
	lud16_input:                           [dynamic]u8, // profile lightning-address draft
	relay_input:                           [dynamic]u8, // profile add-relay draft
	page:                                  Page,
	chats:                                 [dynamic]Chat_Row_Ui,
	chat_members:                          map[string][]string, // group id → member pubkey hex, for folder rules
	chat_folder_reads:                     Folder_Reads,
	chat_list_stale:                       bool, // drain_live owes a worker read (chat_list_request)
	notes_primary:                         string, // borrowed from notes_groups
	notes_groups:                          [dynamic]string, // verified sources, smallest group ID first
	notes_reinitialized:                   [dynamic]string, // borrowed from notes_groups
	notes_archive:                         Chat_Row_Ui, // canonical Notes when the archive pane has not been loaded
	notes_open_pending:                    bool,
	notes_incomplete:                      bool,
	notes_probes:                          map[string]Notes_Probe,
	chat_list_pending:                     bool, // a requested read has not landed; an empty rail shows it loading
	archive_members:                       map[string][]string,
	archive_folder_reads:                  Folder_Reads,
	archived:                              [dynamic]Chat_Row_Ui,
	archive_press:                         Archive_Press,
	archive_return_to_folder:              bool,
	contacts:                              [dynamic]Contact_Ui,
	contact_import:                        ^Contact_Import_Job,
	contact_tools_open:                    bool,
	picking_contacts:                      bool, // route the next picked file to contact import
	profile:                               Profile_Ui,
	profile_job:                           ^Profile_Load,
	recovery:                              Chat_Recovery,
	profile_revision:                      u64,
	profile_pending, profile_edit_wait:    bool,
	theme:                                 int, // index into theme_packs
	accent:                                int,
	selected:                              int, // index into chats, -1 = none
	rail_rows:                             [dynamic]Inbox_Row, // expanded conversations, even if unmounted
	inbox_cursor:                          string, // owned group ID of the highlighted overview row
	rail_peek:                             bool, // chat list opened by hand in a window too narrow for it; see toggle_rail
	messages:                              [dynamic]Msg_Ui, // selected chat's timeline
	reading_places:                        map[string]Reading_Place, // account and group -> message anchor
	reading_pending:                       Reading_Place, // borrowed from reading_places until restored
	stamp_day:                             i64, // local day the cached stamps were formatted on; 0 = reformat next frame
	transcript:                            ^Transcript_Job,
	folder_export_error:                   string, // borrowed from client_status
	pending:                               [dynamic]Pending_Send, // optimistic sends awaiting ack
	offline_unowned:                       [dynamic]Offline_Item,
	offline_unowned_warned:                bool,
	react_pending:                         [dynamic]Pending_React, // optimistic reactions awaiting ack
	reaction_details_id:                   string, // message ID borrowed from messages
	reaction_details_group:                string, // borrowed from messages
	reaction_return:                       Timeline_Control,
	timeline_focus:                        Timeline_Control,
	timeline_press:                        Timeline_Press,
	timeline_retry_back:                   struct {
		focus: Timeline_Control,
		y:     f32,
	},
	compose:                               [dynamic]u8,
	quick_react_target:                    Maybe(string), // owned; empty when no message was available
	quick_react_visible:                   string, // owned ID from the last presented timeline
	quick_react_layout:                    string, // borrowed ID from the current layout pass
	quick_react_target_group:              string,
	quick_react_visible_group:             string,
	quick_react_layout_group:              string,
	// One shared caret/selection/undo state, targeting whichever input
	// buffer was edited last (ed_target). ed_view temporarily wraps the
	// target [dynamic]u8 as the strings.Builder core:text/edit works on.
	ed:                                    edit.State,
	ed_view:                               strings.Builder,
	ed_target:                             rawptr,
	picker_return:                         int, // composer caret to insert at when the picker closes
	editing:                               string, // message id being edited, "" = composing new
	editing_group:                         string,
	edit_ticket:                           int, // outstanding edit; keep the composer until its ack
	replying:                              string, // message id being replied to
	replying_group:                        string,
	reply_revision:                        u64, // changes even when the same message is selected again
	reply_hint:                            string, // preview text for the reply banner
	composer_cancelled_frame:              Maybe(u32),
	show_members:                          bool, // group info page open
	info_tab:                              Info_Tab, // which half of it
	group_files_open:                      bool,
	group_files_type:                      Group_File_Type,
	group_files_sender:                    string, // borrowed from the completed file job
	group_files_menu:                      Group_File_Menu,
	group_files_option:                    int,
	members:                               [dynamic]Member_Ui,
	member_nick:                           int, // member-row nickname editor, -1 = closed
	member_menu:                           int, // member-row "⋯" action menu, -1 = closed
	member_menu_x:                         f32, // its anchor, layout coords
	member_menu_y:                         f32,
	invite_input:                          [dynamic]u8,
	rename_input:                          [dynamic]u8,
	group_desc:                            string, // selected group's description snapshot
	group_relays:                          [dynamic]string,
	disband_option:                        Disband_Option,
	group_relays_status:                   enum {
		Loading,
		Ready,
		Failed,
	},
	staged_drafts:                         map[string][dynamic]Staged_File,
	group_retention:                       u64, // disappearing-message timer in seconds, 0 = off
	desc_input:                            [dynamic]u8, // hero description editor
	desc_editing:                          bool,
	gpic_menu_open:                        bool, // hero "Change photo" chooser row
	picking_ncpic:                         bool, // route the next picked file to the new-chat group image
	photo:                                 Photo_Preview,
	ov_open:                               bool, // Openverse image-search modal
	ov_input:                              [dynamic]u8, // its query box
	focus:                                 Focus,
	search_open:                           bool,
	ctx_open:                              bool, // message context menu
	ctx_message:                           string, // owned message ID, not its current row index
	ctx_group:                             string,
	ctx_items:                             [dynamic]nendo.Id, // current menu order, including quick reactions
	ctx_focus:                             u32, // selected menu item
	ctx_return:                            Timeline_Control,
	ctx_keyboard:                          bool,
	ctx_x:                                 f32, // panel anchor, layout coords
	ctx_y:                                 f32,
	message_details:                       Message_Details,
	hist_versions:                         [dynamic]Edit_Version,
	hist_ticket:                           int,
	hist_original:                         bool,
	hist_open:                             bool, // edit-history modal
	raw_open:                              bool, // view-raw-event modal (dev mode)
	raw_json:                              string, // its pretty-printed record JSON
	event_data:                            Event_Data_View,
	enc_open:                              bool, // encryption-details modal
	enc_epoch:                             string, // its MLS epoch, "" when the lookup failed
	fwd_open:                              bool, // destination-chat picker
	fwd_kind:                              Fwd_Kind, // what the pick sends
	fwd_msg:                               string, // stable source message ID (.Message only)
	fwd_source:                            string, // source group when the picker opened
	fwd_filter:                            [dynamic]u8, // its chat filter box
	fwd_hit_rows:                          [dynamic]Fwd_Row_Hit,
	fwd_hit_keys, fwd_pressed_key:         [dynamic]u8,
	poll_open:                             bool, // composer is in poll mode
	poll_question:                         [dynamic]u8,
	poll_inputs:                           [dynamic][dynamic]u8, // option drafts, blanks skipped
	poll_focus:                            int, // which option input has the caret (focus == .PollOpt)
	poll_multi_in, poll_reveal:            bool,
	poll_days:                             u64, // zero leaves the poll open indefinitely
	poll_ticket:                           int,
	poll_error:                            Poll_Error,
	timestamp:                             Timestamp_Editor,
	location_open:                         bool,
	location_selected:                     bool,
	location_busy:                         bool,
	location_error:                        bool,
	location_request:                      u64,
	location_pin:                          Geo_Point,
	location_account:                      string,
	location_group:                        string,
	location_thread:                       string,
	theme_edit:                            bool, // theme-editor modal
	theme_fields:                          [dynamic][dynamic]u8, // one box per THEME_FIELDS entry; empty = derive
	theme_flags:                           [dynamic]bool, // one per THEME_FLAGS entry
	theme_backdrop:                        string, // picked scene name, "" = none
	theme_edit_idx:                        int, // which box has the caret (focus == .ThemeSeed)
	theme_slot:                            int, // the live working pack in theme_packs
	theme_prev:                            int, // theme to restore if the edit is cancelled
	theme_last:                            string, // last previewed toml, so a still frame reparses nothing
	theme_base:                            string, // toml as the editor opened, so Cancel knows if anything changed
	thread_stack:                          [dynamic]Thread_Root, // last = current root
	thread_placement:                      Thread_Placement,
	thread_placement_revision:             u64,
	gs_open:                               bool, // global cross-chat search modal
	gs_input:                              [dynamic]u8, // its query box
	gs_hits:                               [dynamic]Gs_Hit, // its result cards
	gs_result:                             int, // keyboard row + 1; zero leaves Enter on the first row
	gs_layout:                             Gs_Layout,
	gs_chats:                              [dynamic]Chat_Row_Ui, // all local chats, including archives
	gs_senders:                            [dynamic]string, // public keys seen across local chats
	gs_filters_open:                       bool,
	gs_flash_id:                           string,
	gs_flash_group:                        string,
	gs_flash_until:                        f64,
	gs_account:                            string, // request and catalog owner
	gs_catalog_revision:                   Maybe(u64), // nil until the catalog for gs_account has loaded
	gs_group, gs_sender:                   string, // stable group id and validated sender hex
	gs_sender_explicit:                    bool, // chosen from the picker or entered as a public key
	gs_sender_match:                       Gs_Sender_Match,
	gs_sender_input, gs_since, gs_until:   [dynamic]u8,
	gs_attachment:                         u32, // 0 any, 1 image, 2 video, 3 audio, 4 file, 5 attachment
	gs_more, gs_loading, gs_append:        bool,
	gs_error:                              string,
	gs_cursor_at:                          u64,
	gs_cursor_id:                          string,
	gs_cursor_group:                       string,
	gs_picker:                             u32, // 0 closed, 1 chats, 2 known senders, 3 attachments
	gs_resume, gs_jump_pending:            bool,
	exhausted_pin:                         Message_Pin, // borrows IDs from prefs until unpin
	jump_id:                               string, // message id to center after next layout
	jump_group:                            string,
	tl_has_more:                           bool, // last timeline page had older messages beyond the limit
	tl_has_after:                          bool,
	timeline_loading, timeline_paging:     bool,
	timeline_error:                        string,
	settings_dirty:                        bool, // snapshot after presenting a chat switch
	settings_job:                          ^Settings_Work,
	settings_pending:                      []u8, // newest snapshot, behind the in-flight write
	unread_mark_id:                        string, // NEW MESSAGES divider anchor, snapshotted at select
	// time (mark-as-read clears the row's first_unread)
	slash:                                 Slash_Menu,
	mention_active:                        bool, // composer @-autocomplete popover
	mention_at_b:                          int, // byte offset of the active "@"
	mention_sel:                           int, // selected candidate row
	mention_cands:                         [dynamic]int, // candidate indices into members
	mention_dismissed:                     int, // "@" offset Escaped away, -1 = none
	shortcode_active:                      bool, // composer :shortcode: emoji popover
	shortcode_at_b:                        int, // byte offset of the active ":"
	shortcode_sel:                         int, // selected candidate row
	shortcode_cands:                       [dynamic]Shortcode_Cand,
	shortcode_dismissed:                   int, // ":" offset Escaped away, -1 = none
	mi_open:                               bool, // mentions inbox dropdown
	chat_head_menu:                        bool, // phone conversation header's overflow menu
	mi_account:                            string, // account owning the displayed mentions
	mi_hits:                               [dynamic]Mention_Hit, // its cards, newest first
	picker_open:                           bool, // emoji picker
	picker_target:                         string, // message id to react to; "" = insert in composer
	picker_target_group:                   string, // borrowed from messages
	picker_x:                              f32, // panel anchor, layout coords
	picker_y:                              f32,
	picker_filter:                         [dynamic]u8,
	picker_group:                          Emoji_Group,
	picker_pack:                           int, // one-based in picker_emoji_packs
	picker_pack_revision:                  u64,
	picker_selection:                      nendo.Id, // null leaves the keyboard in search
	picker_columns:                        int, // measured in the hit-tested layout
	picker_query_id:                       u32,
	picker_browse_scroll:                  nendo.Vector2,
	picker_custom_revision:                u64,
	picker_hit_revision:                   u64, // catalog revision of the hit-tested frame
	picker_pressed_category:               nendo.Id,
	picker_press_revision:                 u64,
	picker_batched_category:               nendo.Id,
	picker_reveal:                         bool,
	picker_used:                           [dynamic]string, // recents commit on close, never move under a finger
	sidebar_filter:                        [dynamic]u8, // rail chat filter
	filter_hits:                           [dynamic]bool, // per-chat body match for sidebar_filter
	filter_previews:                       [dynamic]string, // matching message snippet, aligned with filter_hits
	staged:                                [dynamic]Staged_File, // picked attachments, not yet sent
	my_pic_url:                            string, // own kind-0 picture, "" = none
	nicknames:                             map[string]string, // account hex → local nickname (settings.json)
	drafts:                                map[string]string, // group id → unsent composer text (settings.json)
	blocked:                               map[string]bool, // account hex → locally blocked (settings.json)
	blocked_open:                          map[string]bool, // first message id of a blocked run revealed in this chat visit
	hidden:                                map[string]bool, // message id → "Delete for me" hide (hidden.json)
	nick_input:                            [dynamic]u8, // group member nickname editor
	contact_nick_owner, contact_nick_peer: string,
	contact_nick_input:                    [dynamic]u8,
	contact_nick_press:                    struct {
		action, frame: u32,
	},
	contact_nick_hits:                     struct {
		down, up:   u32,
		over_press: bool,
	},
	contact_edit:                          Contact_Edit,
	qr_open:                               bool, // contact QR modal
	qr_tex:                                ^rl.Texture2D,
	qr_npub:                               string,
	chat_folder:                           string, // selected filter, borrowed from prefs.folders
	row_menu:                              int, // right-clicked rail chat index, -1 = closed
	row_mute_menu:                         bool,
	row_menu_x:                            f32, // its panel anchor, layout coords
	row_menu_y:                            f32,
	folder_open:                           bool,
	folder_inline:                         bool, // opened inline on the Folders settings page
	folder_gid:                            string, // the chat it assigns, snapshotted at open
	folder_input:                          [dynamic]u8, // its create/rename name box
	folder_rename:                         int, // folder index being renamed, -1 = creating
	folder_mode:                           Folder_Mode,
	folder_icon:                           int,
	folder_sort:                           Folder_Sort,
	folder_search:                         [dynamic]u8,
	folder_color_input:                    [dynamic]u8,
	folder_description:                    [dynamic]u8,
	folder_include_search:                 [dynamic]u8,
	folder_include_changes:                map[string]bool,
	folder_edit_page:                      Folder_Edit_Page,
	folder_edit_reveal:                    nendo.Id,
	folder_rules:                          [dynamic]Folder_Rule_Draft, // the editor's rule rows, reserved to FOLDER_RULES_CAP
	folder_rule_focus:                     int, // which rule box has the caret (focus == .FolderRule)
	folder_rule_menu:                      int, // rule row whose type menu is open, -1 = none
	folder_rule_next_id:                   u32,
	folder_match:                          Folder_Match, // the editor's all/any toggle
	board_drag:                            Board_Drag, // folder held on the Folders page
	folder_menu_open:                      bool,
	folder_menu_name:                      string, // "" opens the Chats menu
	folder_menu_x, folder_menu_y:          f32,
	search_input:                          [dynamic]u8,
	settings_section:                      Settings_Section,
	settings_return_page:                  Maybe(Page),
	settings_return_focus:                 Focus,
	settings_search:                       [dynamic]u8,
	settings_result:                       int, // selected search result plus one
	settings_search_return:                Maybe(Settings_Section), // Back from this section returns to results
	settings_gallery:                      bool,
	settings_profile_return:               bool,
	settings_anchor:                       string, // borrowed control ID for a task link
	settings_target_focus:                 string, // focus after an anchor is laid out
	settings_scroll_pending:               bool,
	composer_settings_from_chat:           bool,
	composer_editor:                       Composer_Editor,
	agent_connector:                       int, // 0 = connector list; 1..5 = prompt review
	prefs:                                 Prefs, // settings-page knobs (settings.odin)
	tts:                                   Tts_State,
	stt:                                   Stt_State,
	speech:                                Tts_Transport,
	translation:                           Translation_State,
	lang_open:                             bool, // interface-language modal
	shortcuts_open:                        bool, // keyboard-shortcuts modal
	theme_tone:                            Theme_Tone, // gallery browsing filter, never a committed theme
	theme_preview_active:                  bool,
	theme_preview:                         int,
	theme_candidate:                       int,
	theme_candidate_since:                 f64,
	picking_emoji:                         bool, // route the next picked file to custom emoji
	picking_backup:                        bool, // route the next picked file to the backup import
	backup_mode:                           Backup_Mode, // "" = closed; else the password modal
	backup_job:                            ^Backup_Work,
	backup_pw:                             [dynamic]u8, // its password box (masked)
	backup_pw_required:                    bool, // rejected an empty password in the modal
	backup_blob:                           []u8, // the picked .wnbk awaiting its password
	vault_pw_open:                         bool, // change-vault-password modal
	vault_pw:                              [Vault_Pw_Field][dynamic]u8, // its three boxes (masked)
	vault_pw_focus:                        Vault_Pw_Field, // which of them takes the typing
	vault_pw_err:                          string, // in-modal failure line, "" = none
	vault_pw_check:                        Password_Check,
	cache_bytes:                           i64, // media-cache size, from cache_scan
	cache_scanned:                         bool,
	emoji_staged:                          string, // picked emoji file awaiting its shortcode
	emoji_name:                            [dynamic]u8, // its shortcode box
	emoji_save:                            ^Emoji_Save_Job,
	emoji_sets:                            [dynamic]Nostr_Emoji_Set,
	emoji_sets_query:                      [dynamic]u8,
	emoji_sets_job:                        ^Emoji_Set_Job,
	emoji_sets_cover:                      ^Emoji_Set_Job,
	emoji_sets_contacts:                   map[string]bool,
	emoji_sets_order:                      [dynamic]int,
	emoji_sets_page:                       int,
	emoji_sets_selected:                   int,
	emoji_sets_open:                       bool,
	emoji_sets_error:                      string,
	emoji_sets_notice:                     string,
	picker_mode:                           Picker_Mode,
	gemoji:                                [dynamic]string, // emoji picked for a group image, tap order
	gemoji_pic:                            Pic_Draft, // their current render
	gemoji_dest:                           Gemoji_Dest,
	kp_input:                              [dynamic]u8, // KP-inspector pubkey box
	inbox_input:                           [dynamic]u8, // settings inbox-relay box
	fetch_input:                           [dynamic]u8, // settings event-fetch-relay box
	client_input:                          [dynamic]u8, // settings event web-client box, mirrors prefs.event_client
	socks5_input:                          [dynamic]u8, // proxy form draft; owns its bytes
	socks5_username:                       [dynamic]u8,
	socks5_password:                       [dynamic]u8,
	socks5_enabled:                        bool,
	socks5_auth:                           bool,
	socks5_initialized:                    bool,
	socks5_saved:                          bool,
	socks5_save_error:                     bool,
	socks5_load_error:                     bool,
	socks5_job:                            ^Socks5_Work,
	socks5_login_open:                     bool,
	gm_input:                              [dynamic]u8, // settings GM-message box, mirrors prefs.gm_text
	health:                                marmot.Relay_Health, // relay-pool counters (network.odin)
	health_ok:                             bool, // a relay_health call has succeeded
	export_open:                           bool, // export-ncryptsec modal
	export_pw:                             [dynamic]u8, // its password box (masked)
	export_pw_required:                    bool, // rejected an empty password in the modal
	export_result:                         string, // "" = password step, else the ncryptsec
	kp_list:                               [dynamic]Kp_Row, // the account's MLS key packages
	kp_fetched:                            bool, // read from marmot at least once
	kp_own_json:                           string, // kp_list serialized, the inspector's raw plate
	kp_peer:                               [dynamic]Kp_Row, // KP-inspector result for another pubkey
	kp_peer_owner:                         string, // that pubkey in hex, "" = nothing inspected
	kp_peer_json:                          string, // kp_peer serialized
	keys_nsec:                             string, // revealed nsec; wiped when the page closes
	keys_nsec_show:                        bool, // its unmask toggle
	keys_npub_show:                        bool,
	keys_confirm:                          string, // armed danger button id ("" = none)
	audit_enabled:                         bool, // marmot audit_log_settings.enabled
	telemetry_enabled:                     bool, // marmot diagnostics_settings.decision == .Granted
	audit_files:                           [dynamic]Audit_File, // audit-*.jsonl on disk
	audit_scanned:                         bool,
	debug_tab:                             int, // 0 = state, 1 = raw events, 2 = key packages
	debug_text:                            string, // timing names spaced for wrapping; Copy keeps the original JSON
	debug_json:                            string, // composed snapshot shown on the Debug page
	new_chat_open:                         bool,
	nc_page:                               Nc_Page,
	nc_search:                             [dynamic]u8,
	nc_contacts:                           [dynamic]Contact_Ui,
	nc_contact_sel:                        int,
	nc_member:                             [dynamic]u8, // member search or pasted keys
	nc_members:                            [dynamic]Nc_Member,
	nc_remove_focus:                       int,
	nip05_ticket:                          int,
	nc_name:                               [dynamic]u8,
	nc_description:                        [dynamic]u8,
	nc_retention:                          u64,
	nc_retention_focus:                    int,
	nc_created:                            Nc_Created, // creation succeeded; only opening needs a retry
	nc_pic:                                Pic_Draft, // group image staged for Create
	people:                                People_Search, // directory hits for the new-chat fields
	client_status:                         string, // written only through set_status
	client_status_kind:                    Status_Kind,
	profile_pic_notice:                    string,
	profile_pic_notice_kind:               Status_Kind,
	status_reveal:                         string, // folder the next Info toast offers to open; owned
	// ── Shell chrome (shell.odin, palette.odin, confirm.odin,
	// linkguard.odin) ────────────────────────────────────────────────
	banner:                                string, // status/error strip over the status bar; "" = none
	banner_kind:                           Status_Kind, // .Error tints it danger
	send_failure_at:                       f64,
	banner_screen:                         Banner_Screen,
	banner_seen:                           string, // client_status already routed to the banner
	toast:                                 string, // transient confirmation ("Copied")
	toast_until:                           f64, // rl.GetTime() deadline; 0 = no toast
	toast_busy:                            bool, // the toast describes work under way: indeterminate bar, no timeout
	toast_reveal:                          string, // folder behind the toast's "Show in folder"; owned, "" = none
	toast_archive:                         Toast_Archive, // account and chat behind the Undo button
	undo_actions:                          [dynamic]Undo_Action,
	undo_serial, undo_press:               u32,
	pal_open:                              bool, // command palette (Ctrl+P)
	pal_source_focus:                      Focus,
	pal_input:                             [dynamic]u8,
	pal_sel:                               int, // highlighted row in pal_hits
	pal_recent:                            [dynamic; 5]Cmd, // newest first
	pal_hits:                              [dynamic]int, // indices into COMMANDS
	confirm:                               Confirm, // pending destructive action; .kind None = closed
	link_open:                             bool, // external-link guard modal
	link_url:                              string, // the URL it asks about
	link_confirm_site:                     string, // required confirmation, with the host to display
	link_trust:                            bool, // its "always open this site" checkbox
	// Message-body selection (bodysel.odin), scoped to one text block.
	sel_on:                                bool,
	sel_block:                             u32, // body_text id base of the block being selected
	sel_a:                                 int, // anchor byte offset inside that block
	sel_b:                                 int, // drag head
	sel_unit:                              Selection_Unit,
	sel_wa:                                int, // anchor word/sentence bounds for drag selection
	sel_wb:                                int,
	sel_copy:                              string, // the selected text, refreshed as the drag moves
	// Message effects (effects.odin): the composer's armed burst.
	fx_open:                               bool, // effect picker popover
	compose_more:                          bool, // composer tools not pinned to the toolbar
	fx_armed:                              int, // catalog id armed for the next send; 0 = none
	login_scan_consent:                    struct {
		consent_pressed: bool,
		consent_rect:    nendo.Rect,
	},
	login_scan:                            ^Login_Scan,
	login_input:                           [dynamic]u8, // sign-in form input, or a fresh key's name
	login_method:                          Login_Method,
	login_uri:                             string,
	login_qr:                              ^rl.Texture2D,
	login_error:                           string,
}

// Relays a new account starts with. WN_RELAYS can replace both boot lists.
DEFAULT_RELAYS := []cstring{"wss://relay.eu.whitenoise.chat", "wss://relay.us.whitenoise.chat"}

// Imported and remote identities use these when discovery cannot find their lists.
@(private)
ONBOARDING_RELAYS := []cstring {
	"wss://relay.eu.whitenoise.chat",
	"wss://relay.us.whitenoise.chat",
	"wss://relay.ditto.pub",
	"wss://relay.cyberguy.fyi",
}

// Live-update plumbing: a worker thread blocks on the chat-list
// subscription (a chat's row also changes when it gets a message, so
// one stream signals both the rail and the open timeline) and marks
// what changed; the frame loop drains the flags and re-snapshots.
