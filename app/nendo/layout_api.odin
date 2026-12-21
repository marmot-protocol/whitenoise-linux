package nendo

@(private)
Layout_Pass :: enum {
	Static,
	Target,
	Animated,
}

// The caller owns the arena, the text callback and the Odin context. A
// replacement borrows them for one pass and returns no module-owned data.
when #config(WN_PART, false) {
	@(private)
	layout_pass :: proc(ctx: ^Context, measure: Measure_Text, pass: Layout_Pass, emit: bool) {
		active_context = ctx
		measure_text = measure
		calculate_final_layout(pass, emit)
	}

	@(export)
	wn_layout_api :: proc "c" () -> rawptr {return rawptr(layout_pass)}
} else when #config(WN_RELOAD, false) {
	@(private)
	Layout_Run :: proc(ctx: ^Context, measure: Measure_Text, pass: Layout_Pass, emit: bool)
	foreign _ {
		@(private)
		wn_dev_layout :: proc "c" () -> Layout_Run ---
	}

	@(private)
	run_layout :: proc(pass: Layout_Pass, emit := false) {
		if run := wn_dev_layout(); run != nil {
			run(active_context, measure_text, pass, emit)
		} else {
			calculate_final_layout(pass, emit)
		}
	}
}

when !#config(WN_RELOAD, false) {
	run_layout :: calculate_final_layout
}

@(private)
float_equal :: proc(left, right: f32) -> bool {
	subtracted := left - right
	return subtracted < EPSILON && subtracted > -EPSILON
}

@(private)
resolve_percent :: proc(size: Size, available: f32) -> f32 {
	length := cmax(f32(0), available) * size.percent
	return size.max > 0 ? cmin(length, size.max) : length
}

@(private)
add_render_command :: proc(render_command: Render_Command) {
	ctx := active_context
	if ctx.render_commands.length < ctx.render_commands.capacity - 1 {
		array_add(&ctx.render_commands, render_command)
	} else {
		if !ctx.warnings.max_render_commands_exceeded {
			ctx.warnings.max_render_commands_exceeded = true
			report_error(
				.Elements_Capacity_Exceeded,
				"nendo ran out of capacity while attempting to create render commands. This is usually caused by a large amount of wrapping text elements while close to the max element capacity. Try using nendo.set_max_element_count() with a higher value.",
			)
		}
	}
}
