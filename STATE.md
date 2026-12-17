# Runes — System Snapshot (0.4.0)

> **Read this first when resuming.** 0.4.0 shipped the **fleet layer**
> (`docs/FLEET_DSL.md`): `.fleet.rb` files declare a world (agents,
> channels, routes, facts, schedules) and rules (`on … do |e|`) in a
> restricted, statically analyzable Ruby subset. Loading is fail-closed
> (Prism whitelist walker + fixed bindings, `Fleet::LoadError`, zero
> partial world), rules run on a hermetic engine (declaration-order
> all-match firing, deterministic request ids through the `RequestLedger`,
> `max_actions_per_event` with dead-letter, §10 refusal taxonomy), and the
> daemon runs one via `bin/runes-daemon --fleet path.fleet.rb` with a
> JSONL journal under `log/`. The §8 extracts (policy / ACL / topology +
> fingerprint) are golden-tested at L2, `bin/runes-acl --fleet` renders
> the merged mosquitto ACL with fleet roles as broker users, and the
> observatory's `/topology` renders the declared fleet beside the observed
> graph with the drift between them (`FleetDeclaration`,
> `RUNES_OBSERVER_FLEET`). Beneath it
> sits 0.3.0: the transport-agnostic series (MQTT fabric as one
> `Runes::Transport` adapter, MQTT 5 shared subscriptions instead of the
> deleted claim/lease protocol, A2A-over-MQTT discovery, MCP tools both
> directions, per-agent Ed25519 identities), and the Roast-compatible
> seven-rune workflow DSL (`cmd`, `ruby`, `chat`, `agent`, `map`,
> `repeat`, `call`). The user-facing story is `README.md`; the strategy is
> `STRATEGY.md`; the workflow contract is `docs/WORKFLOWS.md`; the history
> is `DEVELOPMENT_LOG.md` (Phases 16–37, fleet = 35–37).

## Hands off to the next session

Where the current goal stands (it stays **active**):

