package main

import "base:intrinsics"
import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

@(private)
Folder_Rule_Kind :: enum {
	Name_Has, // the chat title contains a word, case-insensitive
	Has_Member, // a pubkey is in the group
	Fewer_Than, // the group has fewer than `count` people
	More_Than, // the group has more than `count` people
	Unread, // the chat has unread messages or a manual unread mark
	Has_Draft, // the chat has unsent composer text saved
	Unread_Mention = 7,
	Pending_Send = 8,
	Direct = 9,
	Group = 10,
	Accepted = 11,
	Muted = 12,
	Pinned = 13,
	Archived = 14,
	Group_Node = 15,
	All_Active = 16,
}

@(private)
Folder_Rule :: struct {
	kind:    Folder_Rule_Kind,
	value:   string, // Name_Has: lowercased word; Has_Member: pubkey hex
	count:   int, // Fewer_Than / More_Than bound
	exclude: bool `json:"exclude,omitempty"`,
	nested:  Folder_Rules `json:"nested,omitempty"`,
}

@(private)
Folder_Match :: enum {
	All,
	Any,
}

@(private)
Folder_Rules :: struct {
	match: Folder_Match,
	rules: [dynamic]Folder_Rule,
}

// One editor row: the typed text stays raw until Save parses it.
@(private)
Folder_Rule_Draft :: struct {
	kind:     Folder_Rule_Kind,
	input:    [dynamic]u8,
	field_id: u32, // stable when a sibling shifts to a different index
	depth:    int,
	exclude:  bool,
	match:    Folder_Match,
}

// The editor reserves this many rows up front, so the edit state's
// pointer into a row's buffer survives "Add rule".
@(private)
FOLDER_RULES_CAP :: 16

@(private)
FOLDER_RULE_LABELS := #sparse[Folder_Rule_Kind]string {
	.Name_Has       = N_("Name includes"),
	.Has_Member     = N_("Has member"),
	.Fewer_Than     = N_("Fewer than"),
	.More_Than      = N_("More than"),
	.Unread         = N_("Has unread messages"),
	.Has_Draft      = N_("Has a draft"),
	.Unread_Mention = N_("Has unread mentions of you"),
	.Pending_Send   = N_("Has pending sends"),
	.Direct         = N_("Is a direct chat"),
	.Group          = N_("Is a group chat"),
	.Accepted       = N_("Is accepted"),
	.Muted          = N_("Is muted"),
	.Pinned         = N_("Is pinned"),
	.Archived       = N_("Is archived"),
	.Group_Node     = "",
	.All_Active     = N_("All active chats"),
}

@(private = "file")
ICON_DRAFT :: "\uf044"

@(private = "file")
FOLDER_RULE_ICONS := #sparse[Folder_Rule_Kind]string {
	.Name_Has       = ICON_PENCIL,
	.Has_Member     = ICON_PROFILE,
	.Fewer_Than     = ICON_PEOPLE,
	.More_Than      = ICON_PEOPLE,
	.Unread         = ICON_ENVELOPE,
	.Has_Draft      = ICON_DRAFT,
	.Unread_Mention = "\uf1fa",
	.Pending_Send   = "\uf017",
	.Direct         = ICON_PROFILE,
	.Group          = ICON_PEOPLE,
	.Accepted       = ICON_CHECK,
	.Muted          = ICON_BELL_OFF,
	.Pinned         = ICON_PIN,
	.Archived       = ICON_ARCHIVE,
	.Group_Node     = "",
	.All_Active     = ICON_CHATS,
}

// What the rules read about one inbox row, gathered once per frame.
@(private)
Chat_Facts :: struct {
	title:                                                           string, // lowercased
	unread:                                                          bool,
	draft:                                                           bool,
	members:                                                         []string, // pubkey hex, including you
	known:                                                           bool, // members were read; size rules never guess
	unread_mention, pending_send, accepted, muted, pinned, archived: bool,
	conversation_kind:                                               marmot.Chat_Conversation_Kind,
}

@(private)
folder_rule_holds :: proc(rule: Folder_Rule, facts: Chat_Facts) -> bool {
	switch rule.kind {
	case .Name_Has:
		return strings.contains(facts.title, rule.value)
	case .Has_Member:
		return slice.contains(facts.members, rule.value)
	case .Fewer_Than:
		return facts.known && len(facts.members) < rule.count
	case .More_Than:
		return facts.known && len(facts.members) > rule.count
	case .Unread:
		return facts.unread
	case .Has_Draft:
		return facts.draft
	case .Unread_Mention:
		return facts.unread_mention
	case .Pending_Send:
		return facts.pending_send
	case .Direct:
		return facts.conversation_kind == .DIRECT
	case .Group:
		return facts.conversation_kind == .GROUP
	case .Accepted:
		return facts.accepted
	case .Muted:
		return facts.muted
	case .Pinned:
		return facts.pinned
	case .Archived:
		return facts.archived
	case .All_Active:
		return !facts.archived
	case .Group_Node:
		return folder_rules_match(rule.nested, facts)
	}
	return false
}

