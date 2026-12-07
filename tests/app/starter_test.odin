// Starter identity: deterministic name and guaranteed face art.
// Run: ODIN_ROOT=build/odin-root tests/odin.sh app
package main

import "core:fmt"
import "core:testing"
import rl "sdlrl"

@(test)
starter_identity_deterministic :: proc(t: ^testing.T) {
	a, art_a := starter_identity("npub1testkey")
	b, art_b := starter_identity("npub1testkey")
	testing.expect_value(t, a, b)
	testing.expect(t, raw_data(art_a) == raw_data(art_b), "same key picks the same art")

	other, _ := starter_identity("npub1otherkey")
	testing.expect(t, a != other, "different keys should differ (hash collision otherwise)")
}

// The face blends the art 1:1 over the canvas, so every animal must
// decode at exactly the output edge.
@(test)
starter_animals_have_art :: proc(t: ^testing.T) {
	for animal in ANIMALS {
		art := rl.LoadImageFromMemory(".png", raw_data(animal.art), i32(len(animal.art)))
		testing.expect(t, art.data != nil, fmt.tprintf("%s: art doesn't decode", animal.name))
		testing.expect(
			t,
			art.width == STARTER_SIDE && art.height == STARTER_SIDE,
			fmt.tprintf("%s: art is %dx%d", animal.name, art.width, art.height),
		)
		rl.UnloadImage(art)
	}
}
