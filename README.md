# Property insurance demo on Adobe AIR (ActionScript 3 + Flex MXML)

**Status: source-complete, not run.** The source for a synthetic, non-production property-insurance desktop application was written. It has **not** been compiled, packaged, launched or tested. No Flex SDK, AIR SDK, Java or SQLite engine was present on the build machine, so no ActionScript or MXML has executed. The only checks that ran are local Node tools (see `docs/STATUS.md`).

## What this is

- A desktop client for a fictional property insurer: customers, policies, underwriting, claims, billing, reinsurance, documents, tasks, reports, administration and batch jobs.
- Data is entirely synthetic. The demo database is local, encrypted by nothing, and refuses to be seeded or reset unless it carries the demo marker.
- No server, no network port, no remote call. One local SQLite file.

## What it is not

- Not a production system and not for real customer or financial data.
- Not compiled, not tested, not verified on any machine.
- Not secure against anyone with direct access to the database file.

## Where to start

| Document | Purpose |
| --- | --- |
| [docs/STATUS.md](docs/STATUS.md) | What has and has not been verified, feature by feature |
| [docs/BRING-UP.md](docs/BRING-UP.md) | Install the SDKs, compile, test, launch. Start here to make it real. |
| [docs/OPERATIONS.md](docs/OPERATIONS.md) | Daily operation, troubleshooting, backup and restore, acceptance |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Diagram, layers, dependencies, network matrix, deviations |
| [docs/RESEARCH-NOTE.md](docs/RESEARCH-NOTE.md) | Technology and era research, with what is verified and what is not |
| [docs/LICENCE-ROUTES-REQUEST-DRAFT.md](docs/LICENCE-ROUTES-REQUEST-DRAFT.md) | A template for licence questions. Not sent. |
| [docs/project-summary.html](docs/project-summary.html) | Measured size and verification states |
| [docs/token-usage-and-time.html](docs/token-usage-and-time.html) | Usage record; most figures are unavailable |

## Layout

```
src/pi/core       constants, money, dates, validation, CSV, logging, config
src/pi/db         SQLite wrapper, generated schema statements, schema creation
src/pi/security   SHA-256, PBKDF2, sessions, permissions, context
src/pi/service    business services (static, permission-checked, transactional)
src/pi/job        batch jobs and the in-app scheduler
src/pi/ui         Flex 3.5 MXML views and helpers
src/pi/test       unit and workflow tests (run inside AIR, not yet run)
src/PiApp-app.xml AIR application descriptor (unverified)
sql/schema.sql    the schema (hand-written)
tools/            Node tooling: schema generator, static check, line count, HTML pages
scripts/          check-all.ps1 runs the tooling in order
build/            build.bat (unverified) and build notes
```

## Local checks (no SDK needed)

```powershell
powershell -File scripts\check-all.ps1
```

This regenerates the schema statements, runs the static cross-reference check, measures line counts, rebuilds the two HTML pages and checks their links. It does not compile or run the application.

Measured size (application plus test ActionScript, code lines only): 12,478, which is above the 8,500–11,500 reference range. See `docs/STATUS.md` and `docs/project-summary.html`.

## Licence and third parties

No third-party library is included. The Flex and AIR SDKs must be obtained from their official publishers under their own licence terms. See the request draft and `docs/BRING-UP.md`.
