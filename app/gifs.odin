package main

import marmot "../marmot"
import "core:crypto/hash"
import "core:encoding/endian"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:slice"
import "core:strings"
import "core:thread"
import "core:time"
import "nendo"
import rl "sdlrl"

@(private)
GIF_BYTES_LIMIT :: 24 * 1024 * 1024
@(private)
GIF_PAGE_SIZE :: 24
@(private)
GIF_SEARCH_DELAY :: f64(0.3)
@(private = "file")
GIF_TILE_GAP :: u16(6)
@(private)
Gif_Item :: struct {
	title, url, thumb, sha: string,
	width, height:          int,
	failed:                 bool `json:"-"`,
}
@(private)
Gif_Action :: enum {
	Preview,
	Save,
}
@(private)
Gif_Op :: enum {
	Library,
	Search,
	Preview,
	Send,
	Save,
	Remove,
}
@(private)
Gif_Job :: struct {
	op:                  Gif_Op,
	worker:              ^thread.Thread,
	item:                Gif_Item,
	input, query, error: string,
	data, index:         []u8,
	items:               [dynamic]Gif_Item,
	view:                ^Video_View,
	image:               rl.Image,
	page:                int,
	more:                bool,
	action:              Gif_Action,
}

@(private)
gif_item_free :: proc(item: Gif_Item) {
	delete(item.title); delete(item.url); delete(item.thumb); delete(item.sha)
}

@(private)
gif_item_clone :: proc(item: Gif_Item) -> Gif_Item {
	return {
		strings.clone(item.title),
		strings.clone(item.url),
		strings.clone(item.thumb),
		strings.clone(item.sha),
		item.width,
		item.height,
		item.failed,
	}
}

@(private)
gif_asset_url :: proc(url: string) -> bool {
	scheme, host, _, _, _ := net.split_url(url, context.temp_allocator)
	return(
		scheme == "https" &&
		(host == "gifsnap.com" ||
				host == "media.gifsnap.com" ||
				host == "pub-9502c4126a384b90aa92ed45d7f6c379.r2.dev") \
	)
}

@(private)
gif_parse :: proc(bytes: []u8) -> (items: [dynamic]Gif_Item, more, ok: bool) {
	Response :: struct {
		data:       []struct {
			title, url, preview_url: string,
			width, height:           int,
		},
		pagination: struct {
			page:     int,
			has_next: bool,
		},
	}
	response: Response
	if json.unmarshal(bytes, &response, allocator = context.temp_allocator) != nil ||
	   response.pagination.page < 1 {return}
	for hit in response.data[:min(len(response.data), GIF_PAGE_SIZE)] {
		if !gif_asset_url(hit.url) || !gif_asset_url(hit.preview_url) {continue}
		append(
			&items,
			Gif_Item {
				title = strings.clone(hit.title),
				url = strings.clone(hit.url),
				thumb = strings.clone(hit.preview_url),
				width = hit.width,
				height = hit.height,
			},
		)
	}
	return items, response.pagination.has_next, true
}

// Reject oversized logical canvases before either image decoder sees the bytes.
@(private)
gif_valid :: proc(bytes: []u8) -> bool {
	if len(bytes) < 13 || len(bytes) > GIF_BYTES_LIMIT {return false}
	w, h: int
	if string(bytes[:6]) == "GIF87a" || string(bytes[:6]) == "GIF89a" {
		w, h = int(bytes[6]) | int(bytes[7]) << 8, int(bytes[8]) | int(bytes[9]) << 8
	} else {
		// Animated WebP stores its logical canvas in the extended header.
		if len(bytes) < 30 ||
		   string(bytes[:4]) != "RIFF" ||
		   string(bytes[8:16]) != "WEBPVP8X" {return false}
		size, _ := endian.get_u32(bytes[4:8], .Little)
		header_size, _ := endian.get_u32(bytes[16:20], .Little)
		if size != u32(len(bytes) - 8) || header_size != 10 {return false}
		w = 1 + (int(bytes[24]) | int(bytes[25]) << 8 | int(bytes[26]) << 16)
		h = 1 + (int(bytes[27]) | int(bytes[28]) << 8 | int(bytes[29]) << 16)
	}
	return w > 0 && h > 0 && w <= 4096 && h <= 4096 && w * h <= 4096 * 4096
}

@(private)
giphy_message_url :: proc(body: string, credit: ^string = nil) -> string {
	text := strings.trim_space(body)
	if !strings.has_prefix(text, "https://") {return ""}
	end, url, ok := url_at(text, 0)
	if !ok || end == len(text) || text[end] > ' ' {return ""}
	source := strings.trim_space(text[end:])
	if source != "via GIPHY" {
		prefix :: "via GIPHY · "
		if !strings.has_prefix(source, prefix) ||
		   len(strings.trim_space(source[len(prefix):])) == 0 ||
		   strings.index_any(source, "\r\n") >= 0 {return ""}
	}
	host := url_host(url)
	if host != "media.giphy.com" {
		if !strings.has_prefix(host, "media") ||
		   !strings.has_suffix(host, ".giphy.com") {return ""}
		number := host[len("media"):len(host) - len(".giphy.com")]
		if len(number) == 0 {return ""}
		for digit in number {
			if digit < '0' || digit > '9' {return ""}
		}
	}
	path := url[len("https://") + len(host):]
	if cut := strings.index_any(path, "?#"); cut >= 0 {path = path[:cut]}
	if !strings.has_prefix(path, "/media/") || !strings.has_suffix(path, ".gif") {return ""}
	if credit != nil {credit^ = source}
	return url
}

