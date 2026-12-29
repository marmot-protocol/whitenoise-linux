// Discord-style threads as a sub-route of the chat view.
//
//   thread_stack: []           ["A"]              ["A", "X"]
//   ┌─────────────────┐   ┌──────────────────┐   ┌──────────────────┐
//   │ main timeline   │──▶│ ‹ Thread (A)     │──▶│ ‹ Thread · 2 (X) │
//   │  A  "2 replies" │   │  root plate A    │   │  root plate X    │
//   │                 │   │  X  "1 replies"  │   │  replies to X    │
//   │ composer        │   │  composer        │   │  composer        │
//   └─────────────────┘   └──────────────────┘   └──────────────────┘
//
// One timeline, one composer: the view filters rows by the top of the
// stack (thread_of == thread_cur), and sends use that row as their parent.
// MDK writes the NIP-22 root and parent tags. A parent can itself be a
// thread message, so threads nest to any depth.
// Back (or Escape with an empty composer) pops one level.
package main

import "core:fmt"
import "core:strings"

import "nendo"
import rl "sdlrl"

THREAD_KICK :: f32(26) // px the timeline slides in from on push/pop

@(private)
Thread_Root :: struct {
	id, group:   string,
	jump_unread: int,
}

thread_cur :: proc(ui: ^Ui_State) -> string {
	return len(ui.thread_stack) > 0 ? ui.thread_stack[len(ui.thread_stack) - 1].id : ""
}

@(private)
thread_source :: proc(ui: ^Ui_State) -> string {
	return len(ui.thread_stack) > 0 ? ui.thread_stack[len(ui.thread_stack) - 1].group : ""
}

@(private)
thread_contains :: proc(ui: ^Ui_State, parent, group: string) -> bool {
	return parent == thread_cur(ui) && (parent == "" || group == thread_source(ui))
}

@(private)
current_jump_unread :: proc(ui: ^Ui_State) -> ^int {
	if len(ui.thread_stack) == 0 {return &ui.jump_unread}
	return &ui.thread_stack[len(ui.thread_stack) - 1].jump_unread
}

@(private)
clear_jump_unread :: proc(ui: ^Ui_State) {
	ui.jump_unread = 0
	for &root in ui.thread_stack {root.jump_unread = 0}
}

// Ancestors stay parked at the thread root, even when the open view follows its tail.
@(private)
count_jump_arrival :: proc(ui: ^Ui_State, parent, group: string, follow: bool) {
	if parent == "" {
		if !follow || len(ui.thread_stack) > 0 {ui.jump_unread += 1}
		return
	}
	for &root, i in ui.thread_stack {
		if root.id == parent && root.group == group {
			if !follow || i < len(ui.thread_stack) - 1 {root.jump_unread += 1}
			return
		}
	}
}

@(private)
Thread_Placement :: enum {
	Checking,
	Ready,
	Unavailable,
	Error,
}

@(private)
thread_placement_state :: proc(ui: ^Ui_State) -> Thread_Placement {
	if thread_cur(ui) == "" {return .Ready}
	if !timeline_group_scope(ui, timeline_job) ||
	   !timeline_group_matches(ui, thread_source(ui)) {return .Error}
	return ui.thread_placement
}

thread_can_send :: proc(ui: ^Ui_State) -> bool {
	return(
		thread_placement_state(ui) == .Ready &&
		!message_group_reinitialized(ui, composer_message_group(ui)) \
	)
}

@(private)
thread_placement_text :: proc(placement: Thread_Placement) -> string {
	#partial switch placement {
	case .Checking:
		return tr("Checking the original message…")
	case .Unavailable:
		return tr("Original message unavailable")
	case .Error:
		return tr("Couldn't check the original message. Please try again.")
	}
	return ""
}

thread_send_paused :: proc(ui: ^Ui_State) -> bool {
	group := composer_message_group(ui)
	if group != "" && message_group_reinitialized(ui, group) {
		toast(ui, tr(REINITIALIZED_SEND_TEXT))
		return true
	}
	placement := thread_placement_state(ui)
	if placement == .Ready && group == "" {
		toast(ui, tr("Original message unavailable"))
		return true
	}
	if placement == .Ready {return false}
	toast(ui, thread_placement_text(placement))
	return true
}

