// Entry point: boots the marmot-c runtime, opens the window, and runs
// the nendo layout/render loop.
//
// renderer.odin started as a raylib renderer and now
// draws through sdlrl, the SDL3 shim that kept raylib's call shapes.
//
// Usage: app [home-dir]   (default: $XDG_DATA_HOME/whitenoise)
// Env: WN_SHOT=1 writes wn-odin-shot.png in the working directory, then exits.
//      WN_VAULT_PW unlocks (or creates) the vault without the gate.
//      WN_TEST_PREVIEW=<path> opens the preview modal on a local file.
//      WN_TEST_NES=<file.nes> runs a cartridge in the NES player.
//
// Secrets: everything sealed goes through $home/vault.db (vault.odin),
// unlocked by vault_gate before the runtime boots. Marmot's own account
// signing keys ride the same file through the marmot-c secret-store
// vtable (vault_gate.odin), so nothing lands in an OS keychain.
package main

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:text/edit"
import "core:time"

_ :: libc
_ :: posix

import "nendo"
import rl "sdlrl"

import marmot "../marmot"


@(private)
layout_overflow: bool

// Nonzero after window setup; zoom changes can then refresh live resources.
@(private)
app_started: f64

@(private)
init_layout :: proc(memory: ^[]u8, count: i32, dimensions: nendo.Dimensions) {
	nendo.set_context(nil)
	delete(memory^)
	nendo.set_max_element_count(count)
	memory^ = make([]u8, int(nendo.min_memory_size()))
	nendo.init(memory^, dimensions, {handler = error_handler})
	nendo.set_measure_text(measure_text, nil)
	layout_overflow = false
}

FONT_BODY :: 0
FONT_TITLE :: 1
FONT_MONO :: 2
FONT_ICON :: 3
@(private)
FONT_ITALIC :: 4
@(private)
FONT_BOLD_ITALIC :: 5

// Nerd Font (Font Awesome range) codepoints for the nav and chrome.
ICON_CHATS :: "\uf075"
ICON_PEOPLE :: "\uf0c0"
ICON_ARCHIVE :: "\uf187"
ICON_SETTINGS :: "\uf013"
ICON_PROFILE :: "\uf007"
ICON_SEARCH :: "\uf002"
ICON_CHECK :: "\uf00c"
ICON_CLIP :: "\uf0c6"
ICON_LOCK :: "\uf023"
ICON_BELL :: "\uf0f3"
ICON_SMILE :: "\uf118"
ICON_MIC :: "\uf130"
ICON_REPLY :: "\uf112"
ICON_FORWARD :: "\uf064"
ICON_COPY :: "\uf0c5"
ICON_TRASH :: "\uf014"
ICON_PENCIL :: "\uf040"
ICON_BAN :: "\uf05e"
ICON_CODE :: "\uf121"
ICON_CLOSE :: "\uf00d"
ICON_DOWN :: "\uf063"
ICON_RIGHT :: "\uf061"
ICON_QUESTION :: "\uf059"
ICON_INFO :: "\uf05a"
ICON_GLOBE :: "\uf0ac"
ICON_KEY :: "\uf084"
ICON_BRUSH :: "\uf1fc"
ICON_BUG :: "\uf188"
ICON_DOWNLOAD :: "\uf019"
ICON_PIN :: "\uf08d"
ICON_LOCATION :: "\uf041"
ICON_BELL_OFF :: "\uf1f6"
ICON_ENVELOPE :: "\uf0e0"
ICON_ENVELOPE_OPEN :: "\uf2b6"
ICON_FOLDER :: "\uf07b"
ICON_STAR :: "\uf005"
ICON_POLL :: "\uf080" // bar chart, the create-poll chip
ICON_COMMENTS :: "\uf086" // stacked bubbles, thread affordances

// Nerd Font private-use codepoints (ICON_CODEPOINTS below), so there is
// no system fallback: without one of these the icons render as blanks,
// which is why a packaged build bundles the font.
ICON_CANDIDATES := []cstring {
	"/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf",
	"/usr/share/fonts/truetype/nerd-fonts/JetBrainsMonoNerdFont-Regular.ttf",
	"/usr/share/fonts/jetbrains-mono-nerd/JetBrainsMonoNerdFont-Regular.ttf",
}
ICON_CODEPOINTS := []rune {
	0xF075,
	0xF0C0,
	0xF187,
	0xF013,
	0xF007,
	0xF002,
	0xF00C,
	0xF0C6,
	0xF023,
	0xF0F3,
	0xF118,
	0xF130,
	0xF112,
	0xF064,
	0xF0C5,
	0xF014,
	0xF040,
	0xF05E,
	0xF121,
	0xF00D,
	0xF005,
	0xF041,
}

// Seed for the picker's recents on a fresh settings file.
QUICK_REACT := [6]string{"👍", "❤️", "😂", "😮", "😢", "🙏"}

@(private)
timeline_draw_offset: f32

@(private = "file")
shell_overlay_open :: proc(ui: ^Ui_State) -> bool {
	return(
		ui.confirm.kind != .None ||
		ui.link_open ||
		ui.sticker_open ||
		ui.pal_open ||
		ui.accounts_open ||
		ui.gs_open ||
		ui.peer_open ||
		(ui.folder_open && !ui.folder_inline) ||
		ui.devices.panel != .None ||
		ui.event_data.id != "" ||
		ui.message_details.id != "" ||
		ui.reaction_details_id != "" \
	)
}

@(private = "file")
shell_child_open :: proc(ui: ^Ui_State) -> bool {
	return modal_open(ui) || ui.picker_open || ui.folder_menu_open
}

@(private)
composer_owns_enter :: proc(ui: ^Ui_State) -> bool {
	return(
		ui.page == .Chats &&
		ui.selected >= 0 &&
		ui.focus == .Compose &&
		!ui.show_members &&
		!ui.search_open &&
		!ui.poll_open &&
		!ui.timestamp.open &&
		!ui.new_chat_open &&
		!ui.add_account_open &&
		!ui.ctx_open &&
		!ui.mi_open &&
		!ui.group_files_open &&
		!voice_active() &&
		!shell_child_open(ui) \
	)
}

@(private)
shell_back_keys_open :: proc(ui: ^Ui_State) -> bool {
	return ui.new_chat_open || ui.row_menu >= 0
}

@(private)
handle_shell_back :: proc(ui: ^Ui_State, captured, keys_captured: bool) -> bool {
	if captured {return false}
	if !clicked("PhoneBack") {
		// The foreground handlers get Escape before the chat can go back.
		if keys_captured ||
		   !rl.IsKeyPressed(.ESCAPE) ||
		   ui.page != .Chats ||
		   ui.selected < 0 ||
		   ui.add_account_open ||
		   shell_back_keys_open(ui) ||
		   shell_child_open(ui) ||
		   ui.timeline_focus.id.id != 0 ||
		   ui.mi_open ||
		   ui.chat_head_menu ||
		   ui.compose_more ||
		   ui.fx_open ||
		   ui.poll_open ||
		   ui.timestamp.open ||
		   ui.mention_active ||
		   ui.shortcode_active ||
		   slash_open(ui) ||
		   ui.show_members ||
		   ui.group_files_open ||
		   ui.search_open ||
		   voice_active() ||
		   (ui.stt.file != nil && ui.stt.message == "") ||
		   ui.focus != .Compose ||
		   len(rl.Preedit()) != 0 ||
		   rl.HasTypedText(' ') ||
		   ui.editing != "" ||
		   ui.replying != "" {return false}
		if len(ui.thread_stack) == 0 &&
		   !composer_reinitialized(ui) &&
		   (len(ui.compose) > 0 || len(ui.staged) > 0) {return false}
	}
	phone_back_action(ui)
	return true
}

@(private)
handle_shell_foreground :: proc(ui: ^Ui_State, client: ^marmot.Client, captured: bool) -> bool {
	blocked := captured || shell_child_open(ui)
	undo_id: nendo.Id
	archive := nendo.id("ToastUndo", ui.toast_archive.serial)
	if !blocked {
		for a in ui.undo_actions {
			if a.running || a.account != ui.account_ref {continue}
			id := undo_button_id(a)
			if nendo.pointer_over(id) {undo_id = id; break}
		}
		if undo_id.id == 0 && toast_undo_active(ui) && nendo.pointer_over(archive) {
			undo_id = archive
		}
	}
	if mouse_pressed() {
		ui.undo_press = undo_id.id
		if undo_id.id != 0 && rl.IsMouseButtonPressed(.LEFT) && rl.IsMouseButtonReleased(.LEFT) {
			point, stationary := rl.GetCoalescedLeftClick()
			if !stationary || nendo.pointer().position != transmute(nendo.Vector2)point / UI_ZOOM {
				ui.undo_press = 0
			}
		}
	}
	if !mouse_released() {return mouse_pressed() && ui.undo_press != 0}
	pressed := ui.undo_press
	ui.undo_press = 0
	if blocked {return false}
	if undo_id.id != 0 {
		if pressed == undo_id.id {
			if undo_id == archive {
				if start_archive_job(
					ui,
					client,
					ui.toast_archive.group,
					.Undo_Archive,
				) {ui.toast_until = 0}
			} else {
				undo_cancel(ui, undo_id)
			}
		}
		return true
	}
	if ui.toast_reveal != "" && nendo.pointer_over(nendo.id("ToastReveal")) {
		open_external(ui.toast_reveal)
		toast(ui, tr("Opening in your file manager"))
		return true
	}
	// The toast floats above Settings. The other actions must hit its sheet.
	if settings_modal(ui) && !nendo.pointer_over(nendo.id("SettingsRoot")) {return false}
	if nendo.pointer_over(nendo.id("SttCancel")) {
		stt_stop(ui)
		return true
	}
	return update_handle()
}

build_layout :: proc(ui: ^Ui_State, frame_time: f32) -> []nendo.Render_Command {
	if ui.folder_open &&
	   ui.folder_inline &&
	   (ui.page != .Settings || ui.settings_section != .Folders) {
		folder_editor_reset_members(ui)
		ui.folder_open = false
	}
	anchored_media := ui.picker_open && picker_media(ui) && single_pane()
	anchor_id := nendo.id("ComposeBox")
	anchor: nendo.Element_Data
	if anchored_media {anchor = nendo.element(anchor_id)}
	commands := build_layout_pass(ui, frame_time)
	if layout_overflow {return commands}
	reflow := false
	if ui.page == .Chats {
		// The inbox needs the rail's full height before clamping its outer clip.
		rail := nendo.scroll(nendo.id("RailContent"))
		if rail.found && nendo.element(nendo.id("ChatList")).found {
			bottom := -max(0, rail.content.height - rail.viewport.height)
			if rail.clip.offset.y < bottom {
				rail.position.y = clamp(rail.position.y, bottom, 0)
				reflow = true
			}
		}
	}
	if anchored_media && anchor != nendo.element(anchor_id) {
		commands = build_layout_pass(ui, 0)
		if layout_overflow {return commands}
		reflow = false
	}
	sticker_scroll := sticker_resolve_scroll(ui)
	gif_scroll := gif_resolve_scroll(ui)
	if ui.picker_open && !picker_media(ui) {
		for name in ([2]string{"PkRecentRow", "PkCustomRow"}) {
			if view := nendo.scroll(nendo.id(name));
			   view.found && view.clip.offset.x != view.position.x {
				reflow = true
				break
			}
		}
	}
	return sticker_scroll || gif_scroll || reflow ? build_layout_pass(ui, 0) : commands
}

