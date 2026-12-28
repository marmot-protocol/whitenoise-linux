// Nostr event references (nevent1 / note1, bare or "nostr:"-prefixed)
// drawn as a card under the body instead of a bare token.
//
// The event is pulled by id from the user's fetch relays (Settings >
// Connection) plus any relay hints the nevent
// carries, on its own thread, and cached twice: in memory for the
// session and as <home>/events/<id>.json across runs. Notes, replies,
// articles, pull requests and issues render as author + text; patches
// show their mail subject, description and a literal, colored diff. Product and
// geocache cards show their metadata. Highlights quote the selected
// text with context, commentary and source attribution. Ocarina songs
// play from their note tags. Other kinds show raw event JSON.
// Note text goes through marmot's
// markdown parser like a chat body; image links are fetched into memory
// for this session and drawn inline. Every card offers one
// "Open in client" button, the web client set in Settings > Connection;
// patches use the ngit client chosen there instead.
//
//   body token ──inline_segs──▶ Inline_Seg.evid ──render_segs──▶ nev_card
//                                                    │ miss
//                                              nev_lane_worker ──▶ ws_shim.c
package main

import "core:c"
import "core:c/libc"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import checksum "core:hash"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"

import "nendo"

import marmot "../marmot"
import rl "sdlrl"

foreign import wslib {WN_BUILD_DIR + "/libwnws.a", "system:curl"}

@(default_calling_convention = "c")
foreign wslib {
	wn_http_get :: proc(url: cstring, out: [^]u8, cap: c.size_t, timeout_ms, redirects: c.long, allow_http: c.int, agent, header: cstring, reply: ^Http_Reply) -> c.int ---
	wn_ws_fetch :: proc(url: cstring, req: cstring, out: [^]u8, cap: c.size_t, timeout_ms: c.long) -> c.int ---
	@(private = "file")
	wn_ws_open :: proc() -> rawptr ---
	@(private = "file")
	wn_ws_run :: proc(fetch: rawptr, url: cstring, req: cstring, out: [^]u8, cap: c.size_t, timeout_ms: c.long) -> c.int ---
	@(private = "file")
	wn_ws_cancel :: proc(fetch: rawptr) ---
	@(private = "file")
	wn_ws_close :: proc(fetch: rawptr) ---
}

@(private)
Http_Reply :: struct {
	status, limit_remaining, limit_reset, retry_after: i64,
}

// Worker only. Keep the response limit independent of Content-Length.
@(private)
http_get :: proc(
	url: string,
	limit: int,
	seconds: c.long,
	redirects: c.long = 0,
	allow_http := false,
	agent: cstring = "WhiteNoiseLinux/1.0",
	header: cstring = nil,
	reply: ^Http_Reply = nil,
) -> []u8 {
	if strings.contains(url, "\x00") {return nil}
	proxy := os.get_env("WN_SOCKS5_PROXY", context.temp_allocator)
	if proxy != "" && !socks5_proxy_valid(proxy) {return nil}
	buffer := ([^]u8)(libc.malloc(uint(limit)))
	if buffer == nil {return nil}
	defer libc.free(buffer)
	n := wn_http_get(
		strings.clone_to_cstring(url, context.temp_allocator),
		buffer,
		uint(limit),
		seconds * 1000,
		redirects,
		c.int(allow_http),
		agent,
		header,
		reply,
	)
	if n <= 0 {return nil}
	result := make([]u8, int(n))
	copy(result, buffer[:n])
	return result
}

DEFAULT_FETCH_RELAYS := []string{"wss://relay.ditto.pub", "wss://relay.primal.net"}
DEFAULT_EVENT_CLIENT :: "https://ditto.pub/{id}"

// The ngit web client a patch card opens instead of the event client.
// Each resolves a bare nevent/note path to the patch's repository view,
// e.g. https://committish.app/nevent1….
@(private)
Git_Client :: enum {
	Committish,
	Gitworkshop,
	NostrHub,
}

// Product names, never translated.
@(private)
GIT_CLIENT_NAMES := [Git_Client]string {
	.Committish  = "Committish",
	.Gitworkshop = "gitworkshop",
	.NostrHub    = "NostrHub",
}

@(private = "file")
GIT_CLIENT_URLS := [Git_Client]string {
	.Committish  = "https://committish.app/",
	.Gitworkshop = "https://gitworkshop.dev/",
	.NostrHub    = "https://nostrhub.io/",
}

NEV_IMAGE_EXTS := []string{".jpg", ".jpeg", ".png", ".gif", ".webp"}

@(private = "file")
NEV_IMG_MAX_BYTES :: 16 * 1024 * 1024

// One relay's answer must fit here; bigger events show as a miss.
NEV_MAX :: 256 * 1024
NEV_TIMEOUT_MS :: 6000
@(private = "file")
NEV_DEADLINE :: 12 * time.Second
@(private = "file")
NEV_UNTRUSTED_RELAYS :: 8
@(private = "file")
NEV_LANES :: 32
@(private = "file")
NEV_UNTRUSTED_LANES :: 24
@(private = "file")
NEV_UNTRUSTED_CARD_LANES :: 4
@(private = "file")
NEV_ASK_AGAIN :: u64(1)

// Kinds drawn as author + text.
NEV_TEXT_KINDS := []i64{1, 11, 1111, NEV_PULL_REQUEST_KIND, NEV_ISSUE_KIND, 30023}

@(private = "file")
NEV_PATCH_KIND :: 1617

@(private = "file")
NEV_PULL_REQUEST_KIND :: 1618

@(private = "file")
NEV_ISSUE_KIND :: 1621

Nev_Card :: struct {
	excerpt:   Excerpt,
	product:   Nev_Product,
	geocache:  Nev_Geocache,
	highlight: Nev_Highlight,
	patch:     Nev_Patch,
	oota:      ^Oota_Song,
	asked:     u64,
	done:      bool, // fetch finished; raw == "" then means not found
	kind:      i64,
	pubkey:    string,
	content:   string,
	subject:   string, // NIP-34 patch, pull request or issue title, owned
	created:   i64,
	stamp:     string, // created formatted for the header, set on drain
	raw:       string, // bare event object as received
	id:        string, // signed id, not the address used as the cache key
	tags:      json.Array, // owned only by cards using the fallback
	summary:   Event_Summary,
	blocks:    [dynamic]Md_Block_Ui, // content as markdown blocks, built on drain
}

// event id hex → card. An entry appears the frame the token is first
// laid out and is overwritten when its worker lands, so presence also
// means "already requested".
nev_cards: map[string]Nev_Card

@(private = "file")
nev_replaced: [dynamic]Nev_Card
@(private = "file")
nev_mutex: sync.Mutex
@(private = "file")
nev_fresh: [dynamic]struct {
	id:   string, // owned, moves into nev_cards
	card: Nev_Card,
}

// image url → texture; nil while pending or after a miss. Presence
// means requested, like nev_cards.
@(private = "file")
nev_images: map[string]^rl.Texture2D
@(private = "file")
nev_img_fresh: [dynamic]struct {
	url:  string, // owned, moves into nev_images
	data: []u8, // owned, nil = miss
}

// Body wrapping keeps nested event references as plain text, so a
// self-quote cannot recurse or escape the card's content width.
@(private)
nev_depth: int

@(private = "file")
Nev_Relay_Source :: enum {
	Configured,
	Hinted,
	Discovered,
}

@(private = "file")
Nev_Phase :: enum {
	Waiting,
	Running,
	Finished,
}

@(private = "file")
Nev_Relay :: struct {
	url:    string,
	source: Nev_Relay_Source,
	phase:  Nev_Phase,
	fetch:  rawptr,
}

@(private = "file")
Nev_Job :: struct {
	id:                       string, // borrowed from the nev_cards key
	author:                   string, // owned, for NIP-65 discovery after a miss
	relays:                   [dynamic]Nev_Relay,
	active, untrusted_active: int,
	discovered:               int,
	started:                  time.Tick,
	load:                     Nev_Phase,
	found, settled:           bool,
	best_id, best_raw:        string,
	best_created:             i64,
}

@(private = "file")
Nev_Lane :: struct {
	job:   ^Nev_Job,
	index: int,
	relay: Nev_Relay,
}

@(private = "file")
Nev_Reply :: struct {
	card:   Nev_Card,
	relays: []string,
}

@(private = "file")
nev_jobs: [dynamic]^Nev_Job
@(private = "file")
nev_threads: [dynamic]^thread.Thread
@(private = "file")
nev_lanes, nev_untrusted_lanes: int
@(private = "file")
nev_loading, nev_stopping: bool