@(private)
giphy_load_id :: proc(message, group, url: string) -> nendo.Id {
	return nendo.id("MsgGiphyLoad", nendo.id(url, message_seed(message, group)).id)
}

@(private = "file")
giphy_ready :: proc(view: ^Video_View) -> bool {
	return view != nil && !view.failed && view.w > 0 && view.h > 0
}

@(private)
giphy_load :: proc(url: string, source: External_Gif) {
	key := Media_Key{url, .Loop}
	if media_inflight[key] {return}
	if view, seen := video_views[key]; seen {
		if source != .Manual || giphy_ready(view) {return}
		old, _ := delete_key(&video_views, key)
		delete(old.key)
		if view != nil {video_view_free(view)}
	}
	job := new(Media_Job)
	job^ = {
		key          = strings.clone(url),
		kind         = .Loop,
		external_gif = source,
		queued_at    = time.tick_now(),
	}
	media_inflight[Media_Key{job.key, .Loop}] = true
	append(&media_jobs, job)
}

@(private)
giphy_message :: proc(index: u32, load_id: nendo.Id, url, credit: string) -> bool {
	if g_ui == nil {return false}
	key := Media_Key{url, .Loop}
	view, seen := video_views[key]
	if !giphy_ready(view) {
		pending := media_inflight[key]
		if !seen && !pending && g_ui.prefs.auto_load_gifs {
			giphy_load(url, .Automatic)
			pending = true
		}
		if pending {
			if nendo.box(nendo.id("MsgGiphyPending", index))({direction = .Column, gap = 4}) {
				nendo.text(
					tr("Loading GIF from GIPHY…"),
					{font = FONT_BODY, size = 12, color = TEXT_DIM},
				)
				busy_bar("MsgGiphyProgress", min(180, att_w()), index)
			}
		} else {
			focused := g_ui.timeline_focus.id.id == load_id.id
			target := tap_size() ? tap_min() : 0
			if nendo.box(load_id)(
			{
				width = nendo.fit(min = target),
				height = nendo.fit(min = target),
				padding = nendo.pad(8),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : PLATE,
				radius = rr(7),
				border = focused ? kb_ring(ACCENT) : {color = FIELD_BORDER, width = bw()},
			},
			) {
				label := seen ? tr("Retry GIF load") : tr("Load GIF")
				nendo.text(label, {font = FONT_BODY, size = 12, color = TEXT})
				if hovered() || focused {tooltip(tr("Load this GIF from GIPHY"), .Above)}
			}
		}
		return false
	}
	size := media_fit(media_size({view = view}), {att_w(ALBUM_MAX.x), ALBUM_MAX.y})
	if nendo.box(nendo.id("MsgGiphy", index))(
	{
		width = nendo.fixed(size.x),
		height = nendo.fixed(size.y),
		custom = image_crop(&view.tex),
		radius = rr(8),
	},
	) {
		if hovered() {video_hover = view}
	}
	if nendo.box(nendo.id("MsgGiphySource", index))({}) {
		nendo.text(credit, {font = FONT_BODY, size = 11, color = TEXT_LO})
		if hovered() {link_hover = url}
	}
	return true
}

@(private)
gif_path :: proc(sha: string) -> string {
	assert(sticker_hex(sha))
	return fmt.tprintf("%s/gifs/%s.bin", data_home, sha)
}

@(private)
gif_read :: proc(sha: string) -> []u8 {
	if !sticker_hex(sha) {return nil}
	sealed, err := os.read_entire_file(gif_path(sha), context.temp_allocator)
	if err != nil {return nil}
	data, ok := vault_open_blob(sealed)
	if !ok {return nil}
	actual := string(
		hex.encode(hash.hash_bytes(.SHA256, data, context.temp_allocator), context.temp_allocator),
	)
	if actual != sha || !gif_valid(data) {delete(data); return nil}
	return data
}

@(private)
gif_start :: proc(ui: ^Ui_State, op: Gif_Op) -> ^Gif_Job {
	assert(ui.gif_job == nil)
	job := new(Gif_Job)
	job.op = op
	ui.gif_job, ui.gif_error = job, ""
	// Start on the next drain, after the caller fills the immutable inputs.
	return job
}

@(private)
gif_open :: proc(ui: ^Ui_State) {
	ui.gif_focus = -1
	ui.gif_hover = -1
	if ui.gif_job == nil && !ui.gif_loaded {gif_start(ui, .Library)}
	if ui.gif_job == nil && !ui.gif_saved && len(ui.gif_hits) == 0 {gif_search(ui)}
}

