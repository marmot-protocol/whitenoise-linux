// Native desktop notifications for incoming messages and settings tests.
package main

import marmot "../marmot"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

_ :: fmt

// Chat message; everything else on a group (kind-1009 edits, kind-5
// deletes, kind-7 reactions, kind-1210 system rows) must not notify.
KIND_CHAT_MESSAGE :: 9

@(private = "file")
Notify_Seen :: struct {
	account, msg_id: string,
}

// group id → the message id last notified for it, per account. Dedupes a
// refire on the same latest message: an edit or reaction rewrites the chat
// row without changing the row's latest message id.
@(private = "file")
notify_seen: map[string][dynamic]Notify_Seen

// Which new messages in one chat raise a desktop alert, chosen per
// account and chat. Zero is the default for new chats.
Chat_Notify_Mode :: enum u8 {
	All, // every incoming message
	Mentions, // only messages that mention your account
	Nothing, // no alerts; this is what "muted" means
}

// Nothing is MDK's chat mute, which syncs to the account's linked
// devices and may be timed. All messages and Only mentions are local:
// prefs.notify_modes holds the choice that applies while the chat is not
// muted. Chats muted with the app's old local list stay at Nothing until
// a mode is chosen for them here.
//
//   MDK mute active? ──yes──▶ Nothing
//        │ no
//   notify_modes entry? ──yes──▶ All messages / Only mentions
//        │ no
//   legacy muted_ids? ──yes──▶ Nothing
//        │ no
//        ▼
//   All messages
@(private)
chat_notify_mode :: proc(ui: ^Ui_State, chat: Chat_Row_Ui, now_ms: i64) -> Chat_Notify_Mode {
	if chat.native_muted && (!chat.has_muted_until || chat.muted_until > now_ms) {
		return .Nothing
	}
	// Rows and folder facts ask every frame; keep the key off the heap.
	buf: [160]u8
	key := fmt.bprintf(buf[:], "%s:%s", ui.account_ref, chat.group_id)
	if mode, found := ui.prefs.notify_modes[key]; found && mode < .Nothing {
		return mode
	}
	return ui.prefs.muted_ids[chat.group_id] ? .Nothing : .All
}

// Records the choice for when the chat is not muted. Nothing records All
// messages, so a linked device that unmutes the chat turns alerts back on;
// an entry also outranks a legacy local mute.
@(private)
chat_notify_mode_store :: proc(ui: ^Ui_State, group_id: string, mode: Chat_Notify_Mode) {
	key := draft_key(ui.account_ref, group_id)
	if key == "" {return}
	choice: Chat_Notify_Mode = mode == .Mentions ? .Mentions : .All
	if slot, found := &ui.prefs.notify_modes[key]; found {
		slot^ = choice
	} else {
		ui.prefs.notify_modes[strings.clone(key)] = choice
	}
	save_settings(ui)
}

// A choice from the chat menu or the Notifications card. Nothing mutes the
// chat in MDK; the others unmute it if it is muted. Like marking a chat
// read, the write is a local SQLite update, so the new state shows on this
// frame.
@(private)
chat_notify_mode_choose :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	chat: Chat_Row_Ui,
	mode: Chat_Notify_Mode,
) {
	if mode == .Nothing || chat.native_muted {
		account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
		group := strings.clone_to_cstring(chat.group_id, context.temp_allocator)
		settings: ^marmot.Chat_Notification_Settings
		status :=
			mode == .Nothing ? marmot.set_chat_muted(client, account, group, 0, 0, &settings) : marmot.clear_chat_muted(client, account, group, &settings)
		if status != .OK || settings == nil {
			marmot.chat_notification_settings_free(settings)
			set_status(
				ui,
				strings.clone(
					tr("Couldn't change notifications for this chat. Please try again."),
				),
				.Error,
			)
			return
		}
		// The rail reads the mute from its rows; update them now rather than
		// on the next chat-list refresh, and drop a read already in flight
		// that would put the old mute back.
		for rows in ([2][]Chat_Row_Ui{ui.chats[:], ui.archived[:]}) {
			for &row in rows {
				if row.group_id != chat.group_id {continue}
				row.native_muted = settings.muted
				row.has_muted_until = settings.has_muted_until_ms
				row.muted_until = settings.muted_until_ms
			}
		}
		marmot.chat_notification_settings_free(settings)
		chat_list_request(ui)
	}
	chat_notify_mode_store(ui, chat.group_id, mode)
}