// ── token parsing ───────────────────────────────────────────────────

// Parse an event reference at text[i:]: optional "nostr:", then
// note1/nevent1 plus its bech32 run. end is the byte past the token,
// id the 32-byte event id as hex, relays the nevent's relay hints (both
// temp-allocated).
nevent_at :: proc(text: string, i: int) -> (end: int, id: string, relays: []string, ok: bool) {
	ref: Nostr_Ref
	end, ref = nostr_at(text, i)
	if ref.kind != .Event && ref.kind != .Address {return 0, "", nil, false}
	return end, ref.key, ref.relays, true
}

// ── fetch ───────────────────────────────────────────────────────────

@(private = "file")
nev_cache_path :: proc(id: string) -> string {
	key := id
	if strings.has_prefix(
		id,
		"naddr1",
	) {key = string(hex.encode(hash.hash_string(.SHA256, id, context.temp_allocator), context.temp_allocator))}
	return fmt.tprintf("%s/events/%s.json", data_home, key)
}

@(private = "file")
nev_verified :: proc(body: []u8, shape: Nev_Shape, key: string = "") -> Nev_Card {
	card := nev_parse(body, shape, key)
	if len(card.raw) == 0 {return card}
	raw := strings.clone_to_cstring(card.raw)
	defer delete(raw)
	verified: u8
	if marmot.verify_public_nostr_event_json(raw, &verified) != .OK || verified != 1 {
		nev_card_free(&card)
		card.done = true
	}
	return card
}

@(private = "file")
nev_closed :: proc(job: ^Nev_Job) -> bool {
	expired := job.started != {} && time.tick_since(job.started) >= NEV_DEADLINE
	return nev_stopping || job.settled || expired
}

@(private = "file")
nev_next_relay :: proc(job: ^Nev_Job) -> (index: int, ok: bool) {
	if job.load != .Finished || nev_closed(job) {return}
	untrusted :=
		nev_untrusted_lanes < NEV_UNTRUSTED_LANES &&
		job.untrusted_active < NEV_UNTRUSTED_CARD_LANES
	for relay, i in job.relays {
		if relay.phase != .Waiting {continue}
		if relay.source == .Configured {return i, true}
		if untrusted && !ok {index, ok = i, true}
	}
	return
}

@(private = "file")
nev_take_lane :: proc() -> (lane: Nev_Lane, ok: bool) {
	if nev_lanes >= NEV_LANES {return}
	for job in nev_jobs {
		if ok && job.active >= lane.job.active {continue}
		index := nev_next_relay(job) or_continue
		lane, ok = {job, index, job.relays[index]}, true
	}
	if ok {nev_mark_lane(lane, .Running)}
	return
}

@(private = "file")
nev_mark_lane :: proc(lane: Nev_Lane, phase: Nev_Phase) {
	change := phase == .Running ? 1 : -1
	lane.job.relays[lane.index].phase = phase
	lane.job.active += change
	nev_lanes += change
	if lane.relay.source != .Configured {
		lane.job.untrusted_active += change
		nev_untrusted_lanes += change
	}
}

@(private = "file")
nev_dispatch :: proc() {
	if nev_stopping {return}
	if !nev_loading {
		for job in nev_jobs {
			if job.load != .Waiting {continue}
			if worker := thread.create_and_start(nev_load_worker); worker != nil {
				nev_loading = true
				append(&nev_threads, worker)
			}
			break
		}
	}
	for {
		lane := nev_take_lane() or_break
		worker := thread.create_and_start_with_poly_data(lane, nev_lane_worker)
		if worker == nil {
			nev_mark_lane(lane, .Waiting)
			break
		}
		append(&nev_threads, worker)
	}
}

@(private = "file")
nev_publish :: proc(id: string, card: Nev_Card) {
	append(&nev_fresh, struct {
		id:   string,
		card: Nev_Card,
	}{id, card})
	frame_wake()
}

@(private = "file")
nev_finish_jobs :: proc() {
	for {
		finished: ^Nev_Job
		sync.lock(&nev_mutex)
		scan: for job, i in nev_jobs {
			if job.active > 0 || job.load == .Running {continue}
			if job.load == .Waiting && !nev_stopping {continue}
			if !nev_closed(job) {
				for relay in job.relays {if relay.phase == .Waiting {continue scan}}
			}
			finished = job
			ordered_remove(&nev_jobs, i)
			break
		}
		stopping := nev_stopping
		sync.unlock(&nev_mutex)
		if finished == nil {return}
		if finished.best_raw != "" {
			os.make_directory(fmt.tprintf("%s/events", data_home))
			_ = os.write_entire_file(nev_cache_path(finished.id), transmute([]u8)finished.best_raw)
		}
		if !finished.settled {
			sync.lock(&nev_mutex)
			nev_publish(finished.id, {done = true, asked = stopping ? NEV_ASK_AGAIN : 0})
			sync.unlock(&nev_mutex)
		}
		for relay in finished.relays {delete(relay.url)}
		delete(finished.relays)
		delete(finished.author)
		delete(finished.best_id)
		delete(finished.best_raw)
		free(finished)
	}
}

@(private = "file")
nev_load_worker :: proc() {
	context.allocator = reload_allocator()
	for {
		job: ^Nev_Job
		sync.lock(&nev_mutex)
		if !nev_stopping {for queued in nev_jobs {if queued.load == .Waiting {job = queued; break}}}
		if job == nil {nev_loading = false} else {job.load = .Running}
		sync.unlock(&nev_mutex)
		if job == nil {break}

		card: Nev_Card
		if path := nev_cache_path(job.id); os.is_file(path) {
			data, err := os.read_entire_file(path, context.allocator)
			if err == nil {card = nev_verified(data, .Event, job.id)}
			delete(data)
		}
		sync.lock(&nev_mutex)
		if len(card.raw) > 0 {
			job.best_id, job.best_created = strings.clone(card.id), card.created
			job.settled = !strings.has_prefix(job.id, "naddr1")
			card.done = job.settled
			nev_publish(job.id, card)
		}
		job.load = .Finished
		nev_dispatch()
		sync.unlock(&nev_mutex)
		nev_finish_jobs()
		free_all(context.temp_allocator)
	}
}

@(private = "file")
nev_lane_query :: proc(
	lane: Nev_Lane,
	fetch: rawptr,
	req: string,
	buf: []u8,
) -> (
	body: []u8,
	answered: bool,
) {
	remaining := NEV_DEADLINE - time.tick_since(lane.job.started)
	if remaining <= 0 {return}
	n := wn_ws_run(
		fetch,
		strings.clone_to_cstring(lane.relay.url, context.temp_allocator),
		strings.clone_to_cstring(req, context.temp_allocator),
		raw_data(buf),
		uint(len(buf)),
		min(NEV_TIMEOUT_MS, c.long(remaining / time.Millisecond)),
	)
	return buf[:max(n, 0)], n >= 0
}

@(private = "file")
nev_lane_run :: proc(lane: Nev_Lane, buf: []u8) -> (reply: Nev_Reply) {
	job := lane.job
	fetch := wn_ws_open()
	if fetch == nil {return}
	defer wn_ws_close(fetch)
	sync.lock(&nev_mutex)
	if job.started == {} {job.started = time.tick_now()}
	job.relays[lane.index].fetch = fetch
	closed := nev_closed(job)
	sync.unlock(&nev_mutex)
	defer {
		sync.lock(&nev_mutex)
		job.relays[lane.index].fetch = nil
		sync.unlock(&nev_mutex)
	}
	if closed {return}

	body, answered := nev_lane_query(lane, fetch, nev_request(job.id), buf)
	if len(body) > 0 {reply.card = nev_verified(body, .Message, job.id)}
	if !answered ||
	   len(reply.card.raw) > 0 ||
	   lane.relay.source == .Discovered ||
	   len(job.author) == 0 {return}
	req := fmt.tprintf(`["REQ","wn",{{"authors":["%s"],"kinds":[10002],"limit":1}}]`, job.author)
	body, _ = nev_lane_query(lane, fetch, req, buf)
	if len(body) == 0 {return}
	list := nev_verified(body, .Message)
	if len(list.raw) > 0 {
		found := nev_relay_urls(body, job.author)
		reply.relays = make([]string, len(found))
		for relay, i in found {reply.relays[i] = strings.clone(relay)}
	}
	nev_card_free(&list)
	return
}