- **Done:** round-5 audit implemented (Phase 18); audit leftovers — mqtt311
  reconnect, envelope freshness + forgery test, W5-6..W5-9, retention backstop
  (Phase 19); the observatory became a console — workflow telemetry + runs
  timeline (Phase 20), topology + interaction waterfall + traffic dashboard
  (Phase 21), the publisher/observer topic contract (Phase 22), the guard is
  opt-in for runes (Phase 24), and the observatory now ingests through
  `Runes::Transport` — MQTT 5 properties visible, broker-free `inproc` mode,
  and **no MQTT client of its own** (Phase 25, doc5.md O0.1 + most of O0.2).
  Doing that exposed a harness bug worth knowing: `require "runes/transport"`
  used to load the `mqtt`-gem adapter eagerly, so without the gem it defined
  half a module and `Transport.build` was missing. The 3.1.1 adapter is now
  loaded on demand (guarded in `lib/runes.rb`), pinned by two subprocess tests
  in `test/transport_test.rb`. Phase 26 closed the rest of P0:
  the observer refuses to ever subscribe as a work-group member (O0.6), ingest
  health now carries transport/rate/publisher-lag/reconnects with the payload's
  own clock believed when plausible (O0.5), and `JournalTail` reads the
  harness's durable `log/journal.jsonl` as a second source, deduped against the
  bus (O0.7). Phase 27 landed O0.3: every payload is checked against
  `Runes::Security::Envelope` + `TrustStore` and stored as
  `unsigned`/`verified`/`untrusted`/`invalid` with the key fingerprint,
  `ImpersonationDetector` derives one-agent-two-keys and wrong-key findings, and
  a `RUNES_OBSERVER_REQUIRE_SIGNATURES=1` mode says loudly how much of the feed
  is unproven. Phase 28 added O2.3: `Runes::GuardTelemetry` publishes every
  capability/`WorkflowPolicy` refusal on `runes/guard/denied` (rate-capped,
  one event per refusal), the dispatcher and `bin/runes-workflow` attach sinks
  automatically, and `/security` shows refusals over time, top tools/agents and
  drill-down next to the signature findings. Phase 31 added the fleet board
  (`/board`, `Board::Kanban`): packets folded into Planned / Working / Done and
  rendered as a **Mermaid `kanban`** diagram over a server-rendered HTML board,
  with `GET /board.mmd` as the machine-readable artifact and Mermaid vendored
  (MIT) so it works offline. Phase 32 added the anti-SaaS spike:
  `Runes::Kanban` (the `.mmd` format `pipeline_prospect` publishes, 297 lines /
  14 tests) and `examples/prospect_pipeline.rb` (431 lines of DSL: idea → goal →
  mission kanban → verified todos → CRM next actions → drafted outreach →
  report), proven end to end offline by `test/prospect_pipeline_test.rb`. Phase
  33 completed D1 (`Runes::DocStore` content-addressed documents +
  `Runes::Index` for `#E-001` codes — libraries, not new verbs, to keep Roast
  compatibility) and D3 (the board folds workflow runs), and hardened what the
  review found: title/header sanitising, `flock` around the shared `.mmd`,
  validate-after-write, and a reference-boundary regex bug. Docs:
  `docs/EXAMPLE_CRM_PIPELINE.md` (engine = DSL, surface = Rails) and
  `docs/DSL_POWER.md` + PDF (the DSL on one page, the pipeline scope by scope,
  the three sharp edges). D0–D4 are all in the tree. Phase 29 closed the honesty list's
  first item: `Runes::RequestLedger` claims every inbound request by
  `request_id` before any work is queued, so a redelivered QoS 1 PUBLISH, a
  session replay or a publisher retry runs the planner once and gets the first
  copy's outcome back — prompts, A2A tasks, delegations and tool RPCs.
  Phase 40 reviewed Phase 39 and fixed what the probes proved: a rule body
  that raises no longer half-executes its recorded actions (§5.3.2 whole-rule
  refusal), `Runner` with `tick_every <= 0` no longer spins a busy timer
  thread, `fleet_boot` always journals first (retained replays raced ahead of
  it), and the presence-under-shared-group subsequence caveat is documented
  and pinned. The same review caught `spawn :a` in a fleet file reaching
  `Kernel#spawn` (process exec at load time) — reserved words are now real
  methods on every evaluation binding, and the loader's probe re-raises
  reserved-word refusals. The parked "observatory suite erroring (22 errors)"
  was the Phase-38 capability seam never wired in the observer initializer —
  one `require "runes/backends/cruby"`. Thread 1 (observer-side) landed:
  `FleetDeclaration` loads a `.fleet.rb` and `/topology` renders the declared
  fleet beside the observed one with the drift between them (silent roles,
  undeclared agents/links) — `RUNES_OBSERVER_FLEET`, `off` in tests.
  **Phase 43 landed the workspace** (`docs/WORKSPACE_DISCOVERY.md` →
  `docs/WORKSPACE_PLAN.md`, observer on Rails 8.1.4.1 / Ruby 4.0.4): `/` is
  now a workspace shell (feed + board + agents + runs); `/documents`
  content-addressed uploads over the harness `Runes::DocStore` (sha-validated
  on serve, HTML sandboxed, announced as `runes/docs/added`); `/connectors`
  named MQTT profiles with probe + activate (epoch bump → the ingest rebuilds
  its transport live); `/plan` reads epics/missions from the workspace docs
  and writes them (epic composer, `mode: "plan"` envelope to `runes/prompts`,
  drag-and-drop card moves re-rendered through `Runes::Kanban` + journaled +
  `runes/board/moved`); `/theatre` + `/wall` live agent graph with particles
  from `/feed?fields=1`. All non-GET routes are gated by
  `RUNES_OBSERVER_TOKEN` when set (PR-3), and **fail-closed** by default:
  without a token non-GET returns 403 unless
  `RUNES_OBSERVER_ALLOW_INSECURE_WRITES=1`; tokens compare in constant time,
  API writes with a valid token skip CSRF, publisher envelopes can be signed
  (`RUNES_OBSERVER_SIGN`), and non-GET requests leave structured audit lines.
  Observer suite: **347 runs / 1 754 assertions green**.
