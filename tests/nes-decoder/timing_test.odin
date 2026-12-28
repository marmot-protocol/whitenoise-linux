package main

import "core:testing"

@(private = "file")
Clock :: struct {
	line, dot: int,
}

@(private = "file")
test_nes :: proc(mapper: u8) -> ^Nes {
	rom := make([]u8, 16 + 0x8000 + 0x2000, context.temp_allocator)
	copy(rom, "NES\x1a")
	rom[4], rom[5], rom[6] = 2, 1, mapper << 4
	for &b in rom[16:][:0x8000] {
		b = 0xEA
	}
	rom[16 + 0x7FFC], rom[16 + 0x7FFD] = 0x00, 0xE0
	nes := new(Nes)
	assert(nes_load(nes, rom))
	return nes
}

@(private = "file")
nes_free :: proc(nes: ^Nes) {
	delete(nes.cart.prg)
	delete(nes.cart.chr)
	free(nes)
}

@(private = "file")
place :: proc(nes: ^Nes, line, dot: int, ctrl: u8) {
	nes.ppu.scanline, nes.ppu.dot = line, dot
	nes.ppu.ctrl, nes.ppu.mask = ctrl, 0x18
	nes.ppu.oam = 0xFF
	nes.ppu.spr = 0xFF
	nes.cart.irq_latch = 200
	nes.cart.irq_counter = 0
}

@(private = "file")
run_clocks :: proc(nes: ^Nes, until: Clock, out: ^[dynamic]Clock) {
	p := &nes.ppu
	for {
		nes.cpu.cycles += 1
		for _ in 0 ..< 3 {
			before := nes.cart.irq_counter
			ppu_step(nes)
			if nes.cart.irq_counter != before {
				append(out, Clock{p.scanline, p.dot})
			}
			if p.scanline == until.line && p.dot == until.dot {
				return
			}
		}
	}
}

@(test)
mmc3_clocks_once_per_line_for_both_pattern_layouts :: proc(t: ^testing.T) {
	Case :: struct {
		ctrl: u8,
		dot:  int,
	}
	for c in ([]Case{{0x08, 261}, {0x10, 325}}) {
		for phase in 0 ..< 3 {
			nes := test_nes(4)
			defer nes_free(nes)
			place(nes, 1, phase, c.ctrl)
			nes.cart.a12_low_at = nes.cpu.cycles
			clocks := make([dynamic]Clock, context.temp_allocator)
			run_clocks(nes, {239, 340}, &clocks)
			testing.expect_value(t, len(clocks), 239)
			for clock, i in clocks {
				testing.expect_value(t, clock, Clock{i + 1, c.dot})
			}
		}
	}
}

@(test)
mmc3_irq_asserts_after_latch_plus_one_lines :: proc(t: ^testing.T) {
	for ctrl in ([]u8{0x08, 0x10}) {
		nes := test_nes(4)
		defer nes_free(nes)
		place(nes, 20, 0, ctrl)
		nes.cart.a12_low_at = nes.cpu.cycles
		cart_write(nes, 0xC000, 3)
		cart_write(nes, 0xC001, 0)
		cart_write(nes, 0xE001, 0)
		for !nes.cart.irq && nes.ppu.scanline < 100 {
			nes.cpu.cycles += 1
			for _ in 0 ..< 3 {
				ppu_step(nes)
			}
		}
		testing.expect_value(t, nes.ppu.scanline, 23)
		cart_write(nes, 0xE000, 0)
		testing.expect(t, !nes.cart.irq)
	}
}

@(test)
mmc3_skipped_dot_double_clocks_on_some_alignments :: proc(t: ^testing.T) {
	for odd in ([]bool{false, true}) {
		extra := 0
		for phase in 0 ..< 3 {
			nes := test_nes(4)
			defer nes_free(nes)
			place(nes, 261, 300 + phase, 0x10)
			nes.ppu.odd = odd
			clocks := make([dynamic]Clock, context.temp_allocator)
			run_clocks(nes, {0, 200}, &clocks)
			testing.expect_value(t, clocks[0], Clock{261, 325})
			if len(clocks) == 2 {
				testing.expect_value(t, clocks[1], Clock{0, 5})
				extra += 1
			}
		}
		testing.expect_value(t, extra, 2 if odd else 0)
	}
}