@(private = "file")
nev_accept :: proc(job: ^Nev_Job, reply: ^Nev_Reply) {
	card := reply.card
	if len(card.raw) == 0 {
		if job.found {return}
		for relay in reply.relays {
			if job.discovered >= NEV_UNTRUSTED_RELAYS {break}
			if nev_job_relay(job, relay, .Discovered) {job.discovered += 1}
		}
		return
	}
	job.found = true
	newer :=
		job.best_id == "" ||
		card.created > job.best_created ||
		card.created == job.best_created && card.id < job.best_id
	if job.settled || !newer {return}
	delete(job.best_id)
	delete(job.best_raw)
	job.best_id, job.best_raw = strings.clone(card.id), strings.clone(card.raw)
	job.best_created = card.created
	job.settled = !strings.has_prefix(job.id, "naddr1")
	card.done = job.settled
	reply.card = {}
	nev_publish(job.id, card)
	if job.settled {nev_cancel(job)}
}

@(private = "file")
nev_cancel :: proc(job: ^Nev_Job) {
	for relay in job.relays {if relay.fetch != nil {wn_ws_cancel(relay.fetch)}}
}

@(private = "file")
nev_lane_worker :: proc(first: Nev_Lane) {
	context.allocator = reload_allocator()
	buf := make([]u8, NEV_MAX)
	defer delete(buf)
	lane, ok := first, true
	for ok {
		reply := nev_lane_run(lane, buf)
		sync.lock(&nev_mutex)
		nev_mark_lane(lane, .Finished)
		nev_accept(lane.job, &reply)
		lane, ok = nev_take_lane()
		nev_dispatch()
		sync.unlock(&nev_mutex)
		nev_card_free(&reply.card)
		for relay in reply.relays {delete(relay)}
		delete(reply.relays)
		nev_finish_jobs()
		free_all(context.temp_allocator)
	}
}

@(private = "file")
nev_job_relay :: proc(job: ^Nev_Job, url: string, source: Nev_Relay_Source) -> bool {
	for relay in job.relays {if relay.url == url {return false}}
	append(&job.relays, Nev_Relay{url = strings.clone(url), source = source})
	return true
}

@(private = "file")
nev_enqueue :: proc(id, author: string, configured, hints: []string) {
	job := new(Nev_Job)
	job.id, job.author = id, strings.clone(author)
	for relay in configured {nev_job_relay(job, relay, .Configured)}
	for relay in hints[:min(len(hints), NEV_UNTRUSTED_RELAYS)] {nev_job_relay(job, relay, .Hinted)}
	sync.lock(&nev_mutex)
	append(&nev_jobs, job)
	nev_dispatch()
	sync.unlock(&nev_mutex)
}

@(private = "file")
nev_join :: proc() {
	for {
		sync.lock(&nev_mutex)
		worker, running := pop_safe(&nev_threads)
		sync.unlock(&nev_mutex)
		if !running {return}
		thread.join(worker)
		thread.destroy(worker)
	}
}

@(private)
nev_stop :: proc() {
	sync.lock(&nev_mutex)
	nev_stopping = true
	for job in nev_jobs {nev_cancel(job)}
	sync.unlock(&nev_mutex)
	nev_join()
	nev_finish_jobs()
	sync.lock(&nev_mutex)
	delete(nev_jobs)
	delete(nev_threads)
	nev_jobs, nev_threads = {}, {}
	nev_stopping = false
	sync.unlock(&nev_mutex)
}

@(private)
nev_image_url :: proc(url: string) -> bool {
	if end, _, ok := url_at(url, 0); !ok || end != len(url) {return false}
	path := url
	if cut := strings.index_any(path, "?#"); cut >= 0 {path = path[:cut]}
	// A host named example.png is not an image path.
	scheme := strings.has_prefix(path, "https://") ? 8 : 7
	if !strings.contains(path[scheme:], "/") {return false}
	for ext in NEV_IMAGE_EXTS {
		if len(path) >= len(ext) &&
		   strings.equal_fold(path[len(path) - len(ext):], ext) {return true}
	}
	return false
}

@(private)
nev_image_links :: proc(
	text: string,
	fonts: string = "",
	links: []Inline_Link = nil,
) -> []Inline_Link {
	runs := body_link_runs(text, fonts, links, 0, .Cards)
	n := 0
	for run in runs {
		if run.start >= 0 &&
		   run.end <= len(text) &&
		   link_preview_allowed(run.url, run.policy) &&
		   nev_image_url(run.url) {
			runs[n] = run
			n += 1
		}
	}
	return runs[:n]
}

// Paragraphs holding image links split around them into text /
// Image / text blocks, so the picture sits where the link was.
nev_split_images :: proc(blocks: ^[dynamic]Md_Block_Ui) {
	out := make([dynamic]Md_Block_Ui)
	for block in blocks {
		images :=
			block.kind == .Para ? nev_image_links(block.text, block.fonts, block.links[:]) : nil
		if len(images) == 0 {
			append(&out, block)
			continue
		}
		first := len(out)
		at := 0
		for image in images {
			start := image.start
			before := strings.trim_space(block.text[at:start])
			if len(before) > 0 {
				lo := start - len(strings.trim_left_space(block.text[at:start]))
				append(
					&out,
					Md_Block_Ui {
						kind = .Para,
						text = strings.clone(before),
						fonts = strings.clone(text_fonts(block.fonts, lo, lo + len(before))),
						links = links_clone(block.links[:], lo, lo + len(before)),
						timestamps = timestamps_clone(block.timestamps[:], lo, lo + len(before)),
					},
				)
			}
			append(&out, Md_Block_Ui{kind = .Image, text = strings.clone(image.url)})
			at = image.end
		}
		after := strings.trim_space(block.text[at:])
		if len(after) > 0 {
			lo := len(block.text) - len(strings.trim_left_space(block.text[at:]))
			append(
				&out,
				Md_Block_Ui {
					kind = .Para,
					text = strings.clone(after),
					fonts = strings.clone(text_fonts(block.fonts, lo, lo + len(after))),
					links = links_clone(block.links[:], lo, lo + len(after)),
					timestamps = timestamps_clone(block.timestamps[:], lo, lo + len(after)),
				},
			)
		}
		out[first].blank_lines_before = block.blank_lines_before
		delete(block.text)
		delete(block.fonts)
		links_free(block.links)
		delete(block.timestamps)
	}
	delete(blocks^)
	blocks^ = out
}

// ── images ──────────────────────────────────────────────────────────

// Keep private-message image bytes in memory, never in the public event cache.
// drain_nev consumes the owned buffer for texture upload.
@(private = "file")
nev_img_worker :: proc(url: string) {
	context.allocator = reload_allocator()
	defer frame_wake()
	data := http_get(url, NEV_IMG_MAX_BYTES, 20, 3, true, "WhiteNoiseLinux/1.0 (image previews)")
	sync.lock(&nev_mutex)
	append(&nev_img_fresh, struct {
		url:  string,
		data: []u8,
	}{url, data})
	sync.unlock(&nev_mutex)
}

// Enforce the card's decoded-image budget inside the helper and at its boundary.
@(private)
nev_image_decode :: proc(bytes: []u8) -> rl.Image {
	if len(bytes) < 12 || len(bytes) > NEV_IMG_MAX_BYTES {return {}}
	return rl.LoadImageFromMemory(
		"",
		raw_data(bytes),
		i32(len(bytes)),
		max_dimension = 8192,
		max_bytes = 64 * 1024 * 1024,
	)
}

// The texture for an image link, requesting it on first sight.
nev_img :: proc(url: string) -> ^rl.Texture2D {
	if g_ui != nil && !g_ui.prefs.link_previews {return nil}
	if end, _, ok := url_at(url, 0); !ok || end != len(url) {return nil}
	if tex, seen := nev_images[url]; seen {
		return tex
	}
	owned := strings.clone(url)
	nev_images[owned] = nil
	append(&send_threads, thread.create_and_start_with_poly_data(owned, nev_img_worker))
	return nil
}

// What nev_parse is handed: a relay's ["EVENT",sub,{…}] message or
// the bare event object from the disk cache.
Nev_Shape :: enum {
	Message,
	Event,
}

