package main

import "core:fmt"
import "core:slice"
import "core:strings"

@(private)
Folder_Default :: enum {
	Chats,
	Unread,
	Groups,
}

@(private = "file")
FOLDER_DEFAULT_NAMES := [Folder_Default]string {
	.Chats  = N_("Chats"),
	.Unread = N_("Unread"),
	.Groups = N_("Groups"),
}

@(private = "file")
FOLDER_DEFAULT_RULES := [Folder_Default]Folder_Rule_Kind {
	.Chats  = .All_Active,
	.Unread = .Unread,
	.Groups = .Group,
}

@(private)
folder_default_kind :: proc(prefs: Prefs, name: string) -> (Folder_Default, bool) {
	if name != "" {
		for kind in Folder_Default {
			if prefs.folder_defaults[kind] == name {return kind, true}
		}
	}
	return {}, false
}

@(private = "file")
folder_has_default :: proc(prefs: Prefs, kind: Folder_Default) -> bool {
	name := prefs.folder_defaults[kind]
	return name != "" && slice.contains(prefs.folders[:], name)
}

@(private)
folder_defaults_missing :: proc(prefs: Prefs) -> bool {
	for kind in Folder_Default {
		if !folder_has_default(prefs, kind) {return true}
	}
	return false
}

@(private)
folder_restore_defaults :: proc(ui: ^Ui_State) -> bool {
	changed := !ui.prefs.folders_seeded
	ui.prefs.folders_seeded = true
	for kind in Folder_Default {
		if folder_has_default(ui.prefs, kind) {continue}
		base := FOLDER_DEFAULT_NAMES[kind]
		name := base
		for number := 2; slice.contains(ui.prefs.folders[:], name); number += 1 {
			name = fmt.tprintf("%s (%d)", base, number)
		}
		append(&ui.prefs.folders, strings.clone(name))
		delete(ui.prefs.folder_defaults[kind])
		ui.prefs.folder_defaults[kind] = strings.clone(name)
		set: Folder_Rules
		append(&set.rules, Folder_Rule{kind = FOLDER_DEFAULT_RULES[kind]})
		folder_rules_store(ui, name, set)
		changed = true
	}
	return changed
}

@(private)
folder_label :: proc(ui: ^Ui_State, name: string) -> string {
	kind, is_default := folder_default_kind(ui.prefs, name)
	if !is_default || name != FOLDER_DEFAULT_NAMES[kind] {return name}
	return tr(FOLDER_DEFAULT_NAMES[kind])
}
