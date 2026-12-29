package main

import "core:sync"
import "core:testing"
import "core:time"
import "nendo"

@(test)
pending_retry_focus_border :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	memory: []u8
	init_layout(&memory, 32768, {800, 600})
	defer delete(memory)
	ui := Ui_State{account_ref = "local"}
	append(&ui.accounts, Account_Row_Ui{id_hex = ui.account_ref})
	defer delete(ui.accounts)
	p := Pending_Send{account_ref = ui.account_ref, ticket = 5, failed = true}
	id := pending_retry_id(p.ticket)
	FIELD_BORDER = ACCENT
	for focused in ([]bool{false, true}) {
		if focused {ui.timeline_focus.id = id}
		for width in ([]u16{1, 2, 3}) {
			BORDER_W = width
			nendo.begin()
			pending_row(0, &ui, p)
			commands := nendo.end(0)
			retry := nendo.element(id)
			testing.expect(t, retry.found)
			found := false
			for cmd in commands {
				if cmd.kind != .Border || cmd.rect != retry.rect {continue}
				found = true
				if focused {
					testing.expect(t, cmd.border.width.left > BORDER_W)
				} else {
					testing.expect_value(t, cmd.border.width, bw())
				}
			}
			testing.expect(t, found)
		}
	}
}

@(test)
pending_layout_balanced :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	previous := nendo.current_context()
	memory := make([]u8, int(nendo.min_memory_size()))
	defer {
		nendo.set_context(previous)
		delete(memory)
	}
	errors: int
	nendo.init(memory, {800, 600}, {
		handler = proc(error: nendo.Error) {(^int)(error.user_data)^ += 1},
		user_data = &errors,
	})
	nendo.set_measure_text(measure_text, nil)
	ui: Ui_State
	nendo.begin()
	if nendo.box(nendo.id("TestRoot"))({}) {
		if nendo.box(nendo.id("TestTimeline"))({}) {
			pending_row(0, &ui, Pending_Send{body = "Sending", sending_since = time.tick_now()})
		}
	}
	testing.expect(t, errors == 0, "Pending buttons must not close unopened layout elements")
	if errors > 0 {
		return // A corrupt tree can loop indefinitely in EndLayout.
	}
	nendo.end(0)
	testing.expect_value(t, errors, 0)
}
