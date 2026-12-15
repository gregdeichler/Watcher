# Watcher
A native macOS dashboard for how often local AI gets called and what it costs the Mac.

Watcher 0.4.0 Developer Preview puts observed inference request volume first, with selectable 24-hour and 7-day charts, completed requests and errors, and the time of the last completed request. The dashboard also shows rolling live graphs for CPU, GPU, used memory estimates; per-core CPU activity; swap; memory pressure; thermals; a machine-specific hardware banner; and separate model inventories. Unreported GPU counters stay unavailable rather than displaying fake zeros. Power and GPU frequency are not collected by this build.

## Use on a Mac

Open the built app on Apple Silicon with macOS 27 or later. The local Ollama desktop app normally logs to `~/.ollama/logs/server.log`. For a custom Ollama launch, use **Choose Log**. You may also select a Common/Combined HTTP access log from your inference server or reverse proxy. Only this file drives the chart. Use a dedicated access log without prompts or credentials. Accessing a remote model list does not import request counts.

**Model Servers** checks Ollama (local 11434), LM Studio (local 1234) and OpenAI-compatible model lists (local 1234, 8080 and 8000). You can turn off the three additional local checks and configure an explicit HTTP(S) origin, including its port. Use HTTPS or a trusted private network. One user-specified address is remembered; clear it to remove it. No credentials, redirections, or inference requests are used. Ollama /api/ps and LM Studio /api/v1/models loaded instances indicate residency, not usage. OpenAI-compatible /v1/models entries only show availability, even on llama.cpp or MLX servers. Inventories are limited to 256 compatible models per host and 512 KiB per response. Multiple endpoints can describe the same model. No proxy, administrator access, or internet connection is needed. Pause and Keep on Top are available in the toolbar.

The completed count is logged 2xx POSTs to chat, generation, embeddings, and supported compatible inference endpoints. The chart separates 4xx/5xx errors. Counts aren't distinct users or proof that tokens were generated: an access log cannot always distinguish inference from warm-up or unload calls, and calls outside the selected log are not counted. Health checks, metadata, pulls and other administrative calls are excluded. Streaming calls normally appear when the server finishes logging them.

History is based on observed log records. It backfills up to the most recent 4 MiB of the selected log and can miss unread lines moved away by rotation. Times use the Mac’s local timezone; logs without UTC offsets cannot disambiguate the repeated hour on fall-back day. Hour boundaries are UTC-aligned, which affects display in time zones with fractional-hour offsets.

The reader works in bounded batches, keeps up to 31 days of hourly counts on disk, and retains only about two minutes of hardware samples in memory. It stores only aggregate counts, timestamps and log-reading position locally, never prompts, responses, clients, or raw logs. App settings and checkpoints live in the user’s Library. Memory is estimated non-reclaimable unified RAM, not Ollama RAM; Ollama’s model memory values are runtime-reported estimates.

## Build and verify

On a Mac with Swift command-line tools:

    ./scripts/check.sh
    ./scripts/build-app.sh

Then open `dist/Watcher.app` in Finder. This is an ad-hoc-signed development build, not a notarized release. To test the parser read-only against a real Ollama access log, set `WATCHER_SMOKE_LOG` to the absolute path and run `./scripts/check.sh`.

Before a stable release, run a 72-hour soak covering sleep/wake, Ollama restart, and log replacement on Apple Silicon. Record idle CPU and memory periodically and investigate sustained growth.

### Activity redesign (0.4)

Usage comes first: observed inference requests, last success, request history, and a source panel. An unavailable log has no numerical zero. A readable log with dated history and no observed inference renders zero for the selected period. A readable but unproven feed remains unknown. Model discovery is still separate from usage, and this release does not collect requests remotely.

Use Tab to focus the chart interval buttons and Space to advance or go back. Hover is optional. No continual decorative animation was added. Request chart sparkline data remains bounded by the existing reader. The redesign uses [Impeccable’s native audit](https://github.com/pbakaus/impeccable/blob/main/skill/reference/audit.native.md) and [Emil’s Break UI](https://aiforui.dev/skills/break-ui) as review references, not dependencies.
