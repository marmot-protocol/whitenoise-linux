package main

import "core:fmt"
import "core:strings"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(private)
reaction_chip_id :: proc(message: u32, emoji: string) -> nendo.Id {
	return nendo.id("MsgReactionChip", nendo.id(emoji, message).id)
}

@(private = "file")
REACTION_SENDER_GAP :: 6

@(private = "file")
reaction_sender :: proc(sender: string, width: f32, ink: nendo.Color, size: u16, side: f32) {
	name := strings.trim_space(mention_label(sender))
	if end := strings.index_any(name, "\r\n"); end >= 0 {name = name[:end]}
	photo := person_picture(sender, profile_info(g_client, sender).pic_url)
	avatar("ReactionSenderAvatar", nendo.open_id(), sender, name, side, photo)
	nendo.text(
		text_ellipsis(name, width - side - REACTION_SENDER_GAP, FONT_BODY, size),
		{font = FONT_BODY, size = size, color = ink, wrap = .None},
	)
}

// The chip whose peek was drawn last, and whether the pointer opened it,
// so the pointer can leave the chip for the card without closing it.
// A card opened by keyboard focus alone never holds the pointer.
@(private = "file")
reaction_peek_chip: u32
@(private = "file")
reaction_peek_pointed: bool

// The peek row under the pointer, rebound every build: a reactor opens
// their profile, the FROM row opens its emoji set, Add imports the emoji
// from it, and "+N more" (all fields but message empty) opens the list.
@(private)
reaction_peek_hover: struct {
	message: string,
	group:   string,
	sender:  string,
	set:     string, // the set's "30030:<author>:<d>" coordinate
	add:     string, // with set: the shortcode to import from it
}

// True while the pointer rests on the peek a chip opened by hover.
@(private)
reaction_peek_held :: proc(chip: nendo.Id) -> bool {
	return(
		reaction_peek_pointed &&
		reaction_peek_chip == chip.id &&
		nendo.pointer_over(nendo.id("ReactionPeek")) \
	)
}

// Where a custom reaction's art comes from: an imported set (with its
// coordinate, so the card can link it), the user's own file, or the set
// a received reaction named (`addable`: this device lacks the emoji).
// "" for plain and built-in emoji, which are part of the app, and for a
// received shortcode whose reaction named no set.
@(private = "file")
reaction_emoji_source :: proc(emoji: string) -> (title, coordinate: string, addable: bool) {
	code, custom := emoji_shortcode(emoji)
	if !custom {return}
	if name := emoji_file_for(code); name != "" {
		title, _, coordinate = emoji_source_for(name)
		if coordinate != "" {
			// A set whose d tag no naddr can carry is named but not linked.
			title = title != "" ? title : tr("Emoji set")
			return title, emoji_set_address_ok(coordinate) ? coordinate : "", false
		}
		return tr("Your emoji"), "", false
	}
	coordinate = remote_emoji_sets[code]
	if coordinate == "" {return}
	// A set browsed this session has its title; otherwise its d tag.
	for set in g_ui.emoji_sets {
		if set.coordinate == coordinate {return set.title, coordinate, true}
	}
	identifier := coordinate[len("30030:") + 65:]
	return identifier != "" ? identifier : tr("Emoji set"), coordinate, true
}

