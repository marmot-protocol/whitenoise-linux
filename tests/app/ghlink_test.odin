package main

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(test)
gh_ref_scan :: proc(t: ^testing.T) {
	ref, ok := gh_ref("https://github.com/marmot-protocol/mdk/pull/42")
	testing.expect(t, ok)
	testing.expect_value(t, ref.owner, "marmot-protocol")
	testing.expect_value(t, ref.repo, "mdk")
	testing.expect_value(t, ref.num, "42")
	testing.expect(t, ref.pull)
	testing.expect_value(t, gh_key(ref), "marmot-protocol/mdk/pulls/42")

	iss, ok2 := gh_ref("https://github.com/a/b/issues/7#issuecomment-9")
	testing.expect(t, ok2)
	testing.expect(t, !iss.pull)
	testing.expect_value(t, iss.num, "7")

	_, ok3 := gh_ref("https://github.com/a/b")
	testing.expect(t, !ok3)
	_, ok4 := gh_ref("https://github.com/a/b/pull/head")
	testing.expect(t, !ok4)
	_, ok5 := gh_ref("https://gitlab.com/a/b/pull/1")
	testing.expect(t, !ok5)
}

@(test)
gh_parse_fields :: proc(t: ^testing.T) {
	merged := gh_parse(
		transmute([]u8)string(
			`{"title":"Fix it","state":"closed","merged_at":"2026-01-02T03:04:05Z","draft":false,"user":{"login":"dannym"}}`,
		),
	)
	testing.expect_value(t, merged.title, "Fix it")
	testing.expect_value(t, merged.state, "merged")
	testing.expect_value(t, merged.author, "dannym")

	draft := gh_parse(
		transmute([]u8)string(`{"title":"WIP","state":"open","merged_at":null,"draft":true}`),
	)
	testing.expect_value(t, draft.state, "draft")
	testing.expect_value(t, draft.author, "")

	// A 404 body has no title, so the card keeps its reference fallback.
	miss := gh_parse(transmute([]u8)string(`{"message":"Not Found"}`))
	testing.expect_value(t, miss.title, "")
}

@(private = "file")
Gh_Test_Reply :: struct {
	body:  string,
	reply: Http_Reply,
	calls: int,
}

@(private = "file")
gh_test_reply: Gh_Test_Reply

@(private = "file")
gh_test_fetch :: proc(key: string, reply: ^Http_Reply) -> []u8 {
	gh_test_reply.calls += 1
	reply^ = gh_test_reply.reply
	if reply.status != 200 {return nil}
	return transmute([]u8)strings.clone(gh_test_reply.body)
}

@(test)
gh_backoff_until_reset :: proc(t: ^testing.T) {
	now :: i64(1_800_000_000)
	for c in ([]struct {
			reply: Http_Reply,
			until: i64,
		}{{{200, 12, now + 900, -1}, 0}, {{200, 0, now + 900, -1}, now + 900}, {{403, 0, now + 900, -1}, now + 900}, {{429, 0, now + 900, 120}, now + 120}, {{403, 12, now + 900, -1}, now + 60}, {{403, 0, now - 5, -1}, now + 60}, {{429, 0, now + 90_000, -1}, now + 3600}, {{404, 12, now + 900, -1}, 0}, {{500, -1, -1, -1}, 0}, {{}, 0}}) {
		testing.expect_value(t, gh_backoff(c.reply, now), c.until)
	}
}

