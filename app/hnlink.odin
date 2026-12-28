package main

import "core:encoding/entity"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

import "nendo"

@(private)
Hn_Card :: struct {
	title, author: string,
	refetch_at:    i64,
}

@(private)
HN_TTL :: 6 * 60 * 60
@(private)
HN_FAIL_TTL :: 5 * 60

@(private)
hn_cards: map[string]Hn_Card
@(private = "file")
hn_mutex: sync.Mutex
@(private = "file")
hn_fresh: [dynamic]Hn_Fresh
@(private = "file")
Hn_Fresh :: struct {
	key:   string,
	card:  Hn_Card,
	known: bool,
}

// Only numeric IDs from the exact HN item endpoint reach the fixed API host.
@(private)
hn_ref :: proc(url: string) -> string {
	path := strings.trim_prefix(url, strings.has_prefix(url, "https://") ? "https://" : "http://")
	prefix :: "news.ycombinator.com/item?"
	if path == url || !strings.has_prefix(path, prefix) {return ""}
	query := path[len(prefix):]
	if cut := strings.index_byte(query, '#'); cut >= 0 {query = query[:cut]}
	num := ""
	for part in strings.split_iterator(&query, "&") {
		if !strings.has_prefix(part, "id=") {continue}
		if num != "" {return ""}
		num = part[3:]
		if len(num) == 0 || len(num) > 19 {return ""}
		for c in num {
			if c < '0' || c > '9' {return ""}
		}
	}
	return strings.trim_left(num, "0")
}

@(private)
hn_parse :: proc(body: []u8) -> (card: Hn_Card) {
	val, err := json.parse(body)
	if err != nil {return}
	defer json.destroy_value(val)
	root, ok := val.(json.Object)
	if !ok {return}
	deleted, _ := root["deleted"].(json.Boolean)
	dead, _ := root["dead"].(json.Boolean)
	title, _ := root["title"].(json.String)
	if deleted || dead || title == "" {return}
	decoded, allocated, decode_err := entity.unescape_html(title)
	if decode_err != nil {return}
	card.title = allocated ? decoded : strings.clone(decoded)
	author, _ := root["by"].(json.String)
	card.author = strings.clone(author)
	return
}

@(private = "file")
hn_worker :: proc(key: string) {
	context.allocator = reload_allocator()
	defer frame_wake()
	url := fmt.aprintf("https://hacker-news.firebaseio.com/v0/item/%s.json", key)
	defer delete(url)
	out := http_get(url, 1 << 20, 10)
	defer delete(out)
	card := hn_parse(out)
	card.refetch_at =
		time.time_to_unix(time.now()) + (card.title != "" ? i64(HN_TTL) : HN_FAIL_TTL)
	sync.lock(&hn_mutex)
	append(&hn_fresh, Hn_Fresh{key, card, out != nil})
	sync.unlock(&hn_mutex)
}

@(private)
drain_hn :: proc() {
	sync.lock(&hn_mutex)
	defer sync.unlock(&hn_mutex)
	for fresh in hn_fresh {
		card := &hn_cards[fresh.key]
		if fresh.known {
			delete(card.title)
			delete(card.author)
			card^ = fresh.card
		} else {
			card.refetch_at = fresh.card.refetch_at
		}
	}
	clear(&hn_fresh)
}

@(private)
hn_fetch :: proc(key: string) -> Hn_Card {
	owned, card, inserted, _ := map_entry(&hn_cards, key)
	if inserted {owned^ = strings.clone(key)}
	if card.refetch_at <= time.time_to_unix(time.now()) {
		card.refetch_at = max(i64)
		append(&send_threads, thread.create_and_start_with_poly_data(owned^, hn_worker))
	}
	return card^
}

@(private)
hn_card :: proc(id: u32, key, url: string) {
	card := hn_fetch(key)
	if nendo.box(nendo.id("HnCard", id))(
	{
		width = nendo.fixed(att_w(360)),
		direction = .Column,
		padding = nendo.pad(14),
		gap = 12,
		color = PLATE,
		radius = rr(12),
		border = {color = hovered() ? fade(ACCENT, 0.5) : CARD_BORDER, width = bw()},
	},
	) {
		if hovered() {link_hover = url}
		nendo.text("HACKER NEWS", {font = FONT_BODY, size = 9, color = TEXT_DIM, spacing = 1})
		title := card.title != "" ? card.title : fmt.tprintf("Hacker News #%s", key)
		nendo.text(title, {font = FONT_TITLE, size = 15, color = TEXT})
		if card.author != "" {
			nendo.text(
				fmt.tprintf("@%s", card.author),
				{font = FONT_BODY, size = 11, color = TEXT_DIM},
			)
		}
		nendo.text(external_link_action(), {font = FONT_BODY, size = 10, color = TEXT_DIM})
	}
}
