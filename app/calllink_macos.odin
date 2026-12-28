#+build darwin
package main

import "core:fmt"
import CF "core:sys/darwin/CoreFoundation"

foreign import launch_services "system:CoreServices.framework"

@(private = "file", default_calling_convention = "c")
foreign launch_services {
	LSCopyDefaultApplicationURLForURL :: proc(url: CF.URLRef, roles: u32, error: ^CF.ErrorRef) -> CF.URLRef ---
}

@(private = "file")
LS_ROLES_ALL :: max(u32)

@(private)
call_scheme_handled :: proc(scheme: string) -> bool {
	text := fmt.tprintf("%s://", scheme)
	link := CF.URLCreateWithBytes(
		nil,
		raw_data(text),
		CF.Index(len(text)),
		CF.StringEncoding(CF.StringBuiltInEncodings.UTF8),
		nil,
	)
	if link == nil {return false}
	defer CF.Release(link)
	handler := LSCopyDefaultApplicationURLForURL(link, LS_ROLES_ALL, nil)
	if handler == nil {return false}
	CF.Release(handler)
	return true
}
