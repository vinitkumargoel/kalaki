# Kalki — gap analysis and path to a sellable product

Assessed 2026-07-25 against the working tree at `db48907`. Every claim below was checked against
the code, including MongoKitten's source in `.build/checkouts/`.

---

## 0. Where the product actually stands

| | |
|---|---|
| App code | ~92,000 lines of Swift across 16 feature modules |
| Tests | ~17,000 lines, 865 fast tests + self-test/snapshot/smoke harnesses |
| Release build | clean, zero warnings |
| Driver surface | ~60 operations in `MongoSession` — find, aggregate (incl. write stages), explain, index CRUD, collMod validation, collection/db lifecycle, serverStatus, currentOp/killOp |
| Distribution | none — ad-hoc signed `.app` only |
| Commercial layer | none |

The engineering discipline here is well above a college project: no-mock rule, tokenised theme,
snapshot-per-state, tiered tests, cancellable I/O, Keychain secrets, crash reporter. The feature
*breadth* is roughly MongoDB Compass minus the shell.

What blocks a sale is not polish. It is three things, in this order:

1. **Three connection features are advertised in the UI and do nothing** (§1). A paid database
   tool that silently doesn't tunnel is a refund and a bad review.
2. **There is no commercial layer at all** (§2) — no signing, updates, licence, payment, or site.
3. **The differentiators that would make someone pay for this instead of using free Compass are
   not built yet** (§4).

---

## 1. Tier 0 — truth blockers (the UI promises what the driver cannot do)

These are not missing features. They are **wired controls with no effect**, which breaks the
project's own stated rule ("if a control is visible it works"). Fix before anything else.

### 1.1 SSH tunnel is a form, not a tunnel

- `ConnectionProfile.SSHConfiguration` (host/port/user/key/password) is modelled, validated,
  persisted, and its secrets go to the Keychain.
- `ConnectionEditTabs.swift:345` tells the user *"Kalki opens the tunnel before connecting to
  MongoDB."*
- `MongoTarget` has no SSH field. Nothing in `Sources/` links swift-nio-ssh or spawns `ssh`.
  The tunnel is never opened; the app connects direct or fails.

**Severity:** highest. Bastion-only access is the norm for staging/production Mongo. This is also
a trust problem — a user may believe traffic is tunnelled when it isn't.

**How to fix.** Introduce a `SSHTunnelProvider` protocol and a `TunneledEndpoint` that
`SessionHub` resolves *before* building `ConnectionSettings`:

```
profile ──▶ SSHTunnelProvider.open(config) ──▶ 127.0.0.1:<ephemeral>
                                                    │
                              MongoURIRewriter.rebindHosts(uri, to:) ──▶ ConnectionSettings
```

Two implementations, ship them in this order:

- **Phase 1 — `ProcessTunnel` (≈3 days).** Spawn `/usr/bin/ssh -N -L 127.0.0.1:0:<mongoHost>:<port>`.
  Inherits the user's `~/.ssh/config`, agent, jump hosts, hardware keys, and 2FA prompts for free.
  Parse stderr for auth failures and surface them as `KalkiError`. Requires the app to stay
  non-sandboxed (see §2.1).
- **Phase 2 — `NIOSSHTunnel` (≈2 weeks).** `swift-nio-ssh` (Apple, Apache-2.0), direct-tcpip
  channel. No external binary, precise error reporting, works if Apple ever changes `ssh`.

Three details that separate a real implementation from a demo — get these right:

1. **Hostname verification.** After rebinding to `127.0.0.1`, TLS must still verify against the
   *original* hostname. Pass the real host as the SNI/verification name, or every TLS+SSH
   connection fails or is silently downgraded.
2. **Replica sets.** A single tunnel to one node breaks topology discovery — the driver learns the
   real member hostnames from the hello response and tries to reach them directly. Either open one
   tunnel per seed host and rewrite all of them, or force `directConnection=true` and tell the user
   in the UI that a tunnelled connection is pinned to one node.
3. **Lifecycle.** Tunnel dies → session must report *"SSH tunnel lost"*, not *"connection lost"*.
   Reconnect logic in `MongoSession.runReconnectLoop` needs to re-open the tunnel first.

