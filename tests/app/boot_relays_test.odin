package main

import "core:strings"
import "core:testing"

@(test)
boot_relay_loopback_exact_opt_in :: proc(t: ^testing.T) {
	for raw in ([?]string{"1", "true"}) {
		testing.expectf(t, boot_relay_loopback_enabled(raw), "%q should enable loopback", raw)
	}
	for raw in ([?]string{"", "0", "false", "TRUE", " true", "1 ", "yes"}) {
		testing.expectf(t, !boot_relay_loopback_enabled(raw), "%q must leave loopback off", raw)
	}
}

@(test)
boot_relay_override_defaults :: proc(t: ^testing.T) {
	for raw in ([?]string{"", " \t\n"}) {
		relays, bad := boot_relay_list(raw)
		testing.expect(t, relays == nil)
		testing.expect_value(t, bad, 0)
	}
}

@(test)
boot_relay_override_preserves_order :: proc(t: ^testing.T) {
	want := [?]string {
		"ws://localhost:10547",
		"ws://127.0.0.1:10547",
		"ws://[::1]:10547",
		"wss://3relay/nostr?q=one%20two",
	}
	relays, bad := boot_relay_list(
		" ws://localhost:10547, ws://127.0.0.1:10547, ws://[::1]:10547 , wss://3relay/nostr?q=one%20two ",
	)
	defer delete(relays)
	defer for relay in relays {delete(relay)}
	testing.expect_value(t, bad, 0)
	if !testing.expect_value(t, len(relays), len(want)) {return}
	for url, i in want {testing.expect_value(t, string(relays[i]), url)}
}

@(test)
boot_relay_override_rejects_mixed_lists :: proc(t: ^testing.T) {
	for raw in ([?]string{"ws://localhost:10547,not-a-url", "ws://localhost:10547,ws:///nostr", "ws://localhost:10547,ws://127.0.0.999:10547", "ws://localhost:10547,wss://relay.0x100", "ws://localhost:10547,wss://relay.example.com/https://example.com", "ws://localhost:10547,ws://[::zz]:10547", "ws://localhost:10547,ws://relay.example.com:65536", "ws://localhost:10547,ws://relay.example.com/bad%0X", "ws://localhost:10547,   "}) {
		relays, bad := boot_relay_list(raw)
		defer delete(relays)
		defer for relay in relays {delete(relay)}
		testing.expectf(t, relays == nil, "partially accepted %q", raw)
		testing.expectf(t, bad == 2, "expected entry 2 for %q, got %d", raw, bad)
	}
}

@(test)
boot_relay_override_url_byte_limit :: proc(t: ^testing.T) {
	PREFIX :: "wss://relay.example.com/"
	path := strings.repeat("x", 1024 - len(PREFIX), context.temp_allocator)
	max_url := strings.concatenate({PREFIX, path}, context.temp_allocator)
	too_long := strings.concatenate({PREFIX, path[:len(path) - 1], "é"}, context.temp_allocator)
	for url, i in ([?]string{max_url, too_long}) {
		relays, bad := boot_relay_list(url)
		defer delete(relays)
		defer for relay in relays {delete(relay)}
		testing.expect_value(t, bad, i)
		testing.expect_value(t, len(relays), 1 - i)
	}
}
