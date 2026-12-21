package motion

import "core:math"

@(private)
decay :: proc(rate, dt: f32) -> f32 {
	return 1 - math.exp(-rate * dt)
}

@(private)
spring :: proc(value, velocity, target, stiff, damp, dt: f32) -> (f32, f32) {
	v := velocity + (stiff * (target - value) - damp * velocity) * dt
	return value + v * dt, v
}

@(private)
out :: proc(t: f32) -> f32 {
	k := 1 - clamp(t, 0, 1)
	return 1 - k * k * k
}

@(private)
in_out :: proc(t: f32) -> f32 {
	k := clamp(t, 0, 1)
	return k < 0.5 ? 4 * k * k * k : 1 - 4 * (1 - k) * (1 - k) * (1 - k)
}

@(private)
back :: proc(t: f32) -> f32 {
	OVERSHOOT :: f32(1.7)
	k := clamp(t, 0, 1) - 1
	return k * k * ((OVERSHOOT + 1) * k + OVERSHOOT) + 1
}