// Hover card over a reaction chip: the emoji and its count, who sent
// it, and where a custom emoji's art comes from. Opened by the pointer
// (`pointed`), it takes the pointer: a transparent bridge spans the gap
// to the chip, and the card stays open while the pointer is on either.
// Opened by keyboard focus alone, clicks pass through it.
//
//   ╭──────────────────────────╮
//   │ ▣  3 reactions           │
//   │    :party:               │
//   ├──────────────────────────┤
//   │ ◉ alice                  │  click: their profile
//   │ ◉ bob                    │
//   │ +1 more                  │  click: reaction details
//   ├──────────────────────────┤
//   │ FROM           [ + Add ] │  click FROM: the set in Settings;
//   │ Vector Pixel Pack        │  Add, for an emoji this device
//   ╰──────────────────────────╯  lacks, imports it from the set
//          ┊ bridge ┊
//          [ ▣ 3 ]
@(private)
reaction_peek :: proc(
	id: nendo.Id,
	strip: nendo.Id,
	message: string,
	chip: Reaction_Ui,
	pointed: bool,
	group := "",
) {
	anchor := nendo.element(id)
	if !anchor.found {return}
	view := nendo.element(nendo.id("Timeline")).rect
	if g_ui.timeline_focus.id.id == id.id &&
	   !timeline_button_visible(id, reaction_clip(view, strip)) {return}
	PEEK_ROWS :: 5
	HEAD_H :: 52
	ROW_H :: 32
	FOOT_H :: 52
	GAP :: 6
	senders := chip.senders
	shown := min(PEEK_ROWS, len(senders))
	more := len(senders) - shown
	source, set, addable := reaction_emoji_source(chip.emoji)
	code, custom := emoji_shortcode(chip.emoji)
	width := min(f32(240), view.width - 16)
	height := f32(HEAD_H + 1 + 8 + (shown + int(more > 0)) * ROW_H)
	if source != "" {height += 1 + FOOT_H}
	r := anchor.rect
	above := r.y - height - GAP >= view.y + 8
	y := above ? r.y - height - GAP : r.y + r.height
	x := clamp(r.x + (r.width - width) / 2, view.x + 8, view.x + view.width - width - 8)
	top := clamp(y, 8, max(8, f32(rl.GetScreenHeight()) / UI_ZOOM - height - GAP - 8))
	reaction_peek_chip, reaction_peek_pointed = id.id, pointed
	if nendo.box(nendo.id("ReactionPeek"))(
	{
		width = nendo.fixed(width),
		direction = .Column,
		padding = {top = above ? 0 : GAP, bottom = above ? GAP : 0},
		floating = {
			attach_to = .Root,
			z = 18,
			offset = {x, top},
			pointer = pointed ? .Capture : .Passthrough,
		},
	},
	) {
		if nendo.box(nendo.id("ReactionPeekCard"))(
		{
			width = nendo.grow(),
			direction = .Column,
			color = CARD,
			radius = rr(10),
			border = {color = ELEVATED_BORDER, width = bw()},
		},
		) {
			if nendo.box(nendo.id("ReactionPeekHead"))(
			{
				width = nendo.grow(),
				height = nendo.fixed(HEAD_H),
				padding = {left = 12, right = 12},
				gap = 10,
				align = {y = .Center},
			},
			) {
				if tex := emoji_tex(chip.emoji); tex != nil {
					if nendo.box()({width = nendo.fixed(28), aspect = 1, image = tex}) {}
				} else if !custom {
					nendo.text(
						chip.emoji,
						{font = FONT_BODY, size = 22, color = TEXT, wrap = .None},
					)
				}
				if nendo.box()({width = nendo.grow(), direction = .Column, gap = 2}) {
					nendo.text(
						fmt.tprintf(
							tr(len(senders) == 1 ? N_("%d reaction") : N_("%d reactions")),
							len(senders),
						),
						{font = FONT_BODY, size = 13, color = TEXT_DIM, wrap = .None},
					)
					if custom {
						nendo.text(
							text_ellipsis(fmt.tprintf(":%s:", code), width - 74, FONT_BODY, 11),
							{font = FONT_BODY, size = 11, color = TEXT_LO, wrap = .None},
						)
					}
				}
			}
			if nendo.box()({width = nendo.grow(), height = nendo.fixed(1), color = DIVIDER}) {}
			if nendo.box()({width = nendo.grow(), direction = .Column, padding = nendo.pad(4)}) {
				for sender, i in senders[:shown] {
					if nendo.box(nendo.id("ReactionPeekSender", u32(i)))(
					{
						width = nendo.grow(),
						height = nendo.fixed(ROW_H),
						padding = {left = 8, right = 8},
						gap = REACTION_SENDER_GAP + 2,
						align = {y = .Center},
						color = pointed && hovered() ? HOVER : {},
						radius = rr(6),
					},
					) {
						if pointed && hovered() {reaction_peek_hover = {
								message = message,
								sender  = sender,
							}}
						reaction_sender(sender, width - 24, TEXT, 13, 22)
					}
				}
				if more > 0 {
					if nendo.box(nendo.id("ReactionPeekMore"))(
					{
						width = nendo.grow(),
						height = nendo.fixed(ROW_H),
						padding = {left = 8, right = 8},
						align = {y = .Center},
						color = pointed && hovered() ? HOVER : {},
						radius = rr(6),
					},
					) {
						if pointed && hovered() {reaction_peek_hover = {
								message = message,
								group   = group,
							}}
						nendo.text(
							fmt.tprintf(tr("+%d more"), more),
							{font = FONT_BODY, size = 12, color = TEXT_DIM, wrap = .None},
						)
					}
				}
			}
			if source != "" {
				if nendo.box()({width = nendo.grow(), height = nendo.fixed(1), color = DIVIDER}) {}
				if nendo.box()(
				{
					width = nendo.grow(),
					padding = {left = 4, right = 8, top = 4, bottom = 4},
					gap = 4,
					align = {y = .Center},
				},
				) {
					link := set != ""
					title_w := width - 28 - (link ? 22 : 0) - (addable ? 80 : 0)
					if nendo.box(nendo.id("ReactionPeekSet"))(
					{
						width = nendo.grow(),
						height = nendo.fixed(FOOT_H - 8),
						padding = {left = 8, right = 8},
						gap = 8,
						align = {y = .Center},
						color = link && pointed && hovered() ? HOVER : {},
						radius = rr(6),
					},
					) {
						// The coordinate borrows emoji_sources or remote_emoji_sets,
						// which a drain between this build and the click can free.
						if link && pointed && hovered() {
							reaction_peek_hover = {
								message = message,
								set     = strings.clone(set, context.temp_allocator),
							}
						}
						if nendo.box()({width = nendo.grow(), direction = .Column, gap = 2}) {
							nendo.text(tr("FROM"), {font = FONT_BODY, size = 10, color = TEXT_LO})
							nendo.text(
								text_ellipsis(source, title_w, FONT_BODY, 13),
								{
									font = FONT_BODY,
									size = 13,
									color = link ? ACCENT : TEXT,
									wrap = .None,
								},
							)
						}
						if link {
							nendo.text(ICON_RIGHT, {font = FONT_ICON, size = 11, color = TEXT_DIM})
						}
					}
					if addable {reaction_peek_add(message, set, code, pointed)}
				}
			}
		}
	}
}

