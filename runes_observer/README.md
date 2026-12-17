# Runes Observatory

A **Rails 8.1 / Ruby 4.0.4** app that watches the Runes MQTT fabric and
shows what the fleet is doing — and, since the workspace update
(`docs/WORKSPACE_PLAN.md`), acts on it:

- **Workspace** (`/`) — one page with the live feed, the fleet board, the
  running agents and the recent runs together.
- **Fleet** — which agents are running, which are stale, and which have
  ended (Last Will), with their tools, workspace and last-seen age.
- **Live packet feed** — every PUBLISH on `runes/#`, newest first,
  expandable to the raw JSON payload (a bounded summary inline; the full
  body at `/packets/:id`). `?fields=1` returns structured columns only (no
  rendered HTML and no aggregate stats) for non-DOM consumers (the theatre).
- **Agent view** — click an agent for its card, its **interactions**
  (grouped by `request_id`, with the whole prompt → progress → response →
  journal timeline, paginated), and its recent packet history.
- **Packet log** — filter by agent, kind, request, topic and payload text,
  or by recency.
- **Interaction view** — one screen per request.
- **Ingest health** — is anything actually watching the bus?
- **Board** (`/board`, `/board.mmd`) — planned / working / done, folded
  from packets.
- **Plan** (`/plan`) — epics and missions from the workspace `docs/` dir
  (the files the TUI's `/plan` writes), each mission with its `.mmd` board.
  Write actions: new epic, "plan this epic" (publishes the `mode: "plan"`
  envelope to `runes/prompts`), and drag-and-drop card moves that re-render
  the mission `.mmd` through `Runes::Kanban`, journal the move and announce
  `runes/board/moved`.
- **Documents** (`/documents`) — content-addressed uploads (SHA-256
  addressed, the harness `Runes::DocStore` layout), served with the address
  re-validated, HTML sandboxed; announced on the fabric as
  `runes/docs/added`. Packets referencing a stored sha link to the doc.
- **Connectors** (`/connectors`) — named MQTT broker profiles: probe (reads
  retained `$a2a` cards) and activate. Activating bumps
  `ingest_statuses.connector_epoch`; the ingest process rebuilds its
  transport onto the new broker without a restart. One active broker per
  observer; with no active profile the `RUNES_MQTT_*` env vars are used.
- **Theatre** (`/theatre`, `/wall`) — all agents in one live SVG graph
  (observed fleet + declared fleet as dashed), with message particles
  animated from `/feed`.

**Write paths are fail-closed**: every non-GET route requires
`RUNES_OBSERVER_TOKEN` (`Authorization: Bearer <token>`, or HTTP Basic with
the token as password), constant-time compared. With no token configured,
writes return 403 until the deployment explicitly opts into a trusted local
demo with `RUNES_OBSERVER_ALLOW_INSECURE_WRITES=1`. GET/HEAD stay open.
A valid token skips CSRF for API writes; browser forms still use the CSRF
token. Every non-GET request writes a structured `[observer][audit]` line
(method, route, status, actor mode, remote IP) without credentials/body.

![The workspace: live feed, board, agents and runs in one page](../docs/images/workspace.png)

![The theatre: all agents in one live graph, particles from the feed](../docs/images/theatre.png)

*Both captured from a `runes:demo` seed (headless Chrome, 1600×1000). The
workspace is `/`; the theatre is `/theatre` (`/wall` for the kiosk).*

## Quick start

```bash
cd runes_observer
bundle install
bin/rails db:prepare

# 1) a broker — mosquitto, or the Runes embedded one
mosquitto -p 1883 &
#   or: (cd .. && bundle exec ruby demo/broker.rb 1883)

# 2) the ingest process (long-running)
bin/runes-ingest                  # RUNES_TRANSPORT=auto: mqtt5 → mqtt311 → inproc

# 3) the web UI
bin/rails server -p 3100
# → http://127.0.0.1:3100
```

`RUNES_TRANSPORT` chooses the ingest's adapter. `mqtt5` (the default choice on
a modern broker) and `inproc` need no client gem at all; `mqtt311` is the one
adapter that needs `gem "mqtt"` in this app's Gemfile — the ingest says so
explicitly and keeps retrying rather than dying if it is missing.

No broker handy? Either watch only this process — `RUNES_TRANSPORT=inproc
bin/runes-ingest` — or seed a realistic session through the same code path the
live ingest uses and browse it immediately:

```bash
bin/rails runes:demo        # 2 agents (one running, one ended), 35 packets
bin/rails server -p 3100
```

