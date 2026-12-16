<sub>REFERENCE&ensp;·&ensp;DIAGNOSTICS</sub>

# Timing diagnostics

### 78 operations, 37 stages, and a p95 that names its bucket's upper bound.

Debug > Timings shows where the app spends its time, for this process only. Nothing leaves your machine unless you turn on sharing.

<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="../assets/docs/timings-routes-narrow-dark.svg">
  <source media="(max-width: 600px)" srcset="../assets/docs/timings-routes-narrow-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="../assets/docs/timings-routes-dark.svg">
  <img alt="Where timing data goes. This process: counters for 78 MDK operations and 37 Linux stages fill up across all accounts, keep nanosecond totals locally, and reset on restart or module reload. Debug > Timings: you click Refresh and Copy JSON, empty metrics show zero samples, and WN_TIMINGS writes the JSON on normal exit. With consent: MDK exports aggregate histograms over OTLP in whole milliseconds to otlp.ipf.dev/v1/metrics, never to the audit receiver." src="../assets/docs/timings-routes-light.svg" width="880">
</picture>

## Open Debug > Timings

The pinned MDK includes the timing work from marmot-protocol/mdk#1760.

1. Enable Developer mode in Settings > Advanced.
2. In **Advanced**, open **Debug > Timings** and click **Refresh**.
3. Copy JSON exports all **78 distinct operation distributions**.

The names are listed explicitly in `app/timings.odin`, matching the C snapshot in `marmot/marmot.odin`. Empty metrics stay visible with zero samples and null mean/p95, so you can tell unexercised paths from measured zeroes.

## Reading one operation

Each operation reports samples, successes, failures, total milliseconds, mean milliseconds, the p95 bucket upper bound, and overflow count.

- **The p95 is a histogram bound.** It is not an exact percentile. A null p95 with samples means its rank falls in the unbounded overflow bucket.
- **Counters cover this process.** They span all accounts; restart the app for a fresh baseline.
- **Nested stages overlap.** Do not sum their means into an end-to-end total.

## Uploads need your consent

**Share usage and diagnostics** in **Settings > Privacy & storage** grants MDK's combined consent. Existing relay-only consent requires a new decision. Turning sharing off stops exports. Audit logging has a separate switch in **Advanced**.

The app configures its route before starting MDK and builds marmot-c with `otlp-export`; cached bundles without that feature are rebuilt.

MDK exports its fixed set of aggregate timing histograms and counters to the configured `otlp_metrics_endpoint`, by default `https://otlp.ipf.dev/v1/metrics`.

- **No per-operation filter.** The runtime does not offer a per-operation export filter.
- **`otlp_export` means ready, not delivered.** The local report's field describes readiness, not delivery acknowledgement.
- **No contents or IDs.** Raw message contents and account/group IDs are not timing dimensions. Resource metadata includes a consent-scoped installation ID; relay diagnostics also include relay labels.

> [!WARNING]
> The audit receiver's `/v1/logs` route accepts MDK's v5 audit records, not OTLP metrics. Do not send timing JSON there.

Production retention and server ingestion were not verified by local tests.

### Collector configuration

The app starts with public defaults, then loads the write tokens embedded from generated `build/observability-tokens.toml`.

| Key | Default |
| --- | --- |
| `otlp_metrics_endpoint` | `https://otlp.ipf.dev/v1/metrics` |
| `audit_otlp_endpoint` | `https://otlp.whitenoise.chat/v1/logs` |
| `tenant` | `whitenoise-linux` |
| `deployment_environment` | `production` |
| `otlp_token`, `audit_otlp_token` | Embedded write tokens |

An optional per-user `observability.toml` overrides only the keys it names. It lives in the same directory as `settings.json`:

| Platform | Path |
| --- | --- |
| Linux | `$XDG_CONFIG_HOME/whitenoise/observability.toml`, or `~/.config/whitenoise/observability.toml` when `XDG_CONFIG_HOME` is unset or empty |
| macOS | `~/Library/Application Support/whitenoise/observability.toml` |
| Windows | The LocalAppData known folder, then `whitenoise/observability.toml` |