// Add on a received emoji's card: imports that one emoji from the set
// its reaction named. While it runs the button spins; another emoji set
// job leaves it disabled.
@(private = "file")
reaction_peek_add :: proc(message, set, code: string, pointed: bool) {
	job := g_ui.emoji_sets_job
	adding := job != nil && job.op == .Add && job.code == code
	busy := job != nil || g_ui.emoji_save != nil
	ready := !busy && pointed
	if nendo.box(nendo.id("ReactionPeekAdd"))(
	{
		height = nendo.fixed(30),
		padding = {left = 10, right = 12},
		gap = 6,
		align = {y = .Center},
		color = ready && hovered() ? HOVER : ROW_BG,
		radius = rr(8),
		border = {color = ELEVATED_BORDER, width = bw()},
	},
	) {
		if adding {
			emoji_sets_spinner("ReactionPeekAddSpin")
			nendo.text(tr("Adding…"), {font = FONT_BODY, size = 13, color = TEXT_DIM})
		} else {
			if ready && hovered() {
				reaction_peek_hover = {
					message = message,
					set     = strings.clone(set, context.temp_allocator),
					add     = code,
				}
			}
			ink := busy ? TEXT_LO : TEXT
			nendo.text("+", {font = FONT_BODY, size = 16, color = ink})
			nendo.text(tr("Add"), {font = FONT_BODY, size = 13, color = ink})
		}
	}
}

