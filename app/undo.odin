package main

import marmot "../marmot"
import "core:strings"
import "nendo"
import rl "sdlrl"

@(private)
UNDO_KINDS :: bit_set[Confirm_Kind]{.Delete_All, .Leave_Group, .Leave_Chat, .Remove_Member}

@(private)
Undo_Action :: struct {
	kind: Confirm_Kind,
	account, group, target, name: string,
	serial: u32,
	until: f64,
	running: bool,
}

@(private = "file")
undo_remove :: proc(ui: ^Ui_State, index: int) {
	a := ui.undo_actions[index]
	delete(a.account); delete(a.group); delete(a.target); delete(a.name)
	ordered_remove(&ui.undo_actions, index)
}

@(private)
undo_clear :: proc(ui: ^Ui_State) {
	for len(ui.undo_actions) > 0 {undo_remove(ui, len(ui.undo_actions) - 1)}
	delete(ui.undo_actions)
	ui.undo_actions, ui.undo_press = {}, 0
}

@(private)
undo_queue :: proc(ui: ^Ui_State, c: Confirm) {
	for a in ui.undo_actions {
		if a.kind == c.kind && a.account == c.account && a.group == c.group && a.target == c.arg {return}
	}
	if len(ui.undo_actions) >= 3 {
		set_status(ui, tr("Couldn't queue this action. Undo a pending action or wait for it to finish."), .Error)
		return
	}
	ui.undo_serial += 1
	append(&ui.undo_actions, Undo_Action{
		kind = c.kind,
		account = strings.clone(c.account), group = strings.clone(c.group),
		target = strings.clone(c.arg), name = strings.clone(c.name),
		serial = ui.undo_serial, until = rl.GetTime() + TOAST_ACTION_SECS,
	})
}

@(private)
undo_button_id :: proc(a: Undo_Action) -> nendo.Id {
	return nendo.id("UndoDestructive", a.serial)
}

@(private)
undo_cancel :: proc(ui: ^Ui_State, id: nendo.Id) {
	for a, i in ui.undo_actions {
		if !a.running && a.account == ui.account_ref && undo_button_id(a) == id {undo_remove(ui, i); return}
	}
}

@(private = "file")
undo_failure :: proc(ui: ^Ui_State, kind: Confirm_Kind) {
	#partial switch kind {
	case .Delete_All: set_status(ui, tr("Couldn't delete the message for everyone. Please try again."), .Error)
	case .Leave_Group, .Leave_Chat: set_status(ui, tr("Couldn't leave the chat. Please try again."), .Error)
	case .Remove_Member: set_status(ui, tr("Couldn't remove the member. Please try again."), .Error)
	case: unreachable()
	}
}

@(private)
undo_complete :: proc(ui: ^Ui_State, serial: u32, failed: bool) -> (visible: bool) {
	for a, i in ui.undo_actions {
		if a.serial != serial {continue}
		if ui.account_ref == a.account && !account_revoked(ui, a.account) {
			if failed {undo_failure(ui, a.kind)}
			visible = timeline_group_matches(ui, a.group)
		}
		undo_remove(ui, i)
		return
	}
	return false
}

@(private)
undo_drain :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if len(ui.undo_actions) == 0 {return}
	now := rl.GetTime()
	for i := 0; i < len(ui.undo_actions); {
		a := &ui.undo_actions[i]
		if a.account != ui.account_ref || account_revoked(ui, a.account) ||
		   (!a.running && (account_departing(a.account) || conversation_deleting(a.account, a.group))) {
			undo_remove(ui, i)
			continue
		}
		if a.running {i += 1; continue}
		// Input gets the last frame. A modal or a held Undo button keeps
		// the action cancellable until its controls are reachable again.
		if modal_open(ui) || ui.picker_open || ui.folder_menu_open ||
		   (ui.undo_press == undo_button_id(a^).id && rl.IsMouseButtonDown(.LEFT)) {
			a.until = max(a.until, now + 1)
		}
		if now < a.until || client == nil {i += 1; continue}
		#partial switch a.kind {
		case .Delete_All, .Remove_Member:
			op := a.kind == .Delete_All ? Msg_Op.Delete : Msg_Op.Remove
			spawn_group_op(ui, client, op, a.group, a.target, "", undo_serial = a.serial)
		case .Leave_Group, .Leave_Chat:
			job := account_job_new(ui, client, .Leave, a.account)
			if job == nil {undo_failure(ui, a.kind); undo_remove(ui, i); continue}
			delete(job.group)
			job.group, job.undo_serial = strings.clone(a.group), a.serial
			account_job_start(job)
		case: unreachable()
		}
		a.running = true
		i += 1
	}
}

@(private)
undo_action_card :: proc(a: Undo_Action) {
	text: string
	#partial switch a.kind {
	case .Delete_All: text = a.running ? tr("Deleting message for everyone…") : tr("Message will be deleted for everyone.")
	case .Leave_Group, .Leave_Chat: text = a.running ? tr("Leaving chat…") : tr("You'll leave this chat shortly.")
	case .Remove_Member: text = a.running ? tr("Removing member…") : tr("This member will be removed.")
	case: unreachable()
	}
	if nendo.box(nendo.id("UndoAction", a.serial))(toast_card(true)) {
		if nendo.box(nendo.id("UndoActionText", a.serial))({direction = .Column, gap = 4}) {
			nendo.text(text, {font = FONT_BODY, size = 12, color = TEXT})
			if a.name != "" {
				nendo.text(text_ellipsis(a.name, fit_w(230), FONT_BODY, 11), {font = FONT_BODY, size = 11, color = TEXT_DIM})
			}
			if a.running {
				busy_bar("UndoActionBusy", 56, a.serial)
			} else {
				left := clamp((a.until - rl.GetTime()) / TOAST_ACTION_SECS, 0, 1)
				frame_deadline = min(frame_deadline, a.until)
				if motion_on() {
					anim_moving += 1
				} else {
					frame_deadline = min(frame_deadline, rl.GetTime() + 1)
				}
				if nendo.box(nendo.id("UndoActionTrack", a.serial))(
					{width = nendo.fixed(56), height = nendo.fixed(3), color = ROW_BG, radius = rr(2)},
				) {
					if nendo.box(nendo.id("UndoActionRemaining", a.serial))(
						{width = nendo.fixed(56 * f32(left)), height = nendo.grow(), color = ACCENT, radius = rr(2)},
					) {}
				}
			}
		}
		if !a.running {micro_button("UndoDestructive", tr("Undo"), index = a.serial)}
	}
}
