package main

import "core:strings"
import "core:time"

@(private)
Folder_Async_Fact :: enum {
	Mention,
	Pending,
}

@(private)
Folder_Async_Facts :: bit_set[Folder_Async_Fact]

@(private = "file")
folder_set_async_facts :: proc(set: Folder_Rules) -> Folder_Async_Facts {
	facts: Folder_Async_Facts
	for rule in set.rules {
		if rule.kind == .Group_Node {
			facts += folder_set_async_facts(rule.nested)
		} else if rule.kind == .Unread_Mention {
			facts += {.Mention}
		} else if rule.kind == .Pending_Send {
			facts += {.Pending}
		}
	}
	return facts
}

@(private)
folder_async_facts :: proc(prefs: Prefs) -> Folder_Async_Facts {
	facts: Folder_Async_Facts
	for _, set in prefs.folder_rules {facts += folder_set_async_facts(set)}
	return facts
}

@(private)
Folder_Lookup :: struct {
	slots:       map[string]int,
	folders:     []Folder_Membership,
	pending:     map[string]bool,
	now_ms:      i64,
	needs_name:  bool,
	needs_draft: bool,
}

@(private)
Folder_Membership :: struct {
	name:     string,
	rules:    Folder_Rules,
	includes: map[string]bool,
	excludes: map[string]bool,
	archived: bool,
	preset:   bool,
}

@(private)
folder_lookup :: proc(ui: ^Ui_State) -> Folder_Lookup {
	lookup := Folder_Lookup {
		slots   = make(map[string]int, len(ui.prefs.folders), context.temp_allocator),
		folders = make([]Folder_Membership, len(ui.prefs.folders), context.temp_allocator),
		now_ms  = time.now()._nsec / 1_000_000,
	}
	for name, index in ui.prefs.folders {
		lookup.slots[name] = index
		set := ui.prefs.folder_rules[name]
		_, preset := folder_default_kind(ui.prefs, name)
		lookup.folders[index] = {
			name     = name,
			rules    = set,
			includes = ui.prefs.folder_includes[name],
			excludes = ui.prefs.folder_excludes[name],
			archived = folder_rules_include_archive(set),
			preset   = preset,
		}
		lookup.needs_name = lookup.needs_name || folder_rules_reference(set, .Name_Has)
		lookup.needs_draft = lookup.needs_draft || folder_rules_reference(set, .Has_Draft)
	}
	if len(ui.pending) > 0 &&
	   .Pending in folder_async_facts(ui.prefs) {lookup.pending = folder_pending_sends(ui)}
	return lookup
}

@(private)
folder_editor_lookup :: proc(ui: ^Ui_State, set: Folder_Rules) -> Folder_Lookup {
	lookup := Folder_Lookup {
		now_ms      = time.now()._nsec / 1_000_000,
		needs_name  = folder_rules_reference(set, .Name_Has),
		needs_draft = folder_rules_reference(set, .Has_Draft),
	}
	if len(ui.pending) > 0 &&
	   .Pending in folder_set_async_facts(set) {lookup.pending = folder_pending_sends(ui)}
	return lookup
}

@(private = "file")
folder_pending_sends :: proc(ui: ^Ui_State) -> map[string]bool {
	if ui.account_ref == "" || account_revoked(ui, ui.account_ref) {return nil}
	pending: map[string]bool
	for &send in ui.pending {
		if send.account_ref != ui.account_ref ||
		   send.dismissed ||
		   send.purged ||
		   send.failed ||
		   send.thread_unavailable ||
		   send.acknowledged {continue}
		if len(pending) == 0 {pending = make(map[string]bool, context.temp_allocator)}
		pending[send.group_id] = true
	}
	return pending
}

@(private)
folder_needs_archive :: proc(prefs: Prefs, name: string) -> bool {
	return(
		name != "" &&
		(len(prefs.folder_includes[name]) > 0 ||
				folder_rules_include_archive(prefs.folder_rules[name])) \
	)
}

