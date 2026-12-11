# Watcher
A read-only macOS dashboard for one question: how often is local AI actually called?

## Private first build
On an Apple Silicon Mac with macOS 14+ and Swift command-line tools:

    ./scripts/check.sh
    swift run Watcher

The window reads Ollama's current local access log at `~/.ollama/logs/server.log`. For a custom Ollama launch, start Watcher with `WATCHER_OLLAMA_LOG=/absolute/path/to/ollama.log swift run Watcher`. No proxy, admin access, Ollama change, or internet connection is needed.

Watcher counts logged POSTs to chat, generation, embeddings and supported compatible inference endpoints on that Ollama server. A 2xx response goes into the completed count and 4xx/5xx responses into the error count. These are observed HTTP requests, not sessions, people, distinct models, or proof that tokens were generated: an HTTP log cannot distinguish some warm-up or unload requests from real inference, or see runtimes outside that log. Health checks, metadata, pulls and other administrative calls are excluded. Streaming calls appear when the server logs the request, usually at completion. Model names and individual callers are intentionally not inferred.

The current log is read in bounded batches, with a maximum 4 MiB of initial backfill and 31 days of hourly totals retained. Rotation is recovered on the next poll, but unread lines in rotated-away logs can be missed. State stores only counts, last completion, local log path and byte cursor, under `~/Library/Application Support/Watcher/usage.json`; no prompt, response, client IP or raw log line is saved. Keep the log's time zone the same as the Mac's.

## Release gate
This build prioritizes usage counts. Hardware charts, other backends and model attribution are not implemented. Before release: a 72-hour soak including sleep/wake, Ollama restart and log rotation on Apple Silicon. Record idle CPU and resident memory at intervals and investigate sustained growth. Do not represent the prototype as having passed that soak.

To build a double-clickable developer app locally, run `./scripts/build-app.sh` and open `dist/Watcher.app` in Finder. This is an ad-hoc-signed local build, not a notarized release.