thread_push :: proc(ui: ^Ui_State, root_id, source_group: string) {
	group := message_group(ui, source_group)
	if group == "" || (source_group == "" && len(notes_sources(ui)) > 1) {return}
	if root_id == thread_cur(ui) && group == thread_source(ui) {
		return // the open thread's own root plate can't re-push it
	}
	if ui.location_open {geo_picker_close(ui)}
	poll_close(ui)
	timestamp_picker_close(ui)
	append(&ui.thread_stack, Thread_Root{id = strings.clone(root_id), group = strings.clone(group)})
	thread_check_placement(ui)
	clear_reply(ui)
	quick_react_new_route(ui)
	close_reinitialized_composer(ui)
	ui.scroll_pending = true
	thread_kick()
}

thread_back :: proc(ui: ^Ui_State) {
	if len(ui.thread_stack) == 0 {
		return
	}
	if ui.location_open {geo_picker_close(ui)}
	poll_close(ui)
	timestamp_picker_close(ui)
	root := pop(&ui.thread_stack)
	jump_set(ui, root.id, root.group)
	gs_flash_jump(ui, root.id, root.group)
	delete(root.id); delete(root.group)
	clear_reply(ui)
	quick_react_new_route(ui)
	thread_check_placement(ui)
	close_reinitialized_composer(ui)
	ui.scroll_pending = false
	thread_kick()
}

thread_clear :: proc(ui: ^Ui_State) {
	if ui.location_open {geo_picker_close(ui)}
	poll_close(ui)
	timestamp_picker_close(ui)
	if len(ui.thread_stack) == 0 {return}
	for root in ui.thread_stack {
		delete(root.id); delete(root.group)
	}
	clear(&ui.thread_stack)
	clear_reply(ui)
	quick_react_new_route(ui)
	thread_check_placement(ui)
}

// The route transition: kick the slide offset, anim_to eases it home.
@(private = "file")
thread_kick :: proc() {
	if motion_on() {
		anim_vals[nendo.id("ThreadSlide").id] = {
			v     = THREAD_KICK,
			frame = anim_frame,
		}
	}
}

thread_slide :: proc() -> f32 {
	return 0 // the chat box does not animate; routes land in place
}

// Breadcrumb bar under the chat header while a thread is open: back
// chevron, depth, and the root's one-line summary.
thread_bar :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("ThreadBar"))(
	{
		width = nendo.grow(),
		padding = {left = 8, right = 14, top = 6, bottom = 6},
		gap = 8,
		align = {y = .Center},
		color = RAIL_BG,
	},
	) {
		cast_shade(nendo.id("ThreadBar"), .Down, 14, 0.35)
		if !single_pane(
			
		) {if nendo.box(nendo.id("ThreadBack"))({width = nendo.fit(min = tap_size() ? tap_min() : 0), height = nendo.fit(min = tap_size() ? tap_min() : 0), padding = {left = 10, right = 10, top = 4, bottom = 4}, align = {x = .Center, y = .Center}, color = hovered() ? HOVER : {}, radius = rr(6)}) {
				nendo.text("‹", {font = FONT_TITLE, size = 16, color = TEXT})
			}}
		nendo.text(ICON_COMMENTS, {font = FONT_ICON, size = 12, color = ACCENT})
		if len(ui.thread_stack) > 1 {
			nendo.text(
				fmt.tprintf("%s · %d", tr("Thread"), len(ui.thread_stack)),
				{font = FONT_TITLE, size = 14, color = TEXT},
			)
		} else {
			nendo.text(tr("Thread"), {font = FONT_TITLE, size = 14, color = TEXT})
		}
		cur := thread_cur(ui)
		for msg in ui.messages {
			if msg.id != cur || msg.group != thread_source(ui) {
				continue
			}
			if nendo.box(nendo.id("ThreadSummary"))({width = nendo.grow(), clip = {x = true}}) {
				nendo.text(
					text_ellipsis(
						fmt.tprintf("%s: %s", msg.sender, msg_preview(msg)),
						max(1, page_w(ui) - 160),
						FONT_BODY,
						12,
					),
					{font = FONT_BODY, size = 12, color = TEXT_LO, wrap = .None},
				)
			}
			break
		}
	}
}

