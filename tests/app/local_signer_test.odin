package main

import "base:runtime"
import "core:os"
import "core:testing"

import marmot "../marmot"

@(test)
local_signer_issued_secret_reaches_vault :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("/tmp", "wn-local-signer-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	old_home := data_home
	data_home = dir
	defer {vault_lock(); data_home = old_home}
	if !testing.expect_value(t, vault_create("test"), Vault_Err.None) {return}
	testing.expect(t, local_signer_secret_save("/run/signer.sock", "first"))
	marmot.local_signer_set_secret_callback(local_signer_secret_issued)
	defer marmot.local_signer_set_secret_callback(nil)
	local_signer_secret_issued("/run/signer.sock", "second")
	testing.expect(t, local_signer_save("account", "/run/signer.sock", "Fake"))
	vault_lock()
	if !testing.expect_value(t, vault_open("test"), Vault_Err.None) {return}
	secret := local_signer_secret("/run/signer.sock")
	defer delete(secret)
	testing.expect_value(t, secret, "second")
	other := local_signer_secret("/run/other.sock")
	defer delete(other)
	testing.expect_value(t, other, "")
}
