package main

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

@(test)
profiles_loading_alias :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	defer profile_session_clear()
	hex := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	label := strings.clone(profile_label(nil, hex))
	defer delete(label)
	words := strings.split(label, " ", context.temp_allocator)
	testing.expect(t, len(words) == 2, "loading label is an adjective and animal")
	testing.expect(t, label != short_hex(hex), "loading label is not a public key")
	testing.expect(t, profile_info(nil, hex).name == "", "alias is not profile metadata")

	ui: Ui_State
	testing.expect(t, update_profile(&ui, hex, {about = strings.clone("About")}))
	testing.expect(t, profile_label(nil, hex) == label, "nameless metadata keeps the alias")
	testing.expect(t, update_profile(&ui, hex, {name = strings.clone("Published name")}))
	testing.expect_value(t, profile_label(nil, hex), "Published name")
	testing.expect(t, update_profile(&ui, hex, {}))
	testing.expect(t, profile_label(nil, hex) == label, "cleared metadata restores the alias")

	profile_session_clear()
	testing.expect(t, profile_label(nil, hex) == label, "alias survives a fresh session")
}

@(test)
profiles_update_live_views :: proc(t: ^testing.T) {
	// The profile cache is process-global and outlives this test, so it must
	// not grow in the temp or per-test allocator.
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	defer profile_session_clear()
	hex := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	register_starter_pic(hex, "Before", "", {})
	starter_at := profile_cached(hex).name_at
	published_at := time.tick_add(starter_at, time.Millisecond)
	ui := Ui_State {
		account_ref = hex,
		peer_hex    = hex,
		peer_open   = true,
		member_nick = 0,
	}
	append(&ui.members, Member_Ui{id_hex = hex, name = strings.clone("Before")})
	append(&ui.contacts, Contact_Ui{id_hex = hex, name = strings.clone("Before")})
	ui.profile_contact = Contact_Ui {
		id_hex = hex,
		name   = strings.clone("Before"),
	}
	append(&ui.accounts, Account_Row_Ui{id_hex = hex, name = strings.clone("Before")})
	ui.nicknames[hex] = "Local nickname"
	ui.peer_name = strings.clone("Before")
	defer {
		for member in ui.members {delete(member.name); delete(member.pic_url)}
		for contact in ui.contacts {delete(contact.name); delete(contact.pic_url)}
		for account in ui.accounts {delete(account.name); delete(account.pic_url)}
		delete(ui.profile_contact.name); delete(ui.profile_contact.pic_url)
		delete(ui.peer_name); delete(ui.peer_pic)
		delete(ui.members); delete(ui.contacts)
		delete(ui.accounts); delete(ui.nicknames)
	}

	info := Profile_Info {
		name    = strings.clone("After"),
		name_at = published_at,
		pic_url = strings.clone("https://example.org/new.png"),
		nip05   = strings.clone("after@example.org"),
	}
	testing.expect(t, update_profile(&ui, hex, info))
	testing.expect_value(t, profile_info(nil, hex).name, "After")
	testing.expect_value(t, profile_info(nil, hex).nip05, "after@example.org")
	testing.expect_value(t, ui.members[0].name, "Local nickname")
	testing.expect_value(t, ui.members[0].pic_url, info.pic_url)
	testing.expect_value(t, ui.member_nick, 0)
	testing.expect_value(t, ui.contacts[0].name, "After")
	testing.expect_value(t, contact_label(&ui, ui.contacts[0]), "Local nickname")
	testing.expect_value(t, ui.contacts[0].pic_url, info.pic_url)
	testing.expect_value(t, ui.profile_contact.name, "After")
	testing.expect_value(t, ui.profile_contact.pic_url, info.pic_url)
	testing.expect_value(t, ui.peer_name, "Local nickname")
	testing.expect_value(t, ui.peer_pic, info.pic_url)
	testing.expect_value(t, ui.my_pic_url, info.pic_url)
	testing.expect_value(t, ui.accounts[0].name, "After")
	testing.expect_value(t, ui.accounts[0].pic_url, info.pic_url)

	// Equal results leave the owned strings in place; clearing a profile is an update.
	before := raw_data(ui.members[0].pic_url)
	testing.expect(
		t,
		!update_profile(
			&ui,
			hex,
			{
				name = strings.clone(info.name),
				name_at = published_at,
				pic_url = strings.clone(info.pic_url),
				nip05 = strings.clone(info.nip05),
			},
		),
	)
	testing.expect_value(t, raw_data(ui.members[0].pic_url), before)
	testing.expect(
		t,
		!update_profile(
			&ui,
			hex,
			{
				name = strings.clone("Before"),
				name_at = starter_at,
				pic_url = strings.clone(info.pic_url),
				nip05 = strings.clone(info.nip05),
			},
		),
	)
	testing.expect_value(t, ui.contacts[0].name, "After")
	delete_key(&ui.nicknames, hex)
	testing.expect(
		t,
		update_profile(&ui, hex, {name_at = time.tick_add(published_at, time.Millisecond)}),
	)
	testing.expect_value(t, ui.members[0].name, profile_label(nil, hex))
	testing.expect_value(t, ui.contacts[0].name, profile_label(nil, hex))
	testing.expect_value(t, ui.peer_name, profile_label(nil, hex))
	testing.expect_value(t, ui.members[0].pic_url, "")
	testing.expect_value(t, ui.contacts[0].pic_url, "")
	testing.expect_value(t, ui.profile_contact.pic_url, "")
	testing.expect_value(t, ui.peer_pic, "")
	testing.expect_value(t, ui.my_pic_url, "")
	testing.expect_value(t, profile_info(nil, hex).nip05, "")
}

// A kind-0 `name` that repeats the display name is not a username.
@(test)
profiles_handle_not_display_name :: proc(t: ^testing.T) {
	testing.expect_value(t, profile_handle("Witty Hare", "Witty Hare", "Witty Hare"), "")
	testing.expect_value(t, profile_handle("Witty Hare", "Witty Hare 🐇", "Witty Hare 🐇"), "")
	testing.expect_value(t, profile_handle("alice", "", "alice"), "")
	testing.expect_value(t, profile_handle("alice", "Alice", "Alice"), "alice")
	testing.expect_value(t, profile_handle("", "Alice", "Alice"), "")
}