Publish a live interaction at any time: a card, status, prompt envelope,
progress, response, journal entry and a tool RPC to `127.0.0.1:1883` are
all classified and stored.

## How it works

```
   the fabric ──runes/#──▶ FabricIngest ──▶ PacketClassifier ──▶ PacketRecorder ──▶ SQLite
(mosquitto / embedded /       (bin/runes-ingest)  (topic → kind/agent/request)      │
 in-process hub)                                                                     ▼
                      browser ◀── Stimulus /feed poller ◀── PacketsController ──▶ views
```

- `FabricIngest` subscribes to `runes/#` and `$a2a/#` **through
  `Runes::Transport`** — the same seam the fleet publishes through — so the
  observer sees what the transport sees: MQTT 5 `correlation_id`,
  `response_topic` and `user_properties`, plus `qos` and `retain`.
  `RUNES_TRANSPORT` picks the adapter (`mqtt5`, `mqtt311`, `inproc`; default
  `auto` = mqtt5 → mqtt311 → inproc) and `inproc` runs the whole observatory
  with no broker at all, which is how its own tests drive it. It reconnects
  with backoff — a drop shorter than `DISCONNECT_GRACE_S` is the adapter's own
  business, mirrored from its `on_health` — and writes its health into
  `ingest_statuses` so the UI can show whether, and via what, the bus is being
  watched.
- `PacketClassifier` maps a topic to a `kind` and extracts
  `agent_id` / `request_id` / `event` / `tool` from the topic and the JSON
  payload. It mirrors the Runes topic map; unknown topics are stored as
  `other` rather than dropped. The Phase 16 deletion of the claim/lease
  protocol is mirrored here: there is no claim/started/session vocabulary.