// The root message pinned at the top of a thread view, above the
// replies, so the sub-conversation keeps its subject in sight.
thread_root_plate :: proc(ui: ^Ui_State, hold_media: bool) {
	cur := thread_cur(ui)
	for msg, i in ui.messages {
		if msg.id != cur || msg.group != thread_source(ui) {
			continue
		}
		ui.timeline_root = i
		timeline_draw_body(u32(i), msg, .Full, hold_media)
		if nendo.box(nendo.id("ThreadRootRule"))(
		{
			width = nendo.grow(),
			align = {x = .Center},
			padding = {left = 16, right = 16, top = 4, bottom = 2},
		},
		) {
			nendo.text(
				tr("• THREAD •"),
				{font = FONT_MONO, size = 10, color = ACCENT_DIM, spacing = 2},
			)
		}
		return
	}
}

// ── Cast shadows ────────────────────────────────────────────────────
//
// SDL_Renderer has no shaders; a drop shadow is one gradient quad
// (per-vertex color) mounted floating along the casting edge, the same
// Custom-command ride the glow halos use.

Shade_Dir :: enum u8 {
	Left, // panel casting left onto content (dark at the right edge)
	Down, // header/bar casting down onto content (dark at the top edge)
}

Shade_View :: struct {
	kind:  Model_Kind, // .Shade; must stay the first field
	dir:   Shade_Dir,
	alpha: f32, // 0..1 at the dark edge
}

SHADE_SALT :: u32(0x73686164)

// A shadow along one edge of `parent`, declared inside it. Sized from
// the parent's previous box like the glow, so the first frame is dark.
cast_shade :: proc(parent: nendo.Id, dir: Shade_Dir, span: f32, alpha: f32) {
	box, ok := element_box(parent)
	if !ok || alpha <= 0.01 || !motion_on() {
		return
	}
	view := new(Shade_View, context.temp_allocator)
	view^ = {
		kind  = .Shade,
		dir   = dir,
		alpha = clamp(alpha, 0, 1),
	}
	id := parent
	id.id ~= SHADE_SALT
	down := dir == .Down
	if nendo.box(id)(
	{
		width = nendo.fixed(down ? box.width : span),
		height = nendo.fixed(down ? span : box.height),
		floating = {
			attach_to = .Parent,
			z = 4,
			attach = down ? {element = .Left_Top, parent = .Left_Bottom} : {element = .Right_Top, parent = .Left_Top},
		},
		custom = view,
	},
	) {}
}

shade_draw :: proc(view: ^Shade_View, bounds: nendo.Rect) {
	lucent := rl.FColor{0, 0, 0, 0}
	dark := rl.FColor{0, 0, 0, view.alpha}
	x0, x1 := bounds.x, bounds.x + bounds.width
	y0, y1 := bounds.y, bounds.y + bounds.height
	verts: [6]rl.Vertex
	if view.dir == .Left {
		// Dark against the caster's edge on the right, fading left.
		verts = {
			{position = {x0, y0}, color = lucent},
			{position = {x1, y0}, color = dark},
			{position = {x0, y1}, color = lucent},
			{position = {x1, y0}, color = dark},
			{position = {x1, y1}, color = dark},
			{position = {x0, y1}, color = lucent},
		}
	} else {
		// Dark against the caster's edge on top, fading down.
		verts = {
			{position = {x0, y0}, color = dark},
			{position = {x1, y0}, color = dark},
			{position = {x0, y1}, color = lucent},
			{position = {x1, y0}, color = dark},
			{position = {x1, y1}, color = lucent},
			{position = {x0, y1}, color = lucent},
		}
	}
	rl.DrawTrianglesClipped(verts[:], bounds.x, bounds.y, bounds.width, bounds.height)
}
