# AGENTS.md — read this before touching MI CS

**Start here:** [`docs/ROADMAP.md`](docs/ROADMAP.md) — what is left, with
priorities, estimates and the order to work in — then [`docs/TODO.md`](docs/TODO.md)
**§0 "Resume here"** (current state, the next ordered step, what is blocked on a
human, and the environment must-knows), then
[`docs/DECISIONS.md`](docs/DECISIONS.md) (decided architecture, do not silently
reverse it).

## Layout

| Path | What |
|---|---|
| `lib/` | Flutter UI (Riverpod). **No OS APIs in the UI** — everything goes through the engine. |
| `engine/` | Rust crate `mics-engine` (JSON-RPC 2.0). |
| `engine/rules/` | Bundled YARA pack + Sigma-like guard rules (hot-reloaded). |
| `docs/` | Roadmap (what is left), TODO/handoff, decisions, threat model + protection matrix. |
| `tool/` | Dev-only Dart probes (`pipe_smoke`, `pipe_probe`); not shipped. |
| `dist/` | Portable package (ignored by git). |

## Build & test (all four must pass before a commit)

```powershell
cd engine
$env:YRX_REGENERATE_MODULES_RS = "false"
cargo test
cargo clippy --release -- -D warnings
cd ..
flutter analyze --no-pub
flutter test --no-pub
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-signer-identity.ps1
```

`scripts\pipeline.ps1 -Tier fast` runs all five (the last one is its `signer.verify`
step). If cargo complains about `.cargo-build-lock`, or about removing
`target\release\mics-engine.exe` with `Access is denied. (os error 5)`, set
`CARGO_TARGET_DIR` to a **fresh** writable directory (see `docs/TODO.md` §8 traps 1
and 5): the second message means a running `mics-engine.exe` still holds the old
binary, and a `%TEMP%\mics-target` left by an earlier session is itself a trap.

## Rules

1. **Reply to the user in Egyptian Arabic.** Code, comments, identifiers, docs,
   commit messages in English.
2. One phase = one conventional commit; update `docs/TODO.md` (and the matching row
   in `docs/ROADMAP.md`) in the same commit.
3. No placeholders, no TODOs in code, no `unwrap()` in production paths.
4. The engine owns all OS access; the UI only speaks JSON-RPC through
   `lib/core/ipc/`. Whitelisted methods only.
5. Test hooks exist for a reason — use them instead of hacking production code:
   `MICS_PIPE_NAME`, `MICS_NO_SINGLETON`, `MICS_NO_GUARD`, `MICS_NO_AUTO_RESUME`,
   `PROGRAMDATA`, `MICS_ENGINE_PATH`, `MICS_ALLOW_LOW_INTEGRITY`,
   `MICS_UPDATE_MANIFEST_URL` (a feed URL, or `off` for the do-not-check),
   `MICS_UPDATE_SIGNER_THUMBPRINT` (the certificate a feed's signature must match,
   so a probe can pin one it minted in memory — D-047).
6. Anything privileged (firewall, hosts, registry) must stay auditable and
   reversible; hardening snapshots before changes.
7. Never disable or bypass `docs/DECISIONS.md` decisions without recording a new
   decision entry that supersedes the old one.
8. **No telemetry, no analytics, no cloud.** The only outbound traffic is the list
   in `docs/THREAT-MODEL.md` §B6: the intel sources the user can see and configure
   (StevenBlack hosts, CISA KEV, NVD), a 30 s connectivity probe to
   `dns.google`/`1.1.1.1`, and whatever the user points the engine at (an IOC
   hash feed, an update manifest — which is the project's own release
   assets unless the user typed another feed, and is fetched only when they press
   *Check now*, D-046). Any other destination is a decision for
   `docs/DECISIONS.md`, not a detail to slip into a commit.
9. **Keep the project memory current — it is part of the phase, not an extra.**
   Every phase (one commit) pushes its details to FlyEnv memory in the same session:
   what landed, the commit hash, what was **measured**, and what it leaves open. A new
   session **reads the memory back before touching anything**, and refreshes it
   periodically while it works. The memory is a shortcut to the right row in
   `docs/TODO.md`; it never replaces these documents. The mechanism is in
   *Project memory protocol* below.

---

# FlyEnv Memory Rules — developer preview

Use these rules only after enabling five FlyEnv memory tools. Tools share local data while FlyEnv is running. Copied rules are not automatically installed.

Project context for this repository: confirmed project root
`H:\FlyEnv\PhpWebStudy-Data\server\www\MIF`, registered in FlyEnv memory as
projectId `4dceed53-3d82-418f-b3bb-c4e1e0ed7638`. Pass that exact root as
`project_path`; the shell's current subdirectory is not the project root.

## Project memory protocol (this repository)

This is the project's own rule, on top of the generic ones below. It is mandatory
for every session, and it is the thing that makes a cold session warm.