@(private)
handle_reaction_peek_click :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	hit := reaction_peek_hover
	reaction_peek_hover = {}
	if hit.message == "" || !mouse_released() {return}
	switch {
	case hit.add != "":
		naddr := coordinate_naddr(hit.set)
		defer delete(naddr)
		emoji_sets_job_start(ui, .Add, address = naddr, code = hit.add)
		if ui.emoji_sets_job != nil && ui.emoji_sets_job.op == .Add {
			set_status(ui, fmt.aprintf(tr("Adding :%s:..."), hit.add), .Info)
		}
	case hit.set != "":
		reaction_open_emoji_set(ui, client, hit.set)
	case hit.sender != "":
		open_peer(
			ui,
			client,
			hit.sender,
			profile_label(client, hit.sender),
			profile_info(client, hit.sender).pic_url,
		)
	case:
		reaction_modal_open(ui, hit.message, {}, hit.group)
	}
}

// Show an emoji set in Settings > Chats, fetched by its address the same
// way a pasted naddr is. A fetch already running keeps the address in
// the field for Refresh.
@(private = "file")
reaction_open_emoji_set :: proc(ui: ^Ui_State, client: ^marmot.Client, coordinate: string) {
	naddr := coordinate_naddr(coordinate)
	if naddr == "" {return}
	defer delete(naddr)
	settings_open(ui, client, .Chats, anchor = "EmojiSetsBrowse")
	ui.emoji_sets_open = true
	ui.emoji_sets_selected = -1
	clear(&ui.emoji_sets_query)
	append(&ui.emoji_sets_query, naddr)
	emoji_sets_job_start(ui, .Browse)
}

@(private)
has_reaction_senders :: proc(reactions: []Reaction_Ui) -> bool {
	for chip in reactions {
		if len(chip.senders) > 0 {return true}
	}
	return false
}

@(private = "file")
timeline_message_pointer :: proc(ui: ^Ui_State, messages: []Msg_Ui) -> Timeline_Press {
	for &msg in messages {
		if message_menu_allowed(ui, msg) {
			id := message_more_id(msg.id, msg.group)
			// Only the full-size button is shown on touch rows. The smaller
			// desktop overlay must leave swipes and long presses alone.
			if nendo.pointer_over(id) &&
			   (!rl.TouchActive() ||
					   nendo.element(id).rect.height >= tap_min() - 0.5) {return {id = id.id}}
		}
		if url := giphy_message_url(msg.body); !msg.deleted && url != "" {
			id := giphy_load_id(msg.id, msg.group, url)
			if nendo.pointer_over(id) {return {id.id, true}}
		}
	}
	return {}
}

@(private)
reaction_modal_open :: proc(
	ui: ^Ui_State,
	message: string,
	return_to: Timeline_Control,
	group := "",
) {
	fan_cancel()
	if ui.mention_active {
		ui.mention_dismissed = ui.mention_at_b
		ui.mention_active = false
	}
	if ui.shortcode_active {
		ui.shortcode_dismissed = ui.shortcode_at_b
		ui.shortcode_active = false
	}
	if slash_open(ui) {ui.slash.dismissed = true}
	// Outgoing popovers must not capture clicks over the modal.
	for name in ([]string{"CtxMenu", "MentionPop", "ShortcodePop", "FxPanel"}) {
		delete_key(&opens, nendo.id(name).id)
	}
	scroll_residual = {}
	ui.reaction_details_id, ui.reaction_details_group = message, group
	ui.reaction_return = return_to
	ui.timeline_focus = {}
	kb_focus = "ReactionDetailsClose"
}

@(private = "file")
pending_retry_at :: proc(ui: ^Ui_State) -> ^Pending_Send {
	for &p in ui.pending {
		if p.failed &&
		   thread_contains(ui, p.thread, p.group_id) &&
		   pending_in_timeline(ui, p) &&
		   nendo.pointer_over(pending_retry_id(p.ticket)) &&
		   pending_send_allowed(ui, p) {
			return &p
		}
	}
	return nil
}

