package main

import marmot "../marmot"
import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"

@(test)
view_unsaved_profile :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	ui := Ui_State {
		selected_contact = -1,
		peer_hex         = "visitor",
		peer_name        = "Pepi Testing",
		peer_npub        = "npub-visitor",
		peer_open        = true,
	}
	append(&ui.contacts, Contact_Ui{id_hex = "saved", name = "Saved contact"})
	view_peer_profile(&ui, nil)
	contact, found := shown_contact(&ui)
	testing.expect(t, found && !ui.peer_open && ui.page == .Contacts)
	testing.expect_value(t, contact.id_hex, "visitor")
	testing.expect_value(t, contact.name, "Pepi Testing")
	testing.expect_value(t, len(ui.contacts), 1)
	testing.expect_value(t, ui.selected_contact, -1)
	// Opening another popup cannot replace the profile being viewed underneath it.
	ui.peer_hex = "saved"
	contact, _ = shown_contact(&ui)
	testing.expect_value(t, contact.id_hex, "visitor")
	view_peer_profile(&ui, nil)
	contact, found = shown_contact(&ui)
	testing.expect(t, found && ui.selected_contact == 0 && len(ui.profile_contact.id_hex) == 0)
	testing.expect_value(t, contact.name, "Saved contact")
	ui.account_ref, ui.peer_hex, ui.profile.loaded = "self", "self", true
	view_peer_profile(&ui, nil)
	testing.expect_value(t, ui.page, Page.Profile)
}

@(test)
contacts_named_first :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	defer profile_session_clear()
	ui: Ui_State
	defer {delete(ui.contacts); delete(ui.nicknames)}
	hex := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	append(
		&ui.contacts,
		Contact_Ui{id_hex = hex, name = profile_alias(hex)},
		Contact_Ui{id_hex = "alice", name = "Alice"},
		Contact_Ui{id_hex = "number", name = "123"},
		Contact_Ui{id_hex = "emoji", name = "⚡ Dee Kay ⚡"},
		Contact_Ui{id_hex = "nickname", name = "nickname"},
		Contact_Ui{id_hex = "empty"},
	)
	ui.nicknames["nickname"] = "Bob"
	expected := [6]int{2, 1, 4, 3, 5, 0}
	for row, i in contact_order(&ui, ui.contacts[:]) {
		testing.expect_value(t, row.idx, expected[i])
	}
	// A fetched profile joins the named section on the next frame.
	ui.contacts[0].name = "Aaron"
	testing.expect_value(t, contact_order(&ui, ui.contacts[:])[1].idx, 0)
}

@(test)
new_group_member_selection :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	first :: "6e80970922164ce444ac29f7042a6c8b3d921e4170ead651242ddb10f31c86c2"
	second :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	self :: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	ui := Ui_State {
		account_ref = self,
	}
	nc_member_add(&ui, first, "Alex")
	nc_member_add(&ui, second, "Alex")
	keys := nc_pasted_members(
		&ui,
		" npub1d6qfwzfzzexwg39v98msg2nv3v7ey8jpwr4dv5fy9hd3pucusmpqasx9s6 , AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA ",
	)
	if !testing.expect_value(t, len(keys), 2) {return}
	testing.expect_value(t, keys[0], first)
	for key in keys {
		nc_member_add(&ui, key)
	}
	testing.expect_value(t, nc_group_targets(&ui), first + "\n" + second)
	testing.expect_value(t, len(nc_pasted_members(&ui, first + ", " + self)), 0)
	testing.expect_value(t, len(nc_pasted_members(&ui, first + ", typo")), 0)
}

@(test)
new_chat_contact_filter :: proc(t: ^testing.T) {
	// Ordering inserts each row's alias into the process-global profile cache.
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	defer profile_session_clear()
	ui: Ui_State
	defer {delete(ui.nc_contacts); delete(ui.nicknames)}
	append(
		&ui.nc_contacts,
		Contact_Ui {
			id_hex = "6e80970922164ce444ac29f7042a6c8b3d921e4170ead651242ddb10f31c86c2",
			name = "Alex",
			npub = "npub1d6qfwzfzzexwg39v98msg2nv3v7ey8jpwr4dv5fy9hd3pucusmpqasx9s6",
		},
		Contact_Ui {
			id_hex = "94b5223af9e91c9754927111eadc5f77a3bbc64ed6f48e669af08edd6f857045",
			name = "Bob",
			npub = "npub1jj6jywheaywfw4yjwyg74hzlw73mh3jw6m6gue567z8d6mu9wpzsu0xmaa",
		},
	)
	ui.nicknames[ui.nc_contacts[0].id_hex] = "Pat"
	queries := []string{"p", " pAt ", "NPUB1D6QFW", "6e809709"}
	for query in queries {
		rows := nc_contact_matches(&ui, query)
		testing.expect_value(t, len(rows), 1)
		if len(rows) ==
		   1 {testing.expect_value(t, ui.nc_contacts[rows[0].idx].id_hex, ui.nc_contacts[0].id_hex)}
	}
	testing.expect_value(t, len(nc_contact_matches(&ui, "not a contact")), 0)
}

@(test)
groups_do_not_add_contacts :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	ui: Ui_State
	append(&ui.contacts, Contact_Ui{id_hex = "saved"}, Contact_Ui{id_hex = "no-shared-group"})
	indices: map[string]int
	indices["saved"] = 0
	indices["no-shared-group"] = 1
	members := []marmot.Group_Member_Record {
		{member_id_hex = "self", local = true},
		{member_id_hex = "saved"},
		{member_id_hex = "acquaintance"},
		{},
	}
	contact_groups(ui.contacts[:], "", Common_Group{id = "group", title = "Shared"}, members, indices)
	testing.expect_value(t, len(ui.contacts), 2)
	testing.expect_value(t, len(ui.contacts[0].groups), 1)
	testing.expect_value(t, ui.contacts[0].groups[0].title, "Shared")
	testing.expect_value(t, len(ui.contacts[1].groups), 0)

	// A direct chat must not make its unsaved peer a contact either.
	direct := []marmot.Group_Member_Record{members[0], members[2]}
	contact_groups(ui.contacts[:], "", Common_Group{id = "dm"}, direct, indices)
	testing.expect_value(t, len(ui.contacts), 2)

	// Removing a follow must not recreate it from a shared group.
	clear(&ui.contacts)
	clear(&indices)
	contact_groups(ui.contacts[:], "", Common_Group{id = "group"}, members, indices)
	testing.expect_value(t, len(ui.contacts), 0)
}

// A reload that reorders the list must keep showing the contact the user
// picked, not whoever now sits at that index.
@(test)
contacts_reload_keeps_selection :: proc(t: ^testing.T) {
	ui := Ui_State {
		selected_contact = 1,
	}
	defer nc_contacts_free(&ui.contacts)
	for id in ([]string{"alice", "bob"}) {append(&ui.contacts, Contact_Ui{id_hex = strings.clone(id)})}
	fresh: [dynamic]Contact_Ui
	for id in ([]string{"bob", "carol", "alice"}) {append(&fresh, Contact_Ui{id_hex = strings.clone(id)})}
	contacts_replace(&ui, &fresh)
	testing.expect_value(t, len(fresh), 0)
	testing.expect_value(t, len(ui.contacts), 3)
	testing.expect_value(t, ui.selected_contact, 0)

	// An unfollowed contact leaves nothing selected.
	gone: [dynamic]Contact_Ui
	append(&gone, Contact_Ui{id_hex = strings.clone("carol")})
	contacts_replace(&ui, &gone)
	testing.expect_value(t, ui.selected_contact, -1)
}