// The Timeline's pin to its newest row, carried from one layout to the next.
@(private = "file")
Timeline_Pin :: struct {
	container: [2]f32, // viewport size at the last layout
	at_bottom: bool,
	restore:   bool, // put offset back after the layout arena was regrown
	offset:    f32,
}

// One layout of the frame: build, then settle the scroll positions that
// depend on laid-out sizes. Runs once per frame, and again after the input
// handlers on a frame they could have changed.
@(private = "file")
layout_frame :: proc(ui: ^Ui_State, pin: ^Timeline_Pin, dt: f32) -> []nendo.Render_Command {
	build_start := time.tick_now()
	defer local_timing_end(.frame_layout, build_start)
	defer nendo.refresh_pointer_hits()
	if !pin.restore {
		if data := nendo.scroll(nendo.id("Timeline")); data.found {
			pin.offset = data.position.y
		}
	}
	render_commands := build_layout(ui, dt)
	if !layout_overflow {
		rebuild := settings_resolve_scroll(ui)
		rebuild = folder_editor_resolve_scroll(ui) || rebuild
		rebuild = folder_board_reveal_created(ui) || rebuild
		if rebuild || composer_reveal_inspector(ui) {render_commands = build_layout(ui, 0)}
	}
	if pin.restore && !layout_overflow {
		if data := nendo.scroll(nendo.id("Timeline")); data.found {
			data.position.y = pin.offset
			render_commands = build_layout(ui, dt)
		}
		pin.restore = false
	}

	// A relayout (window resize, rail drag, the rewrap they cause)
	// moves the bottom out from under a bottom-pinned view. Re-pin
	// and lay out AGAIN in the same frame: rendering first and
	// correcting next frame shows one wrong-scroll frame per size
	// step, which a continuous resize turns into a visible bounce.
	// A view the user scrolled away from is left alone. Container
	// size is the relayout tell; a new message only grows the
	// content, so the arrival glide below keeps its motion. The
	// second build is safe: per-frame anim steps are idempotent.
	if data := nendo.scroll(nendo.id("Timeline")); data.found && !layout_overflow {
		overflow := max(data.content.height - data.viewport.height, 0)
		container := [2]f32{data.viewport.width, data.viewport.height}
		if container != pin.container && pin.at_bottom {
			data.position.y = -overflow
			scroll_jumped = true
			render_commands = build_layout(ui, dt)
			data = nendo.scroll(nendo.id("Timeline"))
			overflow = max(data.content.height - data.viewport.height, 0)
			data.position.y = -overflow
			// The rebuild can itself move the container a hair (chrome
			// that measures against the previous layout). Store the
			// post-rebuild size, or the next frame sees "changed"
			// again and the pin oscillates between the two layouts.
			container = {data.viewport.width, data.viewport.height}
		}
		pin.container = container
		pin.at_bottom = data.position.y <= -overflow + 1
	}
	if layout_overflow {return render_commands}

	// Jump to the newest message AFTER layout, so the content
	// height includes rows appended this frame (an optimistic
	// pending row would otherwise sit below the scroll fold for
	// the whole send).
	// Center a global-search hit: the correction is relative to this
	// frame's laid-out row box, so the current offset doesn't matter.
	// A remounted timeline can rewrap after its first measurement.
	// Settle its anchor before drawing, without rebuilding steady frames.
	for _ in 0 ..< 2 {
		timeline_scroll_apply(ui)
		data := nendo.scroll(nendo.id("Timeline"))
		if !data.found || abs(data.position.y - timeline_draw_offset) <= 0.01 {break}
		render_commands = build_layout(ui, 0)
	}
	return render_commands
}

// A failed layout contains only nendo's error screen. Grow its arena and
// retry next frame, before rendering or handling message clicks.
@(private = "file")
regrow_layout :: proc(memory: ^[]u8, pin: ^Timeline_Pin) {
	init_layout(
		memory,
		nendo.max_element_count() * 2,
		{f32(rl.GetScreenWidth()) / UI_ZOOM, f32(rl.GetScreenHeight()) / UI_ZOOM},
	)
	pin.restore = true
}

// Hover targets the build binds while it lays out. Cleared before each
// build, so a hover from an element that is gone cannot fire.
@(private = "file")
reset_build_hovers :: proc() {
	orbit_hover = nil
	geo_hover, geo_action = "", .None
	link_hover, link_hover_policy = "", {}
	md_code_hover = ""
	nev_more_hover = ""
	nev_retry_hover = ""
	nev_hint_hover = ""
	nev_data_hover = ""
	oota_hover = {}
	clear(&sel_lines)
	video_hover = nil
	video_full_hover = {}
	stt_hover = {}
	att_hover = {}
	arc_hover = {}
	arc_more_hover = nil
	tor_open_hover = nil
	tor_hash_hover = nil
	tor_magnet_hover = nil
	nes_hover = {}
	img_hover = {}
	img_link_hover = ""
	img_link_cells = nil
	model_hover = {}
	code_hover = {}
	pdf_flip_hover = nil
	pdf_full_hover = {}
	img_retry_hover = ""
	media_retry_hover = false
	reply_jump_hover, reply_jump_group = "", ""
	mention_hover = ""
	profile_card_hover = ""
	reaction_peek_hover = {}
	clear(&drag_targets)
	clear(&gcode_bars)
	clear(&video_bars)
	clear(&anim_bars)
}

// The WN_SHOT capture plan: one shot at `frame`, or one per frame of a burst.
@(private = "file")
Shot_Plan :: struct {
	on:                        bool,
	frame, burst_lo, burst_hi: int,
}

// Startup and foreground timings that end on the next presented frame.
@(private = "file")
Present_Marks :: struct {
	startup_ready, ready_started, foreground_started: time.Tick,
}

// Clear the whole render target after overlays, before readback or presentation.
// Keep the normal layout and worker loop running while the window is covered.
@(private)
cover_unfocused_window :: proc(ui: ^Ui_State, focused: bool) {
	if ui.prefs.hide_when_unfocused && !focused {rl.ClearFrame()}
}

// Draws and presents a laid-out frame. A window the compositor isn't
// showing would block the present until it shows again, stalling every
// drain on this thread, so it is skipped and the idle wait paces the loop.
// done reports a finished WN_SHOT capture.
@(private = "file")
present_frame :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	render_commands: []nendo.Render_Command,
	frame_start: time.Tick,
	frame: int,
	focused: bool,
	shots: Shot_Plan,
	marks: ^Present_Marks,
) -> (
	visible, done: bool,
) {
	visible = rl.IsWindowVisible()
	if !visible {return}
	draw_start := time.tick_now()
	timeline_drawn := !page_held
	rl.BeginDrawing(clear_bg = len(render_commands) == 0)
	rl.BeginMode2D(rl.Camera2D{zoom = UI_ZOOM})
	draw_frame(render_commands)
	video_mark_drawn(render_commands)
	rl.EndMode2D()
	local_timing_end(.frame_draw, draw_start)
	cover_unfocused_window(ui, focused)
	devctl_draw()
	// Before EndDrawing: the backbuffer is undefined after present,
	// and reading it back then crashes inside Mesa on a frame whose
	// window was just resized.
	if shots.on && shots.burst_hi == 0 && frame + 1 == shots.frame {
		rl.TakeScreenshot("wn-odin-shot.png")
		rl.EndDrawing()
		return true, true
	}
	// WN_SHOT_BURST="A-B": one shot per frame across the range, then
	// exit. One run yields a whole animation timeline.
	if shots.burst_hi > 0 && frame + 1 >= shots.burst_lo {
		if frame + 1 <= shots.burst_hi {
			rl.TakeScreenshot(fmt.ctprintf("wn-odin-burst-%04d.png", frame + 1))
		}
		if frame + 1 >= shots.burst_hi {
			rl.EndDrawing()
			return true, true
		}
	}
	present_start := time.tick_now()
	rl.EndDrawing()
	if timeline_drawn {quick_react_present(ui)}
	oota_present()
	local_timing_end(.frame_present, present_start)
	local_timing_end(.linux_frame_until_present, frame_start)
	if marks.startup_ready != {} {
		local_timing_end(.linux_startup_after_vault, marks.startup_ready)
		marks.startup_ready = {}
	}
	if marks.ready_started != {} && rl.IsWindowFocused() {
		timing_record(client, .Splash_Ready, marks.ready_started)
		marks.ready_started = {}
	}
	if marks.foreground_started != {} && focused {
		timing_record(client, .Foreground_Local_Ready, marks.foreground_started)
		marks.foreground_started = {}
	}
	timings_presented(ui, client)
	when ODIN_TEST {
		if test_presented != nil {done = test_presented(ui, render_commands, frame)}
	}
	video_dbg_draw = max(
		video_dbg_draw,
		f32(time.duration_milliseconds(time.tick_since(draw_start))),
	)
	return
}