// Retain the bare wire object so copying an event also keeps its signature
// and the exact strings covered by it.
nev_parse :: proc(body: []u8, shape: Nev_Shape, key: string = "") -> (card: Nev_Card) {
	card.done = true
	p := json.make_parser_from_bytes(body)
	if shape == .Message {
		if !json.allow_token(&p, .Open_Bracket) {return}
		for expected in ([2]string{"EVENT", "wn"}) {
			if p.curr_token.kind != .String {return}
			value, err := json.unquote_string(p.curr_token, p.spec, context.temp_allocator)
			if err != nil || value != expected {return}
			json.advance_token(&p)
			if !json.allow_token(&p, .Comma) {return}
		}
	}
	if p.curr_token.kind != .Open_Brace {return}
	start := p.curr_token.pos.offset
	ev_val, perr := json.parse_value(&p)
	if perr != nil {return}
	defer json.destroy_value(ev_val)
	end := p.prev_token.pos.offset + 1
	if shape == .Message && p.curr_token.kind != .Close_Bracket {return}

	ev, is_obj := ev_val.(json.Object)
	if !is_obj {
		return
	}
	kind, has_kind := ev["kind"].(json.Float)
	pubkey, has_pk := ev["pubkey"].(json.String)
	if !has_kind || !has_pk {
		return
	}
	if len(key) > 0 {
		_, ref := nostr_at(key, 0)
		if ref.kind == .Address {
			if kind != json.Float(ref.event_kind) || pubkey != json.String(ref.author) {return}
			if ref.event_kind >= 30000 {
				matched := false
				if tags, ok := ev["tags"].(json.Array); ok {
					for tag in tags {
						if values, ok := tag.(json.Array); ok && len(values) >= 2 {
							name, _ := values[0].(json.String)
							if name != "d" {continue}
							identifier, ok := values[1].(json.String)
							matched = ok && identifier == json.String(ref.identifier)
							break
						}
					}
				}
				if !matched {return}
			}
		} else {
			id, _ := ev["id"].(json.String)
			if id != json.String(key) {return}
		}
	}
	card.kind = i64(kind)
	card.pubkey = strings.clone(pubkey)
	if card.kind == NEV_PRODUCT_KIND {card.product = nev_product_parse(ev)}
	if card.kind == NEV_GEOCACHE_KIND {card.geocache = nev_geocache_parse(ev)}
	if card.kind == NEV_HIGHLIGHT_KIND {card.highlight = nev_highlight_parse(ev)}
	if OOTA_SUPPORTED && card.kind == NEV_OOTA_KIND {
		card.oota = oota_parse(ev["tags"].(json.Array) or_else nil)
	}
	if card.kind == NEV_PULL_REQUEST_KIND || card.kind == NEV_ISSUE_KIND {
		tags, _ := ev["tags"].(json.Array)
		for tag in tags {
			values, ok := tag.(json.Array)
			if !ok || len(values) < 2 {continue}
			name, _ := values[0].(json.String)
			subject, is_string := values[1].(json.String)
			if name != "subject" || !is_string {continue}
			card.subject = strings.clone(subject)
			break
		}
	}
	if content, ok := ev["content"].(json.String); ok {
		card.content = strings.clone(content)
	}
	if card.kind == NEV_PATCH_KIND {nev_patch_parse(&card, ev)}
	if created, ok := ev["created_at"].(json.Float); ok {
		card.created = i64(created)
	}
	card.id = strings.clone(string(ev["id"].(json.String) or_else ""))
	if !nev_has_renderer(card.kind) {
		if tags, ok := ev["tags"].(json.Array); ok {
			card.tags = tags
			ev["tags"] = nil
		}
		card.summary = event_summary(card.content, card.tags)
	}
	card.raw = strings.clone(string(body[start:end]))
	return
}

@(private)
nev_card_free :: proc(card: ^Nev_Card) {
	for s in ([]string{card.raw, card.content, card.pubkey, card.stamp, card.subject, card.id, card.summary.title, card.summary.description, card.summary.details, card.patch.repository, card.patch.series, card.highlight.comment, card.highlight.surrounding, card.highlight.fonts}) {delete(s)}
	delete(card.patch.lines); delete(card.patch.rows); delete(card.patch.offsets)
	for source in card.highlight.sources {delete(source.text); delete(source.url)}
	for author in card.highlight.authors {delete(author.pubkey); delete(author.role)}
	delete(card.highlight.sources)
	delete(card.highlight.authors)
	json.destroy_value(card.tags)
	blocks_free(card.blocks)
	nev_product_free(&card.product)
	nev_geocache_free(&card.geocache)
	if card.oota != nil {
		delete(card.oota.title)
		free(card.oota)
	}
	card^ = {}
}

// Hard-wrap literal text, including unbroken ids and URLs. ASCII uses the
// mono cell width; Unicode fallback glyphs can be wider than one cell.
mono_lines :: proc(text: string, width: f32, color: nendo.Color) {
	rest_text := text
	col_w := rl.MeasureTextLine(FONT_MONO, 11, "0", 0).x
	for line in strings.split_lines_iterator(&rest_text) {
		rest := line
		for len(rest) > 0 {
			cut := 0
			line_width := f32(0)
			for cut < len(rest) {
				_, w := utf8.decode_rune_in_string(rest[cut:])
				cell := col_w
				if w > 1 ||
				   rest[cut] ==
					   '\t' {cell = rl.MeasureTextLine(FONT_MONO, 11, rest[cut:cut + w], 0).x}
				if cut > 0 && line_width + cell > width {break}
				line_width += cell
				cut += w
			}
			nendo.text(rest[:cut], {font = FONT_MONO, size = 11, color = color})
			rest = rest[cut:]
		}
	}
}

// Frame-loop drain: publish finished fetches to the render side.
drain_nev :: proc() {
	sync.lock(&nev_mutex)
	defer sync.unlock(&nev_mutex)
	#reverse for worker, i in nev_threads {
		if !thread.is_done(worker) {continue}
		thread.join(worker)
		thread.destroy(worker)
		unordered_remove(&nev_threads, i)
	}
	nev_dispatch()
	for &card in nev_replaced {nev_card_free(&card)}
	clear(&nev_replaced)
	for f in nev_fresh {
		card := f.card
		if old := nev_cards[f.id]; len(old.raw) > 0 {
			if len(card.raw) == 0 {
				old.done = true
				nev_cards[f.id] = old
				continue
			}
			card.excerpt = old.excerpt
			append(&nev_replaced, old)
		} else if card.asked == 0 {
			card.asked = old.asked
		}
		if card.created > 0 {
			card.stamp = format_full(u64(card.created))
		}
		if card.kind == NEV_HIGHLIGHT_KIND {
			// Cache the quote's font map; the literal text stays in card.content.
			font := [1]u8{u8(FONT_TITLE)}
			card.highlight.fonts = strings.repeat(string(font[:]), len(card.content))
		} else if nev_has_renderer(card.kind) &&
		   card.kind != NEV_PATCH_KIND &&
		   card.kind != NEV_OOTA_KIND &&
		   len(card.content) > 0 &&
		   g_client != nil {
			doc: ^marmot.Markdown_Document
			if marmot.parse_markdown(
				   g_client,
				   strings.clone_to_cstring(card.content, context.temp_allocator),
				   &doc,
			   ) ==
			   .OK {
				convert_blocks(
					&card.blocks,
					doc.blocks,
					doc.blocks_len,
					false,
					([^]u8)(doc.blank_lines_before)[:doc.blank_lines_before_len],
				)
				marmot.markdown_document_free(doc)
				nev_split_images(&card.blocks)
			}
		}
		nev_cards[f.id] = card
	}
	clear(&nev_fresh)
	for f in nev_img_fresh {
		if f.data == nil {
			continue
		}
		image := nev_image_decode(f.data)
		delete(f.data)
		if image.data == nil {
			continue
		}
		tex := new(rl.Texture2D)
		tex^ = rl.LoadTextureFromImage(image)
		rl.UnloadImage(image)
		nev_images[f.url] = tex
	}
	clear(&nev_img_fresh)
}

// ── card ────────────────────────────────────────────────────────────

@(private = "file")
nev_fetch_relays_key :: proc() -> u64 {
	key := checksum.fnv64a(nil)
	if g_ui == nil {return key}
	for relay in g_ui.prefs.fetch_relays {
		key = checksum.fnv64a(transmute([]u8)relay, key)
		key = checksum.fnv64a({0}, key)
	}
	return key
}

// Shared cache and relay discovery for cards and profile presentation.
@(private)
nev_lookup :: proc(evid: string, token: string, hints: []string = nil) -> Nev_Card {
	card, cached := nev_cards[evid]
	failed := cached && card.done && card.raw == "" && card.asked != 0
	if !cached || failed && card.asked != nev_fetch_relays_key() {
		owned, entry, inserted, _ := map_entry(&nev_cards, evid)
		if inserted {owned^ = strings.clone(evid)}
		card = {
			asked = nev_fetch_relays_key(),
		}
		entry^ = card
		_, ref := nostr_at(token, 0)
		configured := g_ui != nil ? g_ui.prefs.fetch_relays[:] : nil
		nev_enqueue(owned^, ref.author, configured, hints)
	}
	return card
}