@(private)
gif_search :: proc(ui: ^Ui_State, page := 1) {
	// Every GifSnap request starts here; nothing leaves before the disclosure is accepted.
	if ui.gif_job != nil || !ui.prefs.gif_consent {return}
	query := strings.trim_space(string(ui.picker_filter[:]))
	if len(query) > 512 {ui.gif_due = 0; ui.gif_error = N_("Use a shorter search."); return}
	job := gif_start(ui, .Search)
	ui.gif_due = 0
	delete(ui.gif_filter); ui.gif_filter = strings.clone(string(ui.picker_filter[:]))
	job.query = strings.clone(query)
	job.page = max(1, page)
	job.input = fmt.aprintf(
		"https://gifsnap.com/api/v1/gifs/%s?q=%s&limit=%d&page=%d",
		query == "" ? "trending" : "search",
		net.percent_encode(query, context.temp_allocator),
		GIF_PAGE_SIZE,
		job.page,
	)
	if page == 1 {
		for item in ui.gif_hits {gif_item_free(item)}
		clear(&ui.gif_hits)
		ui.gif_focus = -1
		ui.gif_hover = -1
		ui.gif_page = 0
	}
	ui.gif_more = false
}

@(private)
gif_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	job := (^Gif_Job)(t.data)
	index_path := fmt.tprintf("%s/gifs/library.bin", data_home)
	switch job.op {
	case .Search:
		buffer := make([]u8, 2 * 1024 * 1024, context.temp_allocator)
		n := wn_https_get(
			strings.clone_to_cstring(job.input, context.temp_allocator),
			raw_data(buffer),
			uint(len(buffer)),
			30_000,
		)
		ok: bool
		if n > 0 {job.items, job.more, ok = gif_parse(buffer[:n])}
		if !ok {job.error = N_("Couldn't search GIFs. Please try again.")}
	case .Library:
		sealed, err := os.read_entire_file(index_path, context.temp_allocator)
		if err == .Not_Exist {return}
		job.error = N_("Couldn't load your GIFs. Please try again.")
		if err != nil {return}
		plain, ok := vault_open_blob(sealed, context.temp_allocator)
		if !ok || json.unmarshal(plain, &job.items) != nil {return}
		job.error = ""
	case .Preview, .Send:
		job.error = N_("Couldn't load GIFs. Please try again.")
		if job.op == .Send && job.view != nil {
			// Join mpv's borrower off-thread before moving its downloaded bytes.
			video_view_stop(job.view)
			job.data, job.view.data = job.view.data, nil
		}
		if len(job.data) == 0 && job.item.sha != "" {
			job.data = gif_read(job.item.sha)
		} else if len(job.data) == 0 && gif_asset_url(job.item.url) {
			buffer := make([]u8, GIF_BYTES_LIMIT, context.temp_allocator)
			n := wn_https_get(
				strings.clone_to_cstring(job.item.url, context.temp_allocator),
				raw_data(buffer),
				uint(len(buffer)),
				HTTPS_TIMEOUT_MS,
			)
			if n > 0 {job.data = slice.clone(buffer[:n])}
		}
		if !gif_valid(job.data) {return}
		if job.op == .Send {
			// The still-image helper cannot decode animated WebP; a poster is optional.
			if string(job.data[:4]) != "RIFF" || job.data[20] & 2 == 0 {
				job.image = rl.LoadImageFromMemory("", raw_data(job.data), i32(len(job.data)))
			}
			job.error = ""
			return
		}
		job.view = video_view_make(job.data, .Loop, .Prepare)
		job.data = nil
		if job.view.failed {return}
		job.error = ""
	case .Save:
		if !media_write_sealed(gif_path(job.item.sha), job.data) ||
		   !media_write_sealed(index_path, job.index) {
			job.error = N_("Couldn't save the GIF. Please try again."); return
		}
	case .Remove:
		if !media_write_sealed(
			index_path,
			job.index,
		) {job.error = N_("Couldn't remove the GIF. Please try again."); return}
		if err := os.remove(gif_path(job.item.sha)); err != nil && err != .Not_Exist {
			job.error = N_("Couldn't remove the saved file. Please try again.")
		}
	}
}

@(private)
gif_job_free :: proc(job: ^Gif_Job) {
	if job.worker != nil {thread.join(job.worker); thread.destroy(job.worker)}
	gif_item_free(
		job.item,
	); delete(job.input); delete(job.query); delete(job.data); delete(job.index)
	for item in job.items {gif_item_free(item)}
	delete(job.items)
	if job.view != nil {video_view_free(job.view)}
	rl.UnloadImage(job.image)
	free(job)
}

@(private)
gif_hide :: proc(ui: ^Ui_State, failed: Gif_Item) {
	for &item in ui.gif_hits {if gif_same(item, failed) {item.failed = true}}
	for &item in ui.gif_library {if gif_same(item, failed) {item.failed = true}}
}