- **Next, in order:** the durable, scoped backlog is **`ENHANCEMENT.md`**
  (WASI round-trip diagnosis, fleet v0.2 + planner worlds, observatory P1,
  pipeline promotion, gated optional). In short: (1) fleet — chat-driven
  world changes through the planner, spec v0.2 items (mutable cells,
  nested fleets, rule priorities); the P1 views — `O1.6` plugin catalog,
  `O1.7` plan chain, `O1.5` alerts (impersonation and guard denials are
  already detected and waiting for an `Alert` row), then `O0.4`
  retention/rollups at real volume; optionally a durable request ledger if
  anyone turns MQTT session expiry on. Auth gates O1.2: it is remote
  execution. WASI: the in-process transport
  guest landed (Phase 41 — `Runes::Transport::WasiGuest`, the fabric state
  in a long-lived guest behind a framed file bridge; see
  `docs/wasi-transport-guest.md`); the real-wasm round trip is **closed**
  (2026-10-24: the VM now runs in a child OS process because
  wasmtime-ruby holds the CRuby GVL while guest code runs; the canary is
  green). The **compiled fleet runtime landed 2026-11-12**: a loaded
  world bakes to pure data (`scripts/fleet_bake.rb` →
  `spin/baked_world.json`) and `spin/fleet_kernel.rb` compiles to a
  native kernel (`build/runes-fleet-kernel fleet` → `FLEET KERNEL OK`,
  CRuby parity identical) — what remains on the WASI side is only the S1
  wasm spike (Spinel-C → wasi-sdk, wasi-sdk 25.0 in `tmp/`). Spinel:
  checkout in-repo at pin a2bd89005 with a prebuilt `spinel/bin/spinel`
  (kernel self-check 70/70); both upstream filings (#7213, #6741) fixed
  and the gate stub's workarounds deleted — see the Phase 40
  follow-through in DEVELOPMENT_LOG.md.
- **Next (the pipeline story):** the write-ownership question is answered in
  code (`Runes::Kanban.update_file` locks the read-modify-write), so what is
  left is promotion: an MCP tool surface so any harness can *query* the CRM
  mid-task, and a `Runes::Kanban` CLI for validating a whole tree the way their
  `scripts/harness/validate_mermaid.rb` does. Both are small; neither is needed
  to tell the story.
- **Known open items:** execution is deduped in-process now
  (`Runes::RequestLedger`, Phase 29) — the residue is that a request with **no**
  `request_id` (a plain prompt) has no identity to dedupe on, and the ledger
  does not survive a restart (clean sessions mean the broker does not replay
  either; a durable ledger is the next step only if session expiry is turned
  on). Envelope replay is closed but **A2A peer cards are still
  unauthenticated**, token scanning is not a sandbox, the observatory has no
  auth, and one-shot tool feedback remains. All are in the "What we're honest
  about" list in `docs/WHY_RUNES_V2.md` and in [`docs/How this started/doc5.md`](docs/How%20this%20started/doc5.md).
- **Regenerate the pitch PDF:** `ruby scripts/md_to_pdf.rb docs/WHY_RUNES_V2.md
  docs/WHY_RUNES_V2.pdf` (plain `ruby`, not `bundle exec`: prawn is a system gem).
  The numbers it cites come from `ruby scripts/receipts.rb` (add `--suites` for
  the test counts) — re-measure and paste, never remember.
- Working tree is a git repo with one commit per batch; `git log --oneline`.

## Test status

```
bundle exec rake test                 # parent harness: 1148 runs / 6802 assertions / 0 failures / 3 skips
cd runes_observer && bin/rails test   # observatory: 347 runs / 1754 assertions / 0 failures
bundle exec ruby tmp/verify_mqtt5_live.rb   # live mosquitto 2.1.2: ALL CHECKS PASSED
```

Live MQTT 5 proof (re-run 2026-09-10, mosquitto 2.1.2 on 1883): two clients
in one shared group received 25 messages **exactly once** (13/12 split, no
dupes, no losses), Response Topic/Correlation Data/User Property round-tripped,
a retained message reached a late subscriber, and keepalive held an idle
session open.

Observer ingest proof (Phase 25, doc5.md O0.1): with
`RUNES_TRANSPORT=mqtt5 bin/runes-ingest` running, `ruby scripts/mqtt5_observer_probe.rb`
published one A2A-shaped message and the stored row carried `correlation_id`,
`response_topic`, `user_properties` and `ingest_statuses.transport = "MQTT5"`.
`RUNES_TRANSPORT=inproc bin/runes-ingest` does the same with no broker at all
(and is how `test/services/fabric_ingest_test.rb` drives the real recorder).
After pulling, run `bundle install` and `bin/rails db:migrate` in
`runes_observer/`: the lockfile no longer includes `mqtt`, and the ingest
writes `packets.qos/retain/correlation_id/response_topic/user_properties`.

Current counts (2026-09-10, after Phase 22):
parent **527 runs / 2419 assertions / 0 failures / 0 errors / 0 skips**,
observatory **89 / 454 / 0** (the observatory suite was also re-run against a
database built from `db/schema.rb` alone, i.e. what a clean clone gets).
`lib/runes/core/dispatcher.rb` 1968 → 1545 → **1562** lines (the command
policy moved out), with `lib/runes/agent/{fabric,journal,session_store}.rb`
(403/93/77) holding the transport-facing, journal and session concerns.

The suite is now **actually** hermetic: no live provider calls (HTTP is faked
with a dup transport; the workflow runes are faked at their `command_runner` /
`provider_factory` / `backend` seams), every provider key and
`RUNES_LLM_ADAPTER` stripped from the environment, and broker-using tests start
their own broker on a free port — nothing dials 127.0.0.1:1883, which was
false before Phase 18 (`doc5.md` D5-1).

## Workflows (the Roast-compatible front door)

`lib/runes/workflow.rb` is the entry point; `lib/runes/rune.rb` defines
`Runes::Rune` (aliased `Runes::Cog`), and the seven verbs live in
`lib/runes/plugins/` as `kind: :rune` plugins — `cmd` (199 lines), `ruby`
(86), `chat` (503), `agent` (719), `map` (183), `repeat` (202), `call`
(68). Since Phase 18 a String command is `Shellwords.split` rather than
handed to `/bin/sh` (`shell: true` is the explicit opt-in), `cmd`/`agent`
take a `timeout`, and `repeat` is bounded. The engine is `lib/runes/workflow/` (workflow, cog, cog_input_context,
config_manager, execution_manager, task, system_rune, workflow_params,
util, errors) plus `lib/runes/command_runner.rb` (argv, no shell of its
own, `pgroup`, timeout, optional line handlers).

Entry: `bin/runes-workflow execute FILE [targets...] [-- key=value flag]`
(`--quiet` silences the final-output print; a failing rune exits 1).

Proof of compatibility: `test/roast_compatibility_test.rb` reads
`examples/analyze_codebase.rb` — the **Roast README example, byte for
byte** — and runs it with the cmd runner, the agent provider and the chat
backend faked, asserting the cross-step wiring (`cmd!(:x).lines` inside
the agent block, `agent!(:review).response` inside the chat prompt) and
that no network is touched. `test/workflow_cli_test.rb` exercises the
binstub out of process (exit codes, stdout vs stderr, argument splitting).

Honest gap: the runes do **not** consult the capability guard or
`RUNES_CMD_ALLOWLIST` — those live on the dispatcher/MCP tool path — so a
workflow can run commands the tool path would refuse, and a single-string
`cmd` is shell-interpreted exactly as Roast does. See
`docs/WORKFLOWS.md` § "Not yet done: the guard does not see runes".

## The 0.3 architecture in one diagram

```
  TUI / CLI ─┐
             ├─▶ Runes::Transport ──┬─ inproc   (tests, embeds, offline demos; shared groups natively)
  Dispatcher ┘   (publish/subscribe ├─ mqtt311  (compatibility; NO shared groups → solo consumer or fail)
                  /group/reply)      └─ mqtt5    (hand-rolled: $share groups, PUBLISH properties, CONNACK probing)
                        │
      ┌─────────────────┼──────────────────┬───────────────────┐
      ▼                 ▼                  ▼                   ▼
  Worker pool      A2A discovery        MCP (stdio)       Security
  planner →        $a2a/v1/discovery    server+client     Ed25519 identity,
  guard → tools →  $a2a/v1/tasks        bin/runes-mcp     signed envelopes,
  WASM sandbox     (legacy runes/…      (guarded tools)   bin/runes-acl
      │             cards still sent)
      ▼
  journal.jsonl + observatory (Rails 8.1, runes_observer/)
```

## Key interfaces

### Transports (`lib/runes/transport/`)
- `Base` — the contract: `connect/disconnect/connected?`, `publish(topic, payload, qos:, retain:, properties:)`,
  `subscribe(filter, qos:, group:, &block)`, `supports_groups?`, `supports_properties?`.
  A `group` subscription is a **shared** subscription: exactly one member receives each message.
- `InProcess` — process-local hub (reference implementation; retained + groups).
- `MQTT311` — the classic `mqtt` gem; `subscribe(group:)` raises `Unsupported`.
- `MQTT5` — MQTT 5 codec + client: `$share/<group>/<filter>`, Response Topic (0x08),
  Correlation Data (0x09), User Property (0x26), CONNACK shared-subscription probing.
- `Transport.build(kind:, settings:)`, `Transport.auto(settings:)`.

### Dispatcher (`lib/runes/core/dispatcher.rb` + `lib/runes/agent/`)
- `Dispatcher.new(broker_config=nil, wasm_path=nil, ui=nil, settings:, agent_id:, tool_registry:, transport:)`
- `start` — connect, subscribe, announce, park (handlers run on transport threads; workers do the work)
- Work: `subscribe(PROMPT_TOPIC, group: prompt_group)` → `handle_incoming_broadcast(message)`;
  on 3.1.1 it either fails (`RUNES_REQUIRE_SHARED_SUBSCRIPTIONS=1`) or warns and runs solo
- `handle_prompt(publisher, env, reply_topic:)` routes build/goal/plan/mission; `handle_payload(payload)` is the test/embed shortcut
- `Runes::Agent::Fabric` — subscriptions, A2A announce/discovery/tasks, delegation, signed-envelope enforcement
- `Runes::Agent::Journal` — `log/journal.jsonl`, timestamped rotation under a cross-process flock
- `Runes::Agent::SessionStore` — goal sessions (LRU cap, TTL, trim)
- Mission executor: `execute_mission_step` (plan → guarded tools → bounded evidence) → `verify_mission_step` (fail-closed)

### A2A (`lib/runes/a2a.rb`, `a2a/card.rb`, `a2a/task.rb`)
- `A2A.discovery_topic(org:, unit:, agent_id:)` → `$a2a/v1/discovery/<org>/<unit>/<agent_id>` (retained card)
- `A2A.task_topic(...)`, `A2A.status_properties('online'|'offline'|'working')`
- `Card.build` (A2A fields + `x-runes`), `Task.request/parse/status/to_envelope`

### MCP (`lib/runes/mcp/`)
- `MCP::Server` (stdio: initialize, tools/list, tools/call, ping), `MCP::Client` (spawns a server,
  JSON-RPC by id, stderr drain), `MCP::ToolProvider` (the seam), `bin/runes-mcp` (guarded builtin+manifest tools)

### Security (`lib/runes/security/`)
- `Identity.load_or_create(agent_id:, dir:, key_env:)` — Ed25519, 0600, `#fingerprint`, `#sign/#verify`
- `Envelope.sign(payload, identity)` / `Envelope.verify!(signed, trust_store)` — canonical JSON, fail-closed
- `TrustStore.load_dir(dir)` — empty store trusts nothing
- `Credentials.for_transport(settings)` — redacted broker credentials/token
- `bin/runes-acl` — generates a per-agent mosquitto ACL with no catch-all allow

## Environment variables (new or changed in 0.3)

| Var | Default | Purpose |
|---|---|---|
| `RUNES_TRANSPORT` | `auto`→mqtt311 | `inproc` / `mqtt311` / `mqtt5` / `auto` (probing) |
| `RUNES_PROMPT_GROUP` | `runes-prompts` | shared-subscription group for `runes/prompts` |
| `RUNES_REQUIRE_SHARED_SUBSCRIPTIONS` | unset | `1` = refuse to start when the transport cannot do groups |
| `RUNES_A2A` / `RUNES_A2A_ORG` / `RUNES_A2A_UNIT` | on / `runes` / hostname | A2A discovery + tasks |
| `RUNES_REQUIRE_SIGNATURES` | unset | `1` = verify inbound envelopes, sign outbound delegation |
| `RUNES_TRUST_DIR` | `<root>/config/trust` | peer public keys (`<agent-id>.pem`) |
| `RUNES_LLM_ADAPTER` | `builtin` | `ruby_llm` selects the community adapter (if installed) |

Removed with the claim protocol: `RUNES_CLAIM_WINDOW_S`, `RUNES_STARTED_GRACE_S`,
`RUNES_EXEC_TTL_S`. Everything else (tool caps, WASM, mission, MQTT host/port,
DeepSeek/Synthetic/Cerebras keys, provider preference) is unchanged — see the
README table.

## Project layout additions

```
lib/runes/transport/   Base + inproc/mqtt311/mqtt5 adapters + topic filter
lib/runes/a2a/         A2A card + task shapes (over-MQTT profile)
lib/runes/mcp/         MCP server, client, tool provider
lib/runes/security/    identity, envelope, trust store, credentials
lib/runes/agent/       Fabric, Journal, SessionStore (dispatcher mixins)
lib/runes/plugin.rb    plugin registry; every rune is a `kind: :rune` plugin
lib/runes/rune.rb      Runes::Rune (== Runes::Cog): base class for a step
lib/runes/workflow/    engine: cog, cog_input_context, config_manager,
                       execution manager, task/task group, params
lib/runes/plugins/     the seven runes: cmd, ruby, chat, agent, map, repeat, call
bin/runes-mcp          MCP stdio server for the harness tools
bin/runes-acl          mosquitto ACL generator
bin/runes-workflow     workflow runner (`execute FILE [steps...]`)
examples/              runnable Roast-compatible sample workflows
runes.gemspec, lib/runes.rb, lib/runes/llm*   packaging + adapter seam
STRATEGY.md, GEM_PACKAGING.md, docs/SECURITY.md, docs/WORKFLOWS.md
runes_observer/        Rails 8.1 observatory (fleet + packet UI, A2A aware)
```

## Known gaps / next steps

1. **Workflow runes are guarded only when asked** (Phase 17, narrowed in
   Phase 18 and 24): `cmd`/`agent`/`ruby` consult the capability guard when
   `RUNES_WORKFLOW_POLICY` names a policy — a refusal happens *before* anything
   spawns, an unreadable policy fails closed, and the message says how to fix
   it. Two things remain: it is off by default (default-deny would break
   unmodified Roast files), and the guard's `exec` patterns match the command
   text exactly, so the useful policies are narrow allowlists rather than
   wildcards. The injection half has been closed since Phase 18.
2. **Tool-result feedback** for single build plans is still one-shot; the
   tool-mode prompt states the plan is one turn (DeepSeek plans
   iteratively). A bounded plan→execute→feed-back loop is the next real
   feature; missions already compensate with verify/resume.
2. **MQTT 3.1.1 is compatibility-only**: no shared groups (solo consumer or
   `RUNES_REQUIRE_SHARED_SUBSCRIPTIONS=1` fails), and no PUBLISH properties,
   so A2A presence/decorrelation degrade to the legacy topic conventions.
3. **Signing covers envelopes, not every progress event**; replay
   protection (nonce/timestamp) is designed in `docs/SECURITY.md` §8 but
   not implemented.
4. **Broker auth/ACLs** are now *generatable* (`bin/runes-acl`) but the
   embedded broker remains dev-grade and the shipped demos still run
   unauthenticated on localhost.
5. **MCP client does not service server-initiated requests** (sampling,
   roots); stdio only.
6. **The observatory gates writes fail-closed** (`RUNES_OBSERVER_TOKEN`, or an
   explicit insecure local opt-in) but GET pages stay open; it stores
   everything in SQLite and the live feed is poll-based.
7. **Symlink TOCTOU** on `write_file` (openat-style confinement would
   close it).

## Runbook

```bash
bundle exec rake test                        # no provider calls; needs a broker on 1883 (doc5.md D5-1)
bundle exec ruby demo/smoke.rb               # offline end-to-end (in-process)
bundle exec ruby tmp/verify_mqtt5_live.rb    # live shared-subscription proof (mosquitto)
RUNES_TRANSPORT=mqtt5 bundle exec ruby demo/hello_world_live.rb   # live build on DeepSeek

mosquitto -p 1883 &
RUNES_TRANSPORT=mqtt5 bundle exec ./bin/runes-daemon &
bundle exec ./bin/runes                      # TUI
bundle exec ./bin/runes-client --agents
bin/runes-mcp                                # expose the tools to any MCP client
bin/runes-acl --agent runes-a --a2a --out /tmp/runes.acl
cd runes_observer && bin/runes-ingest & bin/rails server -p 3100
```

House rules: scratch files in `./tmp` (never `/tmp`); never touch `~/Boxes`;
verify suspicions empirically before claiming a bug; never add a test that
calls a real provider (inject a dup transport instead).
