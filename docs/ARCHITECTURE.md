# Architecture

**What has and has not happened.** The design below is implemented in source. None of it has been compiled or executed. Every technology choice is from memory or from one fetched Wikipedia page; see `docs/RESEARCH-NOTE.md`.

## 1. Diagram

```
+--------------------------------------------------------------+
|  Adobe AIR 2.x desktop runtime (Windows)                     |
|                                                              |
|  pi.ui (Flex 3.5 MXML views)                                 |
|    PiApp -> LoginView, Dashboard, Customers, Policies,       |
|             Underwriting, Claims, Billing, Reinsurance,      |
|             Documents, Tasks, Reports, Admin, Jobs           |
|        |  model (AppModel), UiUtil.guarded, Fx helpers       |
|        v                                                     |
|  pi.service + pi.job (ActionScript 3, static services)        |
|    permission check -> validate -> tx { mutate + audit }      |
|    HOOK methods called between services (no UI access)       |
|        |                                                     |
|        v                                                     |
|  pi.db.Database (SQLite via flash.data.SQLConnection, sync)   |
|  pi.security (Sha256, PasswordHasher, Context, Session)      |
|        |                                                     |
|        v                                                     |
|  Local files: pi-demo.db, documents/ folder                  |
+--------------------------------------------------------------+
```

There is no server, no network port and no remote call. Everything runs in one process.

## 2. Layers and rules

| Layer | Package | Rule |
| --- | --- | --- |
| Views | `pi.ui` | Call services only through `UiUtil.guarded`. Never write SQL. Never call HOOK methods. |
| Services | `pi.service` | Every public method is `public static`, takes `ctx:Context` first, checks permission first, writes inside `db.tx`. |
| Jobs | `pi.job` | Call services; one job run writes one `job_run` row; per-item failure is logged and the run continues. |
| Data | `pi.db` | Named parameters only. Rows are plain Objects. `openMemory()` is for tests only. |
| Core | `pi.core` | Money in integer cents, dates as ISO text in UTC, `Clock` is the only source of "now". |
| Security | `pi.security` | Role-to-permission matrix in `Permission`. Sessions expire when idle. |

## 3. Components and versions (research and design, not all verified)

| Component | Chosen | Status |
| --- | --- | --- |
| Desktop runtime | Adobe AIR 2.x, Windows | Version existence and dates **unverified** (see research note) |
| Language | ActionScript 3 | Unverified against an SDK |
| UI | Flex 3.5-style MXML (`mx:` only) | Unverified against an SDK |
| Database | SQLite, built into AIR | Engine version **unverified** |
| Password hash | PBKDF2-HMAC-SHA-256, self-written | Correct only if the known-answer tests pass |
| Tooling | Node.js (schema generation, line counts, static check, HTML) | Run locally, ordinary tests |

## 4. Dependency inventory

| Dependency | Used for | Where it comes from | Status |
| --- | --- | --- | --- |
| Adobe AIR SDK (`adl`, `adt`, `amxmlc` or `mxmlc`) | Build, run, package | Official AIR SDK download | Not installed |
| Flex SDK, 3.5 era | `mx:` components | Official Apache Flex archive | Not installed |
| Java runtime | Runs the Flex compiler | Official Java download | Not installed |
| Node.js | Project tooling only | nodejs.org | Present on the build machine |
| `flash.*` classes (SQL, filesystem, crypto random, timer) | Database, documents, salts, scheduler | Part of AIR | Unverified against an SDK |
| `mx.*` classes (controls, printing, pop-ups) | UI | Part of the Flex SDK | Unverified against an SDK |
| Node built-in `crypto` | Known-answer test vectors only (`tools/gen_crypto_vectors.js`) | Part of Node | Ran; printed vectors, wrote nothing |

No third-party library is used.

## 5. Network matrix

| From | To | Protocol | Port | Direction | Purpose |
| --- | --- | --- | --- | --- | --- |
| Application | Any host | None | None | None | The application makes no network calls and requests no network permission in its descriptor. |
| Application | Local file system | File I/O | n/a | Local | `pi-demo.db`, the documents folder, exports |
| Build tools | Internet | HTTPS | 443 | Only during SDK download | Not part of the application |

## 6. Deviations from a conventional client/server design

1. **Direct local database.** There is no application server. The desktop client opens the SQLite file itself. This matches the era pattern for a local AIR client, but it means every rule is enforced in the client process. Anyone who can write the file can bypass every check.
2. **Synchronous database access.** Queries block the UI. Long reports and the seed freeze the window.
3. **Scheduler only while open.** The batch jobs run from a timer inside the application. Nothing runs when the application is closed.
4. **Weak password derivation.** PBKDF2 uses 1,000 iterations (`PW_ITERATIONS`). That is far below current guidance. Raising it slows every login in ActionScript and is a decision for you to make after measuring.
5. **Self-written cryptography.** SHA-256, HMAC and PBKDF2 are written in ActionScript. They have not been reviewed by a cryptographer and are not safe for real secrets.
6. **Atomicity.** SQLite transactions wrap each service method. A failure inside a transaction rolls back every change in it, including the audit row.
7. **No encryption at rest.** The database and documents are plain files.
8. **Modern host not used.** The runtime is AIR 2.x. Current AIR is a different product line. Nothing here was tested on a modern host.

## 7. Known untested assumptions

- Every API name in `flash.*` and `mx.*` used in the source was written from memory.
- The AIR application descriptor namespace and elements were written from memory.
- The test suites assume SQLite's `LIKE` is case-insensitive for ASCII, and that the date parser rejects month 13.
- The contract's HOOK methods are exercised only by unit tests of the called service, not by an end-to-end run.