// A folder without rules never matches.
@(private)
folder_rules_match :: proc(set: Folder_Rules, facts: Chat_Facts) -> bool {
	if len(set.rules) == 0 {return false}
	for rule in set.rules {
		held := folder_rule_holds(rule, facts) != rule.exclude
		if set.match == .Any && held {return true}
		if set.match == .All && !held {return false}
	}
	return set.match == .All
}

@(private)
folder_rule_count :: proc(set: Folder_Rules) -> int {
	count := 0
	for rule in set.rules {
		count += rule.kind == .Group_Node ? folder_rule_count(rule.nested) : 1
	}
	return count
}

// Reject a saved set as a whole: dropping a child could broaden a match.
@(private)
folder_rules_valid :: proc(set: Folder_Rules, value: json.Value) -> bool {
	object, ok := value.(json.Object)
	if !ok {return false}
	if set.match != .All && set.match != .Any {
		return false
	}
	if mode, found := object["match"]; found && !folder_enum_token(mode, set.match) {
		return false
	}
	if len(set.rules) == 0 {return true}
	nodes, is_array := object["rules"].(json.Array)
	if !is_array || len(nodes) != len(set.rules) {return false}
	for rule, i in set.rules {
		node, is_object := nodes[i].(json.Object)
		if !is_object {return false}
		if kind, found := node["kind"]; !found || !folder_enum_token(kind, rule.kind) {
			return false
		}
		if rule.kind == .Group_Node {
			if len(rule.nested.rules) == 0 || !folder_rules_valid(rule.nested, node["nested"]) {
				return false
			}
		} else if rule.kind < .Name_Has ||
		   rule.kind > max(Folder_Rule_Kind) ||
		   FOLDER_RULE_LABELS[rule.kind] == "" ||
		   len(rule.nested.rules) != 0 {
			return false
		}
	}
	return true
}

@(private = "file")
folder_enum_token :: proc(
	token: json.Value,
	decoded: $T,
) -> bool where intrinsics.type_is_enum(T) {
	#partial switch value in token {
	case json.Integer:
		return value == i64(decoded)
	case json.String:
		return value == fmt.tprintf("%v", decoded)
	}
	return false
}

@(private)
folder_rules_reference :: proc(set: Folder_Rules, kind: Folder_Rule_Kind) -> bool {
	for rule in set.rules {
		if rule.kind == kind ||
		   (rule.kind == .Group_Node && folder_rules_reference(rule.nested, kind)) {return true}
	}
	return false
}

@(private)
folder_rules_include_archive :: proc(set: Folder_Rules) -> bool {
	return folder_has_archive_predicate(set, false)
}

@(private = "file")
folder_has_archive_predicate :: proc(set: Folder_Rules, negated: bool) -> bool {
	for rule in set.rules {
		excluded := negated != rule.exclude
		#partial switch rule.kind {
		case .Archived:
			if !excluded {return true}
		case .All_Active:
			if excluded {return true}
		case .Group_Node:
			if folder_has_archive_predicate(rule.nested, excluded) {return true}
		}
	}
	return false
}

// Membership costs one marmot read per chat, so the chat list asks for
// it only while some rule looks at members.
@(private = "file")
folder_group_needs_members :: proc(set: Folder_Rules) -> bool {
	for rule in set.rules {
		if rule.kind == .Group_Node ? folder_group_needs_members(rule.nested) : rule.kind == .Has_Member || rule.kind == .Fewer_Than || rule.kind == .More_Than {
			return true
		}
	}
	return false
}

@(private)
folder_rules_need_members :: proc(prefs: Prefs) -> bool {
	for _, set in prefs.folder_rules {
		if folder_group_needs_members(set) {
			return true
		}
	}
	return false
}

// Worker side: every row's member pubkeys, keyed by group id. A group
// whose read fails is left out and its size rules stay false.
@(private)
chat_members_fetch :: proc(
	client: ^marmot.Client,
	account: cstring,
	rows: ^marmot.Presented_Chat_List,
	out: ^map[string][]string,
) -> (
	failed: bool,
) {
	for i in 0 ..< rows.rows_len {
		group := rows.rows[i].row.group_id_hex
		list: ^marmot.Group_Member_Record_List
		if marmot.group_members(client, account, group, &list) != .OK {
			failed = true
			continue
		}
		ids := make([]string, list.len)
		for member, j in list.items[:list.len] {
			ids[j] = strings.clone(string(member.member_id_hex))
		}
		marmot.app_group_member_record_list_free(list)
		out[strings.clone(string(group))] = ids
	}
	return
}

@(private)
chat_members_free :: proc(members: ^map[string][]string) {
	for group, ids in members {
		for id in ids {delete(id)}
		delete(ids)
		delete(group)
	}
	delete(members^)
	members^ = nil
}

@(private)
folder_rules_free :: proc(set: Folder_Rules) {
	for rule in set.rules {
		delete(rule.value)
		folder_rules_free(rule.nested)
	}
	delete(set.rules)
}

// Keep a chat in `name` by hand; "" keeps it in Unfiled.
@(private)
folder_place :: proc(ui: ^Ui_State, group_id, name: string) {
	if folder, placed := &ui.prefs.folder_of[group_id]; placed {
		delete(folder^)
		folder^ = strings.clone(name)
		return
	}
	ui.prefs.folder_of[strings.clone(group_id)] = strings.clone(name)
}

