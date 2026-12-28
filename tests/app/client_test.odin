package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"

@(default_calling_convention = "c")
foreign _ {
	@(private = "file", link_name = "marmot_deployment_neutral")
	test_deployment :: proc(out: ^^marmot.Deployment) -> marmot.Status ---
	@(private, link_name = "marmot_create_identity_with_profile")
	restore_test_identity :: proc(client: ^marmot.Client, relays: [^]cstring, relays_len: uint, bootstrap: [^]cstring, bootstrap_len: uint, inbox: [^]cstring, inbox_len: uint, selected_relays_only: u8, out: ^rawptr) -> marmot.Status ---
	@(private, link_name = "marmot_identity_creation_result_free")
	restore_test_identity_free :: proc(result: rawptr) ---
}

@(private)
TEST_RELAY :: "wss://127.0.0.1:9"

// The caller owns the directory and client when a test needs a vault or a reopen.
// A neutral deployment and explicit relay list keep bootstrap off public relays.
@(private)
test_client_open :: proc(
	t: ^testing.T,
	dir: string,
	relays: []cstring = nil,
	loc := #caller_location,
) -> ^marmot.Client {
	deployment: ^marmot.Deployment
	if !testing.expect_value(t, test_deployment(&deployment), .OK, loc) {return nil}
	defer marmot.deployment_free(deployment)
	store := vault_secret_store()
	options := marmot.Client_Options {
		store        = &store,
		relay_policy = .ALLOW_LOOPBACK,
	}
	local := []cstring{TEST_RELAY}
	urls := len(relays) == 0 ? local : relays
	client: ^marmot.Client
	status := marmot.client_new_with_configuration(
		strings.clone_to_cstring(dir, context.temp_allocator),
		raw_data(urls),
		uint(len(urls)),
		&options,
		deployment,
		&client,
	)
	if status != .OK {
		testing.expect(t, false, marmot.last_error(), loc = loc)
		return nil
	}
	return client
}

// Close the creator before reopening the same vault so setup retries cannot
// race the assertions against the persisted account.
@(private)
test_client_reopen :: proc(
	t: ^testing.T,
	dir: string,
	relays: []cstring,
	loc := #caller_location,
) -> (
	client: ^marmot.Client,
	account: string,
) {
	{
		first := test_client_open(t, dir, relays, loc)
		if first == nil {return nil, ""}
		defer marmot.client_free(first)
		result: rawptr
		status := restore_test_identity(
			first,
			raw_data(relays),
			uint(len(relays)),
			nil,
			0,
			nil,
			0,
			0,
			&result,
		)
		if status != .OK {
			testing.expect(t, false, marmot.last_error(), loc = loc)
			return nil, ""
		}
		account = strings.clone(string((^marmot.Account_Summary)(result).label))
		restore_test_identity_free(result)
		marmot.client_shutdown(first)
	}
	client = test_client_open(t, dir, relays, loc)
	if client == nil {delete(account); return nil, ""}
	return client, account
}

// Frame tests reset the temporary allocator while the client is still open.
@(private, deferred_out = temp_client_close)
temp_test_client :: proc(t: ^testing.T, loc := #caller_location) -> (^marmot.Client, string) {
	dir, err := os.make_directory_temp("", "wn-client-*", runtime.default_context().allocator)
	if !testing.expect_value(t, err, nil, loc) {return nil, ""}
	return test_client_open(t, dir, loc = loc), dir
}

@(private = "file")
temp_client_close :: proc(client: ^marmot.Client, dir: string) {
	if client != nil {marmot.client_free(client)}
	if dir != "" {
		os.remove_all(dir)
		delete(dir, runtime.default_context().allocator)
	}
}
