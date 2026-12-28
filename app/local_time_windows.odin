package main

import "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(private = "file")
DYNAMIC_TIME_ZONE_INFORMATION :: struct {
	using zone:                  windows.TIME_ZONE_INFORMATION,
	TimeZoneKeyName:             [128]windows.WCHAR,
	DynamicDaylightTimeDisabled: windows.BOOLEAN,
}
#assert(size_of(DYNAMIC_TIME_ZONE_INFORMATION) == 432)

@(private = "file")
TIME_ZONE_ID_INVALID :: max(windows.DWORD)

@(private = "file", default_calling_convention = "system")
foreign kernel32 {
	GetDynamicTimeZoneInformation :: proc(zone: ^DYNAMIC_TIME_ZONE_INFORMATION) -> windows.DWORD ---
	SystemTimeToTzSpecificLocalTimeEx :: proc(zone: ^DYNAMIC_TIME_ZONE_INFORMATION, utc, local: ^windows.SYSTEMTIME) -> windows.BOOL ---
}

// FILETIME counts 100 ns ticks from 1601-01-01; the Unix epoch is
// 11644473600 s later.
@(private = "file")
FILETIME_UNIX_OFFSET :: 11_644_473_600
@(private = "file")
FILETIME_TICKS_PER_SECOND :: 10_000_000

// Epoch seconds (or millis) shifted to local wall-clock seconds, so the
// UTC-shaped field math in the formatters reads local values.
//
// Win32 converts through the active time zone directly. Odin's
// region_load("local") would need icu.dll for the IANA name, which Windows
// 10 1809 and Wine lack.
local_seconds :: proc(at: u64) -> u64 {
	seconds := at > 100_000_000_000 ? at / 1000 : at
	ticks := (seconds + FILETIME_UNIX_OFFSET) * FILETIME_TICKS_PER_SECOND
	utc_file := windows.FILETIME{windows.DWORD(ticks), windows.DWORD(ticks >> 32)}
	utc, local: windows.SYSTEMTIME
	if !windows.FileTimeToSystemTime(&utc_file, &utc) {
		return seconds
	}
	zone: DYNAMIC_TIME_ZONE_INFORMATION
	if GetDynamicTimeZoneInformation(&zone) == TIME_ZONE_ID_INVALID ||
	   !SystemTimeToTzSpecificLocalTimeEx(&zone, &utc, &local) {
		return seconds
	}
	local_file: windows.FILETIME
	if !windows.SystemTimeToFileTime(&local, &local_file) {
		return seconds
	}
	local_ticks := u64(local_file.dwHighDateTime) << 32 | u64(local_file.dwLowDateTime)
	return local_ticks / FILETIME_TICKS_PER_SECOND - FILETIME_UNIX_OFFSET
}
