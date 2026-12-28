package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:testing"

import "nendo"
import rl "sdlrl"

@(test)
patch_metadata :: proc(t: ^testing.T) {
	for ending in ([]string{"\n", "\r\n"}) {
		content := "From 0123456789abcdef Mon Sep 17 00:00:00 2001\nSubject: [PATCH v3 2/4] Keep **literal**\n\tcode readable\n\nExplain the change.\n\n---\n misleading diffstat: 500 insertions\n\ndiff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1,2 @@\n--- removed text\n+++ added text\n+another addition\n\\ No newline at end of file\ndiff --git a/icon.png b/icon.png\nGIT binary patch\nliteral 0\nHcmV?d00001\n-- \n2.50.0\n"
		if ending ==
		   "\r\n" {content, _ = strings.replace_all(content, "\n", ending, context.temp_allocator)}
		encoded, _ := json.marshal(content, {}, context.temp_allocator)
		event := fmt.tprintf(
			`{{"kind":1617,"pubkey":"author","content":%s,"tags":[null,[],["a"],["a",42],["a","30617:bad:ignored"],["a","30617:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb:repo:subproject"]]}}`,
			string(encoded),
		)
		card := nev_parse(transmute([]u8)event, .Event)
		defer nev_patch_test_free(card)
		testing.expect_value(t, card.subject, "Keep **literal** code readable")
		testing.expect_value(t, card.patch.series, "v3 2/4")
		testing.expect_value(t, card.patch.repository, "repo:subproject")
		testing.expect_value(t, card.patch.description, "Explain the change.")
		testing.expect_value(t, card.patch.files, 2)
		testing.expect_value(t, card.patch.added, 2)
		testing.expect_value(t, card.patch.removed, 1)
		for line in card.patch.lines {testing.expect(t, line.text != "2.50.0", "Mail signatures are not part of the diff.")}
	}
	for content in ([]string{"Subject: [PATCH 0/2] A cover letter\n\nDescribe the series.\n\n---\n a.txt | 1 +\n", "Unstructured patch content."}) {
		encoded, _ := json.marshal(content, {}, context.temp_allocator)
		card := nev_parse(
			transmute([]u8)fmt.tprintf(
				`{{"kind":1617,"pubkey":"author","content":%s,"tags":[]}}`,
				string(encoded),
			),
			.Event,
		)
		defer nev_patch_test_free(card)
		testing.expect_value(t, len(card.patch.lines), 0)
		testing.expect_value(t, card.patch.files, 0)
		testing.expect_value(
			t,
			card.patch.description,
			strings.has_prefix(content, "Subject:") ? "Describe the series." : content,
		)
	}
}

@(test)
patch_diff_virtualizes_every_line :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(800, 600, "Patch rows")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes()
	apply_theme(0, 0)
	init_fonts()
	memory: []u8
	init_layout(&memory, 1024, {800, 600})
	ui: Ui_State
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		delete(memory)
		wrap_clear()
	}
	LINES :: 4000
	key :: "patch-virtual-test"
	long := strings.repeat("界", 10000, context.temp_allocator)
	content := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&content, "diff --git a/a.txt b/a.txt\n@@ -0,0 +1,%d @@\n+%s\n", LINES + 1, long)
	for i in 1 ..= LINES {fmt.sbprintf(&content, "+line %d\n", i)}
	encoded, _ := json.marshal(strings.to_string(content), {}, context.temp_allocator)
	card := nev_parse(
		transmute([]u8)fmt.tprintf(
			`{{"kind":1617,"pubkey":"author","content":%s,"tags":[]}}`,
			string(encoded),
		),
		.Event,
	)
	card.excerpt.expanded = true
	nev_cards[key] = card
	defer {nev_patch_test_free(nev_cards[key]); delete_key(&nev_cards, key)}
	view_id := nendo.id("PatchTestScroll")
	height := f32(0)
	for position in ([]f32{0, 0, 0.25, 0.5, 0.75, 1, 1}) {
		if data := nendo.scroll(view_id); data.found {
			data.position.y = -position * (data.content.height - data.viewport.height)
		}
		nendo.begin()
		if nendo.box(view_id)(
		{
			direction = .Column,
			width = nendo.fixed(340),
			height = nendo.fixed(400),
			clip = {y = true, scroll = true},
		},
		) {
			if nendo.box()({direction = .Column}) {nev_patch_card(7, key, nev_cards[key], 320)}
		}
		commands := nendo.end(0)
		testing.expect(t, !layout_overflow)
		data := nendo.scroll(view_id)
		if height == 0 {height = data.content.height}
		testing.expect_value(t, data.content.height, height)
		last, texts := false, 0
		for command in commands {
			if command.kind != .Text {continue}
			texts += 1
			testing.expect(t, command.rect.x + command.rect.width <= 320)
			if command.text.text == "+line 4000" {last = true}
		}
		testing.expect(t, texts > 20 && texts < 100)
		testing.expect_value(t, last, position == 1)
	}
	patch := nev_cards[key].patch
	testing.expect_value(t, patch.complete, len(patch.lines))
}

@(private)
nev_patch_test_free :: proc(card: Nev_Card) {
	delete(card.raw); delete(card.content); delete(card.pubkey)
	delete(card.subject)
	delete(card.patch.repository); delete(card.patch.series); delete(card.patch.lines)
	delete(card.patch.rows); delete(card.patch.offsets)
}