@(private)
gif_drain :: proc(ui: ^Ui_State) {
	reduce_motion := reduce_motion_enabled(&ui.prefs)
	if ui.gif_view != nil && ui.gif_view.failed {
		gif_hide(ui, ui.gif_selected)
		video_view_free(ui.gif_view); ui.gif_view = nil
	}
	if ui.gif_view != nil && (!ui.picker_open || !ui.gif_tab || reduce_motion) {
		video_view_free(ui.gif_view); ui.gif_view = nil
	}
	job := ui.gif_job
	if job == nil {
		if ui.gif_due > 0 &&
		   rl.GetTime() >= ui.gif_due &&
		   ui.picker_open &&
		   ui.gif_tab &&
		   !ui.gif_saved {gif_search(ui)}
		return
	}
	if job.worker == nil {
		job.worker = thread.create(
			gif_worker,
		); job.worker.data = job; thread.start(job.worker); return
	}
	if !thread.is_done(job.worker) {return}
	thread.join(job.worker)
	stale := job.op == .Search && job.query != strings.trim_space(string(ui.picker_filter[:]))
	if !stale {ui.gif_error = job.error}
	if job.op == .Preview && job.error != "" {
		gif_hide(ui, job.item)
		ui.gif_error = ""
	}
	if job.op == .Search && len(ui.gif_hits) > 0 {ui.gif_error = ""}
	if job.error == "" && !stale {
		// Send preparations belong to pending rows, not the picker.
		#partial switch job.op {
		case .Search:
			append(&ui.gif_hits, ..job.items[:])
			ui.gif_page, ui.gif_more = job.page, job.more && len(job.items) > 0
			clear(&job.items)
			if job.page == 1 && nendo.current_context() != nil {
				if scroll := nendo.scroll(nendo.id("GifGrid"));
				   scroll.found {scroll.position^ = {}}
			}
		case .Library:
			ui.gif_library, job.items = job.items, nil
			ui.gif_loaded = true
		case .Preview:
			if !ui.picker_open || !ui.gif_tab || (reduce_motion && job.action == .Preview) {break}
			if ui.gif_view != nil {video_view_free(ui.gif_view)}
			ui.gif_view, job.view = job.view, nil
			if !reduce_motion {ui.gif_view.tex = rl.CreateStreamTexture(ui.gif_view.w, ui.gif_view.h)}
			gif_item_free(ui.gif_selected); ui.gif_selected, job.item = job.item, {}
			sha := string(
				hex.encode(
					hash.hash_bytes(.SHA256, ui.gif_view.data, context.temp_allocator),
					context.temp_allocator,
				),
			)
			for item in ui.gif_library {
				if item.sha ==
				   sha {delete(ui.gif_selected.sha); ui.gif_selected.sha = strings.clone(sha); break}
			}
		case .Save:
			append(&ui.gif_library, gif_item_clone(job.item))
			delete(ui.gif_selected.sha); ui.gif_selected.sha = strings.clone(job.item.sha)
		case .Remove:
			for item, i in ui.gif_library {
				if item.sha != job.item.sha {continue}
				gif_item_free(item); ordered_remove(&ui.gif_library, i); break
			}
			if ui.gif_view != nil {video_view_free(ui.gif_view); ui.gif_view = nil}
			gif_item_free(ui.gif_selected); ui.gif_selected = {}
		}
	}
	action := job.action
	use_pick :=
		job.op == .Preview && job.error == "" && ui.gif_view != nil && ui.picker_open && ui.gif_tab
	load_trending :=
		job.op == .Library && job.error == "" && ui.picker_open && ui.gif_tab && !ui.gif_saved
	gif_job_free(job); ui.gif_job = nil
	if use_pick && action != .Preview {gif_choose(ui, ui.gif_selected, action)}
	if load_trending {gif_search(ui)}
}

@(private)
gif_save :: proc(ui: ^Ui_State, op: Gif_Op) {
	if ui.gif_job != nil || ui.gif_view == nil {return}
	if !ui.gif_loaded {ui.gif_error = N_("Couldn't load your GIFs. Please try again."); return}
	sha := string(
		hex.encode(
			hash.hash_bytes(.SHA256, ui.gif_view.data, context.temp_allocator),
			context.temp_allocator,
		),
	)
	items := make([dynamic]Gif_Item, context.temp_allocator)
	for item in ui.gif_library {
		if item.sha == sha {
			if op == .Save {return}
			continue
		}
		append(&items, item)
	}
	item := ui.gif_selected; item.sha = sha
	if op == .Save {append(&items, item)}
	index, err := json.marshal(items[:])
	if err != nil {ui.gif_error = N_("Couldn't save the GIF. Please try again."); return}
	job := gif_start(ui, op); job.index = index; job.item = gif_item_clone(item)
	if op == .Save {job.data = slice.clone(ui.gif_view.data)}
}

@(private)
gif_stop :: proc(ui: ^Ui_State) {
	picker_commit_recents(ui)
	delete(ui.picker_used); ui.picker_used = nil
	ui.picker_open = false
	for &p in ui.pending {
		if p.gif == nil {continue}
		gif_job_free(p.gif); p.gif = nil
	}
	if job := ui.gif_job; job != nil {
		if job.worker == nil {gif_drain(ui)}
		thread.join(job.worker); gif_drain(ui)
	}
	if ui.gif_view != nil {video_view_free(ui.gif_view); ui.gif_view = nil}
	gif_item_free(ui.gif_selected)
	for item in ui.gif_hits {gif_item_free(item)}
	for item in ui.gif_library {gif_item_free(item)}
	delete(ui.gif_hits); delete(ui.gif_library)
	delete(ui.gif_filter)
}

@(private)
gif_matches :: proc(ui: ^Ui_State) -> []int {
	items := ui.gif_saved ? ui.gif_library[:] : ui.gif_hits[:]
	filter := strings.to_lower(string(ui.picker_filter[:]), context.temp_allocator)
	indices := make([dynamic]int, context.temp_allocator)
	for item, i in items {
		if item.failed {continue}
		if ui.gif_saved &&
		   filter != "" &&
		   !strings.contains(
				   strings.to_lower(item.title, context.temp_allocator),
				   filter,
			   ) {continue}
		append(&indices, i)
	}
	return indices[:]
}

