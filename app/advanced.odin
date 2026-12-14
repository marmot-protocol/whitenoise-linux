// Link preferences, usage reporting, and Advanced settings.
//
// Both observability switches read and write marmot's own settings, so
// the runtime stays the single source of truth. Where the data would go
// is separate from whether it goes: apply_observability sets the OTLP
// and Goggles routes at boot, and nothing is exported or uploaded until
// the matching toggle is on.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import sysinfo "core:sys/info"
import "core:time"

_ :: sysinfo

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

APP_VERSION :: "2026.11.15+1" // YYYY.M.D + increasing build revision

Audit_File :: struct {
	path:  string,
	name:  string,
	label: string, // "48.5 KB · 2026-08-24 · 17:04"
}

// ── Page ────────────────────────────────────────────────────────────

settings_link_prefs :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("AdvancedPrivacyGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowLinkPreviews"))({width = nendo.grow()}) {
			settings_check(
				"TgLinkPreviews",
				ui.prefs.link_previews,
				tr("Link previews"),
				tr(
					"Automatically load previews of images and supported websites. Their hosts can see your IP address. Shared GIPHY links have a separate setting. Attachment downloads are not affected.",
				),
			)
		}
		settings_divider()
		if nendo.box(nendo.id("RowAutoLoadGifs"))({width = nendo.grow()}) {
			settings_check(
				"TgAutoLoadGifs",
				ui.prefs.auto_load_gifs,
				tr("Automatically load shared GIFs"),
				tr(
					"Load shared GIPHY links without asking. GIPHY can see your IP address. When this is off, you can load each GIF in the chat.",
				),
			)
		}
	}

	when ODIN_OS != .OpenBSD {
		settings_group(tr("Trusted link sites"))
		if nendo.box(nendo.id("AdvancedTrustedGroup"))(settings_box()) {
			nendo.text(
				tr("Links to these exact sites open without confirmation."),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
			if len(ui.prefs.trusted_sites) == 0 {
				if nendo.box(nendo.id("RowNoTrusted"))({padding = {top = 4, bottom = 4}}) {
					nendo.text(
						tr("No trusted sites."),
						{font = FONT_BODY, size = 12, color = TEXT_DIM},
					)
				}
			}
			for site, i in ui.prefs.trusted_sites {
				relay_row("TrustRow", "", "TrustRemove", u32(i), site)
			}
			if len(ui.prefs.trusted_sites) > 0 {
				if nendo.box(nendo.id("TrustActions"))(
					settings_choices(nendo.id("TrustActions")),
				) {
					label :=
						ui.keys_confirm == "TrustForgetAll" ? tr("Confirm forget all") : tr("Forget all")
					settings_button("TrustForgetAll", label, DANGER)
				}
			}
		}
	}

	settings_group(tr("Location maps"))
	if nendo.box(nendo.id("ConnectionLocationGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowMaps"))({width = nendo.grow()}) {
			settings_check("TgMaps", ui.prefs.map_consent, tr("Location maps"), tr(GEO_DISCLOSURE))
		}
		settings_divider()
		// Always stacked: four product names don't fit beside the text.
		if nendo.box(nendo.id("RowMapBrowser"))(
		{width = nendo.grow(), direction = .Column, padding = {top = 4, bottom = 4}, gap = 8},
		) {
			row_labels(
				tr("Open locations in"),
				tr(
					"Where a shared location opens from its card. That site receives the location. Map images on the card always load from OpenStreetMap.",
				),
			)
			if nendo.box(nendo.id("MapBrowserChoices"))(
			{width = nendo.grow(), direction = .Wrap_Row, gap = 6},
			) {
				for name, browser in MAP_BROWSER_NAMES {
					settings_option(
						"MapBrowserChip",
						u32(browser),
						name,
						ui.prefs.map_browser == browser,
					)
				}
			}
		}
	}
}