@(private)
folder_chat_facts :: proc(ui: ^Ui_State, chat: ^Chat_Row_Ui, lookup: Folder_Lookup) -> Chat_Facts {
	member_index := chat.archived ? ui.archive_members : ui.chat_members
	members, known := member_index[chat.group_id]
	return {
		title = lookup.needs_name ? strings.to_lower(chat.title, context.temp_allocator) : "",
		unread = chat.unread > 0 || ui.prefs.unread_ids[chat.group_id],
		draft = lookup.needs_draft && draft_key(ui.account_ref, chat.group_id) in ui.drafts,
		members = members,
		known = known,
		unread_mention = chat.unread_mention && chat.unread > 0 && !chat.pending,
		pending_send = chat.pending_send || lookup.pending[chat.group_id],
		conversation_kind = chat.conversation_kind,
		accepted = chat.accepted,
		muted = ui.prefs.muted_ids[chat.group_id] ||
		(chat.native_muted && (!chat.has_muted_until || chat.muted_until > lookup.now_ms)),
		pinned = ui.prefs.pinned[chat.group_id],
		archived = chat.archived,
	}
}

@(private = "file")
folder_manual_member :: proc(
	folder: Folder_Membership,
	gid, placed: string,
	archived: bool,
) -> (
	included, explicit: bool,
) {
	if folder.excludes[gid] {return false, true}
	if folder.includes[gid] ||
	   (!archived && placed != "" && placed == folder.name) {return true, true}
	return false, false
}

@(private = "file")
folder_can_match_rules :: proc(folder: Folder_Membership, archived: bool) -> bool {
	return len(folder.rules.rules) > 0 && (!archived || folder.archived)
}

@(private)
folder_member_with_facts :: proc(
	folder: Folder_Membership,
	gid, placed: string,
	facts: Chat_Facts,
) -> bool {
	if included, explicit := folder_manual_member(folder, gid, placed, facts.archived); explicit {
		return included
	}
	return(
		folder_can_match_rules(folder, facts.archived) &&
		folder_rules_match(folder.rules, facts) \
	)
}

@(private)
folder_member :: proc(
	ui: ^Ui_State,
	name: string,
	chat: ^Chat_Row_Ui,
	lookup: Folder_Lookup,
) -> bool {
	slot, found := lookup.slots[name]
	if !found {return false}
	folder := lookup.folders[slot]
	if included, explicit := folder_manual_member(
		folder,
		chat.group_id,
		ui.prefs.folder_of[chat.group_id],
		chat.archived,
	); explicit {return included}
	return(
		folder_can_match_rules(folder, chat.archived) &&
		folder_rules_match(folder.rules, folder_chat_facts(ui, chat, lookup)) \
	)
}

// Saved placement wins, then manual includes, then automatic matches.
// Preset rules do not assign chats to grouped sections.
@(private)
chat_folder_slot :: proc(ui: ^Ui_State, chat: ^Chat_Row_Ui, lookup: Folder_Lookup) -> int {
	unfiled := len(ui.prefs.folders)
	if name, placed := ui.prefs.folder_of[chat.group_id]; placed {
		if name == "" {return unfiled}
		if slot, found := lookup.slots[name];
		   found && !lookup.folders[slot].excludes[chat.group_id] {return slot}
	}
	for folder, slot in lookup.folders {
		if folder.includes[chat.group_id] && !folder.excludes[chat.group_id] {return slot}
	}
	facts: Chat_Facts
	have_facts := false
	for folder, slot in lookup.folders {
		if folder.preset ||
		   len(folder.rules.rules) == 0 ||
		   folder.excludes[chat.group_id] {continue}
		if !have_facts {
			facts = folder_chat_facts(ui, chat, lookup)
			have_facts = true
		}
		if folder_rules_match(folder.rules, facts) {return slot}
	}
	return unfiled
}

@(private)
folder_available_chat :: proc(chat: ^Chat_Row_Ui, in_archive: bool) -> bool {
	return chat.archived == in_archive && (in_archive || !chat.search_only)
}

@(private)
folder_counts :: proc(ui: ^Ui_State) -> []int {
	if len(ui.prefs.folders) == 0 {return nil}
	lookup := folder_lookup(ui)
	counts := make([]int, len(lookup.folders), context.temp_allocator)
	for source, part in ([2][]Chat_Row_Ui{ui.chats[:], ui.archived[:]}) {
		for &chat in source {
			if !folder_available_chat(&chat, part == 1) {continue}
			facts := folder_chat_facts(ui, &chat, lookup)
			placed := ui.prefs.folder_of[chat.group_id]
			for folder, slot in lookup.folders {
				if folder_member_with_facts(
					folder,
					chat.group_id,
					placed,
					facts,
				) {counts[slot] += 1}
			}
		}
	}
	return counts
}
