package sdlrl

import "core:sync"
import "core:testing"

@(test)
folder_dialog_routes_once :: proc(t: ^testing.T) {
	sync.lock(&sdl_test_mutex)
	defer sync.unlock(&sdl_test_mutex)
	old := callback_allocator
	callback_allocator = context.allocator
	defer {callback_allocator = old}
	folder_dialog.pending = true
	testing.expect(t, !OpenFolderDialog())
	paths := [2]cstring{"/tmp/example", nil}
	folder_cb(nil, raw_data(paths[:]), 0)
	path, ready, failed := PickedFolder()
	defer delete(path)
	testing.expect(t, ready && !failed && path == "/tmp/example")
	_, again, _ := PickedFolder()
	testing.expect(t, !again)
	paths[0] = nil
	folder_cb(nil, raw_data(paths[:]), 0)
	cancelled, done, error := PickedFolder()
	testing.expect(t, cancelled == "" && done && !error)
	folder_cb(nil, nil, 0)
	_, _, failed = PickedFolder()
	testing.expect(t, failed)
}