@(test)
gh_card_cache :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	previous := data_home
	defer data_home = previous
	home, home_err := os.make_directory_temp("", "wn-gh-cards", context.temp_allocator)
	if !testing.expect_value(t, home_err, nil) {return}
	defer os.remove_all(home)
	data_home = home
	defer vault_lock()
	testing.expect_value(t, vault_create("test"), Vault_Err.None)

	key :: "secret-owner/repo/pulls/12"
	now := i64(1_800_000_000)
	gh_test_reply = {
		body  = `{"title":"Private plan","state":"open","user":{"login":"dannym"}}`,
		reply = {200, 40, now + 900, -1},
	}
	card, known := gh_load(key, now, gh_test_fetch)
	testing.expect(t, known && card.title == "Private plan" && card.refetch_at == now + GH_TTL)

	files, read_err := os.read_directory_by_path(media_cache_dir(), -1, context.temp_allocator)
	testing.expect(t, read_err == nil && len(files) == 1)
	for file in files {
		testing.expect(t, !strings.contains(file.name, "secret-owner"))
		raw, err := os.read_entire_file(file.fullpath, context.temp_allocator)
		testing.expect(t, err == nil && !strings.contains(string(raw), "Private plan"))
	}

	vault_lock()
	testing.expect_value(t, vault_open("test"), Vault_Err.None)
	card, known = gh_load(key, now + GH_TTL - 1, gh_test_fetch)
	testing.expect_value(t, gh_test_reply.calls, 1)
	testing.expect(t, known && card.title == "Private plan" && card.author == "dannym")

	now += GH_TTL
	gh_test_reply.reply = {403, 0, now + 900, -1}
	card, known = gh_load(key, now, gh_test_fetch)
	testing.expect_value(t, gh_test_reply.calls, 2)
	testing.expect(t, known && card.title == "Private plan" && card.refetch_at == now + 900)
	card, known = gh_load("other/repo/issues/1", now + 899, gh_test_fetch)
	testing.expect_value(t, gh_test_reply.calls, 2)
	testing.expect(t, !known && card.refetch_at == now + 900)

	now += 900
	gh_test_reply.body = `{"title":"Private plan","state":"closed","merged_at":"2026-01-02T03:04:05Z"}`
	gh_test_reply.reply = {200, 59, now + 3600, -1}
	card, known = gh_load(key, now, gh_test_fetch)
	testing.expect_value(t, gh_test_reply.calls, 3)
	testing.expect(t, card.state == "merged" && card.refetch_at == now + GH_SETTLED_TTL)

	missing :: "other/repo/issues/2"
	gh_test_reply.reply = {}
	card, known = gh_load(missing, now, gh_test_fetch)
	testing.expect(t, !known && card.refetch_at == now + GH_FAIL_TTL)
	gh_test_reply.reply = {404, 58, now + 3600, -1}
	card, known = gh_load(missing, now + GH_FAIL_TTL, gh_test_fetch)
	testing.expect_value(t, gh_test_reply.calls, 5)
	testing.expect(t, known && card.title == "")
	gh_load(missing, now + GH_FAIL_TTL + 1, gh_test_fetch)
	testing.expect_value(t, gh_test_reply.calls, 5)
}

@(private)
link_workers_join :: proc() {
	for worker in send_threads {thread.join(worker); thread.destroy(worker)}
	clear(&send_threads)
}

@(test)
gh_failed_card_retried :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	testing.expect_value(t, os.set_env("WN_SOCKS5_PROXY", "invalid"), nil)
	ref, _ := gh_ref("https://github.com/a/b/pull/1")
	gh_fetch(ref)
	gh_fetch(ref)
	testing.expect_value(t, len(send_threads), 1)
	link_workers_join()
	drain_gh()
	entry := &gh_cards[gh_key(ref)]
	testing.expect(t, entry.refetch_at > time.time_to_unix(time.now()))
	gh_fetch(ref)
	testing.expect_value(t, len(send_threads), 0)

	entry.title = strings.clone("Kept")
	entry.refetch_at = 1
	testing.expect_value(t, gh_fetch(ref).title, "Kept")
	testing.expect_value(t, len(send_threads), 1)
	link_workers_join()
	drain_gh()
	testing.expect_value(t, gh_fetch(ref).title, "Kept")
	testing.expect_value(t, len(send_threads), 0)
}

@(private = "file")
gh_test_serve :: proc(listener: net.TCP_Socket) {
	client, _, err := net.accept_tcp(listener)
	if err != nil {return}
	defer net.close(client)
	request: [4096]u8
	net.recv_tcp(client, request[:])
	response := "HTTP/1.1 403 Forbidden\r\nX-RateLimit-Remaining: 0\r\nX-RateLimit-Reset: 1800000900\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
	net.send_tcp(client, transmute([]u8)response)
}

@(test)
http_reply_rate_limit :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	os.unset_env("WN_SOCKS5_PROXY")
	listener, err := net.listen_tcp({net.IP4_Loopback, 0})
	if !testing.expect(t, err == nil) {return}
	defer net.close(listener)
	bound, bound_err := net.bound_endpoint(listener)
	if !testing.expect(t, bound_err == nil) {return}
	server := thread.create_and_start_with_poly_data(listener, gh_test_serve)
	defer {thread.join(server); thread.destroy(server)}
	reply: Http_Reply
	out := http_get(
		fmt.tprintf("http://127.0.0.1:%d/", bound.port),
		1024,
		5,
		allow_http = true,
		reply = &reply,
	)
	testing.expect(t, out == nil)
	testing.expect_value(t, reply, Http_Reply{403, 0, 1_800_000_900, -1})
}