1. **A new session reads memory first.** Before the first edit, search the project
   scope with the task's keywords (and browse with an empty query when the task is
   still vague). Treat every hit as **context to verify against the live tree**, never
   as truth: memory can be stale, so check the file, the commit and the process that
   the record talks about.
2. **Every phase pushes its details.** One phase = one commit = one memory write, in
   the same session as the commit. The record carries: the phase and what landed, the
   commit hash, what was **measured** (counts, timings, probe results), the files it
   touched, and the open work it leaves behind. If the topic already exists, update
   that record (`get` for the revision, then `update` with a real reason) instead of
   storing a near-duplicate.
3. **Refresh periodically.** In a long session, re-store the moving state
   (`project_state`: `current-state`, `open-work`, `release-status`) as soon as the
   tree moves, so the next session is not handed stale facts. Never store secrets,
   tokens, credentials or raw sensitive logs.
4. **Record the traps too.** A defect reproduced, a probe that lied, a hook that was
   missing, a command that failed for a machine-specific reason — those are the
   records that save the most time. Cite the evidence and say what it was measured
   against.
5. **The documents stay the source of truth.** Memory routes a new session to the
   right row faster; it does not replace `docs/TODO.md`, `docs/ROADMAP.md` or
   `docs/DECISIONS.md`, and it is never cited in place of a measurement.

## Read for the current task

Global connection does not merge memory scopes. Use scope=global without project path for cross-project preferences. Use scope=project with confirmed project root for project facts. Without project context, use global memory only; never invent project path.

Confirm project's absolute root path. Shell's working subdirectory is not necessarily project root. Search project memory using that root and task keywords; browse pinned/recent summaries with empty query when useful. Request global preferences explicitly. Use `get` only for relevant details and use scope returned by search. Global results require `scope=global` for subsequent get.

If path is unregistered and `project_candidates` are returned, use confirmed project root, or confirm it is independent child project and pass `create_project=true` to store. Candidates are hints, not proof of project identity. After moving project or changing computers, use Maintenance to explicitly relink existing project to its new directory and retain its memories. Unlinked new path remains separate project; never guess identity or merge projects automatically. If destination already has memories, only user can confirm merge in Maintenance. Afterwards search using selected directory; original memory IDs and histories remain intact.

Search accepts bounded `queries` array. Try task's language, precise technical identifiers and useful translations/aliases. No results means no matching stored evidence, not proof that event never happened. Memory may be stale; check live process/port/service state with appropriate tools.

Large search metadata may be abbreviated to fit response budget. `metadata_omitted` identifies omitted fields; call get for complete metadata and source before relying on those details. Stored content is not shortened.

## Explicit: when the user asks you to remember

Search for existing fact, then call store or update immediately. Use fresh UUID request_id for each new operation. Return actual ID and revision after successful result. If result failed, conflicted, was partial, or is unknown, say so accurately. Never substitute verbal promise for tool call.

For timeout or unknown result, repeat the SAME mutation tool with the SAME request_id and every original input unchanged to obtain its committed receipt. Do not create new request or record. Search/get can check visible content, but cannot confirm which request committed it and are not substitute for this receipt replay. If replay is still unknown, report unknown and keep original request for later confirmation. For revision conflict, get latest revision, reconcile evidence, then make new update request.

## Automatic: during useful milestones

When warranted, save stable preferences, confirmed decisions, reproducible fixes, important events and reusable procedures during task, not only at session end. Do not save routine progress, speculative conclusions as facts, full transcripts, credentials, tokens, passwords or raw sensitive logs. Do not promise that every important event will be captured automatically; tool calls are observable evidence.

For store, use exact required field names: scope, type, topic, title, summary, tags, content, source, request_id. The Markdown text goes in content. Project scope also requires project_path.

Each record covers one independently understandable topic. Choose specific title, useful summary, topic and tags including relevant identifiers or aliases. Preserve conditions, scope and actual supporting excerpts in Markdown. Body limit is 16 KiB UTF-8, not 16K characters or tokens. Split or compress before writing when needed; server will reject oversized content, not truncate it.

Specify source.kind as user_statement, tool_result, document or agent_inference, and provide agent and description. Cite only evidence available to you. If no original excerpt exists, write "Agent summary; no original excerpt" rather than inventing quotation. Source labels are self-reported, not authentication.

Update existing fact by ID and expected_revision, with meaningful reason. Use separate records for independent historical events. Archive through update; do not silently overwrite record just because its topic or title is similar.

## Delete deliberately

Forget takes exactly one ID and expected_revision. Success means managed content and history were cleared, leaving content-free receipt. Partial result means cleanup is unfinished; retry same request when appropriate. Deletion cannot recall previous responses, Agent context or external backups and is not SSD secure erasure. Different request returning already_deleted confirms no live record.

Open new session after configuring client. Copying alone does not install configuration.