@(private)
gif_same :: proc(a, b: Gif_Item) -> bool {
	if a.sha != "" && b.sha != "" {return a.sha == b.sha}
	return a.url != "" && a.url == b.url
}

@(private)
gif_choose :: proc(ui: ^Ui_State, item: Gif_Item, action: Gif_Action) {
	if ui.gif_job != nil {return}
	if ui.gif_view == nil || ui.gif_view.failed || !gif_same(item, ui.gif_selected) {
		job := gif_start(ui, .Preview); job.item = gif_item_clone(item); job.action = action
		return
	}
	switch action {
	case .Preview:
	case .Save:
		gif_save(ui, ui.gif_selected.sha == "" ? .Save : .Remove)
	}
}

@(private)
gif_send :: proc(ui: ^Ui_State, client: ^marmot.Client, item: Gif_Item) {
	if !ui.picker_open ||
	   ui.gif_job != nil ||
	   ui.selected < 0 ||
	   ui.selected >= len(ui.chats) ||
	   ui.editing != "" {return}
	if new_send_paused(ui) || thread_send_paused(ui) {return}
	job := new(Gif_Job)
	job.op, job.item = .Send, gif_item_clone(item)
	if ui.gif_view != nil && !ui.gif_view.failed && gif_same(item, ui.gif_selected) {
		job.view, ui.gif_view = ui.gif_view, nil
	}
	info := profile_info(client, ui.account_ref)
	send_ticket += 1
	append(
		&ui.pending,
		Pending_Send {
			gif = job,
			ticket = send_ticket,
			visible_since = time.tick_now(),
			account_ref = strings.clone(ui.account_ref),
			group_id = strings.clone(composer_message_group(ui)),
			sender = strings.clone(info.name != "" ? info.name : "you"),
			body = strings.clone("GIF"),
			reply_to = strings.clone(thread_cur(ui) == "" ? ui.replying : ""),
			thread = strings.clone(thread_cur(ui)),
		},
	)
	spawn_send(ui, client, &ui.pending[len(ui.pending) - 1])
	close_picker(ui)
	ui.scroll_pending = true
	jump_clear(ui)
	if ui.gif_view != nil {video_view_free(ui.gif_view); ui.gif_view = nil}
}

@(private)
gif_send_start :: proc(p: ^Pending_Send) {
	job := p.gif
	if job.worker != nil {
		thread.join(job.worker); thread.destroy(job.worker)
		job.worker = nil
		delete(job.data); job.data = nil
		rl.UnloadImage(job.image); job.image = {}
	}
	job.error = ""
	p.sending_since = time.tick_now()
	job.worker = thread.create(gif_worker)
	job.worker.data = job
	thread.start(job.worker)
}

// A GIF attachment is named for its title, so a chat's GIFs can be told
// apart. Characters a file system or path would reject become spaces; an
// untitled GIF stays "animation".
@(private = "file")
gif_file_name :: proc(title, ext: string) -> string {
	MAX_BYTES :: 80
	b := strings.builder_make(context.temp_allocator)
	for r, at in strings.trim_space(title) {
		if at >= MAX_BYTES {break}
		switch r {
		case 0 ..< 0x20, 0x7f, '/', '\\', ':', '*', '?', '"', '<', '>', '|':
			strings.write_byte(&b, ' ')
		case:
			strings.write_rune(&b, r)
		}
	}
	base := strings.trim_left(strings.trim_space(strings.to_string(b)), ".")
	return fmt.tprintf("%s%s", base == "" ? "animation" : base, ext)
}

@(private)
drain_gif_sends :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	offline_changed := false
	for i := len(ui.pending) - 1; i >= 0; i -= 1 {
		p := &ui.pending[i]
		job := p.gif
		if job == nil || job.worker == nil || p.failed || !thread.is_done(job.worker) {continue}
		if !p.dismissed && !p.purged && account_send_paused(ui, p.account_ref) {continue}
		thread.join(job.worker)
		if !pending_send_owner_available(ui, p^) {
			free_pending(p); ordered_remove(&ui.pending, i); continue
		}
		p.group_read_only = pending_send_read_only(ui, p^, permanent_only = true)
		if job.error != "" {
			p.failed = true
			if !p.group_read_only && p.account_ref == ui.account_ref {
				send_failure_notice(ui, strings.clone(tr(job.error)))
			}
			continue
		}
		name := gif_file_name(job.item.title, string(job.data[:4]) == "RIFF" ? ".webp" : ".gif")
		tex: ^rl.Texture2D
		dim: string
		if job.image.data != nil {
			tex = new(rl.Texture2D)
			tex^ = rl.LoadTextureFromImage(job.image)
			dim = fmt.aprintf("%dx%d", job.image.width, job.image.height)
		}
		append(
			&p.atts,
			Pending_Att {
				name = strings.clone(name),
				media_type = media_type_for(name),
				dim = dim,
				data = job.data,
				tex = tex,
			},
		)
		job.data = nil
		gif_job_free(job); p.gif = nil
		if pending_send_read_only(ui, p^) {
			p.failed = true
			offline_changed = true
		} else {
			spawn_send(ui, client, p)
		}
	}
	if offline_changed {save_offline(ui)}
}

