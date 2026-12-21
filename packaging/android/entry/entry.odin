#+build linux:android
package entry

import "base:intrinsics"
import "base:runtime"

// SDL calls this instead of NativeActivity. Keep Odin's entry point enabled:
// the decoders use its C main and -no-entry-point disables __entry_point too.
@(export)
wn_odin_main :: proc "c" (argc: i32, argv: [^]cstring) -> i32 {
	runtime.args__ = argv[:argc]
	context = runtime.default_context()
	#force_no_inline runtime._startup_runtime()
	intrinsics.__entry_point()
	#force_no_inline runtime._cleanup_runtime()
	return 0
}