macOS and Windows use their native config directory, not `XDG_CONFIG_HOME`. The app does not read configuration from its data directory or the repository. A missing or unreadable override leaves the embedded configuration intact.

The accepted keys are the six in the table above. Use one `key = "value"` assignment per line; lines beginning with `#` are comments. An empty value overrides the embedded value too.

- **Protect credentials.** Use mode 0600 on Unix or an equivalent user-only ACL on Windows.
- **Routes are not consent.** Uploads still require the matching setting in **Privacy & storage** or **Advanced**.

<details>
<summary><b>The thirteen histograms to chart first</b></summary>

Prioritize these OTLP histograms when building a metrics view:

| Measurement | OTLP histogram |
| --- | --- |
| Send queue contention | `app_outbound_message_queue_wait_duration_ms` |
| Optimistic local projection | `app_outbound_message_local_projection_duration_ms` |
| Durable local acceptance | `app_outbound_message_local_accept_duration_ms` |
| Relay publication | `app_outbound_message_publish_duration_ms` |
| Caller response | `app_outbound_message_response_duration_ms` |
| Inbound processing | `app_inbound_delivery_projection_duration_ms` |
| Outbound presentation | `app_host_outbound_message_visible_duration_ms` |
| Inbound presentation | `app_host_inbound_message_visible_duration_ms` |
| Account readiness | `app_account_worker_readiness_duration_ms` |
| Group creation | `app_group_create_total_caller_latency_duration_ms` |
| Media queue wait | `app_media_download_queue_wait_duration_ms` |
| Media first byte | `app_media_download_first_byte_duration_ms` |
| Media transfer | `app_media_download_body_transfer_duration_ms` |

</details>

## Host measurement boundaries

| Metric | Starts | Ends | Notes |
| --- | --- | --- | --- |
| `host_splash_ready` | After vault unlock, before booting the runtime | First foreground application frame presented | Includes synchronous boot work; excludes password-entry time. |
| `host_foreground_local_ready` | A foreground transition observed in the frame loop | That frame presented | Host update/layout/draw time, not relay catch-up or full startup. |
| `host_outbound_message_visible` | Queueing a new text or attachment send | Its optimistic row intersects the timeline viewport in a presented foreground frame | Retrying does not restart it. Sends that settle before their optimistic row is drawn produce no sample. |
| `host_inbound_message_visible` | A chat-list change naming a new incoming message | Its row intersects the timeline viewport in a presented foreground frame | Selected conversation only. Initial history, polling-only discoveries, edits, and rows not presented produce no samples. |

`host_inbound_message_visible` is a sampled host-render metric: coalesced stream updates can omit intermediate messages.

Message visibility includes any wait for foregrounding or scrolling to the row. Compare it with projection timings to separate that wait from processing.

Visibility means SDL presentation of a row intersecting the viewport. It cannot establish compositor scanout, actual reading, recipient delivery, or whether another window obscures part of the app. Host milestones record success only on presentation; missing observations are not counted as failures.

Run `just test` for report/percentile/viewport checks, and `build/smoke <fresh-empty-directory>` for real C snapshot and consent checks. The smoke test never starts the runtime or uploads telemetry.

## Linux stages

Debug > Timings also includes `linux_performance`, with 37 fixed stages.

- **Each stage reports.** Sample count, sum, min, max, mean, p50/p95/p99 upper bounds, and overflow.
- **Totals keep nanoseconds.** They display as fractional milliseconds.
- **Buckets are powers of two.** The local histogram uses powers of two microseconds through 67,108.864 ms; larger samples enter overflow. Empty values and overflow percentiles are null.
- **Counters reset.** On process start or development module reload.

All 37 stages also feed MDK's consent-controlled OTLP exporter to the configured IPF endpoint. They are MDK's host-performance operations after `CONVERSATION_COMPOSER_READY`: 28 shared across platforms and nine Linux-specific (`linux_*`). They use the same installation metadata, route, retry policy, and sharing switch as the original timings. No separate uploader or consent is added.

