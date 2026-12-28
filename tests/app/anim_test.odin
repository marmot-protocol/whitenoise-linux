package main

import "base:runtime"
import "core:sync"
import "core:testing"

import "nendo"

@(test)
test_page_chat_identity :: proc(t: ^testing.T) {
	ui := Ui_State {
		account_ref = "account-a",
		selected    = 1,
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "chat-a"}, Chat_Row_Ui{group_id = "chat-b"})
	defer delete(ui.chats)
	key := page_view_key(&ui)

	ui.chats[0], ui.chats[1] = ui.chats[1], ui.chats[0]
	ui.selected = 0
	testing.expect(t, page_view_key(&ui) == key, "reordering must not restart the transition")

	ui.selected = 1
	testing.expect(t, page_view_key(&ui) != key, "switching chats must change the view")
	ui.selected = 0
	ui.account_ref = "account-b"
	testing.expect(t, page_view_key(&ui) != key, "switching accounts must change the view")
	ui.account_ref = "account-a"
	ui.selected = -1
	testing.expect(t, page_view_key(&ui) != key, "leaving the chat must change the view")
}

// The runner frees each test's allocator when the test ends, so a global
// map first grown inside one test points at dead memory in the next and
// its next insert panics. Allocate the anim maps from the heap up front,
// as the app's own context does.
@(init)
anim_maps_on_heap :: proc "contextless" () {
	context = runtime.default_context()
	anim_vals = make(map[u32]Anim)
	anim_cols = make(map[u32]Anim_Color)
	bumps = make(map[u32]Bump)
	del_seen = make(type_of(del_seen))
}

// The scroll-lag split must never change a row's height: if it does,
// the timeline's content resizes mid-scroll and the bottom-pinned view
// slides off the newest message.
// A pinned entry must not replay: after anim_set, the next anim_to at
// the same target returns it immediately instead of easing in from the
// value the drag started at.
@(test)
test_anim_set_no_replay :: proc(t: ^testing.T) {
	// Layout tests step the same global anim state under this lock.
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	anim_tick(1.0 / 60)
	_ = anim_to(0x77770001, 100) // first sighting seeds at the target
	anim_tick(1.0 / 60)
	anim_set(0x77770001, 340)
	anim_tick(1.0 / 60)
	testing.expect(t, anim_to(0x77770001, 340) == 340, "entry replayed the drag")
}

@(test)
bump_entries_retire :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	SHOWN :: u32(0x77770002)
	GONE :: u32(0x77770003)
	for token in ([]string{"1", "2"}) {
		bump(GONE, token)
		bump(SHOWN, token)
	}
	testing.expect_value(t, bumps[GONE].prev, "1")
	for _ in 0 ..< ANIM_STALE + ANIM_GC_EVERY + 1 {
		anim_tick(1.0 / 60)
		bump(SHOWN, "2")
	}
	testing.expect(t, GONE not_in bumps, "an element no longer drawn keeps no labels")
	testing.expect_value(t, bumps[SHOWN].prev, "1")
	v, prev, _ := bump(GONE, "3")
	testing.expect_value(t, v, 1)
	testing.expect_value(t, prev, "")
	testing.expect_value(t, anim_vals[GONE].vel, 0)
}

@(test)
deleted_rows_collapse_once :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	key := [2]string{"collapse-group", "gone"}
	messages := []Msg_Ui{{group = key[0], id = key[1], deleted = true}}
	_, active := delete_collapse(key[1], key[0], 200)
	testing.expect_value(t, active, motion_on())
	del_seen_collect(messages)
	seen := &del_seen[key]
	if !testing.expect(t, seen != nil, "a loaded tombstone stays recorded") {return}
	seen.at -= DEL_SECS
	del_seen_collect(messages)
	_, active = delete_collapse(key[1], key[0], 200)
	testing.expect(t, !active, "a finished collapse must not replay")
	del_seen_collect({})
	testing.expect(t, key not_in del_seen, "leaving the chat releases its tombstones")
}

@(test)
message_slots_never_alias :: proc(t: ^testing.T) {
	seen := make(map[u32]bool, context.temp_allocator)
	for row in ([]u32{0, 1, 2, 199, 900}) {
		for slot in ([]int{0, 1, 1023, 1024, 4096, 300_000}) {
			id := nendo.id("MsgImage", msg_slot_id(row, slot)).id
			testing.expect(t, id not_in seen)
			seen[id] = true
		}
	}
}
