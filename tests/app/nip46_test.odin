package main

import "base:runtime"
import "core:strings"
import "core:testing"

import marmot "../marmot"

@(test)
nip46_detail_maps_ffi_and_state_errors :: proc(t: ^testing.T) {
	locale := g_prefs != nil ? g_prefs.locale : "en"
	set_locale("en")
	defer set_locale(locale)

	Case :: struct {
		raw:      string,
		expected: string,
	}
	cases := [?]Case {
		{"remote signer unavailable", "Your signer is unavailable."},
		{"remote signer disconnected", "Your signer is disconnected."},
		{
			"NIP-46 permissions require explicit approval",
			"Allow the signer permissions to continue.",
		},
		{
			"remote signer permissions require approval",
			"Allow the signer permissions to continue.",
		},
		{"remote signer request cancelled", "The signer request was cancelled."},
		{"remote signer session logged out", "Your signer session has ended."},
		{"remote signer rejected the request", "Your signer rejected the request."},
		{"remote signer request timed out", "Couldn't reach your signer. Please try again."},
		{
			"remote signer identity or signed event mismatch",
			"Couldn't verify your signer. Reconnect to the intended signer.",
		},
		{
			"remote signer method unsupported",
			"Couldn't complete the signer request. Use a signer that supports this operation.",
		},
		{
			"remote signer does not support the method",
			"Couldn't complete the signer request. Use a signer that supports this operation.",
		},
		{
			"remote signer request queue full",
			"Couldn't send the signer request. Wait a moment and try again.",
		},
		{
			"remote signer is busy",
			"Couldn't send the signer request. Wait a moment and try again.",
		},
		{
			"NIP-46 credential storage failed",
			"Couldn't save your signer session in the encrypted vault. Please try again.",
		},
		{
			"remote signer credential storage failed",
			"Couldn't save your signer session in the encrypted vault. Please try again.",
		},
		{"invalid NIP-46 process proxy configuration", "Check your proxy settings and try again."},
		{"invalid proxy configuration", "Check your proxy settings and try again."},
		{
			"invalid NIP-46 configuration or protocol response",
			"Couldn't complete the signer request. Please try again.",
		},
		{
			"NIP-46 relay publication failed",
			"Couldn't publish the signer request. Check your relay settings and try again.",
		},
		{
			"remote signer request publication failed",
			"Couldn't publish the signer request. Check your relay settings and try again.",
		},
		{
			"no matching active NIP-46 request",
			"Couldn't complete the signer request. Please try again.",
		},
		{
			"remote signer request not found",
			"Couldn't complete the signer request. Please try again.",
		},
	}
	for c in cases {
		testing.expect_value(t, nip46_detail(c.raw), c.expected)
	}
}

@(test)
nip46_login_preserves_previous_pairing :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	client, dir := temp_test_client(t)
	if client == nil {return}
	old_home := data_home
	data_home = dir
	defer {vault_lock(); data_home = old_home}
	if !testing.expect_value(t, marmot.client_start(client), marmot.Status.OK) {return}

	account :: "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
	session: ^marmot.Nip46_Session
	config := cstring(`{"relays":["wss://relay.example.com"],"name":"White Noise"}`)
	if !testing.expect_value(t, marmot.nip46_new(client, config, &session), marmot.Status.OK) {
		marmot.client_shutdown(client)
		return
	}
	previous_handle: ^marmot.Nip46_Session
	pairing := cstring(
		`{"relays":["wss://relay.example.com"],"user_public_key":"` +
		account +
		`","remote_signer_public_key":"` +
		account +
		`","client_secret":"0000000000000000000000000000000000000000000000000000000000000002"}`,
	)
	if !testing.expect_value(
		t,
		marmot.nip46_new(client, pairing, &previous_handle),
		marmot.Status.OK,
	) {
		marmot.nip46_free(session)
		marmot.client_shutdown(client)
		return
	}
	previous := new(Nip46_Account)
	previous.account = strings.clone(account)
	previous.registered = true
	previous.client = client
	previous.handle = previous_handle

	job := new(Auth_Job)
	defer auth_job_free(job)
	job.client = client
	job.method = .Pair
	job.hex = strings.clone(account)
	job.session = session
	job.previous_session = previous
	job.remote_login = true

	defer marmot.client_shutdown(client)
	grants, err := nip46_review(previous_handle)
	defer nip46_grants_free(&grants)
	if !testing.expect_value(t, err, "") {return}
	if !testing.expect_value(t, nip46_approve(previous_handle, grants), "") {return}

	auth_nip46_login(job)
	testing.expect(t, job.err != "", "a locked vault must stop replacement")
	testing.expect(t, job.previous_session == previous)
	delete(job.err); job.err = ""

	if !testing.expect_value(t, vault_create("disposable-test-password"), Vault_Err.None) {return}
	auth_nip46_login(job)
	testing.expect_value(t, job.err, "remote signer unavailable")
	if !testing.expect(t, job.previous_session != nil) {return}
	testing.expect(t, !job.previous_session.registered)
	testing.expect(t, len(job.previous_session.grants.grants) > 0)

	vault_lock()
	if !testing.expect_value(t, vault_open("disposable-test-password"), Vault_Err.None) {return}
	recovered := nip46_recover(client, account)
	if !testing.expect(t, recovered != nil) {return}
	defer nip46_account_free(recovered)
	testing.expect_value(t, recovered.account, account)
	testing.expect(t, len(recovered.grants.grants) > 0)

	nip46_account_free(job.previous_session)
	job.previous_session = nil
	delete(job.err); job.err = ""
	auth_nip46_login(job)
	testing.expect_value(t, job.err, "remote signer unavailable")
	if !testing.expect(
		t,
		job.previous_session != nil,
		"failed login keeps the pairing available",
	) {
		return
	}

	erased := job.previous_session
	// An unapproved logout rejects the RPC but still erases the local keys.
	testing.expect_value(
		t,
		marmot.nip46_logout(erased.handle),
		marmot.Status.EXTERNAL_SIGNER_REJECTED,
	)
	nip46_snapshot(erased.handle, &erased.state)
	if !testing.expect_value(t, erased.state.state, "logged_out") {return}
	erased.registered = true
	delete(job.err); job.err = ""
	auth_nip46_login(job)
	testing.expect_value(t, job.err, "remote signer unavailable")
	testing.expect(t, job.previous_session != nil && !job.previous_session.registered)
}
