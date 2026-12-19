# MI CS — Threat Model

What MI CS protects, from whom, where the trust boundaries are, and what it
honestly does **not** defend against. Companion files: [`DECISIONS.md`](DECISIONS.md)
(what was decided and why), [`PRIVILEGED-OPS.md`](PRIVILEGED-OPS.md) (the closed
privileged operation set), and `PROTECTION-MATRIX.md` (per-layer: detects /
blocks / misses).

Every claim below is either **measured** (a probe whose command is in this file,
in `docs/TODO.md`, or in a `scripts/verify-*.ps1` runbook — both pipe ACLs are
measured by `scripts/verify-pipe-acl.ps1`), **proven by a test or a
`scripts/verify-*.ps1` run**, or explicitly labelled **assumed**. A threat model
that mixes the three is a marketing document.

Scope: the shipped Windows 10/11 x64 product — `mics_app.exe` (UI, manifested
`asInvoker`), `mics-engine.exe` (the engine, stdio or the pipe
`\\.\pipe\mics_engine`), the `MICSHelper` LocalSystem service
(`\\.\pipe\mics_helper`), the bundled `rules\` pack, and the data directory.

## 1. Assumptions

1. Windows itself is not already compromised in the kernel. A rootkit, a bootkit
   or a vulnerable signed driver (BYOVD) is out of scope — nothing running in
   usermode can see or stop it.
2. The user is not the adversary. The person running MI CS wants the machine
   protected; a "disable my protection" click is a decision, not an attack.
3. Single interactive user per machine is the design assumption (see F-2).
4. The build and release machine is trusted; the toolchain (`cargo`, `flutter`,
   NSIS) is out of scope. What the *update path* trusts is in section 5.
5. Other operating systems, the dev probes in `tool/`, and the Web GUI in this
   checkout are not part of this model.

## 2. Assets

| # | Asset | Where it lives | What an attacker gains |
|---|---|---|---|
| A1 | The user's files and credentials | Everywhere | The reason the product exists |
| A2 | The settings MI CS manages: firewall policy, the managed hosts section, hardening registry state, parent snapshots | `HKLM`, Windows Firewall, `drivers\etc\hosts` | A weaker machine (open ports, UAC off, SMBv1 back on) that still looks protected |
| A3 | MI CS binaries and rules | install dir (`%LOCALAPPDATA%\MI CS`, portable folder) | Silence or redirect detection; no privilege gain by itself |
| A4 | **The verdict** — the audit score, a finding's state, a scan result | engine memory, DB, UI | Trust misplaced: a false `Secure` retires the user's vigilance (this is why the engine owns the score — D-014) |
| A5 | Quarantine blobs (live malware samples) | `%PROGRAMDATA%\MICS\Quarantine` | Working samples; also evidence destruction if deleted |
| A6 | Engine state and logs (scan history, incidents, canaries, intel state, job queue, `priv.log`) | data dir, `%PROGRAMDATA%\MICS\logs` | Knowledge of what was detected; tamper evidence |
| A7 | Secrets: `nvd_api_key`, `ioc_feed_key` | `<data dir>\secrets.dat`, DPAPI machine scope (was `settings.json`, plaintext — F-5) | Quota abuse, attribution to the user's key |
| A8 | Reports | `Documents\MICS-Reports` | Findings export (no secrets) |
| A9 | Availability of protection | engine process, guard loop, helper service | Time and quiet to act (F-8) |

## 3. Adversaries

| # | Adversary | Capability | What they try | In scope |
|---|---|---|---|---|
| A-1 | Opportunistic malware | User token, no admin | Persist, evade, disable a security tool it can reach | Yes |
| A-2 | Ransomware | User token, sometimes admin | Mass encrypt, delete shadow copies, kill canaries | Yes (detection + evidence, not prevention) |
| A-3 | Infostealer | User token, reads only | Harvest browsers/wallets/crypto fast, then leave | Partly: a **read** of a decoy is invisible (F-4) |
| A-4 | Fileless / LOLBin abuse | Signed binaries, scripts | Live off the land with no file to hash | Yes, via the guard's behavioural rules; YARA alone misses it |
| A-5 | Another local user | Interactive session, no admin | Use MI CS as a lever on a shared machine (F-2) | Yes |
| A-6 | Administrator-level attacker | Full admin, or the admin's own malware | Turn off Defender/firewall/guard, replace binaries | Evidence only; prevention is impossible by definition |
| A-7 | On-path network attacker | DNS/route/TLS interception | Poison feeds or the update manifest (F-3) | Partly |
| A-8 | Supply chain | Our endpoints, a dependency, a compromised release host | Ship a malicious update or rule pack (F-3) | Partly |
| A-9 | Kernel-level attacker | Drivers, BYOVD, firmware | Total invisibility | **No** — documented, not defended |
| A-10 | The user's own mistake | Downloads and clicks | Get infected on purpose | Yes: reduce damage, never claim prevention |

## 4. Trust boundaries

### B1 — UI process: `mics_app.exe`

Manifested `requestedExecutionLevel level="asInvoker"` (`windows/runner/runner.exe.manifest`,
D-010), so the UI starts unelevated and never holds an admin token. It reaches the
OS only through the engine (`AGENTS.md` rule 4, whitelisted JSON-RPC methods).

### B2 — `\\.\pipe\mics_engine` (UI ↔ engine)

The engine's pipe server passes an **explicit** security descriptor
(`platform/windows/pipe.rs`), measured on the reference machine with an isolated
`service` engine (`scripts\verify-pipe-acl.ps1`):

```
D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;<user-SID>)
S:(ML;;NW;;;LW)
```

- Full control: SYSTEM, Administrators, and the user who started the engine.
  Nobody else: `Everyone` and `ANONYMOUS LOGON` are gone, and `P` marks the DACL
  protected so no inherited ACE can widen it.
- **The object is Low, and a Low caller is equal to it, not below it.** The
  descriptor carries the mandatory label `S:(ML;;NW;;;LW)` as well as the DACL
  (D-057). An object with no label counts as Medium, and mandatory integrity
  control refuses a *Low* subject write access before the DACL is consulted at
  all — which is how the product's own UI came to be refused its own engine on
  2026-11-13, with `EngineException(-1): engine not running`, when the app was
  started from a folder Windows labelled Low (`icacls`, the portable tree as it
  was shipped to a web root). The label is **not** a grant: the DACL above still
  decides who may open the pipe, and it is unchanged.
  The engine's separate answer to being *started* Low is D-058: it refuses by
  name, because serving from below Medium produces SQLite's *"attempt to write a
  readonly database"* and the helper's *"installed but not answering"* on a
  machine where both are healthy. That is a **diagnosis, not a control** — it
  stops nothing, and `MICS_ALLOW_LOW_INTEGRITY=1` runs it anyway for a probe —
  so this boundary is what a Low process actually meets.
- **This was not always so.** Until the fix below, the pipe passed no security
  attributes at all, so it carried Windows' default ACL for a pipe created by
  this process — `D:(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;<user>)(A;;FR;;;WD)(A;;FR;;;AN)`.
  The `WD`/`AN` read ACEs meant any local account on a multi-user machine could
  attach to a free instance and read the broadcast stream (`event`, `progress`;
  `jobs::notify`) — the paths, detection names and incident text in alerts and
  scan progress. Such a client could never *send* a request (that needs write
  access), so it was a confidentiality leak, not control. F-1 recorded it; the
  explicit ACL closes it, and two tests read the ACL back from the live pipe
  object so a regression fails the suite instead of shipping.
- Anything running with the user's own token can call every engine method
  (`guard.kill`, `quarantine.delete`, `settings.set`, `update.apply`, the audit,
  the scanner). That is accepted: the same token can also just start the engine
  binary or write to the install dir. The boundary that matters is *other users*
  and *elevation*, not same-token code.

### B3 — `\\.\pipe\mics_helper` (engine ↔ LocalSystem helper)

Set explicitly as `PIPE_SDDL = "D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;IU)"`
(`privileged/server.rs`) and measured on the reference machine
(`scripts/verify-pipe-acl.ps1`):

```
D:(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;IU)
```

`IU` is `INTERACTIVE`: **any** interactively logged-on user — including a standard
user who cannot answer a UAC prompt — can ask the LocalSystem helper for the
closed operation set. The set is small, shaped-validated and audited
(`PRIVILEGED-OPS.md`), but a standard user can still, without any prompt, have
SYSTEM open an inbound firewall rule, replace the managed hosts section, or run a
hardening action. Accepted for now for one reason: the alternative is a UAC prompt
per action, which is exactly what D-007 removed. It is a real multi-user risk —
F-2, with the caller-identity check as the mitigation.

### B4 — Helper operations: the closed set

`Op` is a closed enum — no shell, no "run this command", no script passthrough.
Payloads are validated **before** execution and before the audit start line:
`hardening.run` action ids must exist in the command table, `hosts.write` must
carry the `# BEGIN MICS-IDS` marker with every line a real `address host` pair and
≤ 4 MiB, `hardening.rollback` accepts at most 8 lines whose `;`-separated commands
must match shapes this codebase generates and absolute `HKLM\` keys. This is what
stops the pipe from being a "write any file / run anything as SYSTEM" primitive
(AP-1, AP-2). `MICSHelper` refuses to act at all when it is running without an
elevated token.

Since D-042 the set also carries four `firewall.wfp.*` operations, which write MI CS'
own objects into the filtering engine: a spec is validated on both sides of the pipe
(it must name an application or a port, so "filter everything" is not expressible; the
note that lands in the BFE's display name is 40 characters of a safe alphabet), the
filter key is derived from the spec rather than supplied by the caller, and
`firewall.wfp.reset` addresses **our own provider key** — so the op set still cannot be
pointed at an object Windows or another product owns. The helper's token and the
per-user pipe ACL are unchanged, and the engine holds no WFP privilege of its own: it
asks, the helper writes.

**When that protection is removed** (D-044): the objects are persistent on purpose, so a
token that is already an administrator can delete MI CS' sublayer or one of its filters
without MI CS being involved at all. That is not preventable in usermode, and it is not
pretended away — a record of what MI CS wrote (`meta` row `wfp_baseline`) is compared
against the BFE by a ~30 s poll, and a loss raises one HIGH incident and card naming what
is gone. It is deliberately **not** self-healing: re-creating an object an administrator
deleted would fight the machine's owner. The limits are stated with it — a delete-and-re-add
inside one poll window is invisible, an unelevated engine with no helper can only answer
`unknown`, and the alert cannot say *who* removed the object.

### B5 — Elevation

One UAC prompt, at helper installation (D-007). The UI stays `asInvoker`; when an
action genuinely needs an admin token and the engine is not elevated, the engine
asks Windows and reports the real failure reason instead of a generic one; the UI
offers an explicit "Relaunch as administrator" (`app.relaunch_elevated`, D-010).
Nothing privileged runs silently in the UI process.

### B6 — The network

Outbound TLS uses `reqwest` with `rustls-tls` (Mozilla root store — an enterprise
TLS-inspecting proxy will break feeds, by design: no corporate CA is trusted).

| Destination | What is sent | Trigger |
|---|---|---|
| `raw.githubusercontent.com` (StevenBlack hosts) | a GET, nothing machine-specific | intel sync, when that source is configured |
| `cisa.gov` KEV feed | a GET | intel sync |
| `www.botvrij.eu` OSINT sha256 list | a GET, nothing machine-specific | intel sync (default hash feed, D-079; user feed/`off` replaces it) |
| `www.ipdeny.com` country zones | a GET, nothing machine-specific | intel sync (GeoIP country lists, D-079) |
| `services.nvd.nist.gov` | installed product identifiers (CPE/keyword query), key optional | vulnerability scan |
| `dns.google`, `1.1.1.1` | a HEAD/GET probe with no payload | the "online?" check, cached 30 s (`sync/mod.rs::online`) |
| `github.com/ibraimfarag/MIF/releases/…` (the channel's own release) | a GET for `update.json`, one for `update.json.sig` beside it, and only if it names a newer version that one, for the zip | **`update.check` — the user's *Check now*, never a timer** (D-046; the manifest's signature is D-047) |

Nothing polls the update feed: `update.check` has one caller (the Updates panel's
button) and `update.download` a second (the button's download), so the row above is
traffic the user asked for and can see the result of — the answer names the feed
that answered, and the panel prints it. An empty manifest URL is not "off": it
means the channel's compiled-in default, the project's own release assets
(`MICS_UPDATE_MANIFEST_URL=off` is the explicit do-not-check, for a probe or an
offline machine).

There is **no VirusTotal client and no key for it** (D-019), so no file and not
even a hash is ever sent anywhere for reputation; that destination is gone from
this list because no code could reach one.

`settings.rs` accepts `https://` everywhere and `http://` **only for loopback**
(`127.0.0.0/8`, `::1`, the literal name `localhost`) — that is what a local LM
Studio needs, and it is the one case where the traffic never leaves the machine.
A cleartext feed or update manifest is refused at `settings.set` and cleared again
on load, so a hand-edited file cannot smuggle one in. What that manifest *says* is
checked separately and before it is parsed: a detached PKCS#7 over its exact bytes
must verify and its signer must match the pin (D-047), so an on-path attacker who
can serve bytes but not sign them changes nothing. The payload that manifest points
at is checked in its turn: SHA-256 against the (now signed) manifest, then the
extracted binaries through `WinVerifyTrust` and the **pin that the engine builds from its own
certificate** (`apply()`'s `require_signed_by_pin`) — the thumbprint when this build has a
certificate of its own, the release CN only where it has none (D-051). What is left of F-3 is no
longer the payload check's *precision*: on the update path the payload is a different file from the
engine judging it, so a forged update is refused by a certificate that is not ours; the half that
remains is the **hand-delivered copy** the note below F-3's row describes, where the pin comes out of
the file under question.
`AGENTS.md` rule 8 now carries this table's list instead of a shorter one — the
intel sources and the connectivity probe used to be missing from it (F-7, closed).

### B7 — The package directory

The install directory is user-writable (`%LOCALAPPDATA%\MI CS` or an unpacked
portable folder). Two consequences: `rules\` is hot-reloaded from a path the user
(and any same-token process) can write, and the updater replaces binaries there.
Impact is limited to detection quality and availability for the same user; it is
not a privilege boundary. Releases are Authenticode-signed (`scripts\sign.ps1`),
and the manifest that names the payload is now signed and pinned too (D-047). The
*updater* checks the payload twice more before it replaces anything: the archive's
SHA-256 against the manifest it just verified the signature over, and then each
extracted `mics-engine.exe` / `mics_app.exe` through `WinVerifyTrust` **against the
same pin the manifest is judged by** (`require_signed_by_pin`, D-016/D-051) — so
what used to be the open half here, "a subject name instead of a thumbprint", is
the pin itself now, and the release subject name survives only for a build with no
certificate of its own. The release gate that runs before publishing asks the same
question the same way (`scripts\verify-manifest.ps1` reads
`MICS_UPDATE_SIGNER_THUMBPRINT`, D-051), so a properly CA-signed release cannot
pass the engine and fail the gate.

### B8 — The data directory

Resolution order (D-011): `MICS_DATA_DIR` → the sticky pointer in
`%LOCALAPPDATA%\MICS\.data-dir` → `%PROGRAMDATA%\MICS` when proven writable (a real
`BEGIN IMMEDIATE`, not a folder probe) or when the engine is elevated → otherwise
`%LOCALAPPDATA%\MICS`. An elevated engine grants the interactive user modify
rights once, idempotently, with a marker file (`icacls`, `settings.rs`).

Quarantine blobs are AES-256-GCM with a per-machine master key in a sidecar file
protected with **DPAPI machine scope** (`scanner/quarantine.rs`). Machine scope
means any local process on this machine can decrypt it; what it actually buys is
that copying a blob to another machine is useless. It is not protection against
local code (F-6).

### B9 — Test hooks, honoured in release builds

`MICS_DATA_DIR`, `MICS_PIPE_NAME` (full path), `PROGRAMDATA`, `MICS_ENGINE_PATH`,
`MICS_NO_SINGLETON`, `MICS_NO_GUARD`, `MICS_NO_AUTO_RESUME`, `MICS_HELPER_PIPE`
(**bare** name — `privileged/ops.rs` prefixes `\\.\pipe\`, F-8),
`NVD_API_KEY`. Whoever can set the engine's environment decides
where it reads and writes and whether the guard runs. That requires the ability to
create a process as the user, which already implies the same-token power described
in B2 — accepted, and the reason the hooks are documented rather than hidden.

### B10 — Notifications

Cards are raised under the app's AUMID. Windows lets any same-token process raise
a card with that AUMID, so **a card is UI, not proof**: the record is the engine's
DB and `priv.log`. The card's action ids are resolved by the engine's own handler,
so a forged card cannot make the engine do anything the caller could not already
ask the engine to do through the pipe.

The AUMID is registered (`scripts/register-aumid.ps1`: `DisplayName "MI CS"` under
`HKCU\Software\Classes\AppUserModelId\MICS`), so Windows now labels the source
"MI CS" instead of the raw id. That makes a forged card *look* better than it did
before, which strengthens the rule above rather than weakening it: the label is
still a claim by whoever raised the card. What the registration does not change is
who can raise one - any process in this user's session - and nothing in the
product trusts the label.

### B11 - The Explorer verb

`Scan with MI CS` is written under the installing user's own hive
(`HKCU\Software\Classes\{*,\Directory,Directory\Background}\shell\MICS`, D-041), so
it is a **per-user** entry: any process running as that user can rewrite the command
line it holds, exactly as it can rewrite the AUMID key above, and the entry then runs
with that user's rights and no more. What it can ask for is bounded the same way - it
starts MI CS with `--scan <path>`, and the path becomes an ordinary scan request that
the engine validates and audits like any other. Nothing privileged hangs off the verb,
a per-machine install still writes it per user rather than for everyone, the
uninstaller removes all three keys, and the MSIX and portable packages carry no verb at
all because this installer is what writes it.

Since D-054 the same three keys can also be written, and removed, by the user from
Settings (`explorer.menu.set`), which changes who may ask for the write but not what it
is: still `HKCU`, still the installing user's own hive, still `"<mics_app.exe>" --scan
"%1"` with no shell in between, and the label is the app's own pack text rather than a
fixed string. Two properties follow. **The write needs no elevation**, because HKCU is
the user's own hive - so the app never asks for a UAC prompt to add a menu item, and
the refusal case in the harness exists because a happy path would put a key on the
machine running the suite. **It is reversible without an uninstaller**: `enabled:false`
deletes exactly the three keys `enabled:true` wrote (the test asserts the two key sets
are equal), so a portable user who turned the entry on leaves nothing behind by turning
it off. What it does *not* do is widen the surface - no `Drive`, no
`AllFilesystemObjects`, no background on `*`; a malicious same-user process could still
rewrite the command line, exactly as before, and the answer is unchanged: the entry
starts MI CS, and MI CS scans a path it validates like any other.

## 5. Attack paths we considered

| # | Attempt | Outcome | Evidence |
|---|---|---|---|
| AP-1 | "write any file as SYSTEM through the helper" | Refused: marker + line-shape validation, ≤ 4 MiB, `MICS-` prefix owned by the helper | `Op::validate`, `scripts/verify-helper.ps1` |
| AP-2 | "make the engine run arbitrary PowerShell" | No op takes a command; hardening ids come from a fixed table (`validate_action`) | `hardening/mod.rs`, helper tests |
| AP-3 | "make the audit lie" | The engine computes the score, flags `partial`, and omits a section whose collector failed instead of reporting it secure; a refused Defender query is `Unknown`, never `Secure` | audit tests, D-014 |
| AP-4 | "poison an update" | The manifest is itself a signed document — a detached PKCS#7 verified over its exact bytes against the engine's pin before a field is parsed (D-047) — its SHA-256 is checked, `http://` is refused outside loopback, and the extracted payload must carry an embedded signature that Windows trusts and that matches the pin over the engine's own certificate, thumbprint first and the release CN only for a build with no certificate of its own (D-016, D-051) | F-3 (the payload pin's half that remains is a hand-delivered copy, not the update path) |
| AP-5 | "steal quarantined samples" | AES-256-GCM + machine-scope DPAPI: an off-box copy is useless, local code can decrypt | `scanner/quarantine.rs` (F-6) |
| AP-6 | "hide from the scanner" | Acknowledged: user-mode, hash-IOC + YARA only — no unpacking, emulation, memory scanning. A custom packer wins round one; the guard's behavioural rules are round two | `scanner/`, F-9 |
| AP-7 | "read the decoys and slip through" | A pure **read** changes neither mtime nor size, so it is invisible; the copy says "modified" and never claims otherwise | `guard/canary.rs` (F-4, copy fixed) |
| AP-8 | "starve the engine with a hung tool" | Every external tool call has a deadline through one choke point, enforced by a source-scanning test | `platform/windows/process.rs`, `every_spawn_site_enforces_its_deadline` |
| AP-9 | "forge a card to trigger a Quarantine click" | The card is display only; the action id is validated when the engine handles it. The in-app card (D-024) is forged the same way a desktop card is — through the AUMID or the pipe — and it is display only too: its tap opens a screen, it never performs an action | `notify/`, D-013, D-024 |
| AP-10 | "read the engine's traffic as another local user" | Was possible through the default `WD`/`AN` read ACEs; **closed** by the explicit pipe ACL below | B2, F-1 (fixed) |
| AP-11 | "redirect traffic through the managed hosts section" | Reversible, audited, shape-validated — but any interactive user may ask (B3) | `PRIVILEGED-OPS.md`, F-2 |
| AP-12 | "kill the engine and stay quiet" | Same-token code can kill it; there is no self-defense or watchdog. The helper service survives, and the UI reconnects and reports the gap | F-8 |

## 6. Residual risks

| # | Risk | Why it is accepted today | Mitigation if we want it |
|---|---|---|---|
| F-2 | **Closed as a distinct-user risk** (F-2a + F-2b): the helper reads the caller's pid, image and token SID, and answers only `mics-engine.exe` running as the account that owns `%PROGRAMDATA%\MICS`. What is left is not another user — it is a process running as the *installing user*, which can already answer a UAC prompt itself (D-007's trade), plus the portable fallback where no account is recorded yet: with no `%PROGRAMDATA%\MICS` there is no account to compare against, so the check falls back to the **image name** and logs `no installer account recorded` once — the pipe ACL (F-1) is what still keeps other users out there. **Measured 2026-11-03 (و4)**: `scripts/verify-helper.ps1` starts the helper in that exact portable layout and shows a non-engine caller refused (`this pipe only serves the MI CS engine`) with the log line present, and the same probe served only after the documented `MICS_ENGINE_PATH` pin names it **Measured 2026-11-05 (CI, D-030)**: on a server-class Windows the directory this process created was owned by `BUILTIN\Administrators` (`S-1-5-32-544`) while the token user was `S-1-5-21-...-500`, so a record naming that group is now satisfied by a caller whose token carries it (`CheckTokenMembership`); a standard user is still refused by both tests, and the same account without the group is refused too | D-007 removes per-action prompts by accepting that the install owner is the trust anchor | Nothing further for F-2; a future service-mode engine running as `SYSTEM` would need a new decision |
| F-3 | **The pinning half is closed (D-047, 2026-11-09; D-051, 2026-11-11) and the self-reference half was never a pinning problem.** The update *manifest* is a signed document: `update.json.sig` travels beside it, the engine verifies the detached PKCS#7 over the exact bytes **before** it parses a field, and the signer is compared against the certificate the engine carries (`MICS_UPDATE_SIGNER_THUMBPRINT` is the environment-only override a probe uses) — so a hostile feed can no longer change the version, the URL or the hash, which is what a manifest *is*. The **payload** check matches that same pin now, not a subject name: `require_signed_by_pin` reads the thumbprint out of the file's own certificate table and compares it with `update_pin()`, which is the engine's own signer (or the environment's), and falls back to the release **subject name** only where the engine has no certificate of its own — a `cargo build`, which also reports `pinned: false` so the weaker check is never called a pin. A certificate with `CN=MI CS Code Signing` issued by a CA that failed identity validation is therefore refused, and a release signed by a real certificate recognises itself instead of refusing itself. **What stays open is not a precision gap but self-reference:** the pin is read out of the file being judged, so a *copy* that somebody re-signed pins its own certificate and `trust()` answers `Ours`. That is a hand-delivered copy, not an update — on the update path the payload is a different file from the engine judging it And the pin carries one precondition the release lane did not meet when it was measured on 2026-11-11: a thumbprint only identifies the release if the *same* certificate signs it, while `make-release.ps1` mints a throwaway certificate per build (`scripts\codesign-cert.ps1`; this machine's stores held 12 certificates with the identical subject `CN=MI CS Code Signing, O=Mourad Ibrahim (MI CS)`, and the published `v0.1.0` adds a thirteenth) — so the *next* release signed by the next one would be refused by the engine inside the published one. Fail-closed, no user can reach it yet (nothing carrying D-051 is published), and the repair is a certificate kept as a secret rather than a code change (ب7). | A thumbprint pin on the *payload* used to break on every locally re-issued certificate, which is why the CN survived this long; the pin is now the certificate whenever there is one, so that trade is gone | Nothing left that a longer-lived certificate would fix: the remaining half is an engine asked to authenticate itself, which no fingerprint inside that engine can do. The answers for a hand-delivered copy are the file hashes the signed manifest lists (D-047) and the publisher name Windows shows, and both are already in place |
| F-4 | Canary decoys detect writes (mtime/size), not reads | NTFS last-access updates are off by default; a read needs a minifilter or handle auditing (kernel, A-9). **The copy no longer overstates it** (alert, card title and incident say "modified", not "accessed") | A read-level detector needs the kernel; keeping the decoy names plausible still makes a read worth attempting |
| F-5 | ~~`nvd_api_key` / `ioc_feed_key` sit in plaintext in `settings.json`~~ — **guarded 2026-11-03 (و4)**: both keys moved to `<data dir>\secrets.dat`, DPAPI-protected at machine scope behind a `MS1\0` header and replaced atomically, and `settings.json` no longer holds them (a file an older build wrote is migrated on the next start). The file is still a **local** secret, not a vault: machine-scope DPAPI can be decrypted by any account on this computer, and `settings.get` still returns the values to the UI that owns the fields (the same interactive user). What the change removes is the plaintext copy — the one that left in backups, synced folders and pasted bug reports | A local user who can read that file can already read the engine's own state; the remaining gap is a per-user DPAPI scope, which would break the helper's service-mode sync | Done; a user-scope option would need a decision (it changes who can decrypt after an admin reinstall) |
| F-6 | Quarantine master key is DPAPI **machine** scope: any local process can decrypt the blobs | The point is that a copied blob is useless off-box; local code with the user's rights can read the DB anyway | User-scope DPAPI per machine account, at the cost of breaking "restore after an admin reinstall" |
| F-8 | No self-defense: same-token code can kill the engine, replace binaries, edit `rules\`, or point the engine at another data dir through its environment | Stopping a same-token attacker requires kernel callbacks or a second service — A-9 territory | Run the engine under a watchdog service and verify the package's signature before loading rules |
| F-9 | No memory scanning, no unpacking/emulation, no AMSI, no pre-execution blocking (no minifilter) | Usermode-only and driver-free is a product decision (no driver install, no BSOD risk) | Documented in `PROTECTION-MATRIX.md`; the guard's behaviour rules are the compensating control |
| F-10 | A local admin can turn everything off and delete the evidence | Unavoidable without kernel enforcement | Ship the audit trail to a location the admin cannot reach (a real solution is an external log sink — out of scope) |
| F-11 | **A repackaged `mics_app.exe`/`mics-engine.exe` cannot be told apart from the published one *by the app itself***. The symbol gap this row used to describe is closed (ج1, D-021): both binaries are Control-Flow-Guard instrumented, LTO'd with one codegen unit, stripped of symbols and PDB paths, and the Dart release is obfuscated — so the shipped artifact no longer names its own classes and functions. What remains is that nothing on the user's disk says "these bytes are the ones that were published" | Obfuscation does not stop a determined reverse engineer and would hide the code from exactly the auditors this project wants looking at it — which is why it is a speed bump here and not a security claim. Repackaging is answered independently of the binaries: the pipe ACL (F-1), the update payload's embedded signature (F-3, D-016), and the fact that a copy the user runs is a copy they chose to trust. The manifest (D-025) narrows it to *silent* edits: the published copy now carries a SHA-256 document of itself inside the engine's own signature, and a start-up check reports any file that no longer matches it | P5 **ج2** — the **detection** half landed 2026-11-03: `make-release.ps1` injects a SHA-256 manifest of every shipped file into the signed engine (`MICS_MANIFEST`), the engine re-reads the resource and re-hashes the folder it runs from at start-up, and `status.integrity` answers `ok` / `untrusted-certificate` / `unverified`, with the line in Settings → About and a card naming the files that moved when the document disagrees. Still open: the engine's own manifest records the hashes of the files as *signed*, so `mics-engine.exe` is the one file a rebuild cannot match byte for byte — `verify-reproducible.ps1` proves the difference is the signature and nothing else, and making that document cover content instead is its own slice (TODO.md §0.6). The residual stays: a from-source rebuild re-signed with another key is indistinguishable to any local check (its own manifest matches its own bytes) |

**Closed since this document was written.** F-1: the engine pipe now carries an
explicit, protected ACL naming the engine's user, `SYSTEM` and administrators. Two
tests read the DACL back from the live pipe object
(`pipe::tests::the_engine_pipe_grants_only_the_owner_system_and_administrators`
and `::the_pipe_acl_is_protected_and_names_a_real_user_sid`), and
`scripts/verify-pipe-acl.ps1` re-measures both pipes end to end — protected DACL,
three ACEs, no `WD`/`AN`/`IU`, and a same-user JSON-RPC `status` call still
answered over the hardened pipe. **F-2 (both halves)**: the helper reads the caller's
pid, image path and token user SID, and answers only the engine running as the account
that owns `%PROGRAMDATA%\MICS` — measured live: an unnamed PowerShell client is
refused with `this pipe only serves the MI CS engine`, and the owner-vs-token test
reads both SIDs back on this machine. **F-4 (the copy)**: the canary alert now says the decoy was
*modified* — in the event detail, the card title (ar/en) and the incident title —
because mtime/size is all the detector compares. The detection gap itself is not
closed: a pure read is still invisible, and that part stays in the table above.
**F-7 (the rule)**: `AGENTS.md` rule 8 now lists what section B6 measures — the
configured intel sources and the 30 s connectivity probe included — instead of
claiming "nothing leaves the machine except VT/NVD/LM". **F-3's cleartext and
signature halves (F-3a/F-3b)**: `http://` is refused outside loopback, the manifest
itself is now a signed document the engine verifies before it parses a field
(D-047), and the
extracted payload must carry an embedded signature Windows trusts before a single
byte is copied over the running install (D-016), compared against the **pin over
the engine's own certificate** — its thumbprint, and the release CN only for a
build that has no certificate of its own — so a same-name certificate from
somebody else is refused (D-051). What F-3 still carries is self-reference rather
than precision: the pin is read out of the file being judged, so a copy that was
re-signed pins its own certificate, and what answers for a hand-delivered copy is
the signed manifest's file hashes and Windows' publisher line.
**F-11's symbol half**: the shipped binaries are Control-Flow-Guard instrumented
(measured from the PE — `GUARD_CF` plus a real guard function table, which was
absent before ج1), the engine is LTO'd, `panic=abort` and stripped, and the Dart
snapshot is obfuscated with its symbol table kept out of the package (D-021).
What F-11 still carries is repackaging: nothing on disk tells the app its own
bytes are the published ones.
**F-11's repackaging half (2026-11-03, ج2/D-025)**: the release now carries a
manifest of itself, and the app does read it. `scripts\make-release.ps1` builds
`MICS_MANIFEST` — every shipped file with its size and SHA-256 — from the final
bytes, injects it into `mics-engine.exe` as an `RT_RCDATA` resource, and signs the
engine, so the document's authenticity is *that signature* and the pin it is judged
against — the certificate the engine carries (D-051), the release name only for a
build with no certificate of its own — while a loose `.json` beside the binaries would have been
editable by whoever repackaged the folder. At start-up the engine reads the
resource out of its own image (`LOAD_LIBRARY_AS_DATAFILE`, nothing executes),
refuses a document that is not the shape this build writes, re-hashes every file
it lists against the folder the engine runs from, and classifies its own
signature — three states, because two would be dishonest: ours with a chain this
Windows trusts, ours with a root it has **not** trusted yet (the self-signed
situation D-002 records: a quiet line in About, no banner), and anything else.
`unverified` puts the notice in Settings → About and raises a card naming the
first files that moved; it is also where a replaced binary, a swapped DLL or an
edited rule pack lands. `scripts\verify-manifest.ps1` proves the published folder
against the document (`-Tier release` refuses one it fails). What this does
**not** cover, and the register row above keeps: a repackager who rebuilds from
source produces a package whose manifest matches their own bytes and can sign it
with their own certificate — no local check can tell that from us. The note that
would let a third party compare now exists and is measured
([`REPRODUCIBLE.md`](REPRODUCIBLE.md)): `make-release.ps1 -Reproducible` takes the
build time from the revision, asks both linkers for `/Brepro` and writes the ZIP
without the clock, and `scripts\verify-reproducible.ps1 -Reference <zip>` rebuilds
and compares — every file byte for byte, every PE on its unsigned content hash, and
`mics-engine.exe` explained instead of ignored (its `MICS_MANIFEST` records the
hashes of the files *as signed*).