settings_usage :: proc(ui: ^Ui_State) {
	settings_group(tr("Usage reporting"))
	if nendo.box(nendo.id("PrivacyUsageGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowTelemetry"))({width = nendo.grow()}) {
			settings_check(
				"TgTelemetry",
				ui.telemetry_enabled,
				tr("Share usage and diagnostics"),
				tr(
					"Share aggregate performance timings and relay diagnostics. Nothing is sent while this is off.",
				),
			)
		}
		settings_divider()
		if nendo.box(nendo.id("TelemetryDisclosure"))(
		{width = nendo.grow(), direction = .Column, padding = {top = 4}, gap = 8},
		) {
			nendo.text(tr("What is shared"), {font = FONT_TITLE, size = 12, color = TEXT})
			nendo.text(
				tr(
					"Diagnostics includes a random installation identifier until you turn sharing off, app and device details, and relay labels. The collector receives your IP address. Message contents and account or group identifiers are excluded. Turning sharing off stops future uploads; already sent data cannot be recalled. Audit logs are separate.",
				),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
			nendo.text(tr("Collector and retention"), {font = FONT_TITLE, size = 12, color = TEXT})
			nendo.text(
				tr(
					"Diagnostics is sent to the operator of otlp.ipf.dev unless you configured another collector. Its retention policy has not been verified here. Usage event export is not configured.",
				),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
		}
	}
}

settings_advanced :: proc(ui: ^Ui_State) {
	settings_group(tr("Audit logs"))
	if nendo.box(nendo.id("AdvancedAuditGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowAudit"))({width = nendo.grow()}) {
			settings_check(
				"TgAudit",
				ui.audit_enabled,
				tr("Audit logs"),
				tr("Record group audit log files on this device. Identifiers are hashed."),
			)
		}
		settings_divider()
		refresh_row := settings_line()
		if settings_body_width(ui) < 260 {refresh_row = settings_row(true)}
		if nendo.box(nendo.id("AuditRefreshRow"))(refresh_row) {
			row_labels(tr("Audit log files"), "")
			settings_button("AuditRefresh", tr("Refresh"))
		}
		if len(ui.audit_files) == 0 {
			if nendo.box(nendo.id("RowNoAudit"))({padding = {top = 4, bottom = 4}}) {
				nendo.text(
					tr("No audit log files."),
					{font = FONT_BODY, size = 12, color = TEXT_DIM},
				)
			}
		}
		for file, i in ui.audit_files {
			if nendo.box(nendo.id("AuditRow", u32(i)))(settings_row(true)) {
				if nendo.box(nendo.id("AuditRowCol", u32(i)))(
				{width = nendo.grow(), direction = .Column, gap = 4},
				) {
					if nendo.box(nendo.id("AuditFileName", u32(i)))(
					{width = nendo.grow(), clip = {x = true}},
					) {
						nendo.text(
							text_ellipsis(file.name, settings_body_width(ui) - 48, FONT_TITLE, 12),
							{font = FONT_TITLE, size = 12, color = TEXT, wrap = .None},
						)
					}
					nendo.text(file.label, {font = FONT_BODY, size = 12, color = TEXT_DIM})
				}
				if nendo.box(nendo.id("AuditDeleteAction", u32(i)))({}) {
					id := audit_delete_id(file.path)
					settings_button(
						id,
						ui.keys_confirm == id ? tr("Confirm delete") : tr("Delete"),
						DANGER,
					)
				}
			}
		}
		if len(ui.audit_files) > 0 {
			nendo.text(
				tr(
					"Deleting the file being recorded rotates it. Recording continues in a fresh file.",
				),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
		}
	}

	settings_group(tr("Graphics"))
	if nendo.box(nendo.id("AdvancedGraphicsGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowRenderer"))(settings_row(true)) {
			row_labels(
				tr("Renderer"),
				tr(
					"Try OpenGL or CPU if the window draws incorrectly. CPU draws without the graphics card and uses more processor time. Restart White Noise to apply a change.",
				),
			)
			if nendo.box(nendo.id("RendererChoices"))(
				settings_choices(nendo.id("RendererChoices")),
			) {
				for label, driver in RENDERER_LABELS {
					settings_option(
						"RendererChip",
						u32(driver),
						label,
						ui.prefs.renderer == driver,
					)
				}
			}
		}
		nendo.text(
			fmt.tprintf(tr("In use: %s."), rl.RendererInUse()),
			{font = FONT_BODY, size = 12, color = TEXT_DIM},
		)
	}
	settings_startup(ui)
	if nendo.box(nendo.id("AdvancedAgentsGroup"))(settings_box()) {
		settings_nav_row("SettingsAgents", tr("AI agents"), "")
	}
	settings_group(tr("Developer"))
	if nendo.box(nendo.id("AdvancedDeveloperGroup"))(settings_box()) {
		if nendo.box(nendo.id("RowDevMode"))({width = nendo.grow()}) {
			settings_check(
				"TgDevMode",
				ui.prefs.dev_mode,
				tr("Developer mode"),
				tr(
					"Shows diagnostics and MLS internals. Adds a Debug entry with account, key-packages, and group state.",
				),
			)
		}
		if ui.prefs.dev_mode {
			settings_divider()
			settings_nav_row("SettingsDebug", tr("Debug"), "")
			settings_divider()
			settings_nav_row("SettingsKP", tr("KP inspector"), "")
		}
	}
}