@(private = "file")
nev_text_kind :: proc(kind: i64) -> bool {
	for k in NEV_TEXT_KINDS {if kind == k {return true}}
	return false
}

@(private = "file")
nev_has_renderer :: proc(kind: i64) -> bool {
	return(
		nev_text_kind(kind) ||
		kind == NEV_PATCH_KIND ||
		kind == NEV_HIGHLIGHT_KIND ||
		kind == NEV_PRODUCT_KIND ||
		(OOTA_SUPPORTED && kind == NEV_OOTA_KIND) ||
		kind == NEV_GEOCACHE_KIND \
	)
}

// The card itself, drawn where the token was written. token is the
// bech32 as written (minus any nostr: prefix), what the button opens.
nev_card :: proc(id: u32, evid: string, token: string, hints: []string) {
	card := nev_lookup(evid, token, hints)
	if card.raw != "" && !nev_has_renderer(card.kind) {
		byline := mention_label(card.pubkey)
		if card.stamp != "" {byline = fmt.tprintf("%s · %s", byline, card.stamp)}
		unsupported_event_card(
			id,
			u64(card.kind),
			card.summary,
			{evid, byline, nev_open_url(card.kind, token)},
		)
		return
	}
	nev_depth += 1
	defer {nev_depth -= 1}

	textual := nev_text_kind(card.kind)
	git_card :=
		(card.kind == NEV_PATCH_KIND ||
			card.kind == NEV_PULL_REQUEST_KIND ||
			card.kind == NEV_ISSUE_KIND) &&
		len(card.raw) > 0
	highlight := card.kind == NEV_HIGHLIGHT_KIND && len(card.raw) > 0
	width := att_w(git_card || highlight || card.oota != nil ? 520 : 320)
	padding := u16(git_card || highlight ? 20 : 12)
	inner_w := width - f32(padding * 2)

	if nendo.box(nendo.id("NevCard", id))(
	{
		width = nendo.fixed(width),
		direction = .Column,
		padding = nendo.pad(padding),
		gap = git_card || highlight ? 18 : 6,
		color = PLATE,
		radius = rr(git_card || highlight ? 16 : 10),
		border = {color = highlight ? fade(ACCENT, 0.18) : CARD_BORDER, width = bw()},
	},
	) {
		if !highlight {
			// Keep nendo's deferred close inside the guard.
			if nendo.box(nendo.id("NevCardHead", id))(
			{width = nendo.fixed(inner_w), gap = 8, align = {y = .Center}},
			) {
				if git_card {
					if nendo.box(nendo.id("NevGitIcon", id))(
					{
						width = nendo.fixed(32),
						height = nendo.fixed(32),
						align = {x = .Center, y = .Center},
						color = fade(ACCENT, 0.1),
						radius = rr(8),
					},
					) {
						nendo.text(
							card.kind == NEV_PATCH_KIND ? "\uf1d3" : (card.kind == NEV_ISSUE_KIND ? "\uf41b" : "\uf407"),
							{font = FONT_ICON, size = 17, color = ACCENT},
						)
					}
				} else {
					icon := card.kind == NEV_OOTA_KIND ? "\uf001" : ICON_GLOBE
					nendo.text(icon, {font = FONT_ICON, size = 11, color = TEXT_LO})
				}
				switch {
				case len(card.raw) == 0:
					eyebrow(tr("NOSTR EVENT"))
				case card.kind == NEV_PRODUCT_KIND:
					eyebrow(tr("PRODUCT"))
				case card.kind == NEV_GEOCACHE_KIND:
					eyebrow(tr("GEOCACHE"))
				case card.kind == NEV_OOTA_KIND:
					eyebrow(tr("OCARINA"))
				case git_card:
					nendo.text(
						card.kind == NEV_PATCH_KIND ? tr("PATCH") : (card.kind == NEV_ISSUE_KIND ? tr("ISSUE") : tr("PULL REQUEST")),
						{font = FONT_BODY, size = 10, color = ACCENT, spacing = 1},
					)
				case textual:
					eyebrow(tr("NOTE"))
				}
				if len(card.pubkey) > 0 &&
				   !git_card &&
				   card.kind != NEV_PRODUCT_KIND &&
				   card.kind != NEV_GEOCACHE_KIND {
					nendo.text(
						fmt.tprintf("%s · %s", mention_label(card.pubkey), card.stamp),
						{font = FONT_MONO, size = 11, color = TEXT_LO},
					)
				}
			}
		}

		switch {
		case !card.done && len(card.raw) == 0:
			nendo.text(tr("Loading…"), {font = FONT_BODY, size = 13, color = TEXT_DIM})
		case len(card.raw) == 0:
			nendo.text(
				tr("Couldn't load this event. Check your relay settings and try again."),
				{font = FONT_BODY, size = 13, color = TEXT_DIM},
			)
			if nendo.box(nendo.id("NevRetry", id))(
			{padding = {top = 4, bottom = 4}, color = hovered() ? HOVER : {}},
			) {
				if hovered() {nev_retry_hover = evid}
				nendo.text(tr("Retry"), {font = FONT_BODY, size = 12, color = ACCENT})
			}
		case card.kind == NEV_PRODUCT_KIND:
			if len(card.pubkey) >
			   0 {body_text(0x30000000 + id, mention_label(card.pubkey), 11, TEXT_LO, wrap_w = inner_w, max_lines = 1)}
			nev_product_card(id, evid, card, inner_w)
		case card.kind == NEV_GEOCACHE_KIND:
			nev_geocache_card(id, evid, card, inner_w)
		case card.kind == NEV_HIGHLIGHT_KIND:
			nev_highlight_card(id, evid, card, inner_w)
		case card.kind == NEV_OOTA_KIND:
			oota_card(id, evid, card.oota, inner_w)
		case textual || card.kind == NEV_PATCH_KIND:
			if git_card {
				if nendo.box(nendo.id("NevGitTitle", id))(
				{width = nendo.fixed(inner_w), direction = .Column, gap = 6},
				) {
					if len(card.subject) > 0 {
						lines := wrapped_lines(
							card.subject,
							inner_w,
							20,
							.Plain,
							plain_font = FONT_TITLE,
						)
						for line, i in lines[:min(len(lines), 3)] {
							text := card.subject[line.start:line.end]
							if i == 2 &&
							   len(lines) >
								   3 {text = text_ellipsis(card.subject[line.start:], inner_w, FONT_TITLE, 20)}
							nendo.text(
								text,
								{font = FONT_TITLE, size = 20, color = TEXT, wrap = .None},
							)
						}
					}
					if len(card.pubkey) > 0 {
						nendo.text(
							text_ellipsis(mention_label(card.pubkey), inner_w, FONT_BODY, 12),
							{font = FONT_BODY, size = 12, color = TEXT_DIM, wrap = .None},
						)
					}
					if len(card.stamp) > 0 {
						body_text(0x32000000 + id, card.stamp, 11, TEXT_LO, wrap_w = inner_w)
					}
				}
			}
			if git_card {
				if nendo.box(nendo.id("NevGitBody", id))(
				{
					direction = .Column,
					width = nendo.grow(),
					padding = {top = 16},
					gap = 8,
					border = {color = DIVIDER, width = {top = 1}},
				},
				) {
					if card.kind == NEV_PATCH_KIND {
						nev_patch_card(id, evid, card, inner_w)
					} else {
						nev_card_excerpt(id, evid, card, inner_w)
					}
				}
			} else {
				nev_card_excerpt(id, evid, card, inner_w)
			}
		}

		// Hovering binds link_hover, so a click goes through the same
		// external-link guard as a text link.
		if url := nev_open_url(card.kind, token); len(url) > 0 {
			if nendo.box(nendo.id("NevOpen", id))(
			{
				width = git_card || highlight ? nendo.grow() : nendo.fit(),
				padding = {
					left = 10,
					right = 10,
					top = git_card || highlight ? 10 : 5,
					bottom = git_card || highlight ? 10 : 5,
				},
				gap = 6,
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : (git_card ? fade(ACCENT, 0.08) : (highlight ? fade(ACCENT, 0.06) : nendo.Color{})),
				radius = rr(7),
				border = {
					color = git_card ? fade(ACCENT, 0.25) : (highlight ? fade(ACCENT, 0.18) : FIELD_BORDER),
					width = bw(),
				},
			},
			) {
				if hovered() {
					link_hover = url
				}
				nendo.text(
					tr("Open in client"),
					{
						font = FONT_BODY,
						size = git_card || highlight ? 12 : 11,
						color = git_card || highlight ? ACCENT : TEXT_DIM,
					},
				)
				if git_card || highlight {
					nendo.text("\uf08e", {font = FONT_ICON, size = 11, color = ACCENT})
				}
			}
		}
	}
}