// Drop a hand placement, handing the chat back to folder rules.
@(private)
folder_unplace :: proc(ui: ^Ui_State, group_id: string) {
	if group_id not_in ui.prefs.folder_of {return}
	key, folder := delete_key(&ui.prefs.folder_of, group_id)
	delete(key)
	delete(folder)
}

// True when a chat sits where it is because someone put it there.
@(private)
folder_placed :: proc(ui: ^Ui_State, group_id: string) -> bool {
	folder, placed := ui.prefs.folder_of[group_id]
	return placed && (folder == "" || slice.contains(ui.prefs.folders[:], folder))
}

// Drop a folder's rules, key included.
@(private)
folder_rules_drop :: proc(ui: ^Ui_State, name: string) {
	if name not_in ui.prefs.folder_rules {return}
	key, set := delete_key(&ui.prefs.folder_rules, name)
	folder_rules_free(set)
	delete(key)
}

// Store a parsed rule set under `name`; an empty set removes the entry.
@(private)
folder_rules_store :: proc(ui: ^Ui_State, name: string, set: Folder_Rules) {
	folder_rules_drop(ui, name)
	if len(set.rules) == 0 {
		folder_rules_free(set)
		return
	}
	ui.prefs.folder_rules[strings.clone(name)] = set
}

@(private)
folder_rule_typed :: proc(kind: Folder_Rule_Kind) -> bool {
	return kind <= .More_Than
}

@(private = "file")
folder_rule_counts :: proc(kind: Folder_Rule_Kind) -> bool {
	return kind == .Fewer_Than || kind == .More_Than
}

@(private)
folder_rule_box_id :: proc(field_id: u32) -> string {
	return fmt.tprintf("FolderRuleBox%d", field_id)
}

@(private = "file")
folder_rule_pick_id :: proc(kind: Folder_Rule_Kind) -> string {
	return fmt.tprintf("FolderRulePick%d", int(kind))
}

@(private = "file")
folder_rules_clear :: proc(ui: ^Ui_State) {
	for draft in ui.folder_rules {delete(draft.input)}
	clear(&ui.folder_rules)
	reserve(&ui.folder_rules, FOLDER_RULES_CAP)
}

// Fill the editor rows from a folder's saved rules ("" = a new folder).
@(private)
folder_rules_load :: proc(ui: ^Ui_State, name: string) {
	folder_rules_clear(ui)
	ui.folder_rule_focus = 0
	ui.folder_rule_menu = -1
	ui.folder_rule_next_id = 0
	ui.folder_match = .All
	if name == "" {return}
	set := ui.prefs.folder_rules[name]
	ui.folder_match = set.match
	folder_group_load(ui, set, 0)
}

@(private = "file")
folder_group_load :: proc(ui: ^Ui_State, set: Folder_Rules, depth: int) {
	for rule in set.rules {
		draft := Folder_Rule_Draft {
			kind     = rule.kind,
			depth    = depth,
			field_id = ui.folder_rule_next_id,
			exclude  = rule.exclude,
			match    = rule.nested.match,
		}
		ui.folder_rule_next_id += 1
		if rule.kind == .Group_Node {
			append(&ui.folder_rules, draft)
			folder_group_load(ui, rule.nested, depth + 1)
			continue
		}
		#partial switch rule.kind {
		case .Name_Has:
			append(&draft.input, rule.value)
		case .Has_Member:
			npub := hex_npub(rule.value)
			append(&draft.input, npub)
			delete(npub)
		case .Fewer_Than, .More_Than:
			append(&draft.input, fmt.tprintf("%d", rule.count))
		}
		append(&ui.folder_rules, draft)
	}
}

// Parse the editor rows. Blank rows are skipped. On a row that doesn't
// parse, `bad` is its index and `why` the toast; the set is then empty.
@(private)
folder_rules_parse :: proc(ui: ^Ui_State) -> (set: Folder_Rules, bad: int, why: string) {
	set.match = ui.folder_match
	index := 0
	bad, why = folder_group_parse(&set, ui.folder_rules[:], &index, 0)
	if bad >= 0 {
		folder_rules_free(set)
		return {}, bad, why
	}
	return set, -1, ""
}

@(private = "file")
folder_group_parse :: proc(
	set: ^Folder_Rules,
	drafts: []Folder_Rule_Draft,
	index: ^int,
	depth: int,
) -> (
	int,
	string,
) {
	for index^ < len(drafts) && drafts[index^].depth == depth {
		i := index^
		index^ += 1
		draft := &drafts[i]
		if draft.kind == .Group_Node {
			append(
				&set.rules,
				Folder_Rule {
					kind = .Group_Node,
					exclude = draft.exclude,
					nested = {match = draft.match},
				},
			)
			nested := &set.rules[len(set.rules) - 1].nested
			bad, why := folder_group_parse(nested, drafts, index, depth + 1)
			if bad >= 0 {
				return bad, why
			}
			if len(nested.rules) == 0 {
				delete(nested.rules)
				pop(&set.rules)
			}
			continue
		}
		text := strings.trim_space(string(draft.input[:]))
		rule := Folder_Rule {
			kind    = draft.kind,
			exclude = draft.exclude,
		}
		#partial switch draft.kind {
		case .Name_Has:
			if text == "" {continue}
			rule.value = strings.to_lower(text)
		case .Has_Member:
			if text == "" {continue}
			hex := mention_hex(text)
			if hex == "" {
				return i, tr("Enter the member as an npub and try again.")
			}
			rule.value = strings.clone(hex)
		case .Fewer_Than, .More_Than:
			if text == "" {
				return i, tr("Enter a number of people.")
			}
			count, ok := strconv.parse_int(text, 10)
			if !ok || count < 0 {
				return i, tr("Enter the number of people as a whole number and try again.")
			}
			if draft.kind == .Fewer_Than && count < 2 {
				return i, tr("Enter at least 2 people. Counts include you.")
			}
			rule.count = count
		}
		append(&set.rules, rule)
	}
	return -1, ""
}