Until Phase 1 lands, the honest interim move is to disable the SSH toggle with a tooltip saying
why. That is one hour of work and removes the worst credibility risk today.

### 1.2 Four of six authentication methods cannot work

`AuthMethod` offers None, SCRAM, **X.509, LDAP, Kerberos, AWS IAM**.
MongoKitten's `Authenticate.swift` implements exactly: `SCRAM-SHA-1`, `SCRAM-SHA-256`, `MONGODB-CR`.
Anything else throws `unsupportedAuthenticationMechanism`.

So X.509, LDAP (PLAIN), Kerberos (GSSAPI) and AWS IAM are dead menu items. This also locks out a
large share of the 2026 Atlas market, which increasingly uses AWS IAM and OIDC workforce SSO.

**How to fix — fork MongoKitten** (`Package.swift` → your fork; upstream the patches as PRs).
Ordered by cost/benefit:

| Mechanism | Work | Effort |
|---|---|---|
| **X.509** | client cert in TLS config + `authenticate: 1, mechanism: "MONGODB-X509"` on `$external` | 2–3 days |
| **PLAIN / LDAP** | SASL PLAIN — a null-separated payload, reuses the existing SASL loop | 1–2 days |
| **MONGODB-AWS** | SigV4 signing + STS session token, 3-step SASL conversation | 1–1.5 weeks |
| **MONGODB-OIDC** | device/callback flow + token cache; needed for Atlas SSO | 1.5–2 weeks |
| **GSSAPI / Kerberos** | needs GSS.framework interop; niche outside big enterprise | **drop it from the UI** |

### 1.3 TLS: client certificates ignored, "allow invalid certificates" is a no-op

In `MongoKitten/Sources/MongoClient/Connection.swift:206` the TLS config sets **only** trust roots
from `tlsCAFile`. There is no `certificateChain`/`privateKey`, and `tlsInsecure` handling is
literally commented out (`ConnectionSettings.swift:296`). `sslVerify` is parsed into
`verifySSLCertificates` and then never read.

Consequence: Kalki's "Client certificate" field and "Allow invalid certificates" checkbox both do
nothing. Mutual-TLS deployments — standard in finance/healthcare, i.e. the customers who pay —
cannot connect at all.

**How to fix.** Same fork. In the channel initialiser: load PEM/PKCS#12 into
`configuration.certificateChain` + `.privateKey`, and map allow-invalid to
`configuration.certificateVerification = .none` (gate it behind an explicit, scary confirm in the
UI — never let it be the silent default). ≈3 days including passphrase-protected key support,
which the Keychain field already collects.

> **Strategic note.** §1.1–1.3 all trace to one root cause: MongoKitten is a good pure-Swift driver
> but is not enterprise-complete. Forking it is not optional overhead — **the fork is your moat**.
> Nobody else has a native-Swift MongoDB client with X.509 + IAM + OIDC + mTLS. Budget ~6 weeks and
> treat it as a first-class subproject with its own test matrix against real servers.

---

## 2. Tier 1 — the commercial layer (currently zero)

None of this exists in the repo. Without it there is no product to sell, only a binary.

### 2.1 Signing, notarization, distribution — ≈1 week
`Scripts/bundle.sh:114` does `codesign --sign -` (ad-hoc). On any other Mac, Gatekeeper blocks it.

- Apple Developer Program, $99/yr → Developer ID Application certificate.
- Extend `bundle.sh`: hardened runtime, `--options runtime`, entitlements, `notarytool submit
  --wait`, `stapler staple`, then build a signed DMG (`create-dmg`).
- **Do not ship on the Mac App Store.** The sandbox breaks the `ssh` subprocess, arbitrary
  certificate-file reads, and free-form export paths. Direct distribution also keeps 100% of revenue
  minus payment fees, versus Apple's 15–30%.