@(private)
timeline_pointer :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	pressed := mouse_pressed()
	if !pressed && ui.timeline_press.id == 0 {return false}
	available :=
		ui.page == .Chats &&
		ui.selected >= 0 &&
		ui.selected < len(ui.chats) &&
		ui.row_menu < 0 &&
		ui.member_menu < 0 &&
		!ui.ctx_open &&
		!ui.mi_open &&
		!ui.show_members &&
		!ui.add_account_open &&
		!ui.new_chat_open &&
		!ui.compose_more &&
		!ui.fx_open &&
		!ui.chat_head_menu &&
		!settings_modal(ui) &&
		!modal_open(ui) &&
		!ui.picker_open &&
		!ui.folder_menu_open
	travel, left_released := rl.GetLeftReleaseTravel()
	released := left_released || forced_release
	if pressed {
		ui.timeline_press = {}
		if !available {return false}
		position := nendo.pointer().position
		press_at, release_at := position, position
		if released && !forced_press && !forced_release && !test_pointer_on {
			press, release := rl.GetLeftClickPoints()
			press_at = transmute(nendo.Vector2)press / UI_ZOOM
			release_at = transmute(nendo.Vector2)release / UI_ZOOM
		}
		if press_at != position {nendo.set_pointer(press_at, .Down)}
		if p := pending_retry_at(ui); p != nil {
			ui.timeline_press = {
				id = pending_retry_id(p.ticket).id,
			}
		} else {
			ui.timeline_press = timeline_message_pointer(ui, ui.messages[:])
			// A worker may replace the rows before the displayed layout is hit-tested.
			if ui.timeline_press.id ==
			   0 {ui.timeline_press = timeline_message_pointer(ui, retired_messages[:])}
		}
		if press_at != position || release_at != position {nendo.set_pointer(release_at, .Up)}
	}
	held := ui.timeline_press
	if held.id == 0 {return false}
	if released {
		press_id := held.id
		ui.timeline_press = {}
		// SDL may deliver a swipe and lift together, before scroll observes the move.
		if held.allow_scroll && !forced_release && travel > DRAG_MIN * UI_ZOOM {return true}
		if available && mouse_released() && nendo.pointer_over({id = press_id}) {
			if p := pending_retry_at(ui); p != nil && pending_retry_id(p.ticket).id == press_id {
				retry_pending(ui, client, p)
				return true
			}
			for &msg in ui.messages {
				if message_menu_allowed(ui, msg) &&
				   message_more_id(msg.id, msg.group).id == press_id {
					open_msg_menu(ui, msg.id, .Button, msg.group)
					break
				}
				if url := giphy_message_url(msg.body);
				   !msg.deleted &&
				   url != "" &&
				   giphy_load_id(msg.id, msg.group, url).id == press_id {
					giphy_load(url, .Manual)
					break
				}
			}
		}
	} else if !rl.IsMouseButtonDown(.LEFT) && !pressed {
		ui.timeline_press = {}
		return false
	}
	// The GIF button tracks a possible tap without claiming the scroll gesture.
	return released || !held.allow_scroll
}

@(private = "file")
reaction_clip :: proc(view: nendo.Rect, strip: nendo.Id) -> nendo.Rect {
	row := nendo.element(strip).rect
	left := max(view.x, row.x)
	return {left, view.y, min(view.x + view.width, row.x + row.width) - left, view.height}
}

@(private = "file")
reveal_reaction_focus :: proc(control: Timeline_Control, view: nendo.Rect) {
	if control.strip.id == 0 {return}
	strip := nendo.scroll(control.strip)
	if !strip.found {return}
	clip := reaction_clip(view, control.strip)
	box := nendo.element(control.id).rect
	strip.position.x += max(0, clip.x - box.x) - max(0, box.x + box.width - clip.x - clip.width)
}