@(private = "file")
FOLDER_QUICK_KEYWORD_ID :: "FolderQuickKeyword"

@(private = "file")
FOLDER_QUICK_RULES := [?]struct {
	kind:  Folder_Rule_Kind,
	label: string,
} {
	{.All_Active, N_("Include all active chats")},
	{.Unread, N_("Unread only")},
	{.Unread_Mention, N_("Unread mentions only")},
	{.Pinned, N_("Pinned chats only")},
	{.Group, N_("Groups only")},
	{.Direct, N_("Direct chats only")},
	{.Archived, N_("Archived only")},
}

@(private = "file")
Folder_Quick_Rule_State :: enum {
	Enabled,
	Advanced,
	Full,
}

// Quick controls edit individual terms of Match all, not groups or exclusions.
@(private = "file")
folder_quick_rule :: proc(
	ui: ^Ui_State,
	kind: Folder_Rule_Kind,
) -> (
	index: int,
	state: Folder_Quick_Rule_State,
) {
	index = -1
	for &draft, i in ui.folder_rules {
		if draft.depth != 0 || draft.kind != kind {continue}
		if draft.exclude || index >= 0 {return -1, .Advanced}
		index = i
	}
	if ui.folder_match != .All {return index, .Advanced}
	return index, index < 0 && len(ui.folder_rules) >= FOLDER_RULES_CAP ? .Full : .Enabled
}

@(private = "file")
folder_quick_toggle :: proc(
	ui: ^Ui_State,
	kind: Folder_Rule_Kind,
) -> (
	index, replace: int,
	state: Folder_Quick_Rule_State,
) {
	index, state = folder_quick_rule(ui, kind)
	if index >= 0 || state == .Advanced {return index, -1, state}
	opposite: Folder_Rule_Kind
	#partial switch kind {
	case .All_Active:
		opposite = .Archived
	case .Archived:
		opposite = .All_Active
	case .Group:
		opposite = .Direct
	case .Direct:
		opposite = .Group
	case:
		return index, -1, state
	}
	other, other_state := folder_quick_rule(ui, opposite)
	if other_state == .Advanced {return index, -1, .Advanced}
	if other >= 0 {return index, other, .Enabled}
	return index, -1, state
}

@(private)
folder_quick_rules :: proc(ui: ^Ui_State) {
	if ui.folder_match == .Any {
		nendo.text(tr("Automatic rules"), {font = FONT_TITLE, size = 14, color = TEXT})
		nendo.text(
			tr("This folder adds chats that match any rule. Open Advanced rules to edit them."),
			{font = FONT_BODY, size = 13, color = TEXT_DIM},
		)
		return
	}
	active := FOLDER_QUICK_RULES[0]
	folder_quick_rule_row(ui, active.kind, tr(active.label), rr(14))
	if nendo.box(nendo.id("FolderQuickRules"))(
	{width = nendo.grow(), direction = .Column, gap = 8},
	) {
		nendo.text(tr("Automatic rules"), {font = FONT_TITLE, size = 14, color = TEXT})
		folder_quick_keyword(ui)
		if nendo.box(nendo.id("FolderQuickSwitches"))(
		{width = nendo.grow(), direction = .Column, gap = 2},
		) {
			corner := rr(14).top_left
			for rule, i in FOLDER_QUICK_RULES[1:] {
				top := i == 0 ? corner : 0
				bottom := i == len(FOLDER_QUICK_RULES) - 2 ? corner : 0
				folder_quick_rule_row(ui, rule.kind, tr(rule.label), {top, top, bottom, bottom})
			}
		}
		nendo.text(
			tr("Chats must match every rule shown here."),
			{font = FONT_BODY, size = 12, color = TEXT_DIM},
		)
	}
}

