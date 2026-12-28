package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

@(private = "file")
Callback_Home :: struct {
	path, previous: string,
}

@(private = "file")
callback_home_open :: proc(t: ^testing.T) -> (home: Callback_Home, ok: bool) {
	path, err := os.make_directory_temp(
		"",
		"wn-vault-callbacks-*",
		runtime.default_context().allocator,
	)
	if !testing.expect_value(t, err, nil) {return}
	home = {path, data_home}
	data_home = path
	return home, testing.expect_value(t, vault_create("callbacks"), Vault_Err.None)
}

@(private = "file")
callback_home_close :: proc(home: Callback_Home) {
	vault_lock()
	data_home = home.previous
	os.remove_all(home.path)
	delete(home.path, runtime.default_context().allocator)
}

@(test)
vault_callbacks_keep_caller_temp_memory :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	home, ok := callback_home_open(t)
	defer callback_home_close(home)
	if !ok {return}

	context.temp_allocator = runtime.default_context().temp_allocator
	defer free_all(context.temp_allocator)
	store := vault_secret_store()
	account: cstring = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	secret: cstring = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

	Callback :: enum {
		Has_Label,
		Write,
		Has_Account,
		Load,
		Load_Missing,
		Free,
		Remove,
		Remove_Missing,
	}
	loaded: cstring
	for callback in Callback {
		free_all(context.temp_allocator)
		caller := make([]u8, 256, context.temp_allocator)
		slice.fill(caller, 0xa5)
		present: u8
		switch callback {
		case .Has_Label:
			testing.expect_value(
				t,
				store.has_secret_for_label(nil, account, &present),
				marmot.Secret_Store_Status.OK,
			)
			testing.expect_value(t, present, 0)
		case .Write:
			testing.expect_value(
				t,
				store.write_secret(nil, account, account, secret),
				marmot.Secret_Store_Status.OK,
			)
		case .Has_Account:
			testing.expect_value(
				t,
				store.has_secret_for_account_id(nil, account, &present),
				marmot.Secret_Store_Status.OK,
			)
			testing.expect_value(t, present, 1)
		case .Load:
			testing.expect_value(
				t,
				store.load_secret(nil, account, account, &loaded),
				marmot.Secret_Store_Status.OK,
			)
			testing.expect_value(t, string(loaded), string(secret))
		case .Load_Missing:
			missing: cstring
			testing.expect_value(
				t,
				store.load_secret(nil, "missing", account, &missing),
				marmot.Secret_Store_Status.NOT_FOUND,
			)
		case .Free:
			store.free_secret(nil, loaded)
		case .Remove:
			testing.expect_value(
				t,
				store.remove_secret(nil, account, account),
				marmot.Secret_Store_Status.OK,
			)
		case .Remove_Missing:
			store.remove_secret(nil, account, account)
		}
		reused := make([]u8, 4096, context.temp_allocator)
		slice.fill(reused, 0x5a)
		for value in caller {
			if !testing.expectf(
				t,
				value == 0xa5,
				"%v freed its caller's temporary memory",
				callback,
			) {break}
		}
	}
}

@(test)
vault_callbacks_do_not_deadlock_marmot :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	testing.set_fail_timeout(t, 60 * time.Second)
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	home, ok := callback_home_open(t)
	defer callback_home_close(home)
	if !ok {return}

	client, account := test_client_reopen(t, home.path, []cstring{TEST_RELAY})
	if client == nil {return}
	defer marmot.client_free(client)
	defer delete(account)
	key := strings.concatenate({"account:", account}, context.temp_allocator)
	testing.expect(t, vault_has(key), "creating an account writes its secret")
	status := marmot.remove_account(
		client,
		strings.clone_to_cstring(account, context.temp_allocator),
	)
	testing.expect_value(t, status, marmot.Status.OK)
	testing.expect(t, !vault_has(key), "removing an account removes its secret")
}