@(private)
gif_visible :: proc(index: int) -> bool {
	grid := nendo.element(nendo.id("GifGrid"))
	tile := nendo.element(nendo.id("GifTile", u32(index)))
	a, b := grid.rect, tile.rect
	return(
		grid.found &&
		tile.found &&
		b.y < a.y + a.height &&
		b.y + b.height > a.y &&
		b.x < a.x + a.width &&
		b.x + b.width > a.x \
	)
}

@(private = "file")
gif_columns :: proc(width: f32) -> int {
	return width >= 440 ? 3 : 2
}

@(private = "file")
gif_ratio :: proc(item: ^Gif_Item) -> f32 {
	return item.width > 0 && item.height > 0 ? f32(item.width) / f32(item.height) : 1
}

@(private)
gif_picker :: proc(ui: ^Ui_State, size: nendo.Dimensions) {
	if !ui.prefs.gif_consent {gif_consent_panel(); return}
	columns := gif_columns(size.width)
	cell := (size.width - f32((columns - 1) * int(GIF_TILE_GAP))) / f32(columns)
	input_box(
		ui,
		"PickerSearch",
		&ui.picker_filter,
		tr("Search GIFs"),
		ui.focus == .Picker && ui.gif_focus < 0,
		0,
	)
	busy := ui.gif_job != nil || ui.gif_due > 0 && !ui.gif_saved
	if nendo.box(nendo.id("GifSources"))({width = nendo.grow(), gap = 16, align = {y = .Center}}) {
		for saved, i in ([]bool{false, true}) {
			selected := ui.gif_saved == saved
			if nendo.box(nendo.id("GifSource", u32(i)))(
			{
				height = nendo.fit(min = tap_size() ? tap_min() : 0),
				padding = {top = 4, bottom = 7},
				align = {y = .Center},
				border = {color = selected ? ACCENT : nendo.Color{}, width = {bottom = 2}},
			},
			) {
				if hovered() {cursor_raise(.Pointer)}
				nendo.text(
					saved ? tr("Saved") : tr("Discover"),
					{font = FONT_BODY, size = 13, color = selected ? TEXT : TEXT_DIM},
				)
			}
		}
		if nendo.box(nendo.id("GifSourceGap"))({width = nendo.grow()}) {}
		if busy {
			nendo.text(
				ui.gif_job == nil || ui.gif_job.op == .Search ? tr("Searching…") : tr("Loading…"),
				{font = FONT_BODY, size = 11, color = TEXT_DIM},
			)
		}
	}
	items := ui.gif_saved ? ui.gif_library[:] : ui.gif_hits[:]
	matches := gif_matches(ui)
	// Queue in reading order, so the first visible rows load before lower columns.
	thumbs := make([]^rl.Texture2D, len(matches), context.temp_allocator)
	loading := make([]bool, len(matches), context.temp_allocator)
	shown := 0
	for i in matches {
		tex, queued, failed := gif_thumb(items[i], i)
		if failed {items[i].failed = true; continue}
		matches[shown], thumbs[shown], loading[shown] = i, tex, queued
		shown += 1
	}
	matches = matches[:shown]
	if ui.gif_reveal {
		ui.gif_focus = clamp(ui.gif_focus, -1, len(matches) - 1)
		ui.gif_focus_span = {}
	}
	failed := 0
	for item in items {if item.failed {failed += 1}}
	all_failed := len(items) > 0 && failed == len(items) && (ui.gif_saved || !ui.gif_more)
	if ui.gif_error != "" && len(matches) > 0 {
		nendo.text(tr(ui.gif_error), {font = FONT_BODY, size = 12, color = DANGER})
	}
	saved_urls := make(map[string]bool, context.temp_allocator)
	for item in ui.gif_library {if item.url != "" {saved_urls[item.url] = true}}
	// Each column owns its heights. The outer grid scrolls the tallest one.
	storage := make([]f32, len(matches) + columns, context.temp_allocator)
	if nendo.box(nendo.id("GifGrid"))(
	{
		width = nendo.grow(),
		height = nendo.grow(min = 44, max = max(44, size.height)),
		gap = GIF_TILE_GAP,
		clip = {y = true, scroll = true},
	},
	) {
		if len(matches) == 0 && !busy {
			if nendo.box(nendo.id("GifEmpty"))(
			{width = nendo.grow(), height = nendo.grow(), align = {x = .Center, y = .Center}},
			) {
				nendo.text(
					ui.gif_error != "" ? tr(ui.gif_error) : all_failed ? tr("Couldn't load GIFs. Please try again.") : ui.gif_saved ? tr("Save GIFs with the star to find them here.") : tr("No GIFs found. Try another search."),
					{font = FONT_BODY, size = 14, color = TEXT_DIM},
				)
			}
		}
		for column in 0 ..< columns {
			if len(matches) == 0 {break}
			count := (len(matches) + columns - 1 - column) / columns
			offsets := storage[:count + 1]
			storage = storage[count + 1:]
			for row in 0 ..< count {
				at := row * columns + column
				height := clamp(cell / gif_ratio(&items[matches[at]]), 72, 210)
				offsets[row + 1] = offsets[row] + height
				if ui.gif_reveal && at == ui.gif_focus {
					ui.gif_focus_span = {offsets[row] + f32(row * int(GIF_TILE_GAP)), height}
				}
			}
			if nendo.box(nendo.id("GifColumn", u32(column)))(
			{width = nendo.fixed(cell), direction = .Column},
			) {
				rows := nendo.virtual_rows(
					nendo.id_local("GifColumnRows"),
					offsets,
					gap = GIF_TILE_GAP,
				)
				for row in rows.first ..< rows.end {
					at := row * columns + column
					i := matches[at]; item := &items[i]
					tex := thumbs[at]
					// A fresh stream texture is black; keep the still until mpv draws.
					playing :=
						ui.gif_view != nil &&
						!ui.gif_view.failed &&
						ui.gif_view.framed &&
						gif_same(item^, ui.gif_selected)
					if playing {tex = &ui.gif_view.tex}
					height := offsets[row + 1] - offsets[row]
					if nendo.box(nendo.id("GifTile", u32(i)))(
					{
						width = nendo.fixed(cell),
						height = nendo.fixed(height),
						align = {x = .Center, y = .Center},
						color = ROW_BG,
						radius = rr(7),
						border = {
							color = ui.gif_focus == at || hovered() ? ACCENT : nendo.Color{},
							width = bw(),
						},
					},
					) {
						if hovered() {cursor_raise(.Pointer); tooltip(item.title)}
						if tex != nil && tex.width > 0 {
							ratio := gif_ratio(item)
							if nendo.box(nendo.id_local("GifThumb"))(
							{
								width = nendo.fixed(min(cell, height * ratio)),
								aspect = ratio,
								image = tex,
								radius = rr(7),
							},
							) {}
						} else if loading[at] {
							progress_dots(fmt.tprintf("GifTileLoading%d", i)); anim_moving += 1
						} else {nendo.text("GIF", {font = FONT_BODY, size = 18, color = TEXT_LO})}
						saved := item.sha != "" || saved_urls[item.url]
						if nendo.box(nendo.id("GifSave", u32(i)))(
						{
							width = nendo.fixed(tap_size() ? tap_min() : 28),
							height = nendo.fixed(tap_size() ? tap_min() : 28),
							align = {x = .Center, y = .Center},
							floating = {
								attach_to = .Parent,
								clip_to = .Parent,
								z = 13,
								offset = {-5, 5},
								attach = {element = .Right_Top, parent = .Right_Top},
							},
							color = MEDIA_CHIP_BG,
							radius = rr(14),
						},
						) {
							if hovered() {
								cursor_raise(.Pointer)
								tooltip(saved ? tr("Remove saved GIF") : tr("Save GIF"))
							}
							nendo.text(
								ICON_STAR,
								{
									font = FONT_ICON,
									size = 12,
									color = saved ? ACCENT : MEDIA_CHIP_FG,
								},
							)
						}
					}
				}
			}
		}
	}
	scrollbar(nendo.id("GifGrid"), 14)
	if nendo.box(nendo.id("GifFooter"))({width = nendo.grow(), gap = 12, align = {y = .Center}}) {
		nendo.text(
			ui.gif_saved ? tr("Available offline") : "GifSnap",
			{font = FONT_BODY, size = 11, color = TEXT_LO},
		)
		if nendo.box(nendo.id("GifFooterGap"))({width = nendo.grow()}) {}
		if busy {progress_dots("GifLoading"); anim_moving += 1}
		if (ui.gif_error != "" || all_failed) &&
		   ui.gif_job == nil {micro_button("GifRetry", tr("Retry"))}
	}
}