@(private = "file")
folder_quick_rule_row :: proc(
	ui: ^Ui_State,
	kind: Folder_Rule_Kind,
	label: string,
	radius: nendo.Radius,
) {
	index, _, state := folder_quick_toggle(ui, kind)
	enabled := state == .Enabled
	id := nendo.id("FolderQuickRule", u32(kind))
	if nendo.box(id)(
	{
		width = nendo.grow(),
		height = nendo.fit(min = settings_tap_size(56)),
		padding = {left = 14, right = 14, top = 8, bottom = 8},
		gap = 12,
		align = {y = .Center},
		color = enabled && hovered() ? HOVER : ROW_BG,
		radius = radius,
		border = enabled && ui.focus == .Compose && kb_focus == FOLDER_RULE_LABELS[kind] ? kb_ring(ACCENT) : {},
	},
	) {
		nendo.text(FOLDER_RULE_ICONS[kind], {font = FONT_ICON, size = 22, color = TEXT_DIM})
		if nendo.box(nendo.id_local("Label"))({width = nendo.grow()}) {
			nendo.text(label, {font = FONT_BODY, size = 16, color = enabled ? TEXT : TEXT_DIM})
		}
		if state == .Advanced && index < 0 {
			nendo.text(ICON_LOCK, {font = FONT_ICON, size = 14, color = TEXT_DIM})
		} else if nendo.box(nendo.id_local("Switch"))(
		{
			width = nendo.fixed(48),
			height = nendo.fixed(28),
			padding = nendo.pad(4),
			align = {x = index >= 0 ? .Right : .Left, y = .Center},
			color = index >= 0 && enabled ? ACCENT : CARD_WELL,
			border = index >= 0 && enabled ? {} : nendo.Border{color = TEXT_DIM, width = bw()},
			radius = rr(14),
		},
		) {
			if nendo.box()(
			{
				width = nendo.fixed(20),
				height = nendo.fixed(20),
				color = index >= 0 && enabled ? ON_ACCENT : TEXT_DIM,
				radius = rr(10),
			},
			) {}
		}
		if hovered() {
			switch state {
			case .Enabled:
				cursor_raise(.Pointer)
			case .Advanced:
				tooltip(tr("Edit in advanced rules"))
			case .Full:
				tooltip(tr("Remove a rule to add another."))
			}
		}
	}
}

@(private = "file")
folder_quick_keyword :: proc(ui: ^Ui_State) {
	index, state := folder_quick_rule(ui, .Name_Has)
	focused :=
		state == .Enabled && index >= 0 && ui.focus == .FolderRule && ui.folder_rule_focus == index
	nendo.text(tr("Keyword"), {font = FONT_BODY, size = 12, color = TEXT_DIM})
	if nendo.box(nendo.id(FOLDER_QUICK_KEYWORD_ID))(
	{
		width = nendo.grow(),
		height = nendo.fixed(settings_tap_size(46)),
		padding = {left = 14, right = 14},
		align = {y = .Center},
		color = ROW_BG,
		border = focused ? nendo.Border{color = ACCENT, width = bw()} : {},
		radius = rr(23),
	},
	) {
		if state == .Enabled {
			empty: [dynamic]u8
			input := index >= 0 ? &ui.folder_rules[index].input : &empty
			field_text(ui, FOLDER_QUICK_KEYWORD_ID, input, tr("Optional"), focused, 14, TEXT_DIM)
			if hovered() {cursor_raise(.Text)}
		} else {
			label :=
				state == .Advanced ? tr("Edit in advanced rules") : tr("Remove a rule to add a keyword")
			nendo.text(label, {font = FONT_BODY, size = 14, color = TEXT_DIM})
		}
	}
	nendo.text(tr("Matches text in chat titles."), {font = FONT_BODY, size = 12, color = TEXT_DIM})
}

@(private)
folder_rules_editor :: proc(ui: ^Ui_State) {
	nendo.text(
		tr("Matching chats are included automatically. People counts include you."),
		{font = FONT_BODY, size = 12, color = TEXT_LO},
	)
	next := 0
	folder_group_editor(ui, &next, -1, 0, ui.folder_match)
}

@(private = "file")
folder_tree_id :: proc(base: string, index: int) -> string {
	return index < 0 ? base : fmt.tprintf("%s%d", base, index)
}

@(private = "file")
folder_group_editor :: proc(ui: ^Ui_State, next: ^int, index, depth: int, mode: Folder_Match) {
	if index >= 0 || len(ui.folder_rules) > 1 || mode == .Any {
		id := nendo.id(folder_tree_id("FolderMatch", index))
		if nendo.box(id)(settings_choices(id)) {
			folder_match_chip(
				folder_tree_id("FolderMatchAll", index),
				tr("Match all rules"),
				mode == .All,
			)
			folder_match_chip(
				folder_tree_id("FolderMatchAny", index),
				tr("Match any rule"),
				mode == .Any,
			)
		}
	}
	for next^ < len(ui.folder_rules) && ui.folder_rules[next^].depth == depth {
		i := next^
		next^ += 1
		draft := &ui.folder_rules[i]
		if draft.kind != .Group_Node {
			folder_rule_row(ui, draft, i)
			continue
		}
		if nendo.box(nendo.id("FolderRuleGroup", u32(i)))(
		{
			width = nendo.grow(),
			direction = .Column,
			gap = 8,
			padding = {left = 7},
			border = {color = FIELD_BORDER, width = {left = bw().left}},
		},
		) {
			if nendo.box(nendo.id("FolderGroupHead", u32(i)))(
			{width = nendo.grow(), gap = 8, align = {y = .Center}},
			) {
				nendo.text(tr("Rule group"), {font = FONT_TITLE, size = 13, color = TEXT})
				folder_node_actions(draft, i)
			}
			folder_group_editor(ui, next, i, depth + 1, draft.match)
		}
	}
	if len(ui.folder_rules) < FOLDER_RULES_CAP {
		id := nendo.id(folder_tree_id("FolderAdd", index))
		if nendo.box(id)(settings_choices(id)) {
			folder_action(folder_tree_id("FolderRuleAdd", index), tr("Add rule"))
			folder_action(folder_tree_id("FolderGroupAdd", index), tr("Add group"))
		}
	}
}

