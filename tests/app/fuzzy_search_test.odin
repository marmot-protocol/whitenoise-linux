package main

import "core:testing"

@(test)
sidebar_search_ranks_literal_before_near_title :: proc(t: ^testing.T) {
	ui: Ui_State
	defer {delete(ui.chats); delete(ui.sidebar_filter); delete(ui.prefs.pinned)}
	append(&ui.chats,
		Chat_Row_Ui{group_id = "near", title = "Weekend Croissant", activity_at = 9},
		Chat_Row_Ui{group_id = "literal", title = "Weekend Côrissant"},
		Chat_Row_Ui{group_id = "two-errors", title = "Weexend Croissant"},
	)
	ui.prefs.pinned["near"] = true
	append(&ui.sidebar_filter, "weekend corissant")
	rows, _ := inbox_filter_rows(&ui, {})
	if !testing.expect_value(t, len(rows), 2) {return}
	testing.expect_value(t, rows[0].key, "literal")
	testing.expect_value(t, rows[1].key, "near")
}

@(test)
local_search_typo_budget :: proc(t: ^testing.T) {
	name := local_search_fold("Cafe\u0301 Menu")
	for query in ([]string{"CAFE", "café", "menu cafe"}) {
		testing.expect_value(t, local_search_rank(name, local_search(query)), Search_Rank.Literal)
	}
	for query in ([]string{"cfae", "caffe", "caxe", "cafez", "mneu cafe"}) {
		testing.expect_value(t, local_search_rank(name, local_search(query)), Search_Rank.Typo)
	}
	for query in ([]string{"cfe", "fazz", "cfae mneu"}) {
		testing.expect_value(t, local_search_rank(name, local_search(query)), Search_Rank.None)
	}
	testing.expect_value(t, local_search_rank(local_search_fold("日本語設定"), local_search("日本語設低")), Search_Rank.Typo)
}
