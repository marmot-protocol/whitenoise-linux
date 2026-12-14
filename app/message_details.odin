package main

import "nendo"
import rl "sdlrl"

@(private)
Message_Details :: struct {
	id, group: string,
	return_to: Timeline_Control,
}

@(private)
message_details_clear :: proc(ui: ^Ui_State) {
	session_string_forget(&ui.message_details.id)
	session_string_forget(&ui.message_details.group)
	ui.message_details = {}
	if kb_focus == "MessageDetailsClose" {kb_focus = ""}
}

@(private)
handle_message_details :: proc(ui: ^Ui_State) {
	key := control_keys({"MessageDetailsClose"})
	if rl.IsKeyPressed(.ESCAPE) || key == .Pressed || clicked("MessageDetailsClose") ||
	   (mouse_released() && !nendo.pointer_over(nendo.id("MessageDetailsModal"))) {
		return_to := ui.message_details.return_to
		message_details_clear(ui)
		restore_timeline_focus(ui, return_to)
	}
}

@(private = "file")
message_details_row :: proc(label, value: string) {
	if nendo.box()({width = nendo.grow(), direction = .Column, gap = 3}) {
		nendo.text(label, {font = FONT_TITLE, size = 12, color = TEXT_DIM})
		nendo.text(value, {font = FONT_BODY, size = 14, color = TEXT})
	}
}

@(private)
message_details_modal :: proc(ui: ^Ui_State) {
	panel := nendo.id("MessageDetailsModal")
	if nendo.box(panel)(
	{
		width = nendo.fixed(fit_w(360)),
		height = nendo.fit(max = modal_h(400)),
		direction = .Column,
		padding = nendo.pad(16),
		gap = 12,
		color = CARD,
		radius = rr(12),
		border = {color = ELEVATED_BORDER, width = bw()},
		floating = {
			attach_to = .Root,
			z = 11,
			attach = {element = .Center_Center, parent = .Center_Center},
		},
		clip = {y = true, scroll = true},
	},
	) {
		if nendo.box()({width = nendo.grow(), align = {y = .Center}, gap = 8}) {
			nendo.text(tr("Message details"), {font = FONT_TITLE, size = 18, color = TEXT})
			if nendo.box()({width = nendo.grow()}) {}
			side := tap_size() ? tap_min() : 24
			if nendo.box(nendo.id("MessageDetailsClose"))(
			{
				width = nendo.fixed(side),
				height = nendo.fixed(side),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(6),
				border = kb_focus == "MessageDetailsClose" ? kb_ring(ACCENT) : {},
			},
			) {
				nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 12, color = TEXT_DIM})
				if hovered() {tooltip(tr("Close"))}
			}
		}

		for &msg in ui.messages {
			if msg.id != ui.message_details.id || msg.group != ui.message_details.group || msg.deleted {
				continue
			}
			if msg.sent_time_missing {
				nendo.text(
					tr("The original send time is unknown."),
					{font = FONT_BODY, size = 14, color = TEXT_DIM},
				)
			} else {
				stamp := date_clock_text(local_time(msg.sort_at), .Show, context.temp_allocator)
				message_details_row(tr("Sent"), stamp)
			}
			if msg.edited {
				stamp := date_clock_text(local_time(msg.edited_at), .Show, context.temp_allocator)
				message_details_row(tr("Last edited"), stamp)
			}
			status: string
			switch msg.delivery_detail {
			case .Unknown:
				status = tr("Unknown")
			case .Recipient_Confirmed:
				status = tr("Received by a recipient")
			case .None:
				switch msg.delivery {
				case .NOT_APPLICABLE:
				case .PENDING: status = tr("Relay delivery pending")
				case .FAILED: status = tr("Relay publication failed")
				case .DELIVERED: status = tr("Accepted by a relay")
				}
			}
			if status != "" {message_details_row(tr("Delivery status"), status)}
			return
		}
		nendo.text(tr("This message is no longer available."), {font = FONT_BODY, size = 14, color = TEXT_DIM})
	}
}
