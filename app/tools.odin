package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"

when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
	@(private)
	strip_appimage_env :: proc(entries: []string) -> []string {
		rules := #load("appimage-host-env.txt", string)
		for rule in strings.split_lines_iterator(&rules) {
			line := rule
			op, _ := strings.fields_iterator(&line)
			name, _ := strings.fields_iterator(&line)
			marker, _ := strings.fields_iterator(&line)
			suffix, _ := strings.fields_iterator(&line)
			owner := ""
			if marker != "" {
				for entry in entries {
					key, _, value := strings.partition(entry, "=")
					if key == marker {
						owner = value
						break
					}
				}
				if owner == "" {continue}
			}
			for &entry in entries {
				key, _, value := strings.partition(entry, "=")
				if key != name {continue}
				if op == "unset" {
					entry = ""
					continue
				}
				if !strings.has_prefix(value, owner) {continue}
				value = value[len(owner):]
				if !strings.has_prefix(value, suffix) {continue}
				value = value[len(suffix):]
				if op == "trim" {
					entry = fmt.tprintf("%s=%s", name, value)
				} else if op == "drop" && value == "" {
					entry = ""
				}
			}
		}
		n := 0
		for entry in entries {
			if entry == "" {continue}
			entries[n] = entry
			n += 1
		}
		return entries[:n]
	}
}

@(private)
host_process_exec :: proc(
	desc: os.Process_Desc,
	allocator: runtime.Allocator,
) -> (
	state: os.Process_State,
	stdout: []u8,
	stderr: []u8,
	err: os.Error,
) {
	desc := desc
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		if os.get_env("WN_APPIMAGE_AUDIO_ROOT", context.temp_allocator) != "" {
			entries := desc.env
			if entries == nil {
				entries = os.environ(context.temp_allocator) or_return
			} else {
				entries = make([]string, len(desc.env), context.temp_allocator)
				copy(entries, desc.env)
			}
			desc.env = strip_appimage_env(entries)
		}
	}
	return os.process_exec(desc, allocator)
}