@(private)
NEV_PRODUCT_KIND :: 30402

// Where a card's "Open in client" goes: patches to the ngit client,
// everything else to the event client template. Empty hides the button.
@(private = "file")
nev_open_url :: proc(kind: i64, token: string) -> string {
	if g_ui == nil {return ""}
	_, ref := nostr_at(token, 0)
	if kind == NEV_PATCH_KIND {
		return strings.concatenate(
			{GIT_CLIENT_URLS[g_ui.prefs.git_client], ref.token},
			context.temp_allocator,
		)
	}
	if !strings.contains(g_ui.prefs.event_client, "{id}") {return ""}
	url, _ := strings.replace_all(
		g_ui.prefs.event_client,
		"{id}",
		ref.token,
		context.temp_allocator,
	)
	return url
}

@(private = "file")
NEV_HIGHLIGHT_KIND :: 9802

@(private = "file")
Nev_Source :: struct {
	text, url: string,
}

@(private = "file")
Nev_Attribution :: struct {
	pubkey, role: string,
}

@(private = "file")
Nev_Highlight :: struct {
	comment, surrounding: string,
	fonts:                string, // cached literal quotation font map
	sources:              [dynamic]Nev_Source,
	authors:              [dynamic]Nev_Attribution,
}

// Convert NIP-84 event/address sources without fetching or nesting another card.
@(private = "file")
nev_highlight_ref :: proc(name, value: string) -> string {
	digest: [32]u8
	if name == "e" {
		bytes, valid := hex.decode_into_buffer(transmute([]u8)value, digest[:])
		if !valid || len(bytes) != len(digest) {return ""}
		return bech32_encode("note", digest[:])
	}
	return coordinate_naddr(value)
}

// An owned naddr for a "<kind>:<author hex>:<d tag>" coordinate, "" when
// the coordinate is malformed.
@(private)
coordinate_naddr :: proc(value: string) -> string {
	digest: [32]u8
	first := strings.index(value, ":")
	if first < 0 {return ""}
	second := strings.index(value[first + 1:], ":")
	if second < 0 {return ""}
	second += first + 1
	kind, valid := strconv.parse_u64(value[:first])
	if !valid || kind > u64(max(u32)) {return ""}
	bytes, decoded := hex.decode_into_buffer(transmute([]u8)value[first + 1:second], digest[:])
	identifier := value[second + 1:]
	if !decoded || len(bytes) != len(digest) || len(identifier) > 255 {return ""}
	data: [297]u8
	data[0], data[1] = 0, u8(len(identifier))
	copy(data[2:], transmute([]u8)identifier)
	at := 2 + len(identifier)
	data[at], data[at + 1] = 2, 32
	copy(data[at + 2:], digest[:])
	at += 34
	data[at], data[at + 1] = 3, 4
	for i in 0 ..< 4 {data[at + 2 + i] = u8(kind >> (24 - u32(i) * 8))}
	token := bech32_encode("naddr", data[:at + 6])
	_, ref := nostr_at(token, 0)
	if ref.kind == .Address {return token}
	delete(token)
	return ""
}

@(private = "file")
nev_highlight_parse :: proc(ev: json.Object) -> (h: Nev_Highlight) {
	tags, _ := ev["tags"].(json.Array)
	comment_seen, context_seen := false, false
	// Explicit source URLs lead; comment mentions must never become attribution.
	for pass in 0 ..< 2 {
		for tag in tags {
			values, ok := tag.(json.Array)
			if !ok || len(values) < 2 {continue}
			name, _ := values[0].(json.String)
			value, is_string := values[1].(json.String)
			if !is_string {continue}
			role: json.String
			if len(values) > 2 {role, _ = values[len(values) - 1].(json.String)}
			explicit := name == "r" && role == "source"
			if explicit != (pass == 0) {continue}
			text := string(value)
			source: Nev_Source
			switch name {
			case "comment":
				if !comment_seen {h.comment = strings.clone(text); comment_seen = true}
			case "context":
				if !context_seen {h.surrounding = strings.clone(text); context_seen = true}
			case "p":
				if role == "mention" {continue}
				digest: [32]u8
				bytes, valid := hex.decode_into_buffer(transmute([]u8)text, digest[:])
				if !valid || len(bytes) != len(digest) {continue}
				// A three-field p-tag ends in its relay hint, not a role.
				author_role := len(values) >= 4 ? string(role) : "author"
				if author_role == "" {author_role = "author"}
				if author_role != "editor" && author_role != "author" {continue}
				append(
					&h.authors,
					Nev_Attribution{strings.clone(text), strings.clone(author_role)},
				)
			case "r", "i":
				if role == "mention" || len(text) == 0 {continue}
				source.text = text
				url := text
				if name == "i" {
					url = ""
					if len(values) > 2 {hint, _ := values[2].(json.String); url = string(hint)}
				}
				if end, _, valid := url_at(url, 0); valid && end == len(url) {source.url = url}
			case "a", "e":
				if role == "mention" {continue}
				source.text = nev_highlight_ref(string(name), text)
				if len(source.text) > 0 {append(&h.sources, source)}
				continue
			}
			if len(source.text) > 0 {
				append(
					&h.sources,
					Nev_Source{strings.clone(source.text), strings.clone(source.url)},
				)
			}
		}
	}
	return
}