@(private = "file")
folder_match_chip :: proc(id, label: string, selected: bool) {
	if nendo.box(nendo.id(id))(
	{
		height = nendo.fixed(settings_tap_size(32)),
		padding = {left = 12, right = 12},
		align = {y = .Center},
		color = selected ? SELECTED : (hovered() ? HOVER : ROW_BG),
		border = {color = selected ? ACCENT : FIELD_BORDER, width = bw()},
		radius = rr(8),
	},
	) {
		nendo.text(label, {font = FONT_TITLE, size = 13, color = TEXT})
		if hovered() {cursor_raise(.Pointer)}
	}
}

@(private = "file")
folder_node_actions :: proc(draft: ^Folder_Rule_Draft, index: int) {
	folder_match_chip(folder_tree_id("FolderExclude", index), tr("Exclude"), draft.exclude)
	if nendo.box(nendo.id("FolderRuleRemove", u32(index)))(
	{
		width = nendo.fixed(settings_tap_size(30)),
		height = nendo.fixed(settings_tap_size(30)),
		align = {x = .Center, y = .Center},
		color = hovered() ? HOVER : {},
		radius = rr(7),
	},
	) {
		nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 12, color = TEXT_DIM})
		if hovered() {
			tooltip(draft.kind == .Group_Node ? tr("Remove group") : tr("Remove rule"))
			cursor_raise(.Pointer)
		}
	}
}

@(private = "file")
folder_rule_row :: proc(ui: ^Ui_State, draft: ^Folder_Rule_Draft, index: int) {
	menu_open := ui.folder_rule_menu == index
	if nendo.box(nendo.id("FolderRule", u32(index)))(
	{
		width = nendo.grow(),
		height = nendo.fit(),
		direction = .Column,
		gap = 8,
		padding = nendo.pad(8),
		border = {color = FIELD_BORDER, width = bw()},
		radius = rr(9),
	},
	) {
		if nendo.box(nendo.id("FolderRuleHead", u32(index)))(
		{width = nendo.grow(), gap = 8, align = {y = .Center}},
		) {
			if nendo.box(nendo.id("FolderRuleKind", u32(index)))(
			{
				width = nendo.grow(),
				height = nendo.fixed(settings_tap_size(36)),
				padding = {left = 10, right = 10},
				gap = 8,
				align = {y = .Center},
				color = menu_open ? SELECTED : (hovered() ? HOVER : ROW_BG),
				border = {color = menu_open ? ACCENT : FIELD_BORDER, width = bw()},
				radius = rr(9),
			},
			) {
				nendo.text(
					FOLDER_RULE_ICONS[draft.kind],
					{font = FONT_ICON, size = 12, color = TEXT_DIM},
				)
				nendo.text(
					tr(FOLDER_RULE_LABELS[draft.kind]),
					{font = FONT_TITLE, size = 13, color = TEXT},
				)
				nendo.text("\u2304", {font = FONT_TITLE, size = 13, color = TEXT_DIM})
				if hovered() && !menu_open {
					tooltip(tr("Change rule type"))
					cursor_raise(.Pointer)
				}
				if menu_open {
					folder_rule_menu(index)
				}
			}
			folder_node_actions(draft, index)
		}
		if folder_rule_typed(draft.kind) {
			if nendo.box(nendo.id("FolderRuleValue", u32(index)))(
			{width = nendo.grow(), gap = 8, align = {y = .Center}},
			) {
				focused := ui.focus == .FolderRule && ui.folder_rule_focus == index
				id := folder_rule_box_id(draft.field_id)
				counts := folder_rule_counts(draft.kind)
				if nendo.box(nendo.id(id))(
				{
					width = nendo.grow(),
					height = nendo.fixed(settings_tap_size(36)),
					padding = {left = 12, right = 12},
					align = {y = .Center},
					color = ROW_BG,
					radius = rr(9),
					border = {color = focused ? ACCENT : FIELD_BORDER, width = bw()},
				},
				) {
					placeholder :=
						draft.kind == .Has_Member ? "npub1..." : (counts ? tr("Number") : tr("Word"))
					field_text(ui, id, &draft.input, placeholder, focused, 13, TEXT_LO)
				}
				if counts {
					nendo.text(tr("people"), {font = FONT_BODY, size = 13, color = TEXT_DIM})
				}
			}
			if draft.kind == .Fewer_Than && len(draft.input) == 0 {
				nendo.text(
					tr("Example: fewer than 2 people."),
					{font = FONT_BODY, size = 12, color = TEXT_DIM},
				)
			}
		}
	}
}

