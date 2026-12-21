package main

import "core:math"
import "nendo"
import rl "sdlrl"

@(private)
loading_sweep :: proc() -> f32 {
	if !motion_on() {return 0.5}
	anim_moving += 1
	return f32(0.5 * (1 + math.sin(rl.GetTime() * 3)))
}

@(private)
loading_stages :: proc(id: string, active: int, labels: []string, working := true) {
	if nendo.box(nendo.id(id))({width = nendo.grow(min = fit_w(210, 56), max = 420), gap = 8}) {
		for label, i in labels {
			if nendo.box(nendo.id_local("Step", u32(i)))({width = nendo.grow(), direction = .Column, gap = 5}) {
				if nendo.box(nendo.id_local("Track"))(
					{width = nendo.grow(), height = nendo.fixed(4), color = i < active ? ACCENT : FIELD_BORDER, radius = rr(2)},
				) {
					if i == active {
						sweep := working ? loading_sweep() : 0.5
						if nendo.box(nendo.id_local("Lead"))({width = nendo.percent(0.55 * sweep)}) {}
						if nendo.box(nendo.id_local("Current"))(
							{width = nendo.percent(0.45), height = nendo.grow(), color = ACCENT, radius = rr(2)},
						) {}
					}
				}
				nendo.text(tr(label), {font = i == active ? FONT_TITLE : FONT_BODY, size = 11, color = i == active ? TEXT : TEXT_DIM})
			}
		}
	}
}

@(private)
RESUME_STAGES := [?]string{N_("Sign in"), N_("Open chats")}

@(private)
DEVICE_LINK_STAGES := [?]string{N_("Connect devices"), N_("Compare codes"), N_("Link device")}

@(private)
HISTORY_STAGES := [?]string{N_("Check for history"), N_("Receive history")}