// Two-step delete id, keyed to the file path so a rescan that reorders
// the list cannot confirm a different row. A plain string dodges the
// indexed-id binding bug.
audit_delete_id :: proc(path: string) -> string {
	return fmt.tprintf("AuditDelete:%s", path)
}

// SDL's GPU renderer runs on Metal on macOS and Vulkan elsewhere. Product
// names, so not translated.
@(private = "file")
RENDERER_LABELS := [rl.Render_Driver]string {
	.Gpu      = ODIN_OS == .Darwin ? "Metal" : "Vulkan",
	.OpenGL   = "OpenGL",
	.Software = "CPU",
}

// ── Interactions ────────────────────────────────────────────────────

@(private = "file")
handle_link_prefs :: proc(ui: ^Ui_State) {
	for _, browser in MAP_BROWSER_NAMES {
		if nendo.pointer_over(nendo.id("MapBrowserChip", u32(browser))) {
			ui.prefs.map_browser = browser
			save_settings(ui)
			return
		}
	}
	for site, i in ui.prefs.trusted_sites {
		if nendo.pointer_over(nendo.id("TrustRemove", u32(i))) {
			delete(site)
			ordered_remove(&ui.prefs.trusted_sites, i)
			save_settings(ui)
			return
		}
	}
	if clicked("TrustForgetAll") {
		if armed(ui, "TrustForgetAll") {
			for site in ui.prefs.trusted_sites {
				delete(site)
			}
			clear(&ui.prefs.trusted_sites)
			save_settings(ui)
		}
	}
}

handle_advanced :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.settings_section == .Connection {
		handle_link_prefs(ui)
		return
	}
	for _, driver in RENDERER_LABELS {
		if nendo.pointer_over(nendo.id("RendererChip", u32(driver))) {
			ui.prefs.renderer = driver
			save_settings(ui)
			return
		}
	}
	if clicked("AuditRefresh") {
		audit_scan(ui, client)
		return
	}
	for file in ui.audit_files {
		id := audit_delete_id(file.path)
		if clicked(id) {
			if owned_arm(ui, id) {
				audit_delete(ui, client, file.path)
			}
			return
		}
	}
}

// ── Telemetry and audit settings ────────────────────────────────────

load_advanced :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if client == nil {
		return
	}

	telemetry: ^marmot.Diagnostics_Settings
	if marmot.diagnostics_settings(client, &telemetry) == .OK {
		ui.telemetry_enabled = telemetry.decision == .Granted
		marmot.diagnostics_settings_free(telemetry)
	}

	audit: ^marmot.Audit_Log_Settings
	if marmot.audit_log_settings(client, &audit) == .OK {
		ui.audit_enabled = audit.enabled
		marmot.audit_log_settings_free(audit)
	}

	audit_scan(ui, client)
}

// An explicit toggle grants the expanded scope; startup never grants consent.
set_telemetry :: proc(ui: ^Ui_State, client: ^marmot.Client, on: bool) {
	out: ^marmot.Diagnostics_Settings
	if client == nil ||
	   marmot.set_diagnostics_consent(client, on ? .Grant : .Decline, &out) != .OK {
		ui.telemetry_enabled = false // MDK fails closed if the receipt cannot be saved.
		set_status(ui, tr("Couldn't change diagnostics sharing. Please try again."), .Error)
		return
	}
	ui.telemetry_enabled = out.decision == .Granted
	marmot.diagnostics_settings_free(out)
}

// Flip the recorder.
set_audit :: proc(ui: ^Ui_State, client: ^marmot.Client, on: bool) {
	if client == nil {
		set_status(
			ui,
			fmt.aprintf(tr("Couldn't change audit logs. %s"), marmot.last_error()),
			.Error,
		)
		return
	}
	next := marmot.Audit_Log_Settings {
		enabled = on,
	}

	out: ^marmot.Audit_Log_Settings
	if marmot.set_audit_log_settings(client, &next, &out) != .OK {
		set_status(
			ui,
			fmt.aprintf(tr("Couldn't change audit logs. %s"), marmot.last_error()),
			.Error,
		)
		return
	}
	ui.audit_enabled = out.enabled
	marmot.audit_log_settings_free(out)

	audit_scan(ui, client)
}

