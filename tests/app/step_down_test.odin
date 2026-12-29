package main

import "core:strings"
import "core:testing"

@(test)
step_down_warns_last_admin :: proc(t: ^testing.T) {
	ui: Ui_State
	previous := confirm_shown
	defer {
		confirm_shown = previous
		delete(ui.members)
		delete(ui.confirm.arg)
		delete(ui.confirm.name)
	}

	append(&ui.members, Member_Ui{is_self = true, is_admin = true})
	for with_member in ([2]bool{false, true}) {
		if with_member {
			append(&ui.members, Member_Ui{})
		}
		confirm_ask(&ui, .Step_Down, "self")
		_, body, _ := confirm_copy(ui.confirm)
		testing.expect(t, strings.contains(body, "only admin"))
		testing.expect(t, strings.contains(body, "no admins"))
		confirm_close(&ui)
	}

	ui.members[1].is_admin = true
	confirm_ask(&ui, .Step_Down, "self")
	_, body, _ := confirm_copy(ui.confirm)
	testing.expect(t, strings.contains(body, "another admin"))
	testing.expect(t, !strings.contains(body, "no admins"))
	confirm_close(&ui)
}
