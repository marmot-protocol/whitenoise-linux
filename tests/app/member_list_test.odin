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

@(test)
member_list_empty_group_is_only_the_header :: proc(t: ^testing.T) {
	testing.expect_value(
		t,
		member_list_csv({}, context.temp_allocator),
		"npub,name,display_name,admin\n",
	)
}

@(test)
member_list_quotes_commas_and_quotes :: proc(t: ^testing.T) {
	csv := member_list_csv(
		{{npub = "npub1x", name = "Smith, Jo", display_name = "Jo \"JJ\" Smith"}},
		context.temp_allocator,
	)
	testing.expect_value(
		t,
		csv,
		"npub,name,display_name,admin\nnpub1x,\"Smith, Jo\",\"Jo \"\"JJ\"\" Smith\",false\n",
	)
}

@(test)
member_list_neutralizes_spreadsheet_formulas :: proc(t: ^testing.T) {
	csv := member_list_csv(
		{
			{npub = "npub1a", name = "=HYPERLINK(\"x\")", display_name = "+1"},
			{npub = "npub1b", name = "-dash", display_name = "\u202E@at"},
		},
		context.temp_allocator,
	)
	testing.expect_value(
		t,
		csv,
		"npub,name,display_name,admin\n" +
		"npub1a,\"'=HYPERLINK(\"\"x\"\")\",'+1,false\n" +
		"npub1b,'-dash,'@at,false\n",
	)
}

@(test)
member_list_names_stay_on_one_line_without_direction_overrides :: proc(t: ^testing.T) {
	csv := member_list_csv(
		{
			{npub = "npub1x", display_name = "two\nlines\tand  tabs"},
			{npub = "npub1y", display_name = "\u202Eevil\u202C name"},
			{npub = "npub1z", display_name = "\u061Cعلي\u2029حسن"},
			{npub = "npub1w", name = "\u061C", display_name = "a\r\nb"},
			{npub = "npub1v", name = "a\u00A0\u2003b\u0085c\x7Fd", display_name = "x \u2066 y"},
		},
		context.temp_allocator,
	)
	testing.expect_value(
		t,
		csv,
		"npub,name,display_name,admin\n" +
		"npub1x,,two lines and tabs,false\n" +
		"npub1y,,evil name,false\n" +
		"npub1z,,علي حسن,false\n" +
		"npub1w,,a b,false\n" +
		"npub1v,a b c d,x y,false\n",
	)
}

@(test)
member_list_keeps_zero_width_and_drops_direction_marks_like_android :: proc(t: ^testing.T) {
	csv := member_list_csv(
		{
			{npub = "npub1a", name = "Ali\u200Fce", display_name = "a\u200Eb"},
			{npub = "npub1b", name = "x\u200By", display_name = "\uFEFFalice"},
			{npub = "npub1c", name = " \u200B = ", display_name = "\uFEFF\uFE0F@"},
		},
		context.temp_allocator,
	)
	testing.expect_value(
		t,
		csv,
		"npub,name,display_name,admin\n" +
		"npub1a,Alice,ab,false\n" +
		"npub1b,x\u200By,\uFEFFalice,false\n" +
		"npub1c,'\u200B =,'\uFEFF\uFE0F@,false\n",
	)
}
