package main

import marmot "../marmot"
import "core:testing"

@(private = "file")
notes_test_page :: proc(rows: []marmot.Timeline_Message_Record, base: marmot.Timeline_Message_Query) -> marmot.Timeline_Page {
	scratch: [66]u8
	query := notes_timeline_query(base, rows[0].group_id_hex, &scratch)
	lo, hi := 0, len(rows)
	if query.has_before {
		for hi > lo {
			row := rows[hi - 1]
			if row.timeline_at < query.before ||
			   (row.timeline_at == query.before && string(row.message_id_hex) < string(query.before_message_id)) {break}
			hi -= 1
		}
	} else if query.has_after {
		for lo < hi {
			row := rows[lo]
			if row.timeline_at > query.after ||
			   (row.timeline_at == query.after && string(row.message_id_hex) > string(query.after_message_id)) {break}
			lo += 1
		}
	}
	more := hi - lo > int(query.limit)
	if more {
		if query.has_after {hi = lo + int(query.limit)} else {lo = hi - int(query.limit)}
	}
	return {raw_data(rows[lo:hi]), uint(hi - lo), !query.has_after && more, query.has_after && more}
}

@(test)
notes_timeline_paginates_uneven_histories :: proc(t: ^testing.T) {
	first := [?]marmot.Timeline_Message_Record{
		{group_id_hex = "11", message_id_hex = "1000000000000000000000000000000000000000000000000000000000000000", timeline_at = 10},
		{group_id_hex = "11", message_id_hex = "3000000000000000000000000000000000000000000000000000000000000000", timeline_at = 30},
		{group_id_hex = "11", message_id_hex = "5000000000000000000000000000000000000000000000000000000000000000", timeline_at = 50},
		{group_id_hex = "11", message_id_hex = "8000000000000000000000000000000000000000000000000000000000000000", timeline_at = 80},
	}
	second := [?]marmot.Timeline_Message_Record{
		{group_id_hex = "22", message_id_hex = "2000000000000000000000000000000000000000000000000000000000000000", timeline_at = 20},
		{group_id_hex = "22", message_id_hex = "4000000000000000000000000000000000000000000000000000000000000000", timeline_at = 40},
	}
	query := marmot.Timeline_Message_Query{has_limit = true, limit = 2}
	direction := Timeline_Direction.None
	for expected, i in ([3][2]u64{{50, 80}, {30, 40}, {10, 20}}) {
		a, b := notes_test_page(first[:], query), notes_test_page(second[:], query)
		pages := [2]^marmot.Timeline_Page{&a, &b}
		rows, more := notes_timeline_merge(pages[:], direction, 2)
		if !testing.expect_value(t, len(rows), 2) {return}
		for row, j in rows {testing.expect_value(t, row.timeline_at, expected[j])}
		testing.expect_value(t, string(rows[0].group_id_hex), "11")
		testing.expect_value(t, string(rows[1].group_id_hex), i == 0 ? "11" : "22")
		testing.expect_value(t, more, i < 2)
		query.has_before, query.before = true, rows[0].timeline_at
		query.before_message_id, query.cursor_group_id = rows[0].message_id_hex, rows[0].group_id_hex
		direction = .Older
	}
}

@(test)
notes_timeline_cursor_keeps_equal_ids_across_sources :: proc(t: ^testing.T) {
	id :: "000000000000000000000000000000000000000000000000000000000000000f"
	a := [1]marmot.Timeline_Message_Record{{group_id_hex = "11", message_id_hex = id, timeline_at = 20}}
	b := [1]marmot.Timeline_Message_Record{{group_id_hex = "22", message_id_hex = id, timeline_at = 20}}

	back := marmot.Timeline_Message_Query{
		cursor_group_id = "22", has_before = true, before = 20, before_message_id = id, has_limit = true, limit = 1,
	}
	old_a, old_b := notes_test_page(a[:], back), notes_test_page(b[:], back)
	old_pages := [2]^marmot.Timeline_Page{&old_b, &old_a}
	old, more_before := notes_timeline_merge(old_pages[:], .Older, 1)
	if !testing.expect_value(t, len(old), 1) {return}
	testing.expect_value(t, string(old[0].group_id_hex), "11")
	testing.expect(t, !more_before)

	forward := marmot.Timeline_Message_Query{
		cursor_group_id = "11", has_after = true, after = 20, after_message_id = id, has_limit = true, limit = 1,
	}
	new_a, new_b := notes_test_page(a[:], forward), notes_test_page(b[:], forward)
	new_pages := [2]^marmot.Timeline_Page{&new_b, &new_a}
	newer, more_after := notes_timeline_merge(new_pages[:], .Newer, 1)
	if !testing.expect_value(t, len(newer), 1) {return}
	testing.expect_value(t, string(newer[0].group_id_hex), "22")
	testing.expect(t, !more_after)

	latest_a, latest_b := notes_test_page(a[:], {limit = 2}), notes_test_page(b[:], {limit = 2})
	latest_pages := [2]^marmot.Timeline_Page{&latest_b, &latest_a}
	latest, _ := notes_timeline_merge(latest_pages[:], .None, 2)
	if !testing.expect_value(t, len(latest), 2) {return}
	testing.expect_value(t, string(latest[0].group_id_hex), "11")
	testing.expect_value(t, string(latest[1].group_id_hex), "22")
}
