package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
selected_ink_past_sixteen_rows :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	ROWS :: 24
	ROW_H :: 20
	rl.InitWindow(64, ROWS * ROW_H, "Selected ink", driver = .Software)
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	SELECTED_INVERTS_TEXT = true
	SELECTED = {0, 0, 255, 255}
	TEXT = {255, 0, 0, 255}
	ON_ACCENT = {0, 255, 0, 255}

	commands: [ROWS * 2]nendo.Render_Command
	for row in 0 ..< ROWS {
		rect := nendo.Rect{0, f32(row * ROW_H), 64, ROW_H}
		commands[row * 2] = {
			kind = .Rectangle,
			id   = u32(row + 1),
			rect = rect,
		}
		commands[row * 2].rectangle.color = SELECTED
		commands[row * 2 + 1] = {
			kind = .Text,
			rect = rect,
		}
		commands[row * 2 + 1].text = {
			text  = "MMM",
			font  = FONT_BODY,
			size  = 16,
			color = TEXT,
		}
	}
	rl.BeginDrawing()
	render_nendo(commands[:])
	path := fmt.tprintf(
		"%s/wn-selected-ink-%d.png",
		os.temp_dir(context.temp_allocator) or_else "/tmp",
		os.get_pid(),
	)
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	rl.TakeScreenshot(cpath)
	rl.EndDrawing()
	defer os.remove(path)

	image := rl.LoadImage(cpath)
	defer rl.UnloadImage(image)
	testing.expect_value(t, image.height, i32(ROWS * ROW_H))
	if image.data == nil {return}
	pixels := ([^][4]u8)(image.data)
	for row in 0 ..< ROWS {
		plain, inverted := 0, 0
		for i in row * ROW_H * int(image.width) ..< (row + 1) * ROW_H * int(image.width) {
			if pixels[i].r > 128 {plain += 1}
			if pixels[i].g > 128 {inverted += 1}
		}
		testing.expectf(
			t,
			plain == 0 && inverted > 0,
			"row %d kept its ink: %d plain, %d inverted",
			row,
			plain,
			inverted,
		)
	}
}