@(private)
gif_resolve_scroll :: proc(ui: ^Ui_State) -> bool {
	reveal := ui.gif_reveal
	ui.gif_reveal = false
	if !ui.picker_open ||
	   !ui.gif_tab ||
	   !ui.prefs.gif_consent ||
	   ui.picker_mode != .Message ||
	   ui.picker_target != "" {return false}
	view := nendo.scroll(nendo.id("GifGrid"))
	if !view.found || view.viewport.height <= 0 {return false}
	if reveal && ui.gif_focus_span.y > 0 {
		return reveal_scroll_span(view, ui.gif_focus_span.x, ui.gif_focus_span.y)
	}
	// Filtering can shorten either column while the old scroll offset is still live.
	bottom := -max(0, view.content.height - view.viewport.height)
	if view.clip.offset.y >= bottom {return false}
	view.position.y = bottom
	return true
}

// First-use disclosure shown in place of the GIF tab until accepted.
@(private)
gif_consent_panel :: proc() {
	if nendo.box(nendo.id("GifConsent"))(
	{
		width = nendo.grow(),
		height = nendo.grow(min = 44),
		direction = .Column,
		padding = nendo.pad(8),
		gap = 12,
		clip = {y = true, scroll = true},
	},
	) {
		nendo.text(tr("Search GIFs with GifSnap"), {font = FONT_TITLE, size = 18, color = TEXT})
		nendo.text(
			tr(
				"GIF search is provided by GifSnap. What you type in the GIF search box and your IP address are sent to GifSnap to find GIFs, and GIF previews load from its servers.",
			),
			{font = FONT_BODY, size = 13, color = TEXT_DIM},
		)
		nendo.text(
			tr(
				"White Noise is not affiliated with GifSnap. There is no reason to expect GifSnap to misuse this data, but it is a third party outside White Noise's control.",
			),
			{font = FONT_BODY, size = 13, color = TEXT_DIM},
		)
		if nendo.box(nendo.id("GifConsentGrow"))({height = nendo.grow()}) {}
		if nendo.box(nendo.id("GifConsentRow"))({width = nendo.grow(), gap = 8}) {
			if nendo.box(nendo.id("GifConsentGap"))({width = nendo.grow()}) {}
			login_button("GifConsentNo", tr("Not now"))
			login_button("GifConsentYes", tr("Accept"), primary = true)
		}
	}
	scrollbar(nendo.id("GifConsent"), 14)
}