@(private = "file")
build_layout_pass :: proc(ui: ^Ui_State, frame_time: f32) -> []nendo.Render_Command {
	if field_hits != nil {clear(&field_hits)}
	caret_id = {}
	tab_scroll_save(ui)
	inbox_mounted := false
	defer if !layout_overflow && !inbox_mounted && ui.inbox_cursor != "" {inbox_cursor_clear(ui)}
	ui.quick_react_layout, ui.quick_react_layout_group = "", ""
	ui.timeline_entries, ui.timeline_root = nil, -1
	defer {ui.timeline_entries, ui.timeline_root = nil, -1}
	timeline_draw_offset = 0
	if data := nendo.scroll(nendo.id("Timeline")); data.found {
		timeline_draw_offset = data.position.y
	}
	settings_check_count = 0 // settings_check lists this frame's switches
	if ui.ctx_open && (ui.page != .Chats || ui.selected < 0) {close_msg_menu(ui)}
	if rl.IsKeyPressed(.ESCAPE) {touch_field = {}; compose_keyboard = false}
	if mouse_pressed() {
		menu_press = {}
		composer_capture_press(ui)
		kb_focus = ""
		ui.timeline_focus = {}
		ui.timeline_retry_back = {}
	}
	nendo.begin()

	if profile := ui.devices.profiles[ui.account_ref]; profile != nil && profile.unlink_check {
		device_unlink_screen(ui)
		return nendo.end(frame_time)
	}
	page_advance(ui)

	logged_in := ui.account_ref != ""
	picker_docked := single_pane() && picker_composer(ui) && !picker_media(ui)
	picker_visible :=
		logged_in &&
		(picker_docked ? ui.picker_open : open_now(nendo.id("PickerPanel"), ui.picker_open))
	settings_float := settings_modal(ui)
	settings_full := settings_workspace_visible(ui) && !settings_float
	page := shell_page(ui)
	page_backdrop := wash_payload()
	LOGIN_MARGIN :: 12

	if nendo.box(nendo.id("Root"))(
	{
		width     = nendo.grow(),
		height    = nendo.grow(),
		direction = .Column,
		// nendo emits an element's Custom command before its own fill, so
		// a washed pack leaves the fill out and lets the gradient be the
		// page: it covers the window opaquely either way.
		color     = page_backdrop != nil ? nendo.Color{} : BG,
		custom    = page_backdrop,
	},
	) {
		// Logged out: the sign-in card alone on the canvas (no sidebar,
		// no status bar).
		if !logged_in {
			if nendo.box(nendo.id("LoginCanvas"))(
			{
				width = nendo.grow(),
				height = nendo.grow(),
				padding = {left = LOGIN_MARGIN, right = LOGIN_MARGIN},
				align = {x = .Center, y = .Center},
			},
			) {
				login_pane(ui)
			}
		} else {
			if nendo.box(nendo.id("CardsRow"))(
			{
				width = nendo.grow(),
				height = nendo.grow(),
				direction = .Row,
				clip = {y = picker_visible && picker_docked},
			},
			) {
				// Navigation and the list share one width preference. Narrow
				// windows show either this sidebar or the detail pane.
				hide_rail := settings_full || (single_pane() && phone_detail(ui))
				if !hide_rail {
					if nendo.box(nendo.id("Rail"))(
					{
						width = nendo.fixed(rail_width(ui)),
						height = nendo.grow(),
						direction = .Row,

						// Only while it is moving: a list that no longer fits slides
						// out of view instead of spilling into the conversation.
						clip = {x = rail_open(ui) > 0 && rail_open(ui) < 1},
						color = CARD,
					},
					) {
						shell_navigation(ui)
						if !rail_narrow(ui) {
							rail_content(ui, page)
							inbox_mounted = page == .Chats
						}
					}
				}

				// Keep the resize target between the connected panes.
				if !hide_rail && !single_pane() && !rail_narrow(ui) {
					gutter("RailGutter")
				}

				// On narrow windows the active page replaces the sidebar
				// until Back returns to its list.
				hide_main := single_pane() && !phone_detail(ui)
				if !hide_main {
					if nendo.box(nendo.id("MainCard"))(
					{
						// Chat and tab pushes translate rendered panes without
						// changing layout. Other views retain the vertical rise.
						width = nendo.grow(),
						height = nendo.grow(),
						direction = .Column,
						padding = {top = page_push ? 0 : u16((1 - page_t) * PAGE_SLIDE)},
						color = decor_canvas_fill(),
						border = {
							color = DIVIDER,
							width = {left = settings_full ? 0 : u16(BORDER_W)},
						},
					},
					) {
						// No rail on screen to click back to. A conversation,
						// the new-chat form and a settings sheet carry Back in
						// their own header.
						if single_pane() &&
						   !ui.new_chat_open &&
						   (ui.add_account_open || ui.page == .Contacts) &&
						   !(ui.page == .Chats && ui.selected >= 0) {
							phone_back(ui)
						}
						if ui.add_account_open {
							if nendo.box(nendo.id("Main"))(
							{
								width = nendo.grow(),
								height = nendo.grow(),
								direction = .Column,
								padding = {left = LOGIN_MARGIN, right = LOGIN_MARGIN},
								align = {x = .Center, y = .Center},
								gap = 12,
							},
							) {
								login_pane(ui)
							}
						} else if ui.new_chat_open {
							new_chat_pane(ui)
						} else {
							switch page {
							case .Chats:
								if ui.selected >= 0 {
									chat_pane(ui, ui.chats[ui.selected], ui.messages[:])
								} else if onboard_pending(ui) {
									get_started_pane(ui)
								} else {
									centered_note(
										"PickChat",
										tr("Select a chat"),
										ui.client_status_kind == .Error || ui.client_status == tr("Runtime running") ? "" : ui.client_status,
									)
								}
							case .Contacts:
								contacts_pane(ui)
							case .Archived:
								archived_pane(ui)
							case .Settings:
								settings_pane(ui)
							case .Profile:
								profile_pane(ui)
							}
						}
					}
				}
			}

			// Message banner and status bar.
			forward_progress(ui)
			if !settings_float || ui.transcript == nil || ui.transcript.folder == nil {
				export_progress(ui)
			}
			contacts_import_progress(ui)
			if picker_visible && picker_docked {
				emoji_picker(ui)
			} else {
				status_bar(ui)
				if !settings_full {phone_navigation(ui)}
			}
		}

		// Root overlays can also open over the sign-in screen.
		modal := modal_open(ui)
		capture := settings_float || modal
		if open_now(nendo.id("ModalVeil"), capture) && (!settings_full || modal) {
			modal_backdrop(
				z = settings_float ? SETTINGS_MODAL_Z : 9,
				pointer = capture ? .Capture : .Passthrough,
			)
		}
		if settings_float {
			settings_pane(ui)
			if modal {modal_backdrop("SettingsChildVeil")}
		}

		if logged_in {
			if open_now(nendo.id("PalModal"), ui.pal_open) {
				palette_modal(ui)
			}
			if open_now(nendo.id("ExportModal"), ui.export_open) {
				export_modal(ui)
			}
			// No exit animation: Cancel immediately releases its texture.
			if photo_has_modal(ui) {photo_preview_modal(ui)}
			// Closing the NES player releases its session immediately.
			if nes_player.open {
				nes_modal_draw(ui)
			}

			// Root level, not the chat pane: settings opens it too.
			if picker_visible && !picker_docked {
				emoji_picker(ui)
			}
			if open_now(nendo.id("StickerPanel"), ui.sticker_open) {sticker_panel(ui)}

			if open_now(nendo.id("RowMenu"), ui.row_menu >= 0) &&
			   row_menu_index(ui) < len(ui.chats) {
				chat_row_menu(ui)
			}
			if open_now(nendo.id("MemberMenu"), ui.member_menu >= 0) &&
			   member_menu_index(ui) < len(ui.members) {
				member_menu(ui)
			}
			if ui.folder_menu_open {
				folder_menu(ui)
			}
			if open_now(nendo.id("FolderModal"), ui.folder_open && !ui.folder_inline) {
				folder_modal(ui)
			}
			if open_now(nendo.id("PeerModal"), ui.peer_open) {
				peer_modal(ui)
			}
			if ui.page != .Settings {
				if open_now(nendo.id("ShortModal"), ui.shortcuts_open) {shortcuts_modal(ui)}
			}
			if open_now(nendo.id("GsModal"), ui.gs_open) {
				gsearch_modal(ui)
			}
			if open_now(nendo.id("EventDataModal"), ui.event_data.id != "") &&
			   ui.event_data.id != "" {
				event_data_modal(&ui.event_data)
			}
			if ui.message_details.id != "" {message_details_modal(ui)}
			if ui.reaction_details_id != "" {reaction_details_modal(ui)}
			// The reaction fan and the flights cross everything, so they are
			// declared last.
			fan_layer(ui)
			fly_layer()
		}
		if open_now(nendo.id("AccountsModal"), ui.accounts_open) {accounts_modal(ui)}
		if open_now(nendo.id("DeviceModal"), ui.devices.panel != .None) {devices_modal(ui)}
		if open_now(nendo.id("LinkModal"), ui.link_open) {link_modal(ui)}
		if open_now(nendo.id("ConfirmModal"), ui.confirm.kind != .None) {confirm_modal(ui)}
		toast_layer(ui)
	}

	commands := nendo.end(frame_time)
	if nendo.transitioning() {
		anim_moving += 1 // a layout move is still gliding; keep drawing
	}
	tab_scroll_restore(ui)
	timeline_measure(ui)
	if !settings_float {compose_scroll(ui)}
	return commands
}

// Optimistic row: the confirmed row's shape in dim colors with
// "sending…" for a stamp. A failed send goes danger and the row is a
// retry target.
// Integer from a test-hook env string, falling back when it isn't one.
parse_int_or :: proc(text: string, fallback: int) -> int {
	value, ok := strconv.parse_int(text)
	return ok ? value : fallback
}

@(private)
WN_STAGING :: #config(WN_STAGING, false)
@(private)
APP_DATA_NAME :: "whitenoise-staging" when WN_STAGING else "whitenoise"
WIN_TITLE :: "White Noise Staging" when WN_STAGING else "White Noise"

// Unread total in the window title, so a minimized window still says
// how much is waiting: "(3) White Noise". Same count the rail
// badges show. Set only when it changes, since the title is a window
// manager round trip and this runs every frame.
@(private = "file")
title_unread := -1

@(private = "file")
update_title :: proc(ui: ^Ui_State) {
	total := 0
	for chat in ui.chats {
		total += int(chat.unread)
	}
	if total == title_unread {
		return
	}
	title_unread = total

	if total == 0 {
		rl.SetWindowTitle(WIN_TITLE)
		return
	}
	rl.SetWindowTitle(
		strings.clone_to_cstring(fmt.tprintf("(%d) %s", total, WIN_TITLE), context.temp_allocator),
	)
}

when ODIN_TEST {
	@(private)
	test_boot: proc(home: string, ui: ^Ui_State) -> ^marmot.Client
	@(private)
	test_presented: proc(ui: ^Ui_State, commands: []nendo.Render_Command, frame: int) -> bool
}

main :: proc() {
	when !#config(WN_RELOAD, false) {app_main()}
}