// Floats outside the editor's scroll clip and stays within the viewport.
@(private = "file")
folder_rule_menu :: proc(index: int) {
	chip := nendo.element(nendo.id("FolderRuleKind", u32(index)))
	menu := nendo.element(nendo.id("FolderRuleMenu"))
	height: f32 = menu.found ? menu.rect.height : 250
	width := fit_w(280)
	x, y := panel_pos(
		chip.rect.x,
		chip.rect.y + chip.rect.height + 4,
		width,
		min(height, modal_h(1200)),
	)
	if nendo.box(nendo.id("FolderRuleMenu"))(
	{
		direction = .Column,
		width = nendo.fixed(width),
		height = nendo.fit(max = modal_h(1200)),
		padding = nendo.pad(4),
		gap = 1,
		floating = {
			attach_to = .Root,
			offset = {x, y},
			attach = {element = .Left_Top, parent = .Left_Top},
			z = 14,
		},
		clip = {y = true, scroll = true},
		color = CARD,
		radius = rr(10),
		border = {color = ELEVATED_BORDER, width = bw()},
	},
	) {
		for kind in Folder_Rule_Kind {
			if FOLDER_RULE_LABELS[kind] == "" {continue}
			ctx_item(
				folder_rule_pick_id(kind),
				FOLDER_RULE_ICONS[kind],
				tr(FOLDER_RULE_LABELS[kind]),
			)
		}
	}
	scrollbar(nendo.id("FolderRuleMenu"), 15)
}

@(private = "file")
focus_rule :: proc(ui: ^Ui_State, index: int, id: string = "") {
	ui.focus = .FolderRule
	ui.folder_rule_focus = index
	if rl.HasTouch() {
		touch_field = nendo.id(id != "" ? id : folder_rule_box_id(ui.folder_rules[index].field_id))
	}
}

@(private)
focus_folder_quick_keyword :: proc(ui: ^Ui_State) -> bool {
	index, state := folder_quick_rule(ui, .Name_Has)
	if state != .Enabled {return false}
	if index < 0 {
		index = len(ui.folder_rules)
		folder_rule_insert(ui, .Name_Has, index, 0)
	}
	focus_rule(ui, index, FOLDER_QUICK_KEYWORD_ID)
	return true
}

@(private)
folder_quick_keys :: proc(ui: ^Ui_State, order: []string) -> int {
	n := 0
	for rule, i in FOLDER_QUICK_RULES {
		if i == 1 {
			if _, state := folder_quick_rule(ui, .Name_Has); state == .Enabled {
				order[n] = FOLDER_QUICK_KEYWORD_ID
				n += 1
			}
		}
		if _, _, state := folder_quick_toggle(ui, rule.kind); state != .Enabled {continue}
		order[n] = FOLDER_RULE_LABELS[rule.kind]
		n += 1
	}
	return n
}

@(private)
folder_quick_key_id :: proc(key: string) -> nendo.Id {
	for rule in FOLDER_QUICK_RULES {
		if key ==
		   FOLDER_RULE_LABELS[rule.kind] {return nendo.id("FolderQuickRule", u32(rule.kind))}
	}
	return {}
}

@(private)
drop_empty_folder_keyword :: proc(ui: ^Ui_State) {
	if ui.focus != .FolderRule {return}
	index := ui.folder_rule_focus
	if index >= len(ui.folder_rules) {return}
	draft := &ui.folder_rules[index]
	if draft.kind == .Name_Has &&
	   draft.depth == 0 &&
	   !draft.exclude &&
	   strings.trim_space(string(draft.input[:])) == "" {folder_rule_remove(ui, index)}
}

@(private)
handle_folder_quick_rules :: proc(ui: ^Ui_State, key: Control_Key) -> bool {
	index, state := folder_quick_rule(ui, .Name_Has)
	if state == .Enabled {
		if index < 0 &&
		   nendo.pointer_over(nendo.id(FOLDER_QUICK_KEYWORD_ID)) &&
		   ((rl.TouchActive() ? mouse_released() : mouse_pressed()) ||
				   rl.IsMouseButtonPressed(.MIDDLE)) {
			index = len(ui.folder_rules)
			folder_rule_insert(ui, .Name_Has, index, 0)
		}
		if index >= 0 &&
		   field_mouse(ui, &ui.folder_rules[index].input, FOLDER_QUICK_KEYWORD_ID, 14) {
			focus_rule(ui, index, FOLDER_QUICK_KEYWORD_ID)
			return true
		}
	}
	released := mouse_released()
	if !released && key != .Pressed {return false}
	for rule in FOLDER_QUICK_RULES {
		if !(released && nendo.pointer_over(nendo.id("FolderQuickRule", u32(rule.kind)))) &&
		   !(key == .Pressed && kb_focus == FOLDER_RULE_LABELS[rule.kind]) {continue}
		drop_empty_folder_keyword(ui)
		ui.focus = .Compose
		ui.ed_target = nil
		at, replace, action := folder_quick_toggle(ui, rule.kind)
		if action != .Enabled {return true}
		if at >= 0 {
			folder_rule_remove(ui, at)
		} else if replace >= 0 {
			ui.folder_rules[replace].kind = rule.kind
		} else {
			folder_rule_insert(ui, rule.kind, len(ui.folder_rules), 0)
		}
		return true
	}
	return false
}