@(private)
restore_timeline_focus :: proc(ui: ^Ui_State, control: Timeline_Control) {
	timeline := nendo.id("Timeline")
	if !nendo.element(control.id).found {
		ui.timeline_focus = {
			id = timeline,
		}
		return
	}
	ui.timeline_focus = control
	scroll_into_view(timeline, control.id)
	reveal_reaction_focus(control, nendo.element(timeline).rect)
}

@(private = "file")
timeline_button_visible :: proc(id: nendo.Id, view: nendo.Rect) -> bool {
	button := nendo.element(id)
	return(
		button.found &&
		button.rect.x >= view.x - 0.5 &&
		button.rect.x + button.rect.width <= view.x + view.width + 0.5 &&
		button.rect.y >= view.y - 0.5 &&
		button.rect.y + button.rect.height <= view.y + view.height + 0.5 \
	)
}

@(private)
timeline_keys :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	if ui.show_members {return false}
	focus := ui.timeline_focus
	focused := focus.id.id != 0
	if handle_message_pin(ui, client) {return true}
	if !focused &&
	   (ui.focus == .Filter ||
			   ui.poll_open ||
			   ui.timestamp.open ||
			   ui.compose_more ||
			   ui.fx_open ||
			   ui.chat_head_menu ||
			   ui.mention_active ||
			   ui.shortcode_active ||
			   slash_open(ui) ||
			   voice_active()) {
		return false
	}
	if focused && rl.IsKeyPressed(.ESCAPE) {
		ui.timeline_focus = {}
		ui.timeline_retry_back = {}
		return true
	}
	step := tab_step()
	menu_key := focused && shift_down() && rl.IsKeyPressed(.F10)
	activate := focused && (menu_key || rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.SPACE))
	if !focused && step == 0 {return false}

	timeline := nendo.id("Timeline")
	view := nendo.element(timeline).rect
	focus_view := focus.strip.id != 0 ? reaction_clip(view, focus.strip) : view
	if focused && focus.id != timeline && !timeline_button_visible(focus.id, focus_view) {
		ui.timeline_retry_back = {}
		// A refresh or scroll can remove the focused control without a keypress.
		focus = {
			id = timeline,
		}
		ui.timeline_focus = focus
	}
	if focus.id == timeline && step == 0 {return true}
	if step == 0 && !activate {return focused}

	first, next, visible_message: Timeline_Control
	found_focus, focus_is_retry, first_is_retry, next_is_retry := false, false, false, false
	// Retry follows the visible message controls and remains tabbable offscreen.
	count := len(ui.messages) + len(ui.pending)
	for i in 0 ..< count {
		index := step < 0 ? count - i - 1 : i
		is_retry := index >= len(ui.messages)
		msg: ^Msg_Ui
		retry: ^Pending_Send
		seed: u32
		strip: nendo.Id
		clip: nendo.Rect
		gif_url: string
		reaction_start := 1
		slots := 1
		if is_retry {
			retry = &ui.pending[index - len(ui.messages)]
			if !retry.failed ||
			   !thread_contains(ui, retry.thread, retry.group_id) ||
			   !pending_in_timeline(ui, retry^) ||
			   !pending_send_allowed(ui, retry^) {continue}
		} else {
			msg = &ui.messages[index]
			if !msg.deleted {
				gif_url = giphy_message_url(msg.body)
				if gif_url != "" {reaction_start += 1}
			}
			slots = reaction_start + len(msg.reactions)
			if len(msg.reactions) > 0 {
				seed = message_seed(msg.id, msg.group)
				strip = nendo.id("MsgReactions", seed)
				clip = reaction_clip(view, strip)
			}
		}
		for j in 0 ..< slots {
			slot := step < 0 ? slots - j - 1 : j
			id: nendo.Id
			candidate := Timeline_Control{}
			if is_retry {
				id = pending_retry_id(retry.ticket)
				button := nendo.element(id)
				if !button.found ||
				   button.rect.x < view.x - 0.5 ||
				   button.rect.x + button.rect.width > view.x + view.width + 0.5 {continue}
			} else if slot == 0 {
				if !message_menu_allowed(ui, msg^) {continue}
				id = message_more_id(msg.id, msg.group)
				if !timeline_button_visible(id, view) {continue}
			} else if slot < reaction_start {
				id = giphy_load_id(msg.id, msg.group, gif_url)
				if !timeline_button_visible(id, view) {continue}
			} else {
				chip := &msg.reactions[slot - reaction_start]
				if len(chip.senders) == 0 {continue}
				id = reaction_chip_id(seed, chip.emoji)
				box := nendo.element(id)
				if !box.found ||
				   box.rect.width > clip.width + 0.5 ||
				   box.rect.y < view.y - 0.5 ||
				   box.rect.y + box.rect.height > view.y + view.height + 0.5 {continue}
				candidate.strip = strip
			}
			candidate.id = id
			if !is_retry && visible_message.id.id == 0 {visible_message = candidate}
			if first.id.id == 0 {first, first_is_retry = candidate, is_retry}
			if id.id == focus.id.id {
				if step == 0 {
					if is_retry {
						if menu_key {return true}
						ui.timeline_focus = {}
						ui.timeline_retry_back = {}
						retry_pending(ui, client, retry)
					} else if slot == 0 || menu_key {
						if message_menu_allowed(
							ui,
							msg^,
						) {open_msg_menu(ui, msg.id, .Keyboard, msg.group)}
					} else if slot < reaction_start {
						giphy_load(gif_url, .Manual)
					} else {
						reaction_modal_open(ui, msg.id, focus, msg.group)
					}
					return true
				}
				found_focus, focus_is_retry = true, is_retry
			} else if found_focus {
				next, next_is_retry = candidate, is_retry
				break
			}
		}
		if next.id.id != 0 {break}
	}
	if activate {
		ui.timeline_focus = {
			id = timeline,
		}
		ui.timeline_retry_back = {}
		return true
	}
	target := found_focus ? next : first
	retry_target := target.id.id != 0 && (found_focus ? next_is_retry : first_is_retry)
	if scroll := nendo.scroll(timeline); scroll.found {
		// Remember where the previous control was before Retry scrolls the timeline.
		if retry_target && found_focus && !focus_is_retry {
			ui.timeline_retry_back = {focus, scroll.position.y}
		} else if retry_target && !found_focus && step < 0 {
			ui.timeline_retry_back = {visible_message, scroll.position.y}
		} else if !retry_target &&
		   step < 0 &&
		   focus_is_retry &&
		   ui.timeline_retry_back.focus.id.id != 0 {
			target = ui.timeline_retry_back.focus
			scroll.position.y = ui.timeline_retry_back.y
		}
	}
	if !retry_target {ui.timeline_retry_back = {}}
	ui.timeline_focus = target
	if retry_target {scroll_into_view(timeline, target.id)}
	reveal_reaction_focus(target, view)
	return focused || target.id.id != 0
}