// ── Audit-log files ─────────────────────────────────────────────────

audit_scan :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	// A fresh listing invalidates a pending delete. The id is also the
	// path, so a confirm that survived would still name the same file.
	keys_disarm(ui)
	for &f in ui.audit_files {
		delete(f.path)
		delete(f.name)
		delete(f.label)
	}
	clear(&ui.audit_files)
	ui.audit_scanned = true

	list: ^marmot.Audit_Log_File_List
	if client == nil || marmot.audit_log_files(client, &list) != .OK {
		return
	}
	defer marmot.audit_log_file_list_free(list)

	for i in 0 ..< int(list.len) {
		file := list.items[i]
		append(
			&ui.audit_files,
			Audit_File {
				path = strings.clone(string(file.path)),
				name = fmt.aprintf(
					tr("%s audit log"),
					account_label(ui, string(file.account_ref)),
				),
				label = audit_label(
					i64(file.size_bytes),
					file.has_modified_at_ms ? i64(file.modified_at_ms) : 0,
				),
			},
		)
	}
}

// "48.5 KB · 2026-08-24 · 17:04", or just the size when marmot reports
// no modification time.
audit_label :: proc(size_bytes: i64, modified_at_ms: i64) -> string {
	if modified_at_ms == 0 {
		return strings.clone(human_size(size_bytes))
	}
	stamp := time.unix(i64(local_seconds(u64(modified_at_ms))), 0)
	year, month, day := time.date(stamp)
	hour, minute, _ := time.clock_from_time(stamp)
	return fmt.aprintf(
		"%s · %04d-%02d-%02d · %02d:%02d",
		human_size(size_bytes),
		year,
		int(month),
		day,
		hour,
		minute,
	)
}

// marmot owns these files (it may be recording into one right now), so
// deletion goes through the runtime, which rotates instead of yanking.
audit_delete :: proc(ui: ^Ui_State, client: ^marmot.Client, path: string) {
	result: ^marmot.Audit_Log_Delete_Result
	if client == nil ||
	   marmot.delete_audit_log_file(
		   client,
		   strings.clone_to_cstring(path, context.temp_allocator),
		   &result,
	   ) !=
		   .OK {
		set_status(
			ui,
			fmt.aprintf(tr("Couldn't delete the audit log file. %s"), marmot.last_error()),
			.Error,
		)
		return
	}
	set_status(
		ui,
		result.still_recording ? tr("Deleted. Recording continues in a fresh file.") : tr("Audit log file deleted."),
		.Info,
	)
	marmot.audit_log_delete_result_free(result)

	audit_scan(ui, client)
}

// ── Observability routes ────────────────────────────────────────────

Observability :: struct {
	otlp_metrics_endpoint:  string,
	otlp_token:             string,
	audit_otlp_endpoint:    string,
	audit_otlp_token:       string,
	tenant:                 string,
	deployment_environment: string,
}

// `key = "value"` lines only; comments and anything else are skipped.
obs_parse :: proc(text: string, out: ^Observability) {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		trimmed := strings.trim_space(line)
		eq := strings.index_byte(trimmed, '=')
		if eq < 0 || strings.has_prefix(trimmed, "#") {
			continue
		}
		value := strings.trim(strings.trim_space(trimmed[eq + 1:]), `"`)
		switch strings.trim_space(trimmed[:eq]) {
		case "otlp_metrics_endpoint":
			out.otlp_metrics_endpoint = value
		case "otlp_token":
			out.otlp_token = value
		case "audit_otlp_endpoint":
			out.audit_otlp_endpoint = value
		case "audit_otlp_token":
			out.audit_otlp_token = value
		case "tenant":
			out.tenant = value
		case "deployment_environment":
			out.deployment_environment = value
		}
	}
}

// Public defaults, embedded write tokens, then an optional per-user override.
// Returned strings borrow the embedded text or the temporary file buffer.
obs_load :: proc(
	path: string,
	tokens := #load("../build/observability-tokens.toml", string),
) -> Observability {
	cfg := Observability {
		otlp_metrics_endpoint  = "https://otlp.ipf.dev/v1/metrics",
		audit_otlp_endpoint    = "https://otlp.whitenoise.chat/v1/logs",
		tenant                 = "whitenoise-linux",
		deployment_environment = "production",
	}
	obs_parse(tokens, &cfg)
	if path != "" {
		if data, err := os.read_entire_file(path, context.temp_allocator); err == nil {
			obs_parse(string(data), &cfg)
		}
	}
	return cfg
}

