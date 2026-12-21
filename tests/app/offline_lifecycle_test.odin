package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private = "file")
Send_Event :: enum {
	Timeout,
	Reject,
	Ack,
	Timer,
	Manual,
	Switch,
	Revoke,
	Discard,
	Restart,
	Other_Ack,
}

@(private = "file")
Send_Phase :: enum {
	Sending,
	Queued,
	Failed,
	Dismissed,
	Removed,
}

@(private = "file")
Send_Model :: struct {
	phase:         Send_Phase,
	attempts:      int,
	away, revoked: bool,
}

// Model the last settled checkpoint separately: a crash during a retry
// restores the previous durable row, not the current worker's memory.
@(private = "file")
offline_schedule :: proc(
	t: ^testing.T,
	seed: u64,
	events: []Send_Event,
	counts: ^[Send_Event]int,
	random: ^u64 = nil,
) -> bool {
	model := Send_Model {
		phase = .Sending,
	}
	disk := Send_Model {
		phase = .Removed,
	}
	ui := Ui_State {
		selected    = -1,
		account_ref = "owner",
	}
	profile: Device_Profile
	ui.devices.profiles["owner"] = &profile
	append(&ui.accounts, Account_Row_Ui{id_hex = "owner"}, Account_Row_Ui{id_hex = "other"})
	send_ticket += 1
	append(
		&ui.pending,
		Pending_Send {
			ticket = send_ticket,
			account_ref = strings.clone("owner"),
			group_id = strings.clone("chat"),
			body = strings.clone("draft"),
		},
	)
	defer {
		for &p in ui.pending {free_pending(&p)}
		delete(ui.pending); delete(ui.accounts); delete(ui.devices.profiles)
		for key in ui.hidden {delete(key)}
		delete(ui.hidden)
		os.remove(offline_path()); os.remove(hidden_path())
	}
	for &event, step in events {
		if model.phase == .Removed {break}
		if random != nil {
			// Xorshift64 keeps a seed reproducible across standard library releases.
			random^ ~= random^ << 13
			random^ ~= random^ >> 7
			random^ ~= random^ << 17
			index := int(random^ % 8)
			switch model.phase {
			case .Sending, .Dismissed:
				choices := [8]Send_Event {
					.Timeout,
					.Timeout,
					.Ack,
					.Reject,
					.Switch,
					.Discard,
					.Revoke,
					.Restart,
				}
				event = choices[index]
			case .Queued, .Failed:
				choices := [8]Send_Event {
					.Timer,
					.Manual,
					.Timer,
					.Manual,
					.Switch,
					.Discard,
					.Revoke,
					.Restart,
				}
				event = choices[index]
			case .Removed:
				unreachable()
			}
		}
		counts[event] += 1
		p := &ui.pending[0]
		before := model
		ok := true
		switch event {
		case .Switch:
			model.away = !model.away
			ui.account_ref = model.away ? "other" : "owner"
		case .Revoke:
			model.revoked = true
			if model.phase == .Queued {model.phase = .Failed}
			profile.revoked = true
			offline_revoke(&ui, "owner")
		case .Timer, .Manual:
			allowed :=
				!model.away &&
				!model.revoked &&
				((event == .Timer && model.phase == .Queued) ||
						(event == .Manual && model.phase == .Failed))
			if allowed {
				model.phase = .Sending
				if event == .Manual {model.attempts = 0}
			}
			ok = begin_pending_retry(&ui, p, event == .Timer ? .Timer : .Manual) == allowed
		case .Other_Ack:
			// A second worker finishing rewrites the whole queue, including
			// the checkpoint of any manual retry still in flight.
			send_ticket += 1
			append(
				&ui.pending,
				Pending_Send {
					ticket = send_ticket,
					account_ref = strings.clone("other"),
					group_id = strings.clone("chat"),
					body = strings.clone("second"),
				},
			)
			append(&sends_done, Send_Done{ticket = send_ticket})
			drain_sends(&ui, nil)
		case .Discard:
			model.phase =
				model.phase == .Sending || model.phase == .Dismissed ? .Dismissed : .Removed
			delete_pending(&ui, 0)
			disk.phase = .Removed
		case .Restart:
			model.phase, model.attempts = disk.phase, disk.attempts
			if model.revoked && model.phase == .Queued {model.phase = .Failed}
			free_pending(p)
			clear(&ui.pending)
			load_offline(&ui)
		case .Ack, .Reject, .Timeout:
			if event == .Ack || model.phase == .Dismissed {
				model.phase = .Removed
			} else if model.revoked {
				model.phase = model.attempts > 0 ? .Failed : .Removed
			} else {
				model.attempts += 1
				model.phase = event == .Reject || model.attempts >= 8 ? .Failed : .Queued
			}
			disk = model
			done := Send_Done {
				ticket = p.ticket,
			}
			if event == .Ack {
				append(&done.ids, strings.clone("receipt"))
			} else {
				done.status = event == .Timeout ? .TIMEOUT : .INVALID_MESSAGE_DRAFT
				done.err = strings.clone("offline fixture")
			}
			append(&sends_done, done)
			drain_sends(&ui, nil)
			delete(ui.client_status); ui.client_status = ""
			if event == .Ack && !model.revoked {
				ok = message_hidden(ui.hidden, "chat", "receipt") == (before.phase == .Dismissed)
			}
		}
		ok &&= len(ui.pending) == (model.phase == .Removed ? 0 : 1)
		ok &&= os.exists(offline_path()) == (disk.phase != .Removed)
		if len(ui.pending) == 1 {
			row := &ui.pending[0]
			ok &&= row.account_ref == "owner" && row.group_id == "chat" && row.body == "draft"
			ok &&=
				row.attempts == model.attempts &&
				row.failed == (model.phase == .Failed) &&
				row.queued == (model.phase == .Queued) &&
				row.dismissed == (model.phase == .Dismissed)
			ok &&=
				pending_in_workspace(&ui, row^, "chat") ==
				(!model.away && !model.revoked && model.phase != .Dismissed)
		}
		if !ok {
			fmt.eprintfln(
				"COUNTEREXAMPLE\tseed=%d\tstep=%d\tevents=%v\tbefore=%v\texpected=%v\tactual=%v\tfile=%t",
				seed,
				step + 1,
				events[:step + 1],
				before,
				model,
				ui.pending[:],
				os.exists(offline_path()),
			)
			testing.expect(
				t,
				false,
				fmt.tprintf("Replay: WN_OFFLINE_SEED=%d just verify offline.send", seed),
			)
			return false
		}
	}
	return true
}