**How that detection is tested (ط2, 2026-11-03)**: `scripts\verify-tamper.ps1` is the
adversarial half. It tampers with one thing at a time in a private copy of the
published package and asks both halves - the release gate, which must refuse the
copy, and the packaged engine, which must report it in `status.integrity`, name the
file in its log and push the card that names it. A byte flipped in each of the nine
shipped binaries, a system DLL padded to a plugin's exact length (so the *hash*,
not the size, is what catches it), one of our own signed plugins cut to the same
length, a manifest rewritten with a hash this build never wrote, the published
manifest injected into an unsigned engine, and a copied install: **41 checks, 0
failures, 108.5 s**, with the pristine package as the control. The probe also found
that a **stripped** signature used to pass the gate while the app still reported
`unverified` - the two halves disagreed about who signs MI CS - and the gate now pins the same
certificate on both sides of that question, the engine's own, with the release CN as the fallback a
build without a signature of its own gets (D-051).

## 7. What is proven, and how

| Claim | Proof |
|---|---|
| No external tool can hang a request | `every_spawn_site_enforces_its_deadline` + the source scan for bare `Command::new(` |
| The helper cannot be turned into "run this as SYSTEM" | `PRIVILEGED-OPS.md` + the validation tests + `scripts/verify-helper.ps1` |
| The audit cannot silently claim a section is fine | `tests.rs` (failed collector omitted, partial flagged, merged report keeps the engine-computed score) |
| The engine pipe refuses everyone but its owner, SYSTEM and administrators | the two `pipe::tests` above (the DACL is read back with `GetSecurityInfo`) |
| A card means Windows recorded it | `scripts/verify-toast.ps1` reads the notification history back |
| A release is complete and signed | `scripts/verify-release.ps1` + `scripts/sign.ps1` |
| The package is the one that was published, or the app says so | `scripts\verify-manifest.ps1` re-reads `MICS_MANIFEST` out of `dist\MICS-portable` and re-hashes all **68** listed files (`RESULT: PASS`); the engine answers `status.integrity` from the same document at start-up (`ok` on the published copy, logged as `68 file(s) hash as the manifest says`), and **one byte flipped in `data\app.so`** of a copy turns that answer into `unverified`, names the file in the log and puts the card in Windows' notification history — read back with `scripts\verify-toast.ps1` after clearing it |
| A tampered package is refused *and* reported | `scripts\verify-tamper.ps1` (the `tamper.verify` release step): one thing tampered with at a time in a private copy, both halves asked — a byte flipped in each shipped binary, a same-size swapped DLL, an edited manifest, the manifest copied into an unsigned engine, a copied install. **41 checks, 0 failures, 108.5 s**, with the published package as the control. It found a real gap: an engine whose signature had been stripped passed `verify-manifest.ps1`, which now refuses no signer, another subject and `HashMismatch` alike |
| The two pipe ACLs are what this file says | `scripts/verify-pipe-acl.ps1` — both pipes, real `service` and `helper-console` processes on private names, 18 checks, `RESULT: PASS` |
| The guard's cost | `scripts/measure-guard-cpu.ps1` — with the shipped 6-rule starter pack loaded (`-RealRules`, four 60 s windows, guard on minus `MICS_NO_GUARD=1`): **0.156–0.521 % of one core, median 0.417 % = 0.0028–0.0093 % of this 56-thread machine, median 0.0074 %**, engine unelevated (ETW denied → the 2 s poll loop); `mics-engine benchmark` says `budget_ok: true` on the stated basis (share of all logical processors) |

## 8. Open questions

1. Should the helper verify the caller's identity instead of trusting `IU` (F-2)?
   That is the only way to keep D-007's single prompt *and* stop a standard user.
   The engine pipe answered the same question the other way (D-015): an explicit
   ACL, no caller check.
2. Is a watchdog service worth the second moving part (F-8)?
3. Do we ever need `http://` outside loopback (F-3)?
4. Should the engine refuse to start at all when it cannot apply its pipe ACL,
   instead of falling back to the default one with a warning?
