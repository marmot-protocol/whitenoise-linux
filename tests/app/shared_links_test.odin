package main

import "core:testing"

@(test)
shared_links_visible_runs :: proc(t: ^testing.T) {
	ui: Ui_State
	defer delete(ui.messages)
	defer delete(ui.hidden)
	defer delete(ui.blocked)
	ui.hidden["a:hidden"] = true
	ui.blocked["blocked"] = true
	append(
		&ui.messages,
		Msg_Ui{id = "same", group = "a", body = "See https://example.org/one."},
		Msg_Ui{id = "same", group = "b", thread_of = "root"},
		Msg_Ui{id = "hidden", group = "a", body = "https://hidden.example"},
		Msg_Ui{id = "gone", deleted = true, body = "https://gone.example"},
		Msg_Ui{id = "blocked", sender_id = "blocked", body = "https://blocked.example"},
	)
	msg := &ui.messages[1]
	append(
		&msg.blocks,
		Md_Block_Ui{kind = .Code, text = "https://code.example"},
		Md_Block_Ui{kind = .Para, text = "Docs and http://example.org/two!"},
	)
	defer delete(msg.blocks)
	append(&msg.blocks[1].links, Inline_Link{start = 0, end = 4, url = "https://docs.example"})
	defer delete(msg.blocks[1].links)
	defer for row in ui.messages {delete(row.shared_urls)}

	ui.messages_hold_media = true
	testing.expect_value(t, len(shared_links(&ui)), 0)
	ui.messages_hold_media = false
	links := shared_links(&ui)
	if !testing.expect_value(t, len(links), 3) {return}
	testing.expect_value(t, links[0].url, "https://docs.example")
	testing.expect_value(t, links[1].url, "http://example.org/two")
	testing.expect_value(t, links[2].url, "https://example.org/one")
	testing.expect_value(t, message_link(msg^).url, links[0].url)
	testing.expect(t, shared_link_id(links[0]).id != shared_link_id(links[1]).id)
	testing.expect(t, shared_link_id(links[0]).id != shared_link_id(links[2]).id)
	testing.expect_value(t, len(shared_links(&ui)), 3)
	ui.scroll_pending = true
	shared_link_jump(&ui, links[1].msg)
	defer jump_clear(&ui)
	testing.expect_value(t, ui.jump_id, "same")
	testing.expect_value(t, ui.jump_group, "b")
	testing.expect(t, ui.gs_jump_pending && !ui.scroll_pending)
}

@(test)
shared_links_limit :: proc(t: ^testing.T) {
	ui: Ui_State
	defer delete(ui.messages)
	for i in 0 ..= SHARED_LINK_CAP {
		append(&ui.messages, Msg_Ui{id = "row", body = "https://example.org"})
	}
	defer for row in ui.messages {delete(row.shared_urls)}
	links := shared_links(&ui)
	testing.expect_value(t, len(links), SHARED_LINK_CAP)
	testing.expect(t, !ui.messages[0].shared_urls_ready)
}

@(test)
shared_links_table :: proc(t: ^testing.T) {
	ui: Ui_State
	defer delete(ui.messages)
	append(&ui.messages, Msg_Ui{id = "table"})
	msg := &ui.messages[0]
	defer delete(msg.shared_urls)
	defer delete(msg.blocks)
	cells := [][]string{{"mail", "web"}}
	fonts := [][]string{{"", ""}}
	links := [][][dynamic]Inline_Link{{{}, {}}}
	append(&links[0][0], Inline_Link{start = 0, end = 4, url = "mailto:test@example.org"})
	append(&links[0][1], Inline_Link{start = 0, end = 3, url = "https://example.org/docs"})
	defer for cell in links[0] {delete(cell)}
	append(
		&msg.blocks,
		Md_Block_Ui{kind = .Table, cells = cells, cell_fonts = fonts, cell_links = links},
	)
	testing.expect_value(t, message_link(msg^).url, "mailto:test@example.org")
	rows := shared_links(&ui)
	if !testing.expect_value(t, len(rows), 1) {return}
	testing.expect_value(t, rows[0].url, "https://example.org/docs")
	msg.deleted = true
	testing.expect_value(t, len(shared_links(&ui)), 0)
}