// Tell the runtime where telemetry and audit uploads would go. Borrowed
// inputs only, so everything here can live in the temp allocator.
apply_observability :: proc(client: ^marmot.Client) {
	if client == nil {
		return
	}
	cfg := obs_load(settings_path(filename = "observability.toml"))

	install_id: cstring
	marmot.telemetry_install_id(client, &install_id)
	defer if install_id != nil {
		marmot.string_free(install_id)
	}

	// Every resource attribute is required: one NULL and the runtime
	// rejects the whole route.
	resource := marmot.Relay_Telemetry_Resource {
		service_version         = APP_VERSION,
		service_instance_id     = install_id != nil ? install_id : "unknown",
		deployment_environment  = obs_cstr(cfg.deployment_environment, "development"),
		tenant                  = obs_cstr(cfg.tenant, "whitenoise-linux"),
		os_type                 = obs_os_type(),
		os_version              = obs_os_version(),
		device_model_identifier = obs_device_model(),
	}
	route := marmot.Relay_Telemetry_Runtime_Config {
		otlp_endpoint              = obs_cstr(cfg.otlp_metrics_endpoint),
		authorization_bearer_token = obs_cstr(cfg.otlp_token),
		resource                   = &resource,
	}
	if marmot.set_relay_telemetry_runtime_config(client, &route) != .OK {
		fmt.eprintfln("telemetry route rejected: %s", marmot.last_error())
	}

	// The delivery cursor is bound to the destination, shared with the
	// iOS and macOS apps; without a token the sender stays off.
	token := obs_cstr(cfg.audit_otlp_token)
	audit := marmot.Audit_Otlp_Config_V5 {
		enabled                    = token != nil,
		destination                = "whitenoise-audit-receiver",
		endpoint                   = obs_cstr(cfg.audit_otlp_endpoint),
		authorization_bearer_token = token,
	}
	audit_out: ^marmot.Audit_Otlp_Config_V5
	if marmot.set_audit_otlp_config_v5(client, &audit, &audit_out) != .OK {
		fmt.eprintfln("audit delivery config rejected: %s", marmot.last_error())
	}
	marmot.audit_otlp_config_v5_free(audit_out)

	source := marmot.Audit_Log_Source {
		hardware_model = obs_device_model(),
		platform       = obs_os_type(),
		app_version    = APP_VERSION,
	}
	source_out: ^marmot.Audit_Log_Source
	if marmot.set_audit_log_source(client, &source, &source_out) != .OK {
		fmt.eprintfln("audit source rejected: %s", marmot.last_error())
		return
	}
	marmot.audit_log_source_free(source_out)
}

obs_cstr :: proc(s: string, fallback: string = "") -> cstring {
	text := len(s) > 0 ? s : fallback
	if len(text) == 0 {
		return nil
	}
	return strings.clone_to_cstring(text, context.temp_allocator)
}

// Host facts (kernel release, DMI product name); "unknown" when the
// file is missing, since the runtime rejects a NULL attribute.
obs_file_cstr :: proc(path: string) -> cstring {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		return "unknown"
	}
	return obs_cstr(strings.trim_space(string(data)), "unknown")
}

@(private = "file")
obs_os_type :: proc() -> cstring {
	when ODIN_OS == .Windows {
		return "windows"
	} else when ODIN_OS == .Darwin {
		return "darwin"
	} else when ODIN_OS == .OpenBSD {
		return "openbsd"
	} else {
		return "linux"
	}
}

@(private = "file")
obs_os_version :: proc() -> cstring {
	when ODIN_OS == .Linux {
		return obs_file_cstr("/proc/sys/kernel/osrelease")
	} else when ODIN_OS == .OpenBSD {
		return obs_cstr(sandbox_os_version, "unknown")
	} else {
		version, ok := sysinfo.os_version(context.temp_allocator)
		return ok ? obs_cstr(version.full, "unknown") : "unknown"
	}
}

@(private = "file")
obs_device_model :: proc() -> cstring {
	when ODIN_OS == .Linux {
		return obs_file_cstr("/sys/devices/virtual/dmi/id/product_name")
	} else {
		return "unknown"
	}
}
