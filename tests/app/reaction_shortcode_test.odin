package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "core:thread"
import "nendo"
import rl "sdlrl"

@(test)
test_react_shortcode :: proc(t: ^testing.T) {
	if !test_isolated("test_react_shortcode") {
		return
	}
	// A custom shortcode can shadow a Unicode alias. Selecting the
	// Unicode suggestion must still send that emoji.
	old_catalog := emoji_catalog
	emoji_catalog = {}
	pixels := [1]u8{1}
	append(
		&emoji_catalog,
		Emoji_Entry{emoji = "👍", name = "thumbs up :marmot:", pixels = pixels[:]},
	)
	defer {
		delete(emoji_catalog)
		emoji_catalog = old_catalog
	}

	ui := Ui_State {
		focus               = .Compose,
		shortcode_dismissed = -1,
	}
	ui.ed_target = &ui.compose
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer delete(ui.compose)
	defer quick_react_clear(&ui)
	defer delete(ui.shortcode_cands)

	for row in ([]struct {
			draft, emoji, completed, reaction: string,
		}{{"+:marm", "", "+:marmot:", ":marmot:"}, {"+:marmot", "👍", "+:👍:", "👍"}, {":marm", "", ":marmot: ", ""}}) {
		ed_set(&ui, &ui.compose, row.draft)
		shortcode_update(&ui)
		if !testing.expect(t, ui.shortcode_active) {
			return
		}
		index := -1
		for cand, i in ui.shortcode_cands {
			if cand.code == "marmot" && cand.emoji == row.emoji {
				index = i
				break
			}
		}
		if !testing.expect(t, index >= 0) {
			return
		}
		shortcode_commit(&ui, index)
		text := string(ui.compose[:])
		testing.expect_value(t, text, row.completed)
		testing.expect_value(t, reaction_emoji(strings.trim_space(text)), row.reaction)
		shortcode_update(&ui)
		testing.expect(t, !ui.shortcode_active)
	}
	testing.expect_value(t, reaction_emoji("+👍"), "")
}

@(test)
quick_reaction_from_history :: proc(t: ^testing.T) {
	if !test_isolated("quick_reaction_from_history") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Quick reaction")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts(); load_themes(); apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(nil); delete(memory)}
	ui := Ui_State {
		page        = .Chats,
		row_menu    = -1,
		member_menu = -1,
		account_ref = "test",
	}
	ui.prefs = default_prefs(); ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	append(&ui.accounts, Account_Row_Ui{id_hex = ui.account_ref, name = "Test account"})
	append(&ui.chats, Chat_Row_Ui{group_id = "history", title = "Trail crew"})
	append(&emoji_catalog, Emoji_Entry{emoji = "👍"})
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer {
		for worker in send_threads {thread.join(worker); thread.destroy(worker)}
		delete(send_threads); send_threads = {}
		ops_stop()
		delete(emoji_catalog); emoji_catalog = {}
		quick_react_clear(&ui)
		delete(ui.quick_react_visible)
		for item in ui.react_pending {delete(item.msg_id); delete(item.group); delete(item.emoji)}
		close_msg_menu(&ui)
		delete(ui.ctx_items)
		delete(ui.react_pending)
		for msg in ui.messages {message_free(msg)}
		delete(ui.messages); delete(ui.chats); delete(ui.accounts); delete(ui.compose)
		delete(ui.client_status)
		clear_reply(&ui)
		edit.destroy(&ui.ed)
		g_ui, g_prefs = nil, nil
	}
	for i in 0 ..< 40 {
		append(
			&ui.messages,
			Msg_Ui {
				id = fmt.aprintf("history-%d", i),
				sender = fmt.aprintf("Sender %d", i),
				body = fmt.aprintf("History message %d", i),
				at = strings.clone("12:00"),
				sort_at = u64(i + 1) * 600,
			},
		)
	}
	ui.tl_has_after = true
	anim_tick(1.0 / 60)
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	view := nendo.element(nendo.id("Timeline")).rect
	old := ""
	for msg, i in ui.messages {
		row := nendo.element(nendo.id("MsgRow", u32(i)))
		if row.found &&
		   row.rect.y < view.y + view.height &&
		   row.rect.y + row.rect.height > view.y {
			old = msg.id
		}
	}
	if !testing.expect(t, old != "" && old != ui.messages[len(ui.messages) - 1].id) {return}
	quick_react_present(&ui)
	rl.PushChar('+'); rl.PushChar(':')
	edit_text(&ui, &ui.compose, true)

	// A later arrival and scroll both change the visible candidate, not the draft.
	append(
		&ui.messages,
		Msg_Ui {
			id = strings.clone("arrival"),
			sender = strings.clone("New sender"),
			body = strings.clone("New arrival"),
			sort_at = 100_000,
		},
	)
	scroll := nendo.scroll(nendo.id("Timeline"))
	scroll.position.y = -max(0, scroll.content.height - scroll.viewport.height)
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	quick_react_present(&ui)
	if !testing.expect(t, ui.quick_react_visible != old) {return}
	rl.PushChar('👍'); rl.PushChar(':')
	edit_text(&ui, &ui.compose, true)
	commands := build_layout(&ui, 0)
	target := quick_react_message(&ui)
	if !testing.expect(t, target != nil && target.id == old) {return}
	title := fmt.tprintf("Reacting to %s", target.sender)
	found := false
	for cmd in commands {if cmd.kind == .Text && cmd.text.text == title {found = true}}
	testing.expect(t, found, "the composer names the pinned sender")
	if path := os.get_env("WN_REACTION_CAPTURE", context.temp_allocator); path != "" {
		rl.BeginDrawing()
		render_nendo(commands)
		rl.TakeScreenshot(strings.clone_to_cstring(path, context.temp_allocator))
		rl.EndDrawing()
	}
	send_composer(&ui, nil)
	if !testing.expect_value(t, len(ui.react_pending), 1) {return}
	testing.expect_value(t, ui.react_pending[0].msg_id, old)

	// Removing a pinned row must not fall through to the next visible row.
	ed_insert(&ui, &ui.compose, "+:👍:")
	target = quick_react_message(&ui)
	if !testing.expect(t, target != nil) {return}
	target.deleted = true
	send_composer(&ui, nil)
	testing.expect_value(t, len(ui.react_pending), 1)
	testing.expect_value(t, string(ui.compose[:]), "+:👍:")
	testing.expect(t, strings.contains(ui.client_status, "Choose a message"))

	// Replying is an explicit choice, including when that row is off screen.
	open_msg_menu(&ui, ui.messages[0].id, .Keyboard)
	build_layout(&ui, 0)
	ui.ctx_focus = nendo.id("CtxReply").id
	rl.PushKey(.ENTER, true)
	handle_ctx_menu(&ui, nil)
	rl.PushKey(.ENTER, false)
	send_composer(&ui, nil)
	if !testing.expect_value(t, len(ui.react_pending), 2) {return}
	testing.expect_value(t, ui.react_pending[1].msg_id, ui.messages[0].id)

	ui.notes_primary = "history"
	append(&ui.notes_groups, "history", "older-notes")
	append(&ui.notes_reinitialized, "older-notes")
	defer {delete(ui.notes_groups); delete(ui.notes_reinitialized)}
	ui.messages[0].group = strings.clone("older-notes")
	ed_set(&ui, &ui.compose, "+:👍:")
	quick_react_pin(&ui, ui.messages[0].id, ui.messages[0].group)
	send_composer(&ui, nil)
	testing.expect_value(t, len(ui.react_pending), 2)
	testing.expect_value(t, string(ui.compose[:]), "+:👍:")
}