### 2.2 Auto-update — ≈3 days
[Sparkle 2](https://sparkle-project.org) + an EdDSA-signed `appcast.xml` on any static host. Without
this, every bug fix requires each user to manually re-download; support cost compounds.

### 2.3 Licensing — ≈1 week
Offline-verifiable licence keys: sign `{email, product, expiry, seats}` with Ed25519, ship the
public key in the app, verify locally. Add a 14-day trial (store the first-run date in the Keychain,
not `UserDefaults`, so a preferences reset doesn't restart it), and a "manage licence" pane. One
online activation call for seat counting is fine; **never make the app require network to start** —
DBAs work on air-gapped networks and this is a common cause of one-star reviews.

### 2.4 Payment and site — ≈1 week
Use **Paddle** or **Lemon Squeezy** as merchant of record: they handle EU VAT, GST and India's
GST/export paperwork, which matters given you're invoicing from India. Landing page with the real
screenshots already in `docs/screenshots/`, pricing, changelog, docs, and a support email that a
human answers within a day.

### 2.5 CI and release engineering — ≈3 days
There is no `.github/` directory. A commercial app needs a GitHub Actions macOS runner doing:
`swift build -c release` (warning-clean), `Scripts/test.sh all`, self-tests, snapshot render with a
diff gate against committed baselines, then bundle + notarize + publish the appcast on tag.

### 2.6 Product hygiene — ≈1 week
First-run onboarding (the welcome window is a good hook), in-app "What's new" after update, an
in-app feedback/bug reporter that attaches the existing `~/Library/Logs/Kalki/` crash report with
consent, and a **written privacy policy** — `KalkiCrashReporter` already behaves correctly and
locally, which is a selling point worth stating plainly.

---

## 3. Tier 2 — feature-matrix parity gaps

What a buyer comparing Kalki to Compass and Studio 3T will check. Verified absent by search.

| Gap | Why it matters | Effort |
|---|---|---|
| **Dark mode** | PRD says light-only. In 2026 a Mac dev tool without dark mode reads as unfinished. Because every colour is already centralised in `Theme.swift`, this is a semantic-token refactor, not a rewrite. | 2 weeks |
| **Export pipeline/query to language** | Compass and Studio 3T both do it; it's the single most-used button in an aggregation builder. Emit mongosh, Node, Python, Java, Go, C#, PHP, Rust — and **Swift**, which no competitor offers. Pure string generation over the existing `AggregationPipeline` AST. | 1.5 weeks |
| **Embedded shell** | Power users refuse tools without an escape hatch. You cannot embed mongosh (Node). Realistic option: a "command runner" that accepts raw `runCommand` documents plus a saved-command library — 80% of the value, 10% of the cost. | 1 week |
| **GridFS browser** | Files-as-documents; listed as a v1 non-goal. Browse/upload/download/delete over `fs.files`/`fs.chunks`. | 1.5 weeks |
| **User & role management** | Every admin tool has it. `createUser`/`dropUser`/`grantRolesToUser`/`usersInfo` against `$external` and per-db. | 1.5 weeks |
| **Query profiler** | `system.profile` reader + `profile` level control + slow-op ranking. Pairs naturally with the explain feature you already have. | 1 week |
| **Atlas integration** | Sign in with an Atlas API key, list projects/clusters, one-click connect, manage Search and **Vector Search** indexes. Vector-index management is barely covered by any desktop tool in 2026 — a genuine wedge. | 3 weeks |
| **Charts over results** | Non-goal in v1. Quick bar/line/pie over an aggregation result, natively rendered with Swift Charts. Cheap relative to impact. | 1.5 weeks |
| **mongodump/restore wrapper** | Backup/restore UI over the CLI tools, with progress. | 1 week |
| **Data compare & sync** | Studio 3T's flagship paid feature — diff two collections/servers, generate a sync script. Hard, and a strong reason to buy. | 3–4 weeks |
| **SQL → aggregation** | Studio 3T charges heavily for this. Large effort, only pursue if targeting SQL-native teams. | 4+ weeks |

---

## 4. Tier 3 — what actually makes someone pay (Compass is free)

Parity alone loses to free. These are the reasons to choose Kalki, and two of them are half-built.

**a. Live tail / change streams — 2 weeks.** `watch()` appears nowhere in the codebase. A native
app that streams a collection's changes at 60 fps with near-zero RAM is something Electron tools do
badly. Add a "Live" toggle on the results view, `$match` filter on the change stream, pause/resume,
and a ring buffer. This is the demo that sells the app in 30 seconds.

**b. Production safety as a headline, not a footnote — 2 weeks.** You already have read-only
profiles enforced in the driver layer, PROD badges, destructive-action confirms, and the new
full-collection-scan warning. Push it further into a coherent "Safe Mode": mandatory `limit` on
unindexed scans, a required typed collection name before any `deleteMany`, an estimated-rows-affected
preview before every write, per-connection field masking for PII, and a local audit log of every
write the app performed. **Nobody sells "the Mongo client that won't let you nuke prod."** For
regulated teams that alone justifies the price.

**c. AI that respects the data — 3 weeks.** `Features/Assist/` already has completion, a query
vocabulary, field harvesting and index hints. Extend it to: natural language → filter/pipeline,
plain-English explanation of an explain plan, and an index advisor from the profiler. Critical
design constraint: **schema-only prompting by default, never document values**, with a visible
"what was sent" panel and support for a local model (Ollama) or the user's own API key. "Your data
never leaves your machine" is a feature Compass's cloud GenAI cannot claim.

**d. Multi-connection workspaces — 1 week.** Saved sessions restoring tabs/queries across several
servers at once, an area where the multi-session `SessionHub` already gives you the foundation.

**e. Speed, proven.** The PRD's performance budgets are enforced in tests. Publish a benchmark page
— cold launch, RAM with 5 connections, time to first page of a 1.2M-doc collection — against
Compass. A measured 10× RAM advantage is a marketing asset most competitors cannot answer.

---

## 5. Positioning and pricing

- **Position:** *"The Mongo client for people who run Mongo in production."* Not "Compass but
  native" — speed alone loses to free. Safety + speed + no cloud is a defensible slot.
- **Price:** $79 one-time including 12 months of updates (perpetual fallback to the last version
  you paid for), or $8/month. Team: $59/seat/year with shared encrypted connection profiles.
  Free tier limited to 2 saved connections and localhost — this converts hobbyists into evangelists
  without cannibalising paid seats.
- **Target buyer:** backend/platform engineers and DBAs at 20–500-person companies on Atlas or
  self-hosted replica sets, on Macs, who currently tolerate Compass.

---

## 6. Sequenced plan

Effort is one experienced developer. Roughly 6 months to a credible v1.0 commercial release.

**Phase 1 — stop lying (3 weeks). Ship nothing else until this is done.**
1. Disable SSH + the four unsupported auth methods + client-cert TLS in the UI today, with tooltips
   saying why. (1 day)
2. `ProcessTunnel` SSH via `/usr/bin/ssh -L`, with hostname-verification and replica-set handling.
3. Fork MongoKitten: X.509, SASL PLAIN, client-cert mTLS, certificate-verification override.
4. Regression suite covering each against a real server (extend `Scripts/mongo-up.sh` with TLS and
   X.509 fixtures).

**Phase 2 — become sellable (4 weeks).**
Developer ID + notarization + DMG · Sparkle · Ed25519 licensing + 14-day trial · Paddle/Lemon
Squeezy · landing page · GitHub Actions release pipeline · privacy policy.

**Phase 3 — become desirable (8 weeks).**
Dark mode · change-stream live tail · export-to-language · Safe Mode · charts · query profiler.

**Phase 4 — become defensible (10 weeks).**
Atlas + Vector Search index management · MONGODB-AWS and OIDC auth · local-first AI assist ·
GridFS · user/role management · data compare & sync.

**Cut from scope:** Kerberos, SQL→aggregation, Windows/Linux ports, team cloud sync. Each is
expensive and none is decisive at this stage.

---

## 7. Two risks worth naming now

- **Single-driver dependency.** MongoKitten has one primary maintainer. You are about to build a
  commercial product on it. Fork deliberately, vendor the fork, keep your own test matrix against
  MongoDB 5/6/7/8, and treat upstream merges as optional.
- **Compass is free and MongoDB Inc. ships it.** You will never win on breadth. Win on the three
  things a company that gives software away for free is structurally bad at: native performance,
  opinionated production safety, and privacy-preserving AI.