@(private)
notify_now_ms :: proc() -> i64 {
	return time.now()._nsec / 1_000_000
}

// Everything the gate reads, so it stays a pure predicate one test can
// drive.
Notify_Gate :: struct {
	enabled: bool, // prefs.notify_desktop
	focused: bool, // the app window has input focus
	viewing: bool, // this chat is the open conversation
	mode:    Chat_Notify_Mode, // the chat's alert choice
	mention: bool, // the chat's unread mention count went up in this update
	from_me: bool, // own send, already on screen
	blocked: bool, // latest message is from someone you blocked
	fresh:   bool, // the chat's unread count went up in this update
	kind:    u64, // latest message's event kind
	msg_id:  string, // latest message id, "" = none
	seen:    bool, // this message was already recorded for the group
}

should_notify :: proc(g: Notify_Gate) -> bool {
	if !g.enabled || g.from_me || g.blocked || !g.fresh {
		return false
	}
	switch g.mode {
	case .All:
	case .Mentions:
		if !g.mention {return false}
	case .Nothing:
		return false
	}
	// A focused window showing the chat is not a missed message;
	// anything else (another chat, or the app in the background) is.
	if g.focused && g.viewing {
		return false
	}
	if g.kind != KIND_CHAT_MESSAGE || len(g.msg_id) == 0 {
		return false
	}
	return !g.seen
}

notify_was_seen :: proc(group_id, msg_id: string) -> bool {
	for seen in notify_seen[group_id] {
		if seen.msg_id == msg_id {return true}
	}
	return false
}

// Record a chat's latest message id whether or not it notified, so
// switching away from an open chat later doesn't re-announce it.
notify_mark :: proc(account, group_id, msg_id: string) {
	if len(msg_id) == 0 {return}
	rows, known := &notify_seen[group_id]
	if !known {
		notify_seen[strings.clone(group_id)] = {}
		rows = &notify_seen[group_id]
	}
	for &seen in rows {
		if seen.account != account {continue}
		if seen.msg_id != msg_id {
			delete(seen.msg_id)
			seen.msg_id = strings.clone(msg_id)
		}
		return
	}
	append(rows, Notify_Seen{strings.clone(account), strings.clone(msg_id)})
}

@(private)
notify_forget_chat :: proc(account, group_id: string) {
	rows, known := &notify_seen[group_id]
	if !known {return}
	#reverse for seen, i in rows {
		if seen.account != account {continue}
		delete(seen.account)
		delete(seen.msg_id)
		unordered_remove(rows, i)
	}
	if len(rows) > 0 {return}
	delete(rows^)
	key, _ := delete_key(&notify_seen, group_id)
	delete(key)
}

@(private)
notify_forget_account :: proc(account: string) {
	groups := make([dynamic]string, context.temp_allocator)
	for group in notify_seen {append(&groups, group)}
	for group in groups {notify_forget_chat(account, group)}
}

