# Service Manager for Agent

> A macOS menu bar app that makes local services created by AI agents **observable** and **manageable**.

AI agents such as Claude Code, Cursor and Trae constantly spin up local services — dev servers, MCP servers, bots, workers, data pipelines. Once the chat ends, those processes are scattered across terminals, with no shared view of what is running, what it costs, or how to stop it.

Service Manager for Agent gives every one of them a home: register the service once, then start/stop/restart it, watch CPU / GPU / memory / uptime, get alerts when it misbehaves, and let the agent itself manage its services through MCP, a local HTTP API or the `smctl` CLI.

![Main window](docs/screenshots/main.png)

## Highlights

- **Registry** — add services with command, working directory, URL, group and environment variables; group, pin and batch-manage them.
- **Lifecycle** — one-click start / stop / restart, launch at login, and automatic restart after a crash (up to 5 attempts).
- **Observability** — per-service CPU, GPU, memory and uptime; aggregated totals in the menu bar panel; system-wide CPU / GPU / memory / disk in the menu bar.
- **Alerts** — CPU / GPU / memory thresholds combined with a duration; delivered via Dock badge, system notification and Webhooks (generic JSON, WeCom, Bark, ServerChan).
- **Agent integration** — a token-protected local HTTP API, an MCP stdio server, and the `smctl` command line, so agents can register and manage the services they create.
- **Bilingual UI** — English and 简体中文, switchable at runtime.
- **Fully local** — configuration, logs and tokens never leave your Mac.

## Screenshots

| Settings | Service list |
| --- | --- |
| ![Settings](docs/screenshots/settings.png) | ![Services](docs/screenshots/main.png) |

## Requirements

- macOS 14 (Sonoma) or later
- Apple Silicon or Intel Mac (universal binary)

## Build from source

```bash
git clone https://github.com/yangshl/service-manager-for-agent.git
cd service-manager-for-agent
./scripts/build.sh
open "dist/Service Manager for Agent.app"
```

`build.sh` produces a universal (arm64 + x86_64) app and a DMG under `dist/`. The app is ad-hoc signed, not notarized — on first launch use right-click → Open, or remove the quarantine flag:

```bash
xattr -dr com.apple.quarantine "dist/Service Manager for Agent.app"
```

## Usage flow

1. **Add a service** — provide the start command, an absolute working directory, and optionally a URL, group, stop command, environment variables and notes. You can also let your agent register it for you (see below).
2. **Start it** — the list shows live status and PID; output is written to a per-service log file.
3. **Observe it** — metric chips show CPU / GPU / memory / uptime; the menu bar panel aggregates all running services.
4. **Set alerts** — pick CPU / GPU / memory thresholds and a duration, then choose Dock badge, system notification and/or Webhook.
5. **Manage from anywhere** — the menu bar icon and the Dock context menu open the service list, the main window and Quit.
6. **Read logs** — open the log viewer from the row menu, or open the log file directly.

## Connect your AI agent

### MCP (stdio)

Paste this into the MCP configuration of your client (Cursor, Claude Desktop, Trae, …):

```json
{
  "mcpServers": {
    "service-manager": {
      "command": "/Users/<you>/Library/Application Support/ServiceManager/bin/smctl",
      "args": ["mcp"]
    }
  }
}
```

Available tools: `list_services`, `start_service`, `stop_service`, `restart_service`, `add_service`, `remove_service`, `get_logs`, `get_metrics`.

The app must be running; `smctl` reads the local token automatically.

### Local HTTP API

The API listens on `127.0.0.1` only and every request must carry the token from **Settings › Local API** in the `X-API-Token` header (default port `47821`).

```bash
TOKEN=$(cat "$HOME/Library/Application Support/ServiceManager/api_token.txt")

# List services with metrics
curl -s -H "X-API-Token: $TOKEN" http://127.0.0.1:47821/services

# Register a service created by an agent
curl -s -X POST -H "X-API-Token: $TOKEN" -H "Content-Type: application/json" \
  -d '{"id":"my-api","name":"My API","command":"npm run dev","workingDirectory":"/Users/you/code/api","group":"Web"}' \
  http://127.0.0.1:47821/services

# Start / stop / remove
curl -s -X POST -H "X-API-Token: $TOKEN" http://127.0.0.1:47821/services/my-api/start
curl -s -X POST -H "X-API-Token: $TOKEN" http://127.0.0.1:47821/services/my-api/stop
curl -s -X DELETE -H "X-API-Token: $TOKEN" http://127.0.0.1:47821/services/my-api
```

Other endpoints: `GET /health`, `GET /alerts`, `GET|POST /groups`, `POST /actions`, `GET /services/{id}/logs?lines=200`.

### CLI

```bash
smctl status
smctl start my-api
smctl add --id my-api --name "My API" --command "npm run dev" --dir /Users/you/code/api
smctl logs my-api --lines 200
smctl metrics
```

## Menu bar and display modes

- **Dock and menu bar**, **Dock only**, or **menu bar only**.
- Each system metric (CPU / GPU / memory / disk) can be enabled independently with its own refresh interval.
- The menu bar panel lists running services first, grouped, with live metrics and quick actions.

## Language

**Settings › General › Language** offers *System*, *简体中文* and *English*. The change applies instantly and is persisted in `state.json`.

## Data and privacy

| Path | Description |
| --- | --- |
| `~/Library/Application Support/ServiceManager/state.json` | Services, groups and settings |
| `~/Library/Application Support/ServiceManager/Logs/<id>.log` | Per-service output |
| `~/Library/Application Support/ServiceManager/api_token.txt` | Local API token (`0600`) |
| `~/Library/Application Support/ServiceManager/bin/smctl` | Stable CLI path used by MCP clients |

Nothing is uploaded anywhere; Webhook delivery happens only if you configure a Webhook channel.

## Project layout

```
Sources/ServiceManager        SwiftUI app (main window, menu bar panel, settings)
Sources/ServiceManagerCore    Models, storage, runtime, metrics, API router, localization
Sources/smctl                 Command-line and MCP stdio client
Resources/*.lproj             English and Simplified Chinese strings
scripts/build.sh              Universal build + DMG packaging
```