@(test)
offline_send_lifecycle :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	root, err := os.make_directory_temp("", "wn-offline-lifecycle-*", context.allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer delete(root)
	defer os.remove_all(root)
	data_home, settings_test_dir = root, root
	defer {data_home, settings_test_dir = "", ""}
	if !testing.expect_value(t, vault_create("offline-test"), Vault_Err.None) {return}
	defer vault_lock()
	// This seed includes a timeout after switching away during a retry.
	seed := u64(1)
	if text := os.get_env("WN_OFFLINE_SEED", context.temp_allocator); text != "" {
		value, valid := strconv.parse_u64(text)
		if !testing.expect(
			t,
			valid && value != 0,
			"Expected a nonzero unsigned WN_OFFLINE_SEED",
		) {return}
		seed = value
	}
	// Old queue records had only the attempt count, not the terminal flag.
	legacy := `[{"account_ref":"owner","group_id":"chat","attempts":8}]`
	sealed, ok := vault_seal_blob(transmute([]u8)legacy, context.temp_allocator)
	if !testing.expect(t, ok && os.write_entire_file(offline_path(), sealed) == nil) {return}
	restored: Ui_State
	load_offline(&restored)
	defer {for &p in restored.pending {free_pending(&p)}; delete(restored.pending)}
	if !testing.expect(
		t,
		len(restored.pending) == 1 && restored.pending[0].failed && !restored.pending[0].queued,
		"An exhausted legacy row needs manual retry",
	) {return}
	os.remove(offline_path())

	counts: [Send_Event]int
	// Force rare boundary crossings before exploring different interleavings.
	boundaries := [][]Send_Event {
		{
			.Timeout,
			.Timer,
			.Timeout,
			.Timer,
			.Timeout,
			.Timer,
			.Timeout,
			.Timer,
			.Timeout,
			.Timer,
			.Timeout,
			.Timer,
			.Timeout,
			.Timer,
			.Timeout,
			.Restart,
			.Timer,
			.Manual,
			.Timeout,
			.Timer,
			.Ack,
		},
		{.Reject, .Restart, .Timer, .Switch, .Manual, .Switch, .Manual, .Discard, .Ack},
		{
			.Timeout,
			.Switch,
			.Timer,
			.Switch,
			.Timer,
			.Restart,
			.Revoke,
			.Restart,
			.Manual,
			.Timer,
			.Discard,
		},
		{.Timeout, .Timer, .Revoke, .Timeout, .Restart, .Discard},
		{.Reject, .Manual, .Other_Ack, .Restart, .Manual, .Ack},
	}
	for trace in boundaries {
		if !offline_schedule(t, seed, trace, &counts) {return}
	}
	random := seed
	generated :: 64
	for _ in 0 ..< generated {
		trace: [24]Send_Event
		if !offline_schedule(t, seed, trace[:], &counts, &random) {return}
	}
	total := 0
	for n in counts {total += n}
	fmt.eprintfln(
		"PROOF\toffline.send\tseed=%d\tgenerated=%d\tboundaries=%d\ttransitions=%d\tevents=%v",
		seed,
		generated,
		len(boundaries),
		total,
		counts,
	)
}