REACTION_LINE_H :: f32(24)

@(private)
reaction_details_modal :: proc(ui: ^Ui_State) {
	chips: []Reaction_Ui
	for msg in ui.messages {
		if msg.id != ui.reaction_details_id || msg.group != ui.reaction_details_group {continue}
		chips = msg.reactions[:]
		break
	}
	count := 0
	for chip in chips {
		if len(chip.senders) > 0 {count += 1 + len(chip.senders)}
	}

	width := fit_w(360)
	panel := nendo.id("ReactionDetailsModal")
	if nendo.box(panel)(
	{
		width = nendo.fixed(width),
		direction = .Column,
		padding = nendo.pad(16),
		gap = 10,
		color = CARD,
		radius = rr(12),
		border = {color = ELEVATED_BORDER, width = bw()},
		floating = {
			attach_to = .Root,
			z = 11,
			attach = {element = .Center_Center, parent = .Center_Center},
		},
	},
	) {
		if nendo.box(nendo.id("ReactionDetailsHead"))(
		{width = nendo.grow(), align = {y = .Center}},
		) {
			nendo.text(tr("Reaction details"), {font = FONT_TITLE, size = 18, color = TEXT})
			if nendo.box()({width = nendo.grow()}) {}
			size := tap_size() ? tap_min() : 24
			if nendo.box(nendo.id("ReactionDetailsClose"))(
			{
				width = nendo.fixed(size),
				height = nendo.fixed(size),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(6),
				border = kb_focus == "ReactionDetailsClose" ? kb_ring(ACCENT) : {},
			},
			) {
				nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 12, color = TEXT_DIM})
				if hovered() {tooltip(tr("Close"))}
			}
		}
		if count == 0 {
			nendo.text(
				tr("No reactions to show."),
				{font = FONT_BODY, size = 13, color = TEXT_DIM},
			)
			return
		}
		list := nendo.id("ReactionDetailsList")
		if nendo.box(list)(
		{
			width = nendo.grow(),
			height = nendo.fixed(min(f32(count) * REACTION_LINE_H, max(1, modal_h(500) - 88))),
			direction = .Column,
			clip = {x = true, y = true, scroll = true},
		},
		) {
			reaction_details_lines(chips, count, width - 60)
		}
		scrollbar(list, 12)
	}
}

