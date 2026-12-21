package motion

// Keep the procedure signatures outside the independently compiled file.
when #config(WN_RELOAD, false) || #config(WN_PART, false) {
	@(private)
	Curves :: struct {
		decay:  proc(rate, dt: f32) -> f32,
		spring: proc(value, velocity, target, stiff, damp, dt: f32) -> (f32, f32),
		out:    proc(t: f32) -> f32,
		in_out: proc(t: f32) -> f32,
		back:   proc(t: f32) -> f32,
	}

	@(private)
	built_in := Curves{decay, spring, out, in_out, back}
}

when #config(WN_PART, false) {
	@(export)
	wn_motion_api :: proc "c" () -> rawptr {return &built_in}
} else when #config(WN_RELOAD, false) {
	foreign _ {
		@(private)
		wn_dev_motion :: proc "c" () -> ^Curves ---
	}

}

step :: proc(rate, dt: f32) -> f32 {
	when #config(WN_RELOAD, false) {
		if api := wn_dev_motion(); api != nil {return api.decay(rate, dt)}
	}
	return decay(rate, dt)
}

pop :: proc(value, velocity, target, stiff, damp, dt: f32) -> (f32, f32) {
	when #config(WN_RELOAD, false) {
		if api := wn_dev_motion(); api != nil {
			return api.spring(value, velocity, target, stiff, damp, dt)
		}
	}
	return spring(value, velocity, target, stiff, damp, dt)
}

ease_out :: proc(t: f32) -> f32 {
	when #config(WN_RELOAD, false) {
		if api := wn_dev_motion(); api != nil {return api.out(t)}
	}
	return out(t)
}

ease_in_out :: proc(t: f32) -> f32 {
	when #config(WN_RELOAD, false) {
		if api := wn_dev_motion(); api != nil {return api.in_out(t)}
	}
	return in_out(t)
}

ease_back :: proc(t: f32) -> f32 {
	when #config(WN_RELOAD, false) {
		if api := wn_dev_motion(); api != nil {return api.back(t)}
	}
	return back(t)
}