> [!NOTE]
> The C API accepts whole milliseconds, so exported samples truncate below one millisecond and use MDK's histogram bounds. Use the local report for sub-millisecond comparisons. Stage spans include error and early returns but always report `Success`, so exported success counters count samples, not successful actions.

<details>
<summary><b>How a stage maps to MDK's exporter</b></summary>

MDK exports each stage through its runtime registry as `app_runtime_host_<stage>_*` series (started, completed, outcome counters, and `_duration_ms`), and lists it by `host_<stage>` in the C snapshot's `runtime_operations`. Local stage names match MDK's, and `Local_Timing` keeps MDK's order so each stage maps to its C value by offset. The upstream catalog defines each boundary: `docs/marmot-architecture/runtime-latency-telemetry.md` in `vendor/mdk`.

Startup samples are buffered until client construction. Collection becomes local-only at runtime shutdown. Turning off sharing stops remote export, while local diagnostics remain available, as with the original timings.

</details>

| Stages | Boundaries |
| --- | --- |
| `linux_startup_before_vault`, `linux_startup_after_vault` | App entry to the vault gate, then post-unlock runtime boot to first normal frame presentation. Password-entry time is excluded. |
| `window_init`, `fonts_init`, `runtime_init` | Window/renderer initialization, font initialization, and runtime boot including account loading. |
| `account_load`, `account_switch` | Account snapshot/setup and synchronous account switch work. |
| `frame_update` | After SDL event polling through worker drains, input preparation and media advancement, before layout. |
| `frame_layout` | Layout builds and scroll correction, including rebuilds. |
| `frame_draw`, `frame_present` | Render-command submission and SDL present respectively. Present can include compositor/vsync wait; neither measures GPU completion. |
| `linux_frame_until_present` | After event polling through normal frame presentation. Excludes post-present handlers and idle sleep. |
| `linux_frame_post_present`, `linux_frame_idle_wait` | Post-present drains and input handlers, then intentional idle sleep measured separately. |
| `chat_list_load`, `contacts_load`, `archived_chat_list_load`, `profile_load`, `profile_read` | Synchronous reads/projection; cached profile no-ops are excluded. |
| `timeline_open`, `timeline_page`, `timeline_handoff`, `timeline_apply` | Subscription/initial snapshot, cursor reads, latest snapshot publication-to-UI handoff, and UI projection. Subscription idle waits are excluded. |
| `message_send` | Send worker execution including uploads/runtime calls and cleanup, excluding thread scheduling. |
| `message_search`, `conversation_search` | Global message search and sidebar conversation filter worker execution, including failed or cancelled partial searches; excludes debounce/queue wait. |
| `media_queue_wait`, `media_prepare` | Enqueue-to-worker-start, then the worker's load/decode/cleanup. |
| `media_load`, `media_cache_read`, `media_decode`, `media_apply` | Cache/download work, successful cache reads, decode/preparation, and UI texture/view installation. Cache reads are a subset of loads. |
| `linux_vault_derive_key`, `linux_vault_open`, `linux_vault_create`, `linux_vault_persist`, `settings_save` | Key derivation, vault operations and settings persistence, including failures. No paths or secret values are recorded. |

Screenshot-exit frames contribute update/layout/draw samples but skip the normal presentation and post-present measurements. Nested spans overlap; their sums are not elapsed wall time. Collection itself adds clock reads and mutex updates and is included in outer spans.

### Recording a comparison

For automated runs, this writes the local Linux report on normal exit, including screenshot runs:

```sh
WN_TIMINGS=/absolute/path/timings.json build/app
```

The report can also be copied alongside MDK counters from Debug > Timings. Record the build, hardware, renderer/display, window size, dataset, workload, network, cache state, sample counts, and warm-up policy with each comparison. Run the same workload on the other apps before making comparative claims.

<sub>[Back to the README](../README.md#further-reading)</sub>
