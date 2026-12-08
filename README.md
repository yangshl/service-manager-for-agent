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

## Make your AI agent register services automatically

Registering services by hand is optional — the real goal is to let the agent do it. Add the rule below to your agent's instruction file so every long-running local service it creates shows up in Service Manager.

The app must be running (menu bar icon visible) so `smctl` can reach the local API. The stable CLI path has no spaces in the app name, so MCP clients keep working after the app is renamed, moved or rebuilt.

### Rule to paste into your agent

```markdown
## Local services

Whenever you start a long-running local service (dev server, MCP server, worker,
bot, app backed by a database, etc.), register it with Service Manager instead
of leaving it in a bare terminal.

- CLI: "$HOME/Library/Application Support/ServiceManager/bin/smctl"
- Check first: run `smctl status` and reuse/update the existing entry instead
  of registering a duplicate.
- Register:
  smctl add --id <slug> --name "<Name>" --command "<start command>" \
    --dir <absolute working directory> [--url <http(s) URL>] \
    [--group <Group>] [--restart] [--env KEY=VALUE]
- Start and stop it through the manager: `smctl start <id>` / `smctl stop <id>`.
- `<slug>` must be 2-64 characters, start with a letter or digit, and contain
  only letters, digits, `.`, `_` and `-`.
- `--dir` must be an existing absolute path; never use `~` or a relative path.
- Prefer the MCP tools when they are available: list_services, add_service,
  start_service, stop_service, restart_service, get_logs, get_metrics.
- Report the service id and URL when you are done.
```

### Where to add it

| Agent | Instruction / rule location | MCP configuration |
| --- | --- | --- |
| **Claude Code** | `CLAUDE.md` at the repo root, or `~/.claude/CLAUDE.md` for all projects | `claude mcp add service-manager -- "/Users/<you>/Library/Application Support/ServiceManager/bin/smctl" mcp` |
| **Claude Desktop** | Project/global instructions, or a paragraph in the conversation | `~/Library/Application Support/Claude/claude_desktop_config.json` (`"command"` = absolute `smctl` path, `"args": ["mcp"]`) |
| **Cursor** | `.cursor/rules/service-manager.mdc` (project rules) | `.cursor/mcp.json` (same `mcpServers` block) |
| **Trae** | Settings › Rules (user or project rules), e.g. `.trae/rules/service-manager.md` | Settings › MCP › Add, same `mcpServers` block |
| **WorkBuddy** | Custom instructions / project memory — paste the rule text above | If it can run shell commands, the rule is enough; otherwise add it as an MCP server |
| **Codex, Windsurf, Cline, …** | Any global or project instruction file (`AGENTS.md`, `WIND_BREEZE` rules, custom instructions, …) | Use the same `mcpServers` block if MCP is supported |

### Verify it worked

```bash
# The agent should have registered something like this
smctl status

# It should also be visible in the app and the menu bar panel
open "dist/Service Manager for Agent.app"   # or /Applications for an installed build
```

Tip: when an agent only has shell access, the rule above is sufficient — `smctl` talks to the running app over the local API, so the service is registered, started, monitored and alertable exactly as if you had added it in the UI.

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

## Accessing the internet freely subscription

1 day free Unlimited data  https://E821CC.mljsq.vip
