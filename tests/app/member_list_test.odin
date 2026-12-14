package main

import "core:testing"

@(test)
member_list_header_then_one_row_per_member :: proc(t: ^testing.T) {
	csv := member_list_csv(
		{
			{npub = "npub1alice", name = "alice", display_name = "Alice Liddell", admin = true},
			{npub = "npub1bob", name = "bob", display_name = "Bob"},
			{npub = "npub1carol", name = "carol"},
			{npub = "npub1dave", display_name = " "},
		},
		context.temp_allocator,
	)
	testing.expect_value(
		t,
		csv,
		"npub,name,display_name,admin\n" +
		"npub1alice,alice,Alice Liddell,true\n" +
		"npub1bob,bob,Bob,false\n" +
		"npub1carol,carol,,false\n" +
		"npub1dave,,,false\n",
	)
}