@(test)
mmc3_tall_sprites_clock_by_their_own_table :: proc(t: ^testing.T) {
	Case :: struct {
		tiles: [8]u8,
		count: int,
		dots:  []int,
	}
	cases := []Case {
		{{1, 0, 1, 0, 1, 0, 1, 0}, 8, {261, 277, 293, 309}},
		{{0, 0, 0, 0, 0, 0, 0, 0}, 8, {}},
		{{0, 0, 0, 0, 0, 0, 0, 0}, 3, {285}},
	}
	for c in cases {
		nes := test_nes(4)
		defer nes_free(nes)
		place(nes, 50, 0, 0x20)
		nes.cart.a12_low_at = nes.cpu.cycles
		for i in 0 ..< c.count {
			nes.ppu.oam[i * 4], nes.ppu.oam[i * 4 + 1] = 45, c.tiles[i]
		}
		clocks := make([dynamic]Clock, context.temp_allocator)
		run_clocks(nes, {50, 340}, &clocks)
		testing.expect_value(t, len(clocks), len(c.dots))
		for dot, i in c.dots {
			testing.expect_value(t, clocks[i], Clock{50, dot})
		}
	}
}

@(private = "file")
set_vram :: proc(nes: ^Nes, addr: u16) {
	ppu_reg_write(nes, 6, u8(addr >> 8))
	ppu_reg_write(nes, 6, u8(addr))
}

@(test)
mmc3_vram_port_toggles_clock_through_the_m2_filter :: proc(t: ^testing.T) {
	nes := test_nes(4)
	defer nes_free(nes)
	nes.cart.irq_latch = 100
	set_vram(nes, 0x1000)
	for low_cycles in u64(0) ..= 4 {
		nes.cart.irq_counter = 50
		set_vram(nes, 0x0000)
		nes.cpu.cycles += low_cycles
		set_vram(nes, 0x1000)
		testing.expect_value(t, nes.cart.irq_counter, 49 if low_cycles >= 3 else 50)
	}

	for write in ([]bool{false, true}) {
		set_vram(nes, 0x0FFF)
		nes.cpu.cycles += 3
		nes.cart.irq_counter = 50
		if write {
			ppu_reg_write(nes, 7, 0)
		} else {
			_ = ppu_reg_read(nes, 7)
		}
		testing.expect_value(t, nes.cart.irq_counter, 49)
	}
}

@(private = "file")
overflow_after_line :: proc(oam: [256]u8) -> bool {
	nes := test_nes(0)
	defer nes_free(nes)
	place(nes, 100, 0, 0)
	nes.ppu.oam = oam
	for nes.ppu.dot < 257 {
		ppu_step(nes)
	}
	return nes.ppu.status & 0x20 != 0
}

@(test)
sprite_overflow_scans_diagonally :: proc(t: ^testing.T) {
	oam: [256]u8 = 0xFF
	for i in 0 ..< 8 {
		oam[i * 4] = 100
	}
	testing.expect(t, !overflow_after_line(oam), "eight sprites")

	ninth := oam
	ninth[8 * 4] = 100
	testing.expect(t, overflow_after_line(ninth), "adjacent ninth sprite")

	missed := oam
	missed[9 * 4] = 100
	testing.expect(t, !overflow_after_line(missed), "false negative")

	for byte, i in ([4]int{1, 2, 3, 0}) {
		diagonal := oam
		diagonal[(9 + i) * 4 + byte] = 100
		testing.expect(t, overflow_after_line(diagonal), "diagonal match")
	}

	few := oam
	few[7 * 4] = 0xFF
	few[9 * 4 + 1] = 100
	testing.expect(t, !overflow_after_line(few), "seven sprites never overflow")
}

@(private = "file")
align_next :: proc(nes: ^Nes, get: bool) {
	if cycle_is_get(nes.cpu.cycles + 1) != get {
		tick(nes)
	}
}

@(private = "file")
arm_dmc :: proc(nes: ^Nes, fires_on_step: int) {
	nes.apu.dmc = {
		full      = true,
		silent    = true,
		bits      = 1,
		period    = 428,
		timer     = u16(fires_on_step - 1),
		start     = 0xC000,
		addr      = 0xC000,
		length    = 33,
		remaining = 33,
	}
}

@(private = "file")
read_cost :: proc(nes: ^Nes, addr: u16) -> int {
	before := nes.cpu.cycles
	_ = cpu_read(nes, addr)
	return int(nes.cpu.cycles - before) - 1
}

