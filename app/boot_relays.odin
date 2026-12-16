package main

import "core:strings"
import "core:unicode/utf8"

// Match the pinned MDK CLI's WN_ALLOW_LOOPBACK_RELAYS switch.
@(private)
boot_relay_loopback_enabled :: proc(value: string) -> bool {
	return value == "1" || value == "true"
}

// Validate every item before retaining any of the override. An empty value
// leaves the defaults in place; an empty item in a nonempty list is an error.
@(private)
boot_relay_list :: proc(raw: string) -> (relays: []cstring, invalid_entry: int) {
	raw := strings.trim_space(raw)
	if raw == "" {return nil, 0}

	parts := strings.split(raw, ",", context.temp_allocator)
	defer delete(parts, context.temp_allocator)
	for &part, i in parts {
		part = strings.trim_space(part)
		// The pinned SDK's RelayUrl parser rejects input over 1024 bytes.
		if len(part) > 1024 ||
		   !utf8.valid_string(part) ||
		   !relay_url_valid(part, strict_config = true) {
			return nil, i + 1
		}
	}

	relays = make([]cstring, len(parts))
	for part, i in parts {relays[i] = strings.clone_to_cstring(part)}
	return relays, 0
}