@(private = "file")
nev_highlight_card :: proc(id: u32, key: string, card: Nev_Card, width: f32) {
	h := card.highlight
	// Both panels expand together; one measured height cannot animate both.
	state := card.excerpt
	state.changed = {}
	base := 0x24000000 + id * 64
	if nendo.box(nendo.id("NevHighlightByline", id))(
	{width = nendo.fixed(width), gap = 10, align = {y = .Center}},
	) {
		name := mention_label(card.pubkey)
		avatar(
			"NevHighlightAvatar",
			id,
			card.pubkey,
			name,
			32,
			url_pic(profile_info(g_client, card.pubkey).pic_url),
		)
		if nendo.box(nendo.id("NevHighlightBylineText", id))(
		{width = nendo.fixed(max(width - 42, 1)), direction = .Column, gap = 4},
		) {
			nendo.text(
				text_ellipsis(name, max(width - 42, 1), FONT_TITLE, 13),
				{font = FONT_TITLE, size = 13, color = TEXT, wrap = .None},
			)
			if len(card.stamp) > 0 {
				nendo.text(
					text_ellipsis(card.stamp, max(width - 42, 1), FONT_BODY, 10),
					{font = FONT_BODY, size = 10, color = TEXT_LO, wrap = .None},
				)
			}
		}
	}
	more := state.expanded
	if len(h.comment) > 0 {
		if nendo.box(nendo.id("NevHighlightComment", id))(
		{width = nendo.fixed(width), direction = .Column},
		) {more = excerpt_body(base + 10, h.comment, nil, state, width, TEXT, .Embed)}
	}
	if nendo.box(nendo.id("NevHighlightQuote", id))(
	{
		width = nendo.fixed(width),
		direction = .Column,
		padding = {left = 18, right = 16, top = 18, bottom = 16},
		gap = 12,
		color = fade(ACCENT, 0.045),
		radius = rr(10),
		border = {color = fade(ACCENT, 0.65), width = {left = max(BORDER_W, 2)}},
	},
	) {
		quote_w := max(width - 34, 1)
		nendo.text("\uf10d", {font = FONT_ICON, size = 26, color = fade(ACCENT, 0.55)})
		if len(card.content) == 0 {
			body_text(base + 2, tr("Media highlight"), 18, TEXT_DIM, wrap_w = quote_w)
		}
		// Context keeps its original order, but never shares the quote's type scale.
		passages := [3]string{"", card.content, h.surrounding}
		if at := strings.index(h.surrounding, card.content); len(card.content) > 0 && at >= 0 {
			passages[0] = strings.trim_space(h.surrounding[:at])
			passages[2] = strings.trim_space(h.surrounding[at + len(card.content):])
		}
		for passage, index in passages {
			if len(passage) == 0 {continue}
			selected := index == 1
			size := u16(selected ? (width < 260 ? 19 : 22) : 12)
			limit :=
				state.expanded || message_line_limit() == max(int) ? max(int) : (selected ? message_line_limit() : 2)
			text := passage
			if index == 0 && limit < max(int) {
				lines := wrapped_lines(passage, quote_w, size, .Plain)
				if len(lines) >
				   limit {text = passage[lines[len(lines) - limit].start:]; more = true}
			}
			panel :=
				selected ? nendo.id("ExcerptBody", base + 5) : nendo.id("NevHighlightContext", id * 4 + u32(index))
			if nendo.box(panel)(
			{width = nendo.fixed(quote_w), direction = .Column, gap = selected ? 5 : 2},
			) {
				literal := [1]Inline_Link{{start = 0, end = len(text)}}
				more =
					body_text(
						base + 5 + u32(index),
						text,
						size,
						selected ? TEXT : TEXT_DIM,
						wrap_w = quote_w,
						max_lines = limit,
						fonts = selected ? h.fonts : "",
						links = literal[:],
					) >
						limit ||
					more
			}
		}
		for author, index in h.authors {
			if nendo.box(nendo.id("NevHighlightAuthor", id * 64 + u32(index)))(
			{
				width = nendo.fixed(quote_w),
				padding = {top = 12},
				gap = 8,
				align = {y = .Center},
				border = {color = fade(ACCENT, 0.12), width = {top = BORDER_W}},
			},
			) {
				name := mention_label(author.pubkey)
				avatar(
					"NevHighlightAuthorAvatar",
					id * 64 + u32(index),
					author.pubkey,
					name,
					20,
					url_pic(profile_info(g_client, author.pubkey).pic_url),
				)
				label := author.role == "editor" ? tr("Editor: %s") : tr("Author: %s")
				nendo.text(
					text_ellipsis(fmt.tprintf(label, name), max(quote_w - 28, 1), FONT_BODY, 11),
					{font = FONT_BODY, size = 11, color = TEXT_DIM, wrap = .None},
				)
			}
		}
	}
	if more && message_line_limit() < max(int) {
		if nendo.box(nendo.id("NevMore", id))(
		{
			padding = {left = 10, right = 10, top = 6, bottom = 6},
			gap = 6,
			align = {y = .Center},
			color = hovered() ? HOVER : fade(ACCENT, 0.06),
			radius = rr(6),
		},
		) {
			if hovered() {nev_more_hover, nev_more_id = key, base + 5}
			nendo.text(
				card.excerpt.expanded ? tr("Show less") : tr("Read more"),
				{font = FONT_BODY, size = 12, color = ACCENT},
			)
			nendo.text(
				card.excerpt.expanded ? "\uf106" : "\uf107",
				{font = FONT_ICON, size = 12, color = ACCENT},
			)
		}
	}
	for source, index in h.sources {
		url := source.url
		_, ref := nostr_at(source.text, 0)
		if (ref.kind == .Event || ref.kind == .Address) && g_ui != nil {
			if strings.contains(g_ui.prefs.event_client, "{id}") {
				url, _ = strings.replace_all(
					g_ui.prefs.event_client,
					"{id}",
					ref.token,
					context.temp_allocator,
				)
			}
		}
		title, detail := source.text, tr("Source")
		if ref.kind == .Event || ref.kind == .Address {
			title = len(ref.identifier) > 0 ? ref.identifier : tr("NOSTR EVENT")
			detail = len(url) > 0 ? url_host(url) : ref.token
		} else if end, _, valid := url_at(source.text, 0); valid && end == len(source.text) {
			title = url_host(source.text)
			start := strings.index(source.text, "://") + 3 + len(title)
			path := strings.trim_left(source.text[start:], "/")
			if cut := strings.index_any(path, "?#"); cut >= 0 {path = path[:cut]}
			if len(path) > 0 {detail = path}
		} else if len(url) > 0 {detail = url_host(url)}
		if nendo.box(nendo.id("NevHighlightSource", id * 64 + u32(index)))(
		{
			width = nendo.fixed(width),
			padding = nendo.pad(12),
			gap = 10,
			align = {y = .Center},
			color = hovered() && len(url) > 0 ? HOVER : CARD,
			radius = rr(9),
			border = {color = CARD_BORDER, width = bw()},
		},
		) {
			if hovered() && len(url) > 0 {link_hover = url}
			if nendo.box(nendo.id("NevHighlightSourceIcon", id * 64 + u32(index)))(
			{
				width = nendo.fixed(28),
				height = nendo.fixed(28),
				align = {x = .Center, y = .Center},
				color = fade(ACCENT, 0.09),
				radius = rr(7),
			},
			) {nendo.text(ref.kind == .Event || ref.kind == .Address ? "\uf02d" : "\uf0c1", {font = FONT_ICON, size = 12, color = ACCENT})}
			if nendo.box(nendo.id("NevHighlightSourceText", id * 64 + u32(index)))(
			{width = nendo.fixed(max(width - 84, 1)), direction = .Column, gap = 4},
			) {
				nendo.text(
					text_ellipsis(title, max(width - 84, 1), FONT_TITLE, 12),
					{font = FONT_TITLE, size = 12, color = TEXT, wrap = .None},
				)
				nendo.text(
					text_ellipsis(detail, max(width - 84, 1), FONT_BODY, 10),
					{font = FONT_BODY, size = 10, color = TEXT_LO, wrap = .None},
				)
			}
			if nendo.box(nendo.id("NevHighlightSourceArrow", id * 64 + u32(index)))(
			{width = nendo.fixed(12), align = {x = .Center}},
			) {
				if len(url) >
				   0 {nendo.text("\uf08e", {font = FONT_ICON, size = 11, color = TEXT_DIM})}
			}
		}
	}
}

@(private)
Nev_Product :: struct {
	title, summary, image, price, availability, stock, location: string,
}

// Clone and free share this fixed-size list of owned strings.
@(private = "file")
nev_product_strings :: proc(product: ^Nev_Product) -> [7]^string {
	return {
		&product.title,
		&product.summary,
		&product.image,
		&product.price,
		&product.availability,
		&product.stock,
		&product.location,
	}
}

@(private = "file")
nev_product_clone :: proc(product: ^Nev_Product) {
	for field in nev_product_strings(product) {field^ = strings.clone(field^)}
}

@(private = "file")
nev_product_free :: proc(product: ^Nev_Product) {
	for field in nev_product_strings(product) {delete(field^); field^ = ""}
}

@(private)
nev_more_hover: string
@(private)
nev_more_id: u32
@(private)
nev_retry_hover: string
@(private)
nev_hint_hover: string
@(private)
nev_data_hover: string

// Read preview metadata once, while the event JSON is already parsed.
@(private)
nev_product_parse :: proc(ev: json.Object) -> (product: Nev_Product) {
	tags, _ := ev["tags"].(json.Array)
	status, visibility := "", ""
	image_order := max(i64)
	for tag, index in tags {
		values, ok := tag.(json.Array)
		if !ok || len(values) < 2 {continue}
		name, _ := values[0].(json.String)
		value, is_string := values[1].(json.String)
		if !is_string {continue}
		text := string(value)
		switch name {
		case "title":
			product.title = text
		case "summary":
			product.summary = text
		case "location":
			product.location = text
		case "status":
			status = text
		case "visibility":
			visibility = text
		case "stock":
			if _, valid := strconv.parse_u64(text); valid {product.stock = text}
		case "image":
			end, _, valid := url_at(text, 0)
			if !valid || end != len(text) {continue}
			order := i64(index)
			if len(values) > 3 {
				if raw, ok := values[3].(json.String); ok {
					if n, valid := strconv.parse_i64(string(raw)); valid {order = n}
				}
			}
			if order < image_order {product.image, image_order = text, order}
		case "price":
			if len(values) < 3 {continue}
			currency, ok := values[2].(json.String)
			if !ok || len(text) == 0 || len(currency) == 0 {continue}
			product.price = fmt.tprintf("%s %s", text, currency)
			if len(values) > 3 {
				if frequency, ok := values[3].(json.String); ok && len(frequency) > 0 {
					product.price = fmt.tprintf("%s / %s", product.price, frequency)
				}
			}
		}
	}
	switch {
	case visibility == "hidden":
		product.availability = N_("Hidden")
	case status == "sold":
		product.availability = N_("Sold")
	case product.stock == "0":
		product.availability = N_("Out of stock")
	case visibility == "pre-order":
		product.availability = N_("Pre-order")
	case visibility == "on-sale" || status == "active":
		product.availability = N_("On sale")
	}
	nev_product_clone(&product)
	return
}

