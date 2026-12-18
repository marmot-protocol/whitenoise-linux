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
			"Couldn't complete the signer request. Please try again.",
		},
		{
			"remote signer request publication failed",
			"Couldn't complete the signer request. Please try again.",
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
nip46_login_detaches_prior_session :: proc(t: ^testing.T) {
	context.allocator = runtime.default_context().allocator
	client, _ := temp_test_client(t)
	if client == nil {return}
	if !testing.expect_value(t, marmot.client_start(client), marmot.Status.OK) {return}

	unknown_hex :: "0000000000000000000000000000000000000000000000000000000000000001"
	testing.expect_value(
		t,
		marmot.nip46_remove(client, unknown_hex),
		marmot.Status.UNKNOWN_ACCOUNT,
	)

	// auth_nip46_login frees previous_session, ignores UNKNOWN_ACCOUNT from
	// nip46_remove, and proceeds to nip46_login (which rejects an unconnected
	// session as unavailable rather than failing on nip46_remove).
	session: ^marmot.Nip46_Session
	config := cstring(`{"relays":["wss://relay.example.com"],"name":"White Noise Linux"}`)
	if !testing.expect_value(t, marmot.nip46_new(client, config, &session), marmot.Status.OK) {
		marmot.client_shutdown(client)
		return
	}
	previous_handle: ^marmot.Nip46_Session
	if !testing.expect_value(
		t,
		marmot.nip46_new(client, config, &previous_handle),
		marmot.Status.OK,
	) {
		marmot.nip46_free(session)
		marmot.client_shutdown(client)
		return
	}
	previous := new(Nip46_Account)
	previous.account = strings.clone(unknown_hex)
	previous.client = client
	previous.handle = previous_handle

	job := new(Auth_Job)
	defer auth_job_free(job)
	job.client = client
	job.method = .Pair
	job.hex = strings.clone(unknown_hex)
	job.session = session
	job.previous_session = previous
	job.remote_login = true

	auth_nip46_login(job)
	testing.expect(t, job.previous_session == nil, "previous_session freed before login")
	testing.expect_value(t, job.err, "remote signer unavailable")

	// When nip46_remove fails for a reason other than UNKNOWN_ACCOUNT
	// (such as a stopped runtime), auth_nip46_login reports that error
	// instead of proceeding to nip46_login.
	testing.expect_value(t, marmot.client_shutdown(client), marmot.Status.OK)
	delete(job.err); job.err = ""
	auth_nip46_login(job)
	testing.expect(t, job.err != "", "non-UNKNOWN_ACCOUNT remove failure sets job.err")
	testing.expect(t, job.err != "remote signer unavailable", "did not skip past remove failure")
}