@(private = "file")
reaction_details_lines :: proc(chips: []Reaction_Ui, count: int, width: f32) {
	rows := nendo.virtual_rows(nendo.id("ReactionDetailsRows"), count, REACTION_LINE_H)
	start := 0
	for chip in chips {
		if start >= rows.end {break}
		if len(chip.senders) == 0 {continue}
		end := start + 1 + len(chip.senders)
		for i in min(end, max(start, rows.first)) ..< min(end, rows.end) {
			header := i == start
			if nendo.box(nendo.id("ReactionDetailsLine", u32(i)))(
			{
				width = nendo.grow(),
				height = nendo.fixed(REACTION_LINE_H),
				align = {y = .Center},
				padding = {left = header ? 8 : 20},
				gap = REACTION_SENDER_GAP,
				color = header ? ROW_BG : {},
				radius = rr(6),
			},
			) {
				if header {
					if tex := emoji_tex(chip.emoji); tex != nil {
						if nendo.box()({width = nendo.fixed(16), aspect = 1, image = tex}) {}
						nendo.text(chip.count, {font = FONT_TITLE, size = 13, color = TEXT})
					} else {
						nendo.text(chip.label, {font = FONT_TITLE, size = 13, color = TEXT})
					}
				} else {
					reaction_sender(chip.senders[i - start - 1], width, TEXT, 13, 14)
				}
			}
		}
		start = end
	}
}

@(private)
reaction_modal_close :: proc(ui: ^Ui_State) {
	if scroll := nendo.scroll(nendo.id("ReactionDetailsList"));
	   scroll.found {scroll.position^ = {}}
	scroll_residual = {}
	ui.reaction_details_id, ui.reaction_details_group = "", ""
	if ui.reaction_return.id.id != 0 {restore_timeline_focus(ui, ui.reaction_return)}
	ui.reaction_return = {}
	if kb_focus == "ReactionDetailsClose" {kb_focus = ""}
}

@(private)
handle_reaction_modal :: proc(ui: ^Ui_State) {
	key := control_keys({"ReactionDetailsClose"})
	if rl.IsKeyPressed(.ESCAPE) ||
	   key == .Pressed ||
	   clicked("ReactionDetailsClose") ||
	   (mouse_released() && nendo.pointer_over(nendo.id("ModalVeil"))) {
		reaction_modal_close(ui)
		return
	}
	if scroll := nendo.scroll(nendo.id("ReactionDetailsList")); scroll.found {
		bottom := min(0, scroll.viewport.height - scroll.content.height)
		switch {
		case key_hit(.UP):
			scroll.position.y = min(0, scroll.position.y + REACTION_LINE_H)
		case key_hit(.DOWN):
			scroll.position.y = max(bottom, scroll.position.y - REACTION_LINE_H)
		case key_hit(.HOME):
			scroll.position.y = 0
		case key_hit(.END):
			scroll.position.y = bottom
		}
	}
}