@(test)
dmc_reload_stall_depends_on_halt_alignment :: proc(t: ^testing.T) {
	expected := [4]int{4, 3, 4, 3}
	for stall, writes in expected {
		nes := test_nes(0)
		defer nes_free(nes)
		align_next(nes, true)
		arm_dmc(nes, 1)
		testing.expect_value(t, read_cost(nes, 0), 0)
		for _ in 0 ..< writes {
			cpu_write(nes, 0, 0)
		}
		testing.expect_value(t, read_cost(nes, 0), stall)
		testing.expect(t, nes.apu.dmc.full)
		testing.expect_value(t, nes.apu.dmc.remaining, 32)
		testing.expect_value(t, read_cost(nes, 0), 0)
	}
}

@(test)
dmc_load_halts_on_the_second_following_get :: proc(t: ^testing.T) {
	for on_get in ([]bool{true, false}) {
		nes := test_nes(0)
		defer nes_free(nes)
		nes.apu.dmc.timer = 400
		cpu_write(nes, 0x4013, 1)
		align_next(nes, on_get)
		cpu_write(nes, 0x4015, 0x10)
		for _ in 0 ..< (3 if on_get else 2) {
			testing.expect_value(t, read_cost(nes, 0), 0)
		}
		testing.expect_value(t, read_cost(nes, 0), 3)
	}
}

@(test)
dmc_stop_aborts_only_in_the_preceding_apu_cycle :: proc(t: ^testing.T) {
	Case :: struct {
		before_halt: int,
		write_first: bool,
		stall:       int,
	}
	for c in ([]Case{{1, false, 4}, {2, false, 1}, {3, false, 1}, {4, false, 0}, {2, true, 0}}) {
		nes := test_nes(0)
		defer nes_free(nes)
		align_next(nes, c.before_halt & 1 == 1)
		arm_dmc(nes, c.before_halt)
		cpu_write(nes, 0x4015, 0)
		stall := 0
		for i in 1 ..< 12 {
			if c.write_first && i == c.before_halt {
				cpu_write(nes, 0, 0)
			} else {
				stall += read_cost(nes, 0)
			}
		}
		testing.expectf(t, stall == c.stall, "%v: stalled %d", c, stall)
	}
}

@(test)
dmc_overlaps_oam_dma :: proc(t: ^testing.T) {
	Case :: struct {
		write_on_get: bool,
		fires:        int,
		cycles:       int,
	}
	cases := []Case {
		{true, 0, 513},
		{false, 0, 514},
		{true, 2, 515},
		{true, 256, 515},
		{false, 1, 516},
		{false, 257, 516},
		{true, 510, 514},
		{true, 512, 516},
		{false, 511, 515},
		{false, 513, 517},
	}
	for c in cases {
		nes := test_nes(0)
		defer nes_free(nes)
		for i in 0 ..< 256 {
			nes.ram[0x200 + i] = u8(i) & 0xE3
		}
		align_next(nes, c.write_on_get)
		cpu_write(nes, 0x4014, 2)
		if c.fires > 0 {
			arm_dmc(nes, c.fires)
		}
		cost := read_cost(nes, 0)
		testing.expectf(t, cost == c.cycles, "%v: took %d", c, cost)
		for v, i in nes.ppu.oam {
			testing.expect_value(t, v, u8(i) & 0xE3)
		}
	}
}

@(test)
dmc_halt_repeats_register_reads :: proc(t: ^testing.T) {
	Case :: struct {
		sample:     u16,
		pad_clocks: uint,
	}
	for c in ([]Case{{0xC000, 2}, {0xC015, 2}, {0xC016, 1}, {0xC017, 2}}) {
		nes := test_nes(0)
		defer nes_free(nes)
		align_next(nes, true)
		arm_dmc(nes, 1)
		nes.apu.dmc.addr = c.sample
		tick(nes)
		nes.pad_shift = 0b01010101
		_ = cpu_read(nes, 0x4016)
		testing.expect_value(
			t,
			nes.pad_shift,
			u8(0b01010101) >> c.pad_clocks | ~(u8(0xFF) >> c.pad_clocks),
		)
	}

	nes := test_nes(0)
	defer nes_free(nes)
	align_next(nes, true)
	arm_dmc(nes, 1)
	tick(nes)
	nes.ppu.v = 0x2000
	_ = cpu_read(nes, 0x2007)
	testing.expect_value(t, nes.ppu.v, 0x2004)
}
