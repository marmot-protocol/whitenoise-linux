package sdlrl

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"

import sdl "vendor:sdl3"

// Keep directory results separate from both composer picks and single-file saves.
// Only one picker can own the result, even across a vault lock.
@(private)
folder_dialog: struct {
	mutex: sync.Mutex,
	pending, ready, failed: bool,
	path: string,
}

@(private)
folder_cb :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	context.allocator = callback_allocator
	sync.lock(&folder_dialog.mutex)
	defer sync.unlock(&folder_dialog.mutex)
	folder_dialog.ready = true
	folder_dialog.failed = filelist == nil
	if filelist != nil && filelist[0] != nil {
		folder_dialog.path = strings.clone(string(filelist[0]))
	}
}

OpenFolderDialog :: proc() -> bool {
	sync.lock(&folder_dialog.mutex)
	if folder_dialog.pending {
		sync.unlock(&folder_dialog.mutex)
		return false
	}
	folder_dialog.pending = true
	sync.unlock(&folder_dialog.mutex)
	when #config(WN_RELOAD, false) {
		wn_dev_dialog(.Folder, folder_cb, nil)
	} else {
		sdl.ShowOpenFolderDialog(folder_cb, nil, state.window, nil, false)
	}
	return true
}

PickedFolder :: proc() -> (path: string, ready, failed: bool) {
	sync.lock(&folder_dialog.mutex)
	defer sync.unlock(&folder_dialog.mutex)
	if !folder_dialog.ready {return}
	when #config(WN_RELOAD, false) {wn_dev_dialogs_consumed(1)}
	path, ready, failed = folder_dialog.path, true, folder_dialog.failed
	folder_dialog.path = ""
	folder_dialog.pending, folder_dialog.ready = false, false
	return
}