- `PacketRecorder` is the single write path — live ingest and the demo
  seeder both go through it, so the UI can never show rows the recorder
  would not have produced. It also updates the agent row (card metadata,
  online/offline, last seen, packet count), repairs non-UTF-8 payloads to
  valid UTF-8 (flagging the row `scrubbed`), backfills a request's
  `agent_id` when the executor becomes known (the journal entry's `agent`,
  or a delegation envelope's `from`), and prunes on a schedule.
  The ingest drops a single message it cannot store — counted in
  `ingest_statuses.packets_dropped` — instead of tearing down the
  connection.
![The fleet board: Planned / Working / Done, with cards for each workflow step and its duration](../docs/images/board.png)

*The board after a `prospect_pipeline.rb` run: 40 cards in Done, each naming its
rune and duration. (Planned and Working are empty because the run finished —
the engine names a step when it starts, not before.)*

- `BoardController` (`/board`) is the **fleet board**: three columns —
  Planned / Working / Done — folded from the packet stream by
  `Board::Kanban`. No new ingestion and no guessing: `plan_ready` announces N
  steps (cards named `step N`, because the planner does not publish their names
  until each starts), a written mission and an addressed A2A task are planned
  work, `prompt_received`/`step_start`/`mission_step_start` are Working,
  `step_end`/`prompt_complete`/mission verdicts and every journal entry are
  Done. A card keeps one identity across its life, so a planned step *moves*;
  a card quiet for over 30 minutes stays in Working, flagged — quiet is not
  finished. The board is generated as **Mermaid `kanban` text** and rendered by
  a vendored Mermaid (`vendor/assets/mermaid.min.js`, MIT; see
  `mermaid.LICENSE.txt`), with the server-rendered HTML board left in place
  when JavaScript is off or Mermaid fails. `GET /board.mmd` returns the same
  diagram as `text/plain`, which is the point: an agent, a harness or
  `bin/runes-replay` can read the fleet's work state without a browser.
- `SecurityController` (`/security`) answers *what was refused*: every
  capability denial the fleet publishes on `runes/guard/denied`, counted by
  hour/24 h/all-time, grouped by tool and agent with filters, each row linking
  to the packet that recorded it. Together with the signature panel beside it,
  the page is the whole security question — who published, and what was
  blocked. The dispatcher attaches a `Runes::GuardTelemetry` sink to its
  transport automatically; `bin/runes-workflow` does the same for
  `RUNES_WORKFLOW_POLICY` refusals when `RUNES_TELEMETRY` is set.
- `ObserverSignature` answers *who really published this*: every payload is
  checked against `Runes::Security::Envelope` + `TrustStore` and stored as
  `unsigned`, `verified`, `untrusted` or `invalid` with the signing key's
  fingerprint. `ImpersonationDetector` turns that history into findings — one
  `agent_id` under two keys, or a key the trust store does not hold for the
  agent it claims to be. Nothing here blocks traffic; the observer reports.
- `JournalTail` is the **second source**. The harness publishes every
  prompt-lifecycle end on `runes/_log/prompts` *and* appends the same payload
  to a durable JSONL journal (`<repo>/log/journal.jsonl`, rotated at 10 MB), so
  the file is the only history that survives a broker restart or a stopped
  observer. The tail follows inode + offset, emits only complete lines, and
  re-reads from zero on rotation or truncation — and before storing a line it
  asks whether that exact `(topic, payload)` row already exists, so an entry
  heard on the bus is never stored twice. Off with
  `RUNES_OBSERVER_JOURNAL=off`; point it elsewhere (including at a path that
  does not exist yet) by naming a file.
- The web process **polls** `GET /feed?after_id=…` (JSON) from a small
  Stimulus controller and prepends rows rendered by the same partial as the
  first page. Every list view serves only a bounded payload summary
  (2 KiB); the full body lives at `/packets/:id`. SQLite WAL lets the
  ingest write while the UI reads; no message broker is needed between the
  two Rails processes.

## Data model

| Table | Purpose |
|---|---|
| `agents` | one row per observed agent: card metadata, `state` (online/offline/unknown), first/last seen, packet count |
| `packets` | every observed PUBLISH: topic, payload (≤256 KiB), classified `kind`, `agent_id`, `request_id`, `event`, `tool`, timestamps, `run_id`, the transport's view (`qos`, `retain`, `correlation_id`, `response_topic`, `user_properties`), and the signature verdict (`signature_state`, `key_fingerprint`) |
| `ingest_statuses` | singleton row: connected?, broker, transport, last message, packets this run, packets dropped, reconnects, publisher lag, last error |

## A2A topics

The harness also speaks the A2A-over-MQTT profile (`lib/runes/a2a.rb`), and
the observer classifies those topics into the same feed and agent views:

| Topic | Kind | What the observer shows |
|---|---|---|
| `$a2a/v1/discovery/<org>/<unit>/<agent_id>` | `a2a_card` | The retained Agent Card for `<agent_id>`. Its Runes facts (`kind`, `workspace`, `tools`) live under `x-runes`; the classifier lifts them onto the top level, so the fleet row is populated exactly like a legacy card. Presence (`online`/`offline`/`lwt`) rides on the MQTT 5 `a2a-status` user property, so a retained card never flips the agent's state. |
| `$a2a/v1/tasks/<org>/<unit>/<agent_id>` | `a2a_task` | An addressed task for `<agent_id>`: it appears in the packet feed and that agent's packet history, with `request_id` taken from the payload's `request_id`/`taskId` when present. |

MQTT wildcards never match `$`-prefixed topics, so the ingest must subscribe
to `$a2a/#` in addition to `runes/#` for these packets to be seen.

`runes/guard/denied` is classified as `guard_denied` and is the only topic that
carries a refusal: `{tool, action, resource, agent, phase, at}`. The `/security`
page groups those into tools, agents and actions.

## Rake tasks

```bash
bin/rails runes:ingest               # run the subscriber in the foreground
bin/rails runes:demo                 # seed a demo session (RUNES_OBSERVER_RESET=0 to append)
bin/rails runes:stats                # agents/packets/kinds + ingest health
bin/rails runes:prune[7]             # drop packets older than 7 days, then cap the table
bin/rails runes:reset                # delete every observed packet and agent
```

## Configuration

| Env var | Default | Purpose |
|---|---|---|
| `RUNES_MQTT_HOST` | `127.0.0.1` | Broker host |
| `RUNES_MQTT_PORT` | `1883` | Broker port |
| `RUNES_TRANSPORT` | `auto` | Ingest adapter: `auto` (mqtt5 → mqtt311 → inproc), `mqtt5`, `mqtt311`, `inproc` |
| `RUNES_HARNESS_LIB` | `../lib` | Where `Runes::Transport` is loaded from |
| `RUNES_OBSERVER_FLEET` | sibling harness `examples/prospection.fleet.rb`, if it exists | A `.fleet.rb` file whose §8 extracts render on `/topology` as the declared fleet beside the observed graph, with the drift between them (silent roles/routes, undeclared agents/links); `off` disables, any other value is a path (a bad file renders its error, never breaks the page) |
| `RUNES_OBSERVER_JOURNAL` | sibling harness `log/journal.jsonl`, if it exists | Journal file to tail; `off` disables, any other value is a path (waited for) |
| `RUNES_OBSERVER_JOURNAL_INTERVAL_S` | `2` | How often the journal tail polls |
| `RUNES_OBSERVER_TRUST_DIR` | `$RUNES_TRUST_DIR`, else the harness `config/trust` | Public keys used to verify signed envelopes; a missing directory means an empty store, so signed traffic reads `untrusted` |
| `RUNES_OBSERVER_REQUIRE_SIGNATURES` | unset | `1` makes the dashboard shout about unsigned traffic in the last hour |
| `RUNES_OBSERVER_RETENTION_DAYS` | `7` | Prune packets older than this |
| `RUNES_OBSERVER_MAX_PACKETS` | `200000` | Hard cap on stored packets; `0` or less (or non-numeric) means no cap |
| `RUNES_OBSERVER_ALERT_RETENTION_DAYS` | `30` | Prune alerts not seen for this many days (`0` disables) |
| `RUNES_OBSERVER_DOCUMENT_RETENTION_DAYS` | `30` | Prune stale document metadata rows (`0` disables; content-addressed files on disk are kept) |
| `RUNES_OBSERVER_WORKFLOW_RETENTION_DAYS` | `30` | Prune workflow runs (and their steps) older than this (`0` disables) |
| `RUNES_OBSERVER_TOKEN` | unset | Required for non-GET routes (Bearer or Basic password); GET stays open. Unset means writes are refused unless the insecure opt-in below is set |
| `RUNES_OBSERVER_ALLOW_INSECURE_WRITES` | unset | `1` allows unauthenticated non-GET writes for a trusted local demo (ignored when `RUNES_OBSERVER_TOKEN` is set) |
| `RUNES_OBSERVER_SIGN` | unset | `1` signs outbound publisher envelopes with the observer Ed25519 identity (freshness `ts`/`nonce` included); needs `Runes::Security` on the load path |
| `RUNES_OBSERVER_AGENT_ID` | `runes-observer` | Agent id used for the publisher signing identity |
| `RUNES_OBSERVER_KEYS_DIR` | harness identity dir | Where the publisher loads/creates its signing key |
| `RUNES_OBSERVER_KEY` | unset | PEM private-key string or path for the publisher signing identity (overrides keys dir) |
| `RUNES_OBSERVER_DOCSTORE` | `<harness>/docs/store` | Root of the content-addressed document store |
| `RUNES_OBSERVER_WORKSPACE` | harness root (`RUNES_ROOT` aware) | Workspace whose `docs/epics` + `docs/missions` the `/plan` pages read and write |
| `RUNES_OBSERVER_PUBLISH` | `on` | `off` disables the web process's fabric announcements (`runes/docs/added`, `runes/board/moved`, plan prompts) |
| `RUNES_CONNECTOR_PROBE_SECONDS` | `5` | How long a connector probe reads retained `$a2a` cards |
| `RAILS_MAX_THREADS` | `5` | Puma/DB pool size |

## Tests

```bash
bin/rails test     # 347 runs, 1 754 assertions
```

Covers the topic classifier (every Runes topic shape, including the A2A
discovery/task topics and their fallback to `other`, and the deleted
claim/lease grammar falling through to `other`), the recorder's agent
bookkeeping, UTF-8 repair of non-UTF-8 payloads, journal backfill
attribution, publisher-clock extraction and lag, retained-replay dedupe and
retention, the transport-backed ingest driven over a real inproc hub
(including the refusal to ever subscribe as a work-group member), the
journal tail (read-once, partial lines, rotation, truncation, dedupe against
the bus), the per-message ingest isolation and its survival of a locked
database, the singleton ingest status (including the dead-ingest state and
the health counters), the demo seeder, all four
controllers (HTML, the bounded JSON feed and the full-payload page) and an
integration walk from recorded packet → dashboard → agent → interaction →
filtered log.

## Notes and limits

- Payloads larger than 256 KiB are truncated for storage (the real size is
  kept and the row is flagged).
- The classifier is a mirror of the Runes topic map; a new topic shape shows
  up as `other` until it is added.
- `json` is pinned to `~> 2.21`: the `json 3.0.0` gem on this machine
  changed `JSON.parse`'s signature, which breaks Rails 8.1's
  ActiveSupport::JSON decoding of flash/cookie metadata.
- Writes are fail-closed by default: set `RUNES_OBSERVER_TOKEN` before
  using the write paths (epic composer, plan trigger, board moves, connector
  activation, document upload) or pointing the app at a shared broker. The
  insecure opt-in exists only for a trusted local demo. Connector secrets are
  read only from `RUNES_CONNECTOR_*` env vars.
