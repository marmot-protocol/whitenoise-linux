package main

import "core:testing"

@(test)
palette_recent_commands :: proc(t: ^testing.T) {
	ui := Ui_State {
		selected = -1,
	}
	defer delete(ui.pal_hits)
	defer delete(ui.pal_input)

	pal_refresh(&ui)
	count := len(ui.pal_hits)
	testing.expect_value(t, Cmd(ui.pal_hits[0]), Cmd.Goto_Chats)
	pal_remember(&ui, .Next_Accent)
	pal_remember(&ui, .Next_Theme)
	pal_remember(&ui, .Next_Accent)
	pal_remember(&ui, .Toggle_Members)
	pal_refresh(&ui)
	testing.expect_value(t, len(ui.pal_hits), count)
	testing.expect_value(t, len(ui.pal_recent), 3)
	testing.expect_value(t, Cmd(ui.pal_hits[0]), Cmd.Next_Accent)
	testing.expect_value(t, Cmd(ui.pal_hits[1]), Cmd.Next_Theme)
	testing.expect_value(t, Cmd(ui.pal_hits[2]), Cmd.Goto_Chats)

	append(&ui.pal_input, "next")
	pal_refresh(&ui)
	testing.expect_value(t, Cmd(ui.pal_hits[0]), Cmd.Next_Theme)
	testing.expect_value(t, Cmd(ui.pal_hits[1]), Cmd.Next_Accent)

	clear(&ui.pal_input)
	pal_remember(&ui, .Zoom_In)
	pal_remember(&ui, .Zoom_Out)
	pal_remember(&ui, .Zoom_Reset)
	pal_refresh(&ui)
	testing.expect_value(t, len(ui.pal_recent), cap(ui.pal_recent))
	testing.expect_value(t, Cmd(ui.pal_hits[0]), Cmd.Zoom_Reset)
	testing.expect_value(t, Cmd(ui.pal_hits[3]), Cmd.Next_Accent)
	testing.expect_value(t, Cmd(ui.pal_hits[4]), Cmd.Goto_Chats)
}

@(test)
palette_account_actions_never_recent :: proc(t: ^testing.T) {
	ui := Ui_State {
		selected    = -1,
		account_ref = "first",
	}
	defer delete(ui.pal_hits)
	defer delete(ui.pal_input)

	pal_remember(&ui, .Next_Theme)
	pal_remember(&ui, .Sign_Out)
	pal_remember(&ui, .Wipe_Account)
	ui.account_ref = "second"
	pal_refresh(&ui)
	testing.expect_value(t, len(ui.pal_recent), 1)
	testing.expect_value(t, Cmd(ui.pal_hits[0]), Cmd.Next_Theme)
	testing.expect_value(t, Cmd(ui.pal_hits[len(ui.pal_hits) - 2]), Cmd.Sign_Out)
	testing.expect_value(t, Cmd(ui.pal_hits[len(ui.pal_hits) - 1]), Cmd.Wipe_Account)

	append(&ui.pal_input, "sign out")
	pal_refresh(&ui)
	testing.expect_value(t, Cmd(ui.pal_hits[0]), Cmd.Sign_Out)
	clear(&ui.pal_input)
	append(&ui.pal_input, "remove account")
	pal_refresh(&ui)
	testing.expect_value(t, Cmd(ui.pal_hits[0]), Cmd.Wipe_Account)
}