do_notify :: proc(ui: ^Ui_State, title, body: string) -> bool {
	if !ui.prefs.notify_desktop {return false}
	shown := ui.prefs.notify_preview ? body : tr("New message")
	when ODIN_OS == .Windows {
		// A transient tray icon works for unpacked releases without requiring
		// a Store identity or an installed Start Menu shortcut.
		sound := ui.prefs.notify_sound ? "[System.Media.SystemSounds]::Asterisk.Play();" : ""
		spawn_cmd(
			fmt.tprintf(
				"Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing; $n = New-Object System.Windows.Forms.NotifyIcon; $n.Icon = [System.Drawing.SystemIcons]::Information; $n.Visible = $true; $n.BalloonTipTitle = %s; $n.BalloonTipText = %s; $n.ShowBalloonTip(10000); %s Start-Sleep -Seconds 10; $n.Dispose()",
				shell_quote(title),
				shell_quote(shown),
				sound,
			),
		)
	} else when ODIN_OS == .Darwin {
		script := `on run argv
display notification (item 2 of argv) with title (item 1 of argv)
end run`
		spawn_argv({"osascript", "-e", script, "--", title, shown})
		if ui.prefs.notify_sound {spawn_argv({"afplay", "/System/Library/Sounds/Glass.aiff"})}
	} else when DESKTOP_DBUS {
		return notify_start(title, shown, ui.prefs.notify_sound, false)
	} else {
		return false
	}
	return true
}

// A successful test requires a reply from the notification service.
@(private)
notify_test_pending: bool
@(private)
Notify_Test_Result :: enum {
	Idle,
	Pending,
	Accepted,
	Failed,
	Unconfirmed,
}
@(private)
notify_test_result: Notify_Test_Result

@(private)
notify_test_enabled :: proc(ui: ^Ui_State) -> bool {
	return ui.prefs.notify_desktop && !notify_test_pending
}

@(private = "file")
DESKTOP_DBUS :: (ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android) || ODIN_OS == .OpenBSD

when DESKTOP_DBUS {
	foreign import notifications {"system:gio-2.0", "system:gobject-2.0", "system:glib-2.0"}
	@(private = "file")
	foreign notifications {
		wn_notify :: proc "c" (app, title, body: cstring, sound: c.int) -> c.int ---
	}

	@(private = "file")
	Notify_Job :: struct {
		title, body: cstring,
		sound, test: bool,
		allocator:   mem.Allocator,
	}

	@(private = "file")
	notify_start :: proc(title, body: string, sound, test: bool) -> bool {
		worker := thread.create(notify_worker)
		if worker == nil {return false}
		allocator := reload_allocator()
		job := new(Notify_Job, allocator)
		job^ = {
			title     = strings.clone_to_cstring(title, allocator),
			body      = strings.clone_to_cstring(body, allocator),
			sound     = sound,
			test      = test,
			allocator = allocator,
		}
		worker.data = job
		append(&send_threads, worker)
		thread.start(worker)
		return true
	}

	@(private = "file")
	notify_worker :: proc(worker: ^thread.Thread) {
		job := (^Notify_Job)(worker.data)
		context.allocator = job.allocator
		defer free(job)
		defer delete(job.title)
		defer delete(job.body)
		accepted := wn_notify(WIN_TITLE, job.title, job.body, c.int(job.sound)) != 0
		if job.test {
			sync.atomic_store(&notify_test_result, accepted ? .Accepted : .Failed)
			frame_wake()
		}
	}
}

@(private)
notify_test_start :: proc(ui: ^Ui_State) {
	if !notify_test_enabled(ui) {return}
	title := tr("Test notification")
	body := tr("This is what a message alert looks like.")
	when DESKTOP_DBUS {
		notify_test_pending = true
		sync.atomic_store(&notify_test_result, .Pending)
		shown := ui.prefs.notify_preview ? body : tr("New message")
		if !notify_start(title, shown, ui.prefs.notify_sound, true) {
			sync.atomic_store(&notify_test_result, .Failed)
		}
	} else {
		result := Notify_Test_Result.Unconfirmed
		notify_test_result = do_notify(ui, title, body) ? result : .Failed
	}
}

@(private)
notify_test_tick :: proc(_: ^Ui_State) {
	if !notify_test_pending {return}
	if sync.atomic_load(&notify_test_result) == .Pending {return}
	notify_test_pending = false
}