@(private)
handle_gif_picker :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if rl.IsKeyPressed(.ESCAPE) ||
	   mouse_released() && !nendo.pointer_over(nendo.id("PickerPanel")) {
		close_picker(ui); return
	}
	if !ui.prefs.gif_consent {
		if clicked("GifConsentNo") {ui.gif_tab = false; return}
		if clicked("GifConsentYes") {ui.prefs.gif_consent = true; save_settings(ui); gif_open(ui)}
		return
	}
	if clicked("GifRetry") {
		gif_retry(ui)
		if !ui.gif_loaded {gif_open(ui)} else if !ui.gif_saved {gif_search(ui)}
		return
	}
	for saved, i in ([]bool{false, true}) {
		if !clicked_indexed("GifSource", u32(i)) {continue}
		ui.gif_saved = saved; ui.gif_focus = -1; ui.gif_hover = -1; ui.gif_error = ""
		if scroll := nendo.scroll(nendo.id("GifGrid")); scroll.found {scroll.position^ = {}}
		if ui.gif_view != nil {video_view_free(ui.gif_view); ui.gif_view = nil}
		ed_set(ui, &ui.picker_filter, "")
		ui.gif_due = saved ? 0 : rl.GetTime() + GIF_SEARCH_DELAY
		return
	}
	old_focus := ui.gif_focus
	if field_mouse(ui, &ui.picker_filter, "PickerSearch") {ui.gif_focus = -1; ui.focus = .Picker}
	if rl.IsKeyPressed(.TAB) {ui.gif_focus = ui.gif_focus < 0 ? 0 : -1}
	if ui.focus == .Picker && ui.gif_focus < 0 {edit_text(ui, &ui.picker_filter)}
	if ui.gif_filter != string(ui.picker_filter[:]) {
		delete(ui.gif_filter); ui.gif_filter = strings.clone(string(ui.picker_filter[:]))
		ui.gif_due = ui.gif_saved ? 0 : rl.GetTime() + GIF_SEARCH_DELAY
		ui.gif_error = ""; ui.gif_page = 0; ui.gif_more = false
	}
	if ui.gif_job != nil {return}
	matches := gif_matches(ui)
	columns := gif_columns(nendo.element(nendo.id("PickerSearch")).rect.width)
	if rl.IsKeyPressed(.DOWN) {ui.gif_focus = ui.gif_focus < 0 ? 0 : ui.gif_focus + columns}
	if ui.gif_focus >= 0 {
		if rl.IsKeyPressed(.UP) {ui.gif_focus -= columns}
		if rl.IsKeyPressed(.LEFT) {ui.gif_focus -= 1}
		if rl.IsKeyPressed(.RIGHT) {ui.gif_focus += 1}
		ui.gif_focus = clamp(ui.gif_focus, -1, len(matches) - 1)
	}
	if ui.gif_focus >= 0 && ui.gif_focus != old_focus {
		ui.gif_reveal = true
		scroll_residual = {}
		if fling_id.id == nendo.id("GifGrid").id {fling_vel = {}}
	}
	if rl.IsKeyPressed(.ENTER) && ui.gif_focus < 0 && !ui.gif_saved {gif_search(ui); return}
	items := ui.gif_saved ? ui.gif_library[:] : ui.gif_hits[:]
	hover := -1
	for i, at in matches {
		if clicked_indexed("GifSave", u32(i)) {gif_choose(ui, items[i], .Save); return}
		if clicked_indexed("GifTile", u32(i)) ||
		   rl.IsKeyPressed(.ENTER) && ui.gif_focus == at {gif_send(ui, client, items[i]); return}
		if gif_visible(i) &&
		   (nendo.pointer_over(nendo.id("GifTile", u32(i))) || ui.gif_focus == at) {hover = i}
	}
	if hover != ui.gif_hover {ui.gif_hover = hover; ui.gif_hover_at = rl.GetTime()}
	// ponytail: animate one hovered GIF; a shared decoder can replace per-view mpv if simultaneous playback is needed.
	if hover >= 0 &&
	   ui.gif_error == "" &&
	   !reduce_motion_enabled(&ui.prefs) &&
	   rl.GetTime() - ui.gif_hover_at >= GIF_SEARCH_DELAY {
		gif_choose(ui, items[hover], .Preview)
	}
	// A reveal can move away from the paging threshold before the next draw.
	if ui.gif_reveal {return}
	if !ui.gif_saved && ui.gif_more && ui.gif_due == 0 && ui.gif_job == nil && ui.gif_error == "" {
		scroll := nendo.scroll(nendo.id("GifGrid"))
		if scroll.found &&
		   scroll.content.height + scroll.position.y <= scroll.viewport.height + 160 {
			gif_search(ui, ui.gif_page + 1)
		}
	}
}
