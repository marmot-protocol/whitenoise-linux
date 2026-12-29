package main

import marmot "../marmot"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
sticker_defaults :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	home := data_home
	data_home = "/tmp/wn-sticker-defaults"
	defer data_home = home
	os.remove_all(data_home)
	os.make_directory(data_home)
	defer os.remove_all(data_home)
	defer vault_lock()
	testing.expect_value(t, vault_create("offline"), Vault_Err.None)

	first, second := STICKER_DEFAULTS[0], STICKER_DEFAULTS[1]
	testing.expect_value(t, first, STICKER_WHITE_NOISE + "white-noise-originals")
	testing.expect_value(t, second, STICKER_WHITE_NOISE + "marmot")
	for coordinate in STICKER_DEFAULTS {
		testing.expect_value(
			t,
			string(sticker_default_input(coordinate)),
			fmt.tprintf("https://sonarprivacy.xyz/stickers?a=%s&relay=%s&relay=%s",
				coordinate,
				"wss%3A%2F%2Frelay.eu.whitenoise.chat",
				"wss%3A%2F%2Frelay.us.whitenoise.chat",
			),
		)
	}
	job := new(Sticker_Job)
	defer sticker_job_free(job)
	job.account = strings.clone("alice")
	testing.expect(t, !sticker_default_needed(job, first))
	job.listed = true
	job.error = "offline"
	testing.expect(t, !sticker_default_needed(job, first))
	job.error = ""
	testing.expect(t, sticker_default_needed(job, first))

	// Synthetic MDK rows, not a live account or a relay publication.
	hashes := [2]cstring {
		"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
		"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
	}
	for coordinate, i in STICKER_DEFAULTS {
		testing.expect(t, sticker_default_needed(job, coordinate))
		address := strings.clone_to_cstring(coordinate, context.temp_allocator)
		item := marmot.Sticker {
			pack_coordinate  = address,
			shortcode        = "wave",
			plaintext_sha256 = hashes[i],
			mime             = "image/png",
		}
		pack := marmot.Sticker_Pack {
			coordinate   = address,
			title        = i == 0 ? "White Noise Originals" : "Marmot",
			installed    = true,
			stickers     = &item,
			stickers_len = 1,
		}
		sticker_record_installed(job, &pack)
		testing.expect(t, !sticker_default_needed(job, coordinate))
	}
	testing.expect_value(t, job.error, "")
	ui := Ui_State {
		row_menu         = -1,
		member_menu      = -1,
		selected_contact = -1,
		account_ref      = job.account,
		picker_open      = true,
		sticker_tab      = true,
		picker_x         = 4,
		picker_y         = 4,
		focus            = .Compose,
	}
	sticker_take_installed(&ui, job)
	testing.expect_value(t, len(ui.stickers), 2)
	testing.expect_value(t, len(ui.sticker_packs), 2)
	testing.expect_value(t, ui.stickers[1].ref.pack, second)

	rl.InitWindow(900, 760, "Offline sticker defaults")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {900, 760})
	defer delete(memory)
	ui.prefs.rail_w = RAIL_W_MIN
	ui.prefs.reduce_motion = true
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "test", title = "Stickers"})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	defer sticker_stop()
	for art, i in ([2]string{"1f44b", "1f9ab"}) {
		image := rl.LoadImage(fmt.ctprintf("%s/emoji/noto/%s.png", res_dir(), art))
		testing.expect(t, image.data != nil)
		tex := new(rl.Texture2D)
		tex^ = sticker_texture_load(image)
		rl.UnloadImage(image)
		sticker_textures[strings.clone(string(hashes[i]))] = tex
	}
	for width in ([]i32{900, 320}) {
		rl.SetWindowSize(width, 760)
		nendo.set_dimensions({f32(width), 760})
		delete(ui.sticker_filter); ui.sticker_filter = ""
		for _ in 0 ..< 8 {anim_frame += 1; build_layout(&ui, 0)}
		personal := nendo.element(nendo.id("StickerPersonal", 0)).rect
		filters := nendo.element(nendo.id("StickerPacks")).rect
		testing.expect(t, personal.x + personal.width <= filters.x + filters.width)
		nendo.set_pointer(
			{personal.x + personal.width / 2, personal.y + personal.height / 2},
			.Up,
		)
		forced_release = true
		handle_picker(&ui, nil)
		forced_release = false
		testing.expect_value(t, ui.sticker_filter, "personal")
		for coordinate, i in STICKER_DEFAULTS {
			tab := nendo.element(nendo.id("StickerPack", u32(i)))
			row := nendo.element(nendo.id("StickerPackTabs")).rect
			r := tab.rect
			testing.expect(t, tab.found && r.x >= row.x && r.x + r.width <= row.x + row.width)
			nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
			forced_release = true
			handle_picker(&ui, nil)
			forced_release = false
			testing.expect_value(t, ui.sticker_filter, coordinate)
			for _ in 0 ..< 3 {anim_frame += 1; build_layout(&ui, 0)}
			commands := build_layout(&ui, 0)
			testing.expect(t, nendo.element(nendo.id("StickerPick", u32(i))).found)
			testing.expect(t, !nendo.element(nendo.id("StickerPick", u32(1 - i))).found)
			testing.expect_value(t, len(sticker_jobs), 0)
			rl.BeginDrawing()
			draw_frame(commands)
			rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-default-%d-%d.png", width, i))
			rl.EndDrawing()
		}
	}

	// A later empty projection after removal must not reinstall either pack.
	sticker_take_installed(&ui, job)
	testing.expect_value(t, len(ui.stickers), 0)
	vault_lock()
	testing.expect_value(t, vault_open("offline"), Vault_Err.None)
	empty := Sticker_Job{account = "alice", listed = true}
	sticker_install_defaults(&empty, "alice", 0)
	for coordinate in STICKER_DEFAULTS {
		testing.expect(t, !sticker_default_needed(&empty, coordinate))
		other := Sticker_Job{account = "bob", listed = true}
		testing.expect(t, sticker_default_needed(&other, coordinate))
	}
}