// The open type menu captures every event until a release picks a type
// or dismisses it. Runs before the modal's own outside-click dismissal,
// since the menu can hang past the modal's bottom edge.
@(private)
handle_folder_rule_menu :: proc(ui: ^Ui_State) -> bool {
	index := ui.folder_rule_menu
	if index < 0 {return false}
	if rl.IsKeyPressed(.ESCAPE) {
		ui.folder_rule_menu = -1
		return true
	}
	if !mouse_released() {return true}
	ui.folder_rule_menu = -1
	if index >= len(ui.folder_rules) {return true}
	draft := &ui.folder_rules[index]
	for kind in Folder_Rule_Kind {
		if FOLDER_RULE_LABELS[kind] == "" ||
		   !nendo.pointer_over(nendo.id(folder_rule_pick_id(kind))) ||
		   kind == draft.kind {continue}
		draft.kind = kind
		clear(&draft.input)
		if folder_rule_typed(kind) {
			focus_rule(ui, index)
		} else if ui.focus == .FolderRule && ui.folder_rule_focus == index {
			ui.focus = .Folder
		}
		break
	}
	return true
}

// Rule-row input inside the editor; true when the event was consumed.
@(private)
handle_folder_rules :: proc(ui: ^Ui_State, key: Control_Key) -> bool {
	if key == .Pressed && (kb_focus == "FolderRuleAdd" || kb_focus == "FolderGroupAdd") {
		return click_folder_group(ui, -1, &ui.folder_match, key)
	}
	for &draft, i in ui.folder_rules {
		if !folder_rule_typed(draft.kind) {continue}
		if field_mouse(ui, &draft.input, folder_rule_box_id(draft.field_id)) {
			focus_rule(ui, i)
			return true
		}
	}
	if !mouse_released() {return false}
	for &draft, i in ui.folder_rules {
		if nendo.pointer_over(nendo.id("FolderRuleKind", u32(i))) {
			ui.folder_rule_menu = i
			return true
		}
		if clicked(folder_tree_id("FolderExclude", i)) {
			draft.exclude = !draft.exclude
			return true
		}
		if nendo.pointer_over(nendo.id("FolderRuleRemove", u32(i))) {
			folder_rule_remove(ui, i)
			return true
		}
		if draft.kind == .Group_Node && click_folder_group(ui, i, &draft.match) {
			return true
		}
	}
	return click_folder_group(ui, -1, &ui.folder_match)
}

@(private = "file")
folder_subtree_end :: proc(drafts: []Folder_Rule_Draft, index: int) -> int {
	depth := drafts[index].depth
	end := index + 1
	for end < len(drafts) && drafts[end].depth > depth {
		end += 1
	}
	return end
}

@(private = "file")
folder_rule_remove :: proc(ui: ^Ui_State, index: int) {
	end := folder_subtree_end(ui.folder_rules[:], index)
	for i in index ..< end {delete(ui.folder_rules[i].input)}
	copy(ui.folder_rules[index:], ui.folder_rules[end:])
	resize(&ui.folder_rules, len(ui.folder_rules) - (end - index))
	ui.ed_target = nil
	if ui.focus == .FolderRule {
		if ui.folder_rule_focus >= end {
			ui.folder_rule_focus -= end - index
		} else if ui.folder_rule_focus >= index {
			ui.focus = .Folder
		}
	}
}

@(private = "file")
folder_rule_insert :: proc(ui: ^Ui_State, kind: Folder_Rule_Kind, at, depth: int) {
	// Moving existing rows can invalidate the active edit buffer pointer.
	if at < len(ui.folder_rules) || len(ui.folder_rules) == cap(ui.folder_rules) {
		ui.ed_target = nil
	}
	inject_at(
		&ui.folder_rules,
		at,
		Folder_Rule_Draft{kind = kind, field_id = ui.folder_rule_next_id, depth = depth},
	)
	ui.folder_rule_next_id += 1
}

@(private = "file")
click_folder_group :: proc(
	ui: ^Ui_State,
	index: int,
	mode: ^Folder_Match,
	key: Control_Key = .None,
) -> bool {
	if clicked(folder_tree_id("FolderMatchAll", index)) {
		mode^ = .All
		return true
	}
	if clicked(folder_tree_id("FolderMatchAny", index)) {
		mode^ = .Any
		return true
	}
	if len(ui.folder_rules) >= FOLDER_RULES_CAP {
		return false
	}
	group :=
		clicked(folder_tree_id("FolderGroupAdd", index)) ||
		(key == .Pressed && kb_focus == "FolderGroupAdd")
	if !group && !clicked(folder_tree_id("FolderRuleAdd", index)) && key != .Pressed {
		return false
	}
	depth, at := 0, len(ui.folder_rules)
	if index >= 0 {
		depth = ui.folder_rules[index].depth + 1
		at = folder_subtree_end(ui.folder_rules[:], index)
	}
	folder_rule_insert(ui, group ? .Group_Node : .Name_Has, at, depth)
	if !group {
		focus_rule(ui, at)
	} else if ui.focus == .FolderRule {
		ui.focus = .Folder
	}
	return true
}