@(private)
app_main :: proc() {
	update_hooks() // Velopack install/update hooks exit inside; must run first
	heap_limit_retention()
	// Relay sockets can close during a write. Let the runtime handle EPIPE.
	when ODIN_OS != .Windows {
		libc.signal(libc.int(posix.SIGPIPE), transmute(proc "c" (_: libc.int))libc.SIG_IGN)
	}
	configure_bundle_environment()
	startup_start := time.tick_now()
	local_timing_stopped = false
	defer local_timings_export()
	home: string
	link: string
	if len(os.args) > 1 {
		// The OS scheme handler passes the deep link as the sole
		// argument (Exec=… %u); anything else is the home-dir arg.
		if is_marmot_url(os.args[1]) {
			link = os.args[1]
		} else {
			home = os.args[1]
		}
	}
	when ODIN_OS == .Darwin {
		relaunch_home := macos_update_relaunch_home()
		if len(os.args) <= 1 {home = relaunch_home} else {delete(relaunch_home)}
	}
	if len(home) == 0 {
		data, err := os.user_data_dir(context.temp_allocator)
		if err != nil {
			fmt.eprintfln("Cannot locate the user data directory: %v", err)
			return
		}
		home = fmt.aprintf("%s/%s", data, APP_DATA_NAME)
	}
	when ODIN_OS == .OpenBSD {home = sandbox_prepare(home)}
	defer {when ODIN_OS == .OpenBSD {sandbox_stop()}}

	ui: Ui_State
	ui.selected = -1
	ui.emoji_sets_selected = -1
	ui.selected_contact = -1
	ui.mention_dismissed = -1
	ui.shortcode_dismissed = -1
	ui.member_nick = -1
	ui.member_menu = -1
	ui.row_menu = -1
	ui.folder_rename = -1
	edit.init(&ui.ed, context.allocator, context.allocator)
	// Grapheme motion/deletion is done in edit_text via prev/next_grapheme;
	// the stdlib's translate_by_grapheme is broken for wide (CJK) chars.
	ui.ed.set_clipboard = clip_set
	ui.ed.get_clipboard = clip_get
	data_home = home // before load_themes: user themes live in <home>/themes
	os.make_directory_all(home) // the vault writes here before marmot boots
	harden_perms(home)
	// Two runtimes over one sqlite store corrupt it, so a second
	// instance stops here instead of booting.
	if !instance_lock(home) {
		fmt.eprintfln("White Noise is already running on %s", home)
		return
	}
	defer instance_unlock()
	load_themes()
	defer stop_system_theme()
	load_settings(&ui, .Preferences)
	// Freeze networking configuration before starting any workers. Settings
	// edits take effect on restart, not halfway through an active request.
	if err := os.set_env("WN_SOCKS5_PROXY", ui.prefs.socks5_proxy); err != nil {
		fmt.eprintfln("Cannot configure SOCKS5 proxy: %v", err)
		return
	}
	when ODIN_OS == .Windows {
		if set_c_env(
			   "WN_SOCKS5_PROXY",
			   strings.clone_to_cstring(ui.prefs.socks5_proxy, context.temp_allocator),
		   ) !=
		   0 {
			fmt.eprintln("Cannot configure SOCKS5 proxy for network helpers")
			return
		}
	}
	append(&ui.client_input, ..transmute([]u8)ui.prefs.event_client)
	append(&ui.gm_input, ..transmute([]u8)ui.prefs.gm_text)
	for key in ([2]string{"WN_SOCKS5_USERNAME", "WN_SOCKS5_PASSWORD"}) {
		if os.set_env(key, "") != nil {return}
		when ODIN_OS == .Windows {if set_c_env(strings.clone_to_cstring(key, context.temp_allocator), "") != 0 {return}}
	}
	defer {
		for key in ([2]string{"WN_SOCKS5_USERNAME", "WN_SOCKS5_PASSWORD"}) {
			os.unset_env(key)
			when ODIN_OS == .Windows {set_c_env(strings.clone_to_cstring(key, context.temp_allocator), "")}
		}
	}
	set_locale(ui.prefs.locale)
	g_prefs = &ui.prefs
	ui.stamp_day = local_day(now_unix()) // rows loaded below are stamped today
	apply_theme(ui.theme, ui.accent)

	// Headroom over nendo's defaults (8192 elements): per-letter effect
	// runs, burst particles and the pre-wrapped body lines all spend
	// elements, and nendo treats an exceeded capacity as an error
	// callback, not a stop.
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer delete(memory)

	win_w, win_h := ui.prefs.window_w, ui.prefs.window_h
	if tw := os.get_env("WN_TEST_WINDOW", context.temp_allocator); tw != "" {
		if x := strings.index_byte(tw, 'x'); x > 0 {
			w, _ := strconv.parse_int(tw[:x])
			h, _ := strconv.parse_int(tw[x + 1:])
			win_w = i32(w)
			win_h = i32(h)
		}
	}
	window_start := time.tick_now()
	rl.InitWindow(win_w, win_h, WIN_TITLE, helper_path("wn-image"), ui.prefs.renderer)
	local_timing_end(.window_init, window_start)
	// SDL opens its display and renderer before the filesystem is locked;
	// attachment workers, the vault and Marmot only run after confinement.
	when ODIN_OS == .OpenBSD {sandbox_enter()}
	// After the window, never before: the zoom is derived from the
	// window's width, and there is no window to ask until now. The
	// vault gate runs its own frames before the main loop, so getting
	// this wrong renders the gate at a zoom of 1/360 and the app opens
	// on a black screen.
	apply_zoom(&ui)
	app_started = rl.GetTime()
	defer stop_pic_worker()
	defer stop_gimg_worker()
	defer snd_close()
	rl.SetTargetFPS(60)
	refresh_ui_scale()
	init_fonts()
	init_decor()

	load_emoji_catalog()
	emoji_set_load(ui.prefs.emoji_set)
	defer emoji_pack_unmap()
	// Before any picker or message needs them, not on first Settings visit.
	custom_emoji_scan()
	defer emoji_sources_clear()

	// Every secret lives in $home/vault.db, marmot's account keys
	// included, so the vault opens before the runtime does; closing the
	// window at the gate quits.
	local_timing_end(.linux_startup_before_vault, startup_start)
	update_start(os.get_env("WN_TEST_UPDATE_FEED", context.temp_allocator))
	defer update_stop()
	proxy_ready := true
	for first_session := true;; first_session = false {
		if !dev_resume() {break}
		if !vault_gate(&ui) {
			dev_begin_cleanup()
			if ui.lock_requested {vault_relock()} else {vault_lock()}
			rl.CloseWindow()
			return
		}
		if !dev_resume() {vault_lock(); break}
		load_session_settings(&ui)
		if first_session {
			proxy_ready = socks5_configure(&ui)
			if !proxy_ready &&
			   ui.login_error ==
				   "" {ui.login_error = strings.clone(tr("Couldn't configure the proxy. Please try again."))}
		}
		if proxy_ready {
			start_pic_worker()
			start_gimg_worker()
		}
		start_hidden := first_session && ui.prefs.start_in_tray && reload_generation == 0
		apply_tray(&ui, start_hidden ? .Hidden : .Visible)

		marks := Present_Marks {
			ready_started = time.tick_now(),
		}
		marks.startup_ready = marks.ready_started
		splash_frame(0)
		client: ^marmot.Client
		if proxy_ready {
			boot := boot_marmot
			when ODIN_TEST {
				if test_boot != nil {boot = test_boot}
			}
			client = boot(home, &ui)
		}
		splash_frame(1)
		// The boot line already showed on the splash; don't repeat it as a
		// banner over the first screen.
		ui.banner_seen = ui.client_status
		g_ui = &ui
		g_client = client
		restore_workspace(&ui, client)
		if mode := os.get_env("WN_TEST_NIP46", context.temp_allocator);
		   mode != "" && client != nil {
			ui.add_account_open = ui.account_ref != ""
			ui.login_method = mode == "bunker" ? .Bunker : .Pair
			if mode == "pair" {start_remote_auth(&ui, client, .Pair, string(DEFAULT_RELAYS[0]))}
		}
		if client != nil {
			load_offline(&ui) // restore queued sends; first flush_queued tick retries them
		}

		shot := os.get_env("WN_SHOT", context.allocator) != ""
		debug_size := os.get_env("WN_DEBUG_SIZE", context.allocator) != ""
		frame := 0

		// WN_TEST_RESIZE="WxH@N" or "WxH@N~M": resize the window at frame N,
		// stepped over M frames (a compositor drag delivers a stream of
		// sizes, not one jump), for headless checks that content tracks a
		// live resize.
		test_resize_w, test_resize_h, test_resize_frame := i32(0), i32(0), -1
		test_resize_ramp := 1
		if tr_env := os.get_env("WN_TEST_RESIZE", context.allocator); tr_env != "" {
			if x := strings.index_byte(tr_env, 'x'); x > 0 {
				if at := strings.index_byte(tr_env, '@'); at > x {
					rest := tr_env[at + 1:]
					if tilde := strings.index_byte(rest, '~'); tilde > 0 {
						m, _ := strconv.parse_int(rest[tilde + 1:])
						test_resize_ramp = max(m, 1)
						rest = rest[:tilde]
					}
					w, _ := strconv.parse_int(tr_env[:x])
					h, _ := strconv.parse_int(tr_env[x + 1:at])
					n, _ := strconv.parse_int(rest)
					test_resize_w, test_resize_h, test_resize_frame = i32(w), i32(h), n
				}
			}
		}
		test_resize_from_w, test_resize_from_h := i32(0), i32(0)

		// Automation hooks for headless runs: create an identity when none
		// exists; create a group when none exists; send a message; select
		// the first chat so the screenshot shows the timeline.
		if client != nil &&
		   len(ui.accounts) == 0 &&
		   os.get_env("WN_TEST_CREATE", context.allocator) != "" {
			do_create_identity(&ui, client)
		}
		if client != nil &&
		   ui.account_ref != "" &&
		   len(ui.chats) == 0 &&
		   os.get_env("WN_TEST_GROUP", context.allocator) != "" {
			created: ^marmot.Group_Creation_Result
			account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
			if marmot.create_group(client, account, NOTES_TITLE, nil, 0, "test group", &created) !=
			   .OK {
				set_status(
					&ui,
					fmt.aprintf("create group failed: %s", marmot.last_error()),
					.Error,
				)
			} else {
				marmot.group_creation_free(created)
				chat_list_request(&ui)
			}
		}
		// WN_TEST_SEND fires inside the frame loop (after the subscription
		// is armed) with no manual reload, so the rendered message proves
		// the live-update path.
		// Any pack by its mode name ("light", "nixie", "paravion"), so a
		// screenshot run can land on one directly.
		if tt := os.get_env("WN_TEST_THEME", context.allocator); tt != "" {
			for pack, i in theme_packs {
				if pack.mode == tt {
					ui.theme = i
					break
				}
			}
			apply_theme(ui.theme, ui.accent)
			save_settings(&ui)
		}
		test_peer_pending := false
		if path := os.get_env("WN_TEST_CONTACT_IMPORT", context.temp_allocator);
		   path != "" && client != nil && ui.account_ref != "" {
			ui.page = .Contacts
			contacts_import_start(&ui, client, path)
		}
		if client != nil && ui.account_ref != "" {
			switch os.get_env("WN_TEST_PAGE", context.allocator) {
			case "contacts":
				ui.page = .Contacts
				contacts_load(&ui, client)
			case "archived":
				ui.page = .Archived
				load_archived(client, &ui)
			case "members", "group":
				if len(ui.chats) > 0 {
					ui.selected = 0
					load_timeline(client, &ui)
					ui.show_members = true
					ui.info_tab =
						os.get_env("WN_TEST_PAGE", context.temp_allocator) == "group" ? .Settings : .Members
					load_members(client, &ui)
				}
			case "settings":
				settings_enter(&ui, client)
			case "debug", "kp":
				// Both are dev-mode only; the harness forces the flag on.
				ui.prefs.dev_mode = true
				section: Settings_Section =
					os.get_env("WN_TEST_PAGE", context.temp_allocator) == "kp" ? .KP : .Debug
				settings_open(&ui, client, section)
			case "fx":
				// Arms the first catalog effect, so WN_TEST_COMPOSE's send
				// exercises the tagged path.
				ui.fx_armed = 1
			case "about":
				settings_open(&ui, client, .Help)
			case "palette":
				pal_open_modal(&ui)
			case "advanced":
				settings_open(&ui, client, .Advanced)
			case "network":
				settings_open(&ui, client, .Connection)
			case "profile":
				ui.page = .Profile
				load_profile(client, &ui)
			case "profile-edit":
				ui.page = .Profile
				request_profile_edit(&ui, client)
			case "accounts":
				ui.accounts_open = true
			case "gsearch":
				gs_open_modal(&ui, client)
			case "peer":
				test_peer_pending = true
				if len(ui.chats) > 0 {
					ui.selected = 0
					load_timeline(client, &ui)
				}
			}
		}

		// Deep link from the OS scheme handler: open the profile once
		// booted (own account routes to the profile page, like a mention
		// click). A second running instance is not detected; the link
		// opens in this fresh instance.
		if client != nil && len(ui.account_ref) > 0 && len(link) > 0 {
			if hx := deeplink_hex(marmot_link_ref(link)); len(hx) > 0 {
				if hx == ui.account_ref {
					ui.page = .Profile
					load_profile(client, &ui)
				} else {
					info := profile_info(client, hx)
					open_peer(&ui, client, hx, profile_label(client, hx), info.pic_url)
				}
			}
		}

		test_send := os.get_env("WN_TEST_SEND", context.allocator)

		// Shot waits out the click sequence: 25 frames per extra pair.
		shot_frame := test_send != "" ? 300 : 30
		if test_click := os.get_env("WN_TEST_CLICK", context.allocator); test_click != "" {
			pairs := (strings.count(test_click, ",") + 1) / 2
			shot_frame += max(pairs - 1, 0) * 25
		}
		if sf := os.get_env("WN_SHOT_FRAME", context.allocator); sf != "" {
			shot_frame = parse_int_or(sf, shot_frame)
		}
		burst_lo, burst_hi := 0, 0
		if bf := os.get_env("WN_SHOT_BURST", context.allocator); bf != "" {
			if dash := strings.index_byte(bf, '-'); dash > 0 {
				burst_lo = parse_int_or(bf[:dash], 0)
				burst_hi = parse_int_or(bf[dash + 1:], 0)
			}
		}
		// WN_TEST_TYPE="N:text": inject the runes as typed input at frame
		// N, for headless checks of whoever holds the keyboard.
		test_type_frame, test_type_text := -1, ""
		if tt := os.get_env("WN_TEST_TYPE", context.allocator); tt != "" {
			if colon := strings.index_byte(tt, ':'); colon > 0 {
				test_type_frame = parse_int_or(tt[:colon], -1)
				test_type_text = tt[colon + 1:]
			}
		}
		if client != nil &&
		   len(ui.chats) > 0 &&
		   os.get_env("WN_TEST_SELECT", context.allocator) != "" {
			ui.selected = 0
			load_timeline(client, &ui)
		}

		// Reopen the last chat, the General-settings startup toggle. After
		// Lock now, reopen exactly what was open instead: a chat, or none.
		reopen := ui.prefs.restore_last_chat ? ui.prefs.last_chat : ""
		if !first_session {reopen = relock_chat}
		if client != nil && len(reopen) > 0 && ui.selected < 0 {
			select_by_id(&ui, client, reopen)
		}

		// Last splash beat: the relay pool is polled once here so the status
		// bar opens with a real count instead of the pre-poll placeholder.
		splash_frame(2)
		health_refresh(&ui, client)

		test_thread_pending := os.get_env("WN_TEST_THREAD", context.allocator) != ""
		live: Live
		pin: Timeline_Pin
		win_was: [2]i32
		focused_was: bool
		shots := Shot_Plan{shot, shot_frame, burst_lo, burst_hi}

		// WN_STRICT_UI: report each stack that calls the runtime from this
		// thread inside the frame loop (marmot.strict_ui_begin). Boot above
		// is left out; it blocks behind the splash on purpose.
		strict_ui := os.get_env("WN_STRICT_UI", context.temp_allocator) != ""
		if strict_ui {marmot.strict_ui_begin()}
		frame_input: bool
		for !rl.WindowShouldClose(&frame_input, composer_enter = composer_owns_enter(&ui)) {
			frame_start := time.tick_now()
			reaction_was_open := ui.reaction_details_id != ""
			when ODIN_OS == .Darwin {macos_update_tick()}
			if ui.lock_requested {lock_wait_frame(); break}
			if dev_reload_poll(&ui) {break}
			defer free_all(context.temp_allocator)
			enter_owner := capture_composer_enter(&ui)
			// A worker can close an overlay. Keep its closing frame from
			// passing input to the page underneath.
			photo_captured := photo_input_capture(&ui)
			location_captured := ui.location_open
			overlay_captured := shell_overlay_open(&ui)
			child_captured := shell_child_open(&ui)
			back_keys_captured := shell_back_keys_open(&ui)
			photo_interactive := photo_has_modal(&ui)
			defer messages_collect()
			defer chats_collect()
			defer {if wrap_flush {wrap_clear()}}
			poll_system_theme(&ui, rl.GetTime())
			if stamps_tick(&ui) {live.refresh_dirty = true}

			focused := rl.IsWindowFocused()
			if focused && !focused_was {
				marks.foreground_started = time.tick_now()
				devices_reconcile(&ui)
				activation_focus(&ui)
			}
			focused_was = focused

			if ui.login_scan != nil &&
			   (login_scan_focus_lost(ui.login_scan, focused) ||
			    ui.login_method != .Import || auth_job != nil ||
			    (ui.account_ref != "" && !ui.add_account_open)) {
				login_scan_stop(&ui)
			}
			anim_tick(rl.GetFrameTime())
			frame_deadline = rl.GetTime() + f64(IDLE_REFRESH_MS) / 1000

			// A monitor change can bring a new pixel density; glyphs baked
			// for the old one would draw scaled. Cheap check, rare hit.
			if max(rl.GetWindowScaleDPI().x, 1) * UI_ZOOM != UI_SCALE {
				refresh_ui_scale()
			}

			win_now := [2]i32{rl.GetScreenWidth(), rl.GetScreenHeight()}
			if win_now != win_was {
				// Zoom is derived from the width (zoom_for_width), so a
				// resize or a rotation can change it. apply_zoom only pays
				// for a re-bake when the value actually moves.
				apply_zoom(&ui)
				if debug_size {
					fmt.eprintfln(
						"size: frame %d win %dx%d density %.4f",
						frame,
						win_now.x,
						win_now.y,
						rl.GetWindowScaleDPI().x,
					)
				}
				win_was = win_now
				if win_now.x > 0 &&
				   win_now.y > 0 &&
				   (ui.prefs.window_w != win_now.x || ui.prefs.window_h != win_now.y) {
					ui.prefs.window_w, ui.prefs.window_h = win_now.x, win_now.y
					ui.settings_dirty = true
				}
			}

			start_events(&live, client)
			devices_drain(&ui, client, &live)
			timeline_drain_reads(&ui)
			account_job_drain(&ui, &live)
			if profile := ui.devices.profiles[ui.account_ref];
			   profile != nil && profile.unlink_check {
				// Keep the workspace intact but do not run any of its input handlers.
				archive_press_clear(&ui)
				oota_cancel()
				rl.SetTextInput(false)
				for rl.GetCharPressed() != 0 {}
				forced_press, forced_release = false, false
				pointer := transmute(nendo.Vector2)rl.GetMousePosition() / UI_ZOOM
				nendo.set_pointer(pointer, rl.IsMouseButtonDown(.LEFT) ? .Down : .Up)
				nendo.set_dimensions({f32(win_now.x) / UI_ZOOM, f32(win_now.y) / UI_ZOOM})
				if clicked("DeviceVerifyUnlink") {ui.devices.inventory_dirty = true; frame_wake()}
				if clicked("VoiceCancel") {voice_cancel()}
				voice_poll()
				if rl.IsWindowVisible() {
					commands := build_layout(&ui, 0)
					rl.BeginDrawing(clear_bg = len(commands) == 0)
					rl.BeginMode2D(rl.Camera2D{zoom = UI_ZOOM})
					render_nendo(commands)
					rl.EndMode2D()
					cover_unfocused_window(&ui, focused)
					rl.EndDrawing()
				}
				if !frame_input {rl.Wait(IDLE_REFRESH_MS)}
				frame += 1
				continue
			}
			start_live(&live, client, ui.account_ref)
			live_tick(&live, &ui, client) // poll fallback when the stream stalls
			drain_live(&live, &ui, client)
			timeline_drain(&ui, client)
			members_drain(&ui, client)
			member_list_drain(&ui)
			group_files_tick(&ui, client)
			if ui.account_ref != "" && !ui.timeline_loading && test_peer_pending {
				test_peer_pending = false
				for msg in ui.messages {
					if !msg.mine && msg.sender_id != "" {
						open_peer(&ui, client, msg.sender_id, msg.sender, msg.pic_url)
						break
					}
				}
				if !ui.peer_open {
					open_peer(
						&ui,
						client,
						ui.account_ref,
						account_label(&ui, ui.account_ref),
						ui.my_pic_url,
					)
				}
			}
			if !ui.timeline_loading && test_thread_pending && ui.selected >= 0 {
				test_thread_pending = false
				for i := len(ui.messages) - 1; i >= 0; i -= 1 {
					if ui.messages[i].thread_of == "" && !ui.messages[i].system {
						thread_push(&ui, ui.messages[i].id, ui.messages[i].group)
						break
					}
				}
			}
			export_drain(&ui, client)
			contacts_import_drain(&ui, client)
			contacts_drain(&ui, client)
			fetch_drain(&ui)
			pdf_flips_drain(&ui)
			gemoji_drain(&ui)
			search_drain(&ui, client)
			people_search_drain(&ui, client)
			media_drain(&ui)
			clipboard_copy_drain(&ui)
			drain_sends(&ui, client)
			notify_test_tick(&ui)
			stage_files_tick(&ui)
			tts_tick(&ui)
			oota_tick(&ui)
			translation_tick(&ui)
			drain_ops(&ui, client)
			activation_drain(&ui, client)
			nes_tick(&ui) // NES player: emulate the owed frames, queue their audio
			drain_auth(&ui, client) // a finished sign-in lands on the UI thread
			nip46_tick(&ui)
			local_signer_tick(&ui) // finds a signer daemon for the login menu
			devices_present(&ui, focused)
			overlay_captured = overlay_captured || shell_overlay_open(&ui)
			flush_queued(&ui, client)
			mi_tick(&ui, client) // periodic mentions-inbox badge refresh
			health_tick(&ui, client) // relay-pool counters, Network page only
			retention_tick(&ui, client) // prune disappeared messages
			recovery_tick(&ui, client)
			tray_tick(&ui) // unread total in the tray tooltip

			contact_edit_tick(&ui)
			contact_nickname_check(&ui)
			photo_check_target(&ui)
			photo_crop_drain(&ui, client, false)

			// Interface zoom shortcuts (Ctrl + / - / 0).
			if (!photo_captured || (ui.photo.kind == .Profile && !ui.photo.pending)) &&
			   !location_captured &&
			   !overlay_captured &&
			   (rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL)) {
				if rl.IsKeyPressed(.EQUAL) {
					ui.prefs.zoom_pct += 10
					apply_zoom(&ui)
					save_settings(&ui)
				}
				if rl.IsKeyPressed(.MINUS) {
					ui.prefs.zoom_pct -= 10
					apply_zoom(&ui)
					save_settings(&ui)
				}
				if rl.IsKeyPressed(.ZERO) {
					ui.prefs.zoom_pct = 100
					apply_zoom(&ui)
					save_settings(&ui)
				}
			}
			if ui.account_ref != "" &&
			   !photo_captured &&
			   !location_captured &&
			   !overlay_captured &&
			   !settings_modal(&ui) {
				inbox_shortcuts(&ui, client)
			}

			// Synthetic click injection for headless tests: "x,y[,x,y...]",
			// one click per pair, released every 25 frames from frame 20.
			forced_release = false
			forced_press = false
			pointer := transmute(nendo.Vector2)rl.GetMousePosition()
			if test_click := os.get_env("WN_TEST_CLICK", context.temp_allocator);
			   test_click != "" && frame >= 15 {
				parts := strings.split(test_click, ",", context.temp_allocator)
				step := min(int(frame - 15) / 25, len(parts) / 2 - 1)
				if len(parts) >= 2 && step >= 0 {
					px, _ := strconv.parse_f64(parts[step * 2])
					py, _ := strconv.parse_f64(parts[step * 2 + 1])
					pointer.x = f32(px)
					pointer.y = f32(py)
					test_pointer = {f32(px), f32(py)}
					test_pointer_on = true
					forced_press = int(frame) == 18 + step * 25
					forced_release = int(frame) == 20 + step * 25
				}
			}
			if test_type_frame >= 0 && int(frame) == test_type_frame {
				for r in test_type_text {
					rl.PushChar(r)
				}
			}
			// After the forced_press reset and the WN_TEST_CLICK block, so a
			// devctl click owns the same hooks, and before the pointer is
			// scaled and handed to nendo.
			devctl_poll(&ui, client, int(frame), &pointer)
			if ui.lock_requested {lock_now(&ui); lock_wait_frame(); break}
			handle_file_drop(&ui) // publish preparation chips before this frame's layout
			pointer_px := pointer // window pixels, rescaled if a handler changes the zoom
			pointer = archive_pointer_position(&ui, pointer)
			nendo.set_pointer(pointer, (rl.IsMouseButtonDown(.LEFT)) ? .Down : .Up)
			contact_nickname_sample_click(&ui)
			// Before anything takes the typed text.
			input_frame := rl.HadUserInput() || forced_press || forced_release
			timeline_captured := false
			if overlay_captured || photo_captured || location_captured {
				ui.timeline_press = {}
			} else if client != nil {
				timeline_captured = timeline_pointer(&ui, client)
			}
			ui.picker_hit_revision = ui.picker_custom_revision
			picker_sample_click(&ui)
			speech_model_sample_press()
			fwd_sample_pointer(&ui)

			scroll_thumb_tick()
			// A drag-selection ending with text selected feeds the primary
			// selection (select-to-copy), except from sensitive fields.
			if !photo_captured &&
			   !location_captured &&
			   !overlay_captured &&
			   !timeline_captured &&
			   rl.IsMouseButtonReleased(.LEFT) &&
			   text_drag != nil {
				if text_drag != &ui.login_input &&
				   text_drag != &ui.socks5_password &&
				   text_drag != &ui.contact_edit.note &&
				   ui.ed_target == text_drag &&
				   ui.ed.selection[0] != ui.ed.selection[1] {
					buf := (^[dynamic]u8)(text_drag)
					lo, hi, _ := field_sel(&ui, buf)
					rl.SetPrimaryText(
						strings.clone_to_cstring(string(buf[lo:hi]), context.temp_allocator),
					)
				}
			}
			// Held through the release frame so mouse_released can tell a
			// selection drag from a click.
			if !rl.IsMouseButtonDown(.LEFT) && !rl.IsMouseButtonReleased(.LEFT) {
				text_drag = nil
			}

			// Sidebar hit boxes come from the frame the user clicked. Switch
			// before drawing so the release doesn't present the old modal again.
			settings_captured :=
				client != nil &&
				ui.account_ref != "" &&
				settings_workspace_visible(&ui) &&
				!(ui.folder_open && ui.folder_inline) &&
				!photo_captured &&
				!location_captured &&
				!overlay_captured &&
				!timeline_captured &&
				!child_captured &&
				!shell_child_open(&ui) &&
				ui.board_drag.kind == .None &&
				ui.composer_editor.drag.source == .None &&
				settings_category_click(&ui, client)

			if os.get_env("WN_DEBUG_INPUT", context.temp_allocator) != "" {
				if rl.IsMouseButtonPressed(.LEFT) || rl.IsMouseButtonReleased(.LEFT) {
					fmt.eprintfln(
						"input: pos=%v down=%v pressed=%v released=%v over_nav1=%v",
						rl.GetMousePosition(),
						rl.IsMouseButtonDown(.LEFT),
						rl.IsMouseButtonPressed(.LEFT),
						rl.IsMouseButtonReleased(.LEFT),
						nendo.pointer_over(nendo.id("Nav", 1)),
					)
				}
			}
			// Wheel over a 3D tile (hover from last frame's build) zooms
			// the model instead of scrolling the timeline.
			wheel := rl.GetMouseWheelMoveV()
			location_scroll := location_captured || ui.location_open
			ctx_backdrop := ui.ctx_open && !nendo.pointer_over(nendo.id("CtxMenu"))
			if photo_captured ||
			   ctx_backdrop ||
			   reaction_was_open != (ui.reaction_details_id != "") ||
			   (location_scroll &&
					   (!ui.location_open || !nendo.pointer_over(nendo.id("LocationModal")))) {
				wheel = {}
				scroll_residual = {}
			}
			// Ctrl + wheel zooms the interface; the wheel is consumed so
			// it doesn't also scroll.
			if !location_scroll &&
			   !ui.ctx_open &&
			   !overlay_captured &&
			   ctrl_down() &&
			   wheel.y != 0 {
				ui.prefs.zoom_pct += wheel.y > 0 ? 10 : -10
				apply_zoom(&ui)
				save_settings(&ui)
				wheel = {}
			}
			chat_filter_wheel(&ui, &wheel)
			if wheel.y != 0 {
				rows := [3]string{"RetentionRow", "DefaultRetention", "NCRetention"}
				if ui.picker_open {rows = {"PickerCategories", "PkCustomRow", "PkRecentRow"}}
				for name in rows {
					id := nendo.id(name)
					if !nendo.pointer_over(id) {continue}
					if view := nendo.scroll(id);
					   view.found && view.content.width > view.viewport.width {
						wheel.x += wheel.y
						wheel.y = 0
						break
					}
				}
			}
			if ui.timestamp.open && nendo.pointer_over(nendo.id("TimestampFormats")) {
				data := nendo.scroll(nendo.id("TimestampFormats"))
				if data.found && data.content.width > data.viewport.width {
					wheel.x += wheel.y
					wheel.y = 0
				}
			}
			if ui.link_open && nendo.pointer_over(nendo.id("LinkAddress")) {
				wheel.x += wheel.y
				wheel.y = 0
			}
			if preview_shown &&
			   (preview.kind == .Image || preview.kind == .Slides) &&
			   nendo.pointer_over(nendo.id("PvScroll")) {
				data := nendo.scroll(nendo.id("PvScroll"))
				if data.found && (shift_down() || data.content.height <= data.viewport.height) {
					wheel.x += wheel.y
					wheel.y = 0
				}
			}
			wheel.x *= f32(ui.prefs.scroll_speed) / 100
			wheel.y *= f32(ui.prefs.scroll_speed) / 100
			if orbit_hover != nil || geo_hover != "" {
				wheel = {}
				if location_scroll {scroll_residual = {}}
			}
			if wheel.y != 0 &&
			   ui.reading_pending.message != "" &&
			   nendo.pointer_over(nendo.id("Timeline")) {
				ui.reading_pending = {}
				ui.gs_jump_pending, ui.scroll_pending = false, false
				jump_clear(&ui)
			}
			// Wheel notches land in a residual that drains a fraction per
			// frame, so a scroll glides to a stop instead of stepping.
			scroll_residual += transmute(nendo.Vector2)wheel
			// Conversation navigation follows wheel input immediately.
			drain := nendo.pointer_over(nendo.id("ChatList")) ? f32(1) : anim_drain(SCROLL_DRAIN)
			step := nendo.Vector2{scroll_residual.x * drain, scroll_residual.y * drain}
			scroll_residual -= step
			if abs(scroll_residual.x) < 0.01 {
				scroll_residual.x = 0
			}
			if abs(scroll_residual.y) < 0.01 {
				scroll_residual.y = 0
			}
			if scroll_residual != {} {
				anim_moving += 1
			}
			scroll_jumped = false
			nendo.update_scroll(.Off, step, rl.GetFrameTime())
			nendo.set_dimensions(
				{f32(rl.GetScreenWidth()) / UI_ZOOM, f32(rl.GetScreenHeight()) / UI_ZOOM},
			)

			reset_build_hovers()
			advance_videos() // pull decoded frames into the video textures
			voice_poll() // drain the mic stream while recording
			snd_release_idle()
			screensaver_update()
			drain_refresh(client, &ui)
			profile_load_drain(&ui, client)
			local_timing_end(.frame_update, frame_start)
			build_start := time.tick_now()
			settings_theme_preview_guard(&ui)
			child_captured = child_captured || shell_child_open(&ui)
			banner_tick(&ui)
			// anim_dt, not the raw frame time: the first frame after an idle
			// wait would otherwise spend a whole layout move in one step.
			field_hits = make(map[u32]Editor_Layout, 8, context.temp_allocator)
			defer {field_hits = nil}
			render_commands := layout_frame(&ui, &pin, anim_dt)
			if layout_overflow {regrow_layout(&memory, &pin); continue}

			// Models register during the build and are posed before the
			// renderer walks the commands, so a playing take advances only
			// while its tile is actually mounted.
			advance_models(rl.GetFrameTime())
			video_dbg_build = max(
				video_dbg_build,
				f32(time.duration_milliseconds(time.tick_since(build_start))),
			)

			// The handlers below act on this layout. On a frame with input
			// they run before the draw and the frame is laid out again, so a
			// click or keystroke shows on this present instead of the next.
			// Other frames draw first: a drain or timer there can free what
			// this layout's commands still point at, and has no input to
			// answer within the frame.
			visible: bool
			if !input_frame {
				done: bool
				visible, done = present_frame(
					&ui,
					client,
					render_commands,
					frame_start,
					frame,
					focused,
					shots,
					&marks,
				)
				if done {break}
			}

			post_start := time.tick_now()
			remember_workspace(&ui)
			socks5_drain(&ui)
			if ui.settings_dirty {save_settings(&ui, background = true)}
			settings_drain(&ui)
			// Profile pictures fetched by the libcurl worker decode here (the
			// render thread owns texture creation).
			drain_pics()
			drain_kp()
			drain_relays(&ui, client)
			update_title(&ui)
			drain_gimg(&ui)
			drain_ppic(&ui)
			drain_ov()
			drain_gh()
			drain_hn()
			drain_jitsi()
			drain_nev()
			drain_geo()
			drain_stickers(&ui, client)
			emoji_sets_drain(&ui)
			settings_emoji_tick(&ui)
			gif_drain(&ui)

			// Files picked in the async SDL dialog land here; they become
			// composer chips, custom emoji when the settings "+" asked, or
			// the group photo when the hero chooser asked.
			pick_completed := false
			picked := rl.PickedFiles(&pick_completed)
			photo_route := ui.photo.pending
			if photo_route && pick_completed {photo_pick_complete(&ui, picked[:])}
			for path in picked {
				if photo_route {
					// Already consumed as a photo (or discarded tombstone).
				} else if ui.picking_contacts {
					contacts_import_start(&ui, client, path)
				} else if ui.picking_sticker {
					job := sticker_job_add(.Import)
					job.input = strings.clone(path)
				} else if ui.picking_backup {
					backup_stage(&ui, path)
				} else if ui.picking_emoji {
					stage_emoji(&ui, path)
				} else if ui.picking_ncpic {
					if draft, ok := load_pic_draft(&ui, path); ok {
						nc_pic_set(&ui, draft)
					}
				} else {
					stage_file(&ui, path)
				}
				delete(path)
			}
			if pick_completed {
				ui.picking_sticker = false
				ui.picking_emoji = false
				ui.picking_ncpic = false
				ui.picking_backup = false
				ui.picking_contacts = false
			}
			delete(picked)
			photo_captured = photo_captured || photo_input_capture(&ui)
			location_captured = location_captured || ui.location_open
			overlay_captured = overlay_captured || shell_overlay_open(&ui)

			if tc := os.get_env("WN_TEST_COMPOSE", context.temp_allocator); tc != "" {
				// Semicolon-separated "N:text" entries. Text lands in the
				// focused input; on the Chats page it also sends.
				for entry in strings.split(tc, ";", context.temp_allocator) {
					if colon := strings.index_byte(entry, ':');
					   colon > 0 && frame == parse_int_or(entry[:colon], -1) {
						ed_set(&ui, active_buf(&ui), entry[colon + 1:])
						if active_buf(&ui) == &ui.compose {
							quick_react_clear(&ui)
							quick_react_sync(&ui)
						}
						test_send_now = ui.page == .Chats
					}
				}
			}

			native_drag :=
				(preview_shown &&
					(preview.kind == .Image || preview.kind == .Slides) &&
					nendo.pointer_over(nendo.id("PvScroll"))) ||
				(ui.photo.crop.active && nendo.pointer_over(nendo.id("PhotoImage")))
			composer_captured := handle_composer_drag(&ui)
			update_drag_scroll(
				&ui,
				composer_captured ||
				timeline_captured ||
				ctx_backdrop ||
				native_drag ||
				text_drag != nil ||
				orbit_hover != nil ||
				geo_hover != "" ||
				geo_drag != "" ||
				fan_open() ||
				video_bar_active(),
			)
			if composer_captured || timeline_captured {
				long_pressed = false
			} else {
				long_press_tick() // before any handler reads long_pressed
			}
			blur_field, blur_focus := touch_field, ui.focus
			shell_captured :=
				composer_captured ||
				timeline_captured ||
				photo_captured ||
				location_captured ||
				overlay_captured
			ctx_captured := ui.ctx_open
			row_menu_open := ui.row_menu >= 0 || ui.member_menu >= 0
			background_captured := shell_captured || ctx_captured || settings_modal(&ui)
			if ui.add_account_open && !background_captured {
				for page in Page {
					if clicked_indexed("Nav", u32(page)) {
						if auth_cancel(&ui) {ui.add_account_open = false}
						break
					}
				}
			}
			shell_back := handle_shell_back(
				&ui,
				background_captured,
				settings_captured || child_captured || back_keys_captured,
			)
			if !background_captured && !shell_back {
				if clicked("LockNow") {
					lock_now(&ui)
					lock_wait_frame()
					break
				}
				handle_gutters(&ui)
				if clicked("SttFinish") {
					stt_finish(&ui)
				}
				if clicked("TtsStopGlobal") {
					tts_stop(&ui)
				}
				if clicked("TranslationStopGlobal") {
					translation_cancel(&ui)
				}
				if clicked("BannerClose") {
					ui.banner = "" // borrowed from client_status; never freed here
				}
				if clicked("ProfilePicDismiss") {
					delete(ui.profile_pic_notice)
					ui.profile_pic_notice = ""
				}
				if clicked("BannerCopy") {
					copy_text(&ui, ui.banner, tr("Copied"))
				}
				if clicked("RailCollapse") {
					toggle_rail(&ui)
				}
			}
			foreground_captured := handle_shell_foreground(
				&ui,
				client,
				shell_captured ||
				ctx_captured ||
				shell_back ||
				settings_captured ||
				child_captured,
			)

			// After consumed input, dispatch the top visible modal.
			if settings_captured {
				settings_search_field(&ui)
			} else if composer_captured || timeline_captured || shell_back || foreground_captured {
				// Already handled.
			} else if photo_captured {
				if photo_interactive &&
				   photo_input_capture(&ui) {handle_photo_preview(&ui, client)}
			} else if ui.confirm.kind != .None {
				handle_confirm(&ui, client)
			} else if ui.link_open {
				handle_link_modal(&ui)
			} else if ui.sticker_open {
				handle_sticker_panel(&ui)
			} else if ui.pal_open {
				handle_palette(&ui, client)
			} else if ui.accounts_open {
				handle_accounts(&ui, client)
			} else if ui.gs_open {
				handle_gsearch(&ui, client)
			} else if ui.peer_open {
				handle_peer_modal(&ui, client)
			} else if ui.folder_open && !ui.folder_inline {
				handle_folder_modal(&ui, client)
			} else if ui.devices.panel != .None {
				handle_device_modal(&ui, client)
			} else if ui.event_data.id != "" {
				handle_event_data(&ui)
			} else if ui.message_details.id != "" {
				handle_message_details(&ui)
			} else if ui.reaction_details_id != "" {
				handle_reaction_modal(&ui)
			} else if location_captured {
				if ui.location_open {
					handle_geo(&ui)
					handle_geo_picker(&ui, client)
				}
				if !ui.location_open {scroll_residual = {}}
			} else if overlay_captured {
				// The overlay closed during a worker drain.
			} else if nes_player.open {
				handle_nes_input(&ui) // the game owns the keyboard
			} else if ctx_captured {
				handle_ctx_menu(&ui, client)
			} else if ui.account_ref != "" &&
			   !ui.add_account_open &&
			   ctrl_down() &&
			   rl.IsKeyPressed(.P) {
				pal_open_modal(&ui)
			} else if ui.shortcuts_open {
				handle_settings(&ui, client)
			} else if ui.export_open {
				edit_text(&ui, export_buffer(&ui))
				handle_settings(&ui, client)
			} else if ui.backup_mode != .None {
				handle_backup(&ui)
			} else if ui.vault_pw_open {
				handle_vault_pw(&ui)
			} else if ui.picker_open {
				// Closing the picker still consumes this frame's input.
				handle_picker(&ui, client)
			} else if ui.folder_menu_open {
				handle_folder_navigation(&ui)
			} else if ui.account_ref != "" &&
			   !ui.add_account_open &&
			   !settings_modal(&ui) &&
			   ((ctrl_down() && rl.IsKeyPressed(.K)) || clicked("GSearchBtn")) {
				gs_open_modal(&ui, client)
			} else if ui.page == .Chats && !ui.add_account_open && !modal_open(&ui) &&
			   ui.selected >= 0 && ui.chats[ui.selected].disband == .Failed &&
			   clicked("DismissDisbandFailure") {
				account_job_start(account_job_new(&ui, client, .Acknowledge_Disband))
				background_captured = true
			} else if ui.account_ref != "" &&
			   ui.page == .Chats &&
			   !ui.add_account_open &&
			   !modal_open(&ui) &&
			   handle_devices_banner(&ui, client) {
				background_captured = true
			} else if ui.account_ref == "" &&
			   clicked("LoginChooseAccount") &&
			   len(ui.accounts) != 0 {
				ui.accounts_open = true
			} else if ui.account_ref == "" && clicked("LoginUnlinkedProfiles") {
				devices_open_unlinked(&ui)
			} else if ui.folder_open && ui.folder_inline && !modal_open(&ui) {
				if !child_captured {
					if settings_sidebar_input(&ui, client) {
						background_captured = true
					} else {
						handle_folder_modal(&ui, client)
					}
				}
			} else {
				chat_input := ui.page == .Chats && !ui.add_account_open
				handle_login(&ui, client)
				handle_pages(&ui, client)
				if ui.account_ref != "" &&
				   chat_input &&
				   ui.page == .Chats &&
				   !ui.add_account_open {
					handle_chat(
						&ui,
						client,
						overview_captured = background_captured ||
						child_captured ||
						back_keys_captured,
						enter_owner = enter_owner,
					)
				}
			}
			// The new-chat form belongs to Chats but outranks every page in
			// the main pane. Any jump elsewhere (rail, palette, a profile
			// link) dismisses it, or it would hide the page just picked.
			if ui.new_chat_open && ui.page != .Chats {
				close_new_chat(&ui)
			}
			// Body text selection and the link guard share the pointer over
			if ui.lock_requested {lock_wait_frame(); break}
			// message bodies: a drag that selected something swallows the
			// release, so dragging across a link doesn't open it.
			photo_captured = photo_captured || photo_input_capture(&ui)
			background_captured =
				background_captured ||
				shell_back ||
				foreground_captured ||
				photo_captured ||
				ui.location_open ||
				shell_overlay_open(&ui) ||
				settings_modal(&ui)
			if ui.account_ref != "" && !background_captured {
				if !rl.TouchActive() {handle_body_sel(&ui)}
				handle_body_copy(&ui)
				// A press that missed a body drags the timeline instead, and
				// a drag that moved is not a click on whatever is under it.
				handle_react_fan(&ui, client)
				if len(ui.sel_copy) == 0 && !drag_moved {
					handle_link_click(&ui, client)
					if nev_data_hover != "" && mouse_released() && !modal_open(&ui) {
						card := nev_cards[nev_data_hover]
						event_data_open(
							&ui.event_data,
							.Linked,
							nev_data_hover,
							card.summary.title,
							mention_label(card.pubkey),
							card.stamp,
						)
					}
					if md_code_hover != "" && mouse_released() {
						copy_text(&ui, md_code_hover, tr("Copied"))
					}
					if nev_retry_hover != "" && mouse_released() && !modal_open(&ui) {
						for key, card in nev_cards {
							if key != nev_retry_hover || !card.done || len(card.raw) > 0 {continue}
							delete_key(&nev_cards, key)
							delete(key)
							break
						}
					}
					if nev_more_hover != "" && mouse_released() && !modal_open(&ui) {
						card := nev_cards[nev_more_hover]
						excerpt_toggle(&card.excerpt, nev_more_id)
						nev_cards[nev_more_hover] = card
						for &msg in ui.messages {msg.row_measure = {}}
					}
					if nev_hint_hover != "" && mouse_released() && !modal_open(&ui) {
						preview_message(nev_cards[nev_hint_hover].geocache.hint)
					}
					if !shell_overlay_open(&ui) {handle_geo(&ui)}
				}
			}
			oota_available :=
				ui.account_ref != "" &&
				ui.page == .Chats &&
				ui.selected >= 0 &&
				!background_captured &&
				!child_captured &&
				!row_menu_open &&
				ui.row_menu < 0 &&
				ui.member_menu < 0 &&
				!modal_open(&ui) &&
				len(ui.sel_copy) == 0 &&
				!drag_moved
			oota_pointer(oota_available ? .Available : .Blocked)
			// Keep the held target still until its release has been dispatched.
			if mouse_released() &&
			   touch_field.id != 0 &&
			   touch_field.id == blur_field.id &&
			   ui.focus == blur_focus &&
			   !nendo.pointer_over(touch_field) &&
			   !(touch_field == nendo.id("ComposeClip") &&
					   nendo.pointer_over(nendo.id("ComposeJumps"))) {
				touch_field = {}
				compose_keyboard = false
				ui.focus = .Compose
				text_field_live = false
			}
			// Text input follows the field, not the window: it drives the
			// IME and it is what raises and dismisses a phone's on-screen
			// keyboard. The area points the compositor at the caret.
			if photo_captured || location_captured || ui.location_open {
				text_field_live = false
				for rl.GetCharPressed() != 0 {}
			} else if client != nil &&
			   ui.account_ref != "" &&
			   settings_workspace_visible(&ui) &&
			   ui.focus == .Compose &&
			   !rl.HasTouch() &&
			   !shell_child_open(&ui) {
				// Idle desktop Settings also accepts text for type-to-search.
				text_field_live = true
			}
			rl.SetTextInput(text_field_live)
			if text_field_live {
				caret_box := caret_bounds()
				rl.SetTextInputArea(
					i32(caret_box.x * UI_ZOOM),
					i32(caret_box.y * UI_ZOOM),
					i32(max(caret_box.width, 1) * UI_ZOOM),
					i32(caret_box.height * UI_ZOOM),
				)
			}
			text_field_live = false
			if ui.account_ref != "" &&
			   !background_captured &&
			   !ui.location_open &&
			   !shell_overlay_open(&ui) {
				handle_orbit()
				handle_gcode_bar()
				handle_anim_bar()
				if mouse_released() && stt_hover.message != "" {
					if stt_hover.action == .Toggle {
						stt_hover.view.transcript_open = !stt_hover.view.transcript_open
					} else if stt_hover.action == .Cancel {
						stt_stop(&ui)
					} else {
						stt_start(
							&ui,
							stt_hover.message,
							stt_hover.attachment,
							source_group = stt_hover.group,
						)
					}
				}
				handle_video()
				handle_video_bar()
				handle_pdf()
				handle_preview(&ui, client)
				handle_arc_click(&ui)
				handle_tor_click(&ui)
				handle_nes_click(&ui)
				handle_att_click(&ui, client)
				handle_img_click(&ui, client)
				handle_model_click(&ui, client)
				handle_code_click(&ui, client)
				handle_pdf_full(&ui, client)
				handle_profile_card_click(&ui, client)
				handle_reaction_peek_click(&ui, client)
				handle_mention_click(&ui, client)
				handle_img_retry(&ui, client)
				handle_media_retry(&ui, client)
				handle_reply_jump(&ui)
			}
			// Drain after input: Enter finishing dictation must not send its result.
			stt_tick(&ui)
			backup_drain(&ui)
			undo_drain(&ui, client)

			// Destination chosen in the save dialog: fetch and write.
			saved := rl.SavedFiles()
			for path in saved {
				save_attachment(&ui, client, path)
				if backup_saving {
					backup_saved(&ui, path)
				}
				delete(path)
			}
			delete(saved)

			cursor_apply() // every raise for this frame is in by now
			local_timing_end(.linux_frame_post_present, post_start)

			if input_frame {
				// Lay out again as the next frame would: input edges consumed,
				// the pointer hit-tested against this frame's boxes at the
				// current zoom, hover bound afresh by the build.
				rl.ClearFrameInput()
				forced_press, forced_release = false, false
				nendo.set_dimensions(
					{f32(rl.GetScreenWidth()) / UI_ZOOM, f32(rl.GetScreenHeight()) / UI_ZOOM},
				)
				nendo.set_pointer(pointer_px / UI_ZOOM, rl.IsMouseButtonDown(.LEFT) ? .Down : .Up)
				reset_build_hovers()
				render_commands = layout_frame(&ui, &pin, 0)
				if layout_overflow {regrow_layout(&memory, &pin); continue}
				done: bool
				visible, done = present_frame(
					&ui,
					client,
					render_commands,
					frame_start,
					frame,
					focused,
					shots,
					&marks,
				)
				if done {break}
			}

			// A frame with input or a worker wake runs once more before
			// sleeping, to present what its drains changed and what its
			// handlers left for the next frame's input pass. Input and
			// worker events wake immediately; timers poll at most 4 Hz.
			// A hidden window has nothing to present, so it always sleeps.
			if !shot && !frame_input && (frame_idle() || !visible) {
				heap_trim_when_idle()
				wait_start := time.tick_now()
				defer local_timing_end(.linux_frame_idle_wait, wait_start)
				rl.Wait(
					u32(clamp((frame_deadline - rl.GetTime()) * 1000, 1, f64(IDLE_REFRESH_MS))),
				)
			} else if !shot && visible {
				battery_frame_cap(frame_start)
			}

			frame += 1
			if test_resize_frame >= 0 &&
			   frame >= test_resize_frame &&
			   frame < test_resize_frame + test_resize_ramp {
				if frame == test_resize_frame {
					test_resize_from_w, test_resize_from_h =
						rl.GetScreenWidth(), rl.GetScreenHeight()
				}
				t := f32(frame - test_resize_frame + 1) / f32(test_resize_ramp)
				w := test_resize_from_w + i32(f32(test_resize_w - test_resize_from_w) * t)
				h := test_resize_from_h + i32(f32(test_resize_h - test_resize_from_h) * t)
				rl.SetWindowSize(w, h)
			}
			if test_send != "" && frame == 10 && client != nil && len(ui.chats) > 0 {
				summary: ^marmot.Send_Summary
				account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
				group := strings.clone_to_cstring(ui.chats[0].group_id, context.temp_allocator)
				if marmot.send_text(
					   client,
					   account,
					   group,
					   strings.clone_to_cstring(test_send, context.temp_allocator),
					   &summary,
				   ) ==
				   .OK {
					marmot.send_summary_free(summary)
				}
			}
			if frame == 10 && ui.selected >= 0 {
				if media_path := os.get_env("WN_TEST_MEDIA", context.allocator); media_path != "" {
					data, read_err := os.read_entire_file(media_path, context.temp_allocator)
					if read_err == nil {
						attachment := marmot.Media_Upload_Attachment_Request {
							file_name     = strings.clone_to_cstring(
								media_path,
								context.temp_allocator,
							),
							media_type    = "image/png",
							plaintext     = raw_data(data),
							plaintext_len = len(data),
						}
						request := marmot.Media_Upload_Request {
							attachments     = &attachment,
							attachments_len = 1,
							caption         = "attachment test",
							send            = true,
						}
						result: ^marmot.Media_Upload_Result
						account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
						group := strings.clone_to_cstring(
							ui.chats[ui.selected].group_id,
							context.temp_allocator,
						)
						if marmot.upload_media(client, account, group, &request, &result) != .OK {
							fmt.eprintfln("media: upload failed: %s", marmot.last_error())
						} else {
							fmt.eprintfln(
								"media: uploaded %d attachment(s)",
								result.attachments_len,
							)
							marmot.media_upload_result_free(result)
							load_timeline(client, &ui)
						}
					}
				}
			}
			if frame == 5 && ui.selected >= 0 {
				if seed := os.get_env("WN_TEST_COMPOSE", context.allocator); seed != "" {
					ed_set(&ui, &ui.compose, seed)
					ui.ed_target = &ui.compose
					mid := rune_snap(seed, len(seed) / 2)
					ui.ed.selection = {mid, mid}
				}
			}
			if frame == 22 &&
			   ui.selected >= 0 &&
			   os.get_env("WN_TEST_PICKER", context.temp_allocator) != "" {
				open_picker(&ui, "")
			}
			// WN_TEST_PREVIEW=<path> opens the preview modal on a local
			// file, the only way to reach the model inspector headlessly
			// (the modal otherwise opens from an attachment).
			// Frame 12, before WN_TEST_CLICK's release at 20, so a click can
			// land on the modal.
			// WN_TEST_LINK=<url> raises the external-link guard on a URL.
			if frame == 12 {
				// Exercise native photo completion without a desktop file picker.
				if path := os.get_env("WN_TEST_PHOTO", context.temp_allocator); path != "" {
					kind: Photo_Kind =
						os.get_env("WN_TEST_PAGE", context.temp_allocator) == "group" ? .Group : .Profile
					if photo_pick_begin(&ui, kind) {photo_pick_complete(&ui, []string{path})}
				}
				if url := os.get_env("WN_TEST_LINK", context.temp_allocator); url != "" {
					open_link(&ui, url)
				}
			}
			if frame == 12 && !preview_shown {
				if path := os.get_env("WN_TEST_NES", context.temp_allocator); path != "" {
					if bytes, err := os.read_entire_file(path, context.allocator); err == nil {
						if view := nes_view_make(bytes); view != nil {
							nes_play(&ui, view, path)
						} else {
							fmt.eprintfln("nes: %s has no iNES header", path)
						}
					}
				}
				if path := os.get_env("WN_TEST_PREVIEW", context.temp_allocator); path != "" {
					if bytes, err := os.read_entire_file(path, context.allocator); err == nil {
						preview_show(path, bytes) // the extension is what dispatches
					}
				}
			}
			if frame == 22 && os.get_env("WN_TEST_HIST", context.temp_allocator) != "" {
				for msg in ui.messages {
					if msg.edited {
						ui.hist_open = true
						break
					}
				}
			}
			if frame == 20 &&
			   ui.selected >= 0 &&
			   len(ui.messages) > 0 &&
			   os.get_env("WN_TEST_CTX", context.temp_allocator) != "" {
				msg := ui.messages[len(ui.messages) - 1]
				open_msg_menu(&ui, msg.id, .Pointer, msg.group)
				ui.ctx_x = 400
				ui.ctx_y = 120
			}
			if frame == 12 && ui.selected >= 0 && len(ui.messages) > 0 {
				if os.get_env("WN_TEST_REACT", context.allocator) != "" {
					msg := ui.messages[len(ui.messages) - 1]
					message_op(&ui, client, .React, msg.id, "👍", msg.group)
				}
				if edit_to := os.get_env("WN_TEST_EDIT", context.allocator); edit_to != "" {
					for msg in ui.messages {
						if msg.mine {
							clear(&ui.compose)
							append(&ui.compose, edit_to)
							set_edit_target(&ui, msg)
							break
						}
					}
					if len(ui.editing) > 0 {
						queue_edit(&ui, client)
					}
				}
			}
		}
		login_scan_stop(&ui)
		if strict_ui {marmot.strict_ui_end()}
		dev_begin_cleanup()

		// Persist the open chat's half-written draft across restarts.
		remember_workspace(&ui)
		messages_collect()
		chats_collect()
		stash_draft(&ui)

		// Shutdown order matters: closing the runtime makes the blocking
		// subscription read return CLOSED (worker exits), then the sub is
		// freed before the client that created it.
		session_stop(&ui, client, &live)
		preview_close()
		nes_close()
		lock_scrub_ui(&ui)
		close_msg_menu(&ui)
		delete(ui.ctx_items)
		for done in failed_edits {edit_result_free(done)}
		delete(failed_edits); failed_edits = {}
		ops_stop()
		for len(ui.staged) > 0 {remove_staged(&ui, len(ui.staged) - 1)}
		delete(ui.staged)
		for key, files in ui.staged_drafts {
			ui.staged = files
			for len(ui.staged) > 0 {remove_staged(&ui, len(ui.staged) - 1)}
			delete(ui.staged); delete(key)
		}
		delete(ui.staged_drafts)
		archive_press_clear(&ui)
		inbox_cursor_clear(&ui)
		for row in ui.chats {chat_free(row)}
		for row in ui.archived {chat_free(row)}
		delete(ui.chats); delete(ui.archived); delete(retired_chats); retired_chats = {}
		for msg in ui.messages {message_free(msg)}
		delete(ui.messages)
		reading_clear(&ui)
		delete(ui.messages_group)
		delete(ui.messages_account)
		wrap_clear()
		delete(wrap_cache); wrap_cache = {}
		math_stop()
		session_media_clear()
		vault_lock()
		if !ui.lock_requested {break}
		prefs, theme, accent := ui.prefs, ui.theme, ui.accent
		ui = {}
		ui.prefs, ui.theme, ui.accent = prefs, theme, accent
		ui.lock_requested = true
		ui.selected = -1
		ui.selected_contact = -1
		ui.mention_dismissed = -1
		ui.shortcode_dismissed = -1
		ui.member_nick = -1
		ui.member_menu = -1
		ui.row_menu = -1
		ui.folder_rename = -1
		edit.init(&ui.ed, context.allocator, context.allocator)
		ui.ed.set_clipboard = clip_set
		ui.ed.get_clipboard = clip_get
		append(&ui.client_input, ..transmute([]u8)ui.prefs.event_client)
		g_prefs = &ui.prefs
		devctl_reset_input()
		append(&ui.gm_input, ..transmute([]u8)ui.prefs.gm_text)
	}
	dev_begin_cleanup()
	rl.CloseWindow()
}