@(private)
nev_product_card :: proc(id: u32, key: string, card: Nev_Card, width: f32) {
	p := card.product
	nev_card_image(id, p.image, width)
	base := 0x20000000 + id * 64
	if len(p.title) > 0 {
		fonts := make([]u8, len(p.title), context.temp_allocator)
		for &font in fonts {font = u8(FONT_TITLE)}
		body_text(base, p.title, 17, TEXT, wrap_w = width, max_lines = 2, fonts = string(fonts))
	}
	if len(p.price) > 0 {body_text(base + 1, p.price, 16, ACCENT, wrap_w = width, max_lines = 2)}
	if len(p.availability) >
	   0 {body_text(base + 2, tr(p.availability), 12, TEXT_DIM, wrap_w = width)}
	if len(p.stock) >
	   0 {body_text(base + 3, fmt.tprintf(tr("Stock: %s"), p.stock), 12, TEXT_LO, wrap_w = width)}
	if len(p.location) >
	   0 {body_text(base + 4, p.location, 12, TEXT_LO, wrap_w = width, max_lines = 2)}
	nev_card_excerpt(id, key, card, width, p.summary)
}

@(private)
nev_card_image :: proc(id: u32, url: string, width: f32) {
	if len(url) == 0 {return}
	if tex := nev_img(url); tex != nil && tex.width > 0 && tex.height > 0 {
		scale := min(width / f32(tex.width), 200 / f32(tex.height))
		if nendo.box(nendo.id("NevImage", id))(
		{
			width = nendo.fixed(f32(tex.width) * scale),
			height = nendo.fixed(f32(tex.height) * scale),
			image = tex,
			radius = rr(6),
		},
		) {}
	}
}

@(private = "file")
nev_card_excerpt :: proc(id: u32, key: string, card: Nev_Card, width: f32, summary: string = "") {
	description := len(summary) > 0 ? summary : card.content
	base := 0x20000000 + id * 64
	full :=
		message_line_limit() == max(int) ||
		card.excerpt.expanded ||
		card.excerpt.changed != {} &&
			motion_on() &&
			time.tick_since(card.excerpt.changed) < EXCERPT_DURATION
	blocks := card.blocks[:]
	if len(summary) > 0 {
		blocks = nil
		if full && card.kind == NEV_PRODUCT_KIND {
			description, blocks = card.content, card.blocks[:]
		}
	}
	if full && len(card.geocache.mission) > 0 {
		with_mission := make([]Md_Block_Ui, max(len(blocks), 1) + 1, context.temp_allocator)
		copy(with_mission, blocks)
		if len(blocks) == 0 {with_mission[0] = {
				kind = .Para,
				text = description,
			}}
		with_mission[len(with_mission) - 1] = {
			kind = .Para,
			text = card.geocache.mission,
		}
		blocks = with_mission
	}
	more := excerpt_body(base + 5, description, blocks, card.excerpt, width, TEXT_DIM, .Embed)
	if message_line_limit() < max(int) &&
	   (more || len(summary) > 0 && summary != card.content || len(card.geocache.mission) > 0) {
		if nendo.box(nendo.id("NevMore", id))(
		{padding = {top = 4, bottom = 4}, color = hovered() ? HOVER : {}},
		) {
			if hovered() {nev_more_hover, nev_more_id = key, base + 5}
			nendo.text(
				card.excerpt.expanded ? tr("Show less") : tr("Read more"),
				{font = FONT_BODY, size = 12, color = ACCENT},
			)
		}
	}
}

@(private)
NEV_GEOCACHE_KIND :: 37516

@(private)
Nev_Geocache :: struct {
	name, image, hint, size, mission, geohash: string,
	difficulty, terrain:                       int,
	lat, lon:                                  f64,
}

// Only string metadata owns storage; numeric fields remain unchanged.
@(private = "file")
nev_geocache_strings :: proc(cache: ^Nev_Geocache) -> [6]^string {
	return {&cache.name, &cache.image, &cache.hint, &cache.size, &cache.mission, &cache.geohash}
}

@(private = "file")
nev_geocache_clone :: proc(cache: ^Nev_Geocache) {
	for field in nev_geocache_strings(cache) {field^ = strings.clone(field^)}
}

@(private = "file")
nev_geocache_free :: proc(cache: ^Nev_Geocache) {
	for field in nev_geocache_strings(cache) {delete(field^); field^ = ""}
}

// Geohash alternates longitude and latitude bisections, most significant bit first.
@(private)
geohash_coords :: proc(value: string) -> (lat, lon: f64, valid: bool) {
	if len(value) < 3 || len(value) > 9 {return}
	lo, hi := [2]f64{-180, -90}, [2]f64{180, 90}
	axis := 0
	for c in value {
		n := strings.index_rune("0123456789bcdefghjkmnpqrstuvwxyz", c)
		if n < 0 {return}
		for bit := 4; bit >= 0; bit -= 1 {
			mid := (lo[axis] + hi[axis]) / 2
			if n & (1 << uint(bit)) != 0 {lo[axis] = mid} else {hi[axis] = mid}
			axis = 1 - axis
		}
	}
	return (lo[1] + hi[1]) / 2, (lo[0] + hi[0]) / 2, true
}

@(private)
nev_geocache_parse :: proc(ev: json.Object) -> (cache: Nev_Geocache) {
	tags, _ := ev["tags"].(json.Array)
	for tag in tags {
		values, ok := tag.(json.Array)
		if !ok || len(values) < 2 {continue}
		name, _ := values[0].(json.String)
		value, is_string := values[1].(json.String)
		if !is_string {continue}
		text := string(value)
		switch name {
		case "name":
			if len(cache.name) == 0 {cache.name = text}
		case "hint":
			if len(cache.hint) == 0 {cache.hint = text}
		case "mission":
			if len(cache.mission) == 0 {cache.mission = text}
		case "S":
			switch text {
			case "micro":
				cache.size = N_("Micro")
			case "small":
				cache.size = N_("Small")
			case "regular":
				cache.size = N_("Regular")
			case "large":
				cache.size = N_("Large")
			case "other":
				cache.size = N_("Other")
			}
		case "D", "T":
			n, valid := strconv.parse_int(text)
			if !valid || n < 1 || n > 5 {continue}
			if name == "D" {cache.difficulty = n} else {cache.terrain = n}
		case "image":
			end, _, valid := url_at(text, 0)
			if valid && end == len(text) && len(cache.image) == 0 {cache.image = text}
		case "g":
			lat, lon, valid := geohash_coords(text)
			if valid &&
			   len(text) >
				   len(cache.geohash) {cache.geohash, cache.lat, cache.lon = text, lat, lon}
		}
	}
	nev_geocache_clone(&cache)
	return
}

@(private = "file")
nev_geocache_card :: proc(id: u32, key: string, card: Nev_Card, width: f32) {
	c := card.geocache
	base := 0x28000000 + id * 64
	fonts := make([]u8, len(c.name), context.temp_allocator)
	for &font in fonts {font = u8(FONT_TITLE)}
	body_text(base, c.name, 17, TEXT, wrap_w = width, max_lines = 2, fonts = string(fonts))
	nev_card_image(id, c.image, width)
	if c.difficulty >
	   0 {body_text(base + 1, fmt.tprintf(tr("Difficulty: %d/5"), c.difficulty), 12, TEXT_DIM, wrap_w = width)}
	if c.terrain >
	   0 {body_text(base + 2, fmt.tprintf(tr("Terrain: %d/5"), c.terrain), 12, TEXT_DIM, wrap_w = width)}
	if len(c.size) >
	   0 {body_text(base + 3, fmt.tprintf(tr("Size: %s"), tr(c.size)), 12, TEXT_DIM, wrap_w = width)}
	nev_card_excerpt(id, key, card, width)
	if len(c.mission) >
	   0 {body_text(base + 4, c.mission, BODY_FS, TEXT_DIM, wrap_w = width, max_lines = 3)}
	if len(c.hint) > 0 {
		if nendo.box(nendo.id("NevHint", id))(
		{padding = {top = 4, bottom = 4}, color = hovered() ? HOVER : {}},
		) {
			if hovered() {nev_hint_hover = key}
			nendo.text(tr("Show hint"), {font = FONT_BODY, size = 12, color = ACCENT})
		}
	}
	if len(c.geohash) == 0 {return}
	// The geohash's precision picks the zoom: a coarse hash only says the area.
	zoom := min(15, len(c.geohash) * 2 + 2)
	view_key := geo_card_key(c.geohash)
	geo_map(id, view_key, {c.lat, c.lon}, zoom, width, min(width, 256))
	open_url, open_label := geo_open(view_key, {c.lat, c.lon}, zoom)
	if nendo.box(nendo.id("NevMapOpen", id))(
	{width = nendo.fixed(width), padding = {top = 4, bottom = 4}},
	) {
		if hovered() {link_hover = open_url}
		nendo.text(open_label, {font = FONT_BODY, size = 12, color = ACCENT})
	}
}
