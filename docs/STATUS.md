# Status

**Status: source-complete, not run.** The application source is written. It has **not** been compiled, packaged, launched or tested by anyone. The only checks that ran were local Node tools (listed below). Every feature is **Not run** until someone builds the application and records the result in the table below.

Three honesty states are used throughout:

- **Verified by execution**: an artefact was built or run and the observed result is recorded. Nothing in the application is in this state.
- **Statically checked**: the heuristic cross-reference tool (`tools/static_check.js`) found no problem. It is not a compiler and does not check types, SDK members or runtime behaviour.
- **Not run**: written, not executed.

## 1. What ran

| Command | Result |
| --- | --- |
| `node tools/gen_schema_as.js` | Generated `src/pi/db/SchemaSql.as` from the schema (25 tables, 51 statements). |
| `node tools/gen_crypto_vectors.js` | Printed known-answer vectors from Node's built-in crypto. The ActionScript was not run against them. |
| `node tools/static_check.js` | 0 errors and 0 warnings. Statically checked only. |
| `node tools/count_loc.js` | Line counts are in `docs/loc-measurement.json` and quoted in the summary page. |

## 2. Size (measured by script, not estimated)

Figures come from `docs/loc-measurement.json`. The same numbers appear in `docs/project-summary.html`.

Target: about 10,000 lines, reference range 8,500 to 11,500 across application and test code.

Measured (`node tools/count_loc.js`, 2026-12-16, after the last source edit):

- Application ActionScript and MXML script: 7,483 code lines (60 files).
- Test ActionScript: 4,995 code lines (43 files, 402 test declarations).
- Application plus test: **12,478 code lines**, which is **above** the 11,500 top of the reference range by 978 lines. This was not trimmed or padded.
- Markup (MXML layout, 17 files): 1,025 code lines. SQL: 314. Generated schema: 57. Tooling: 955. Reported separately.

## 3. Feature status

| Area | Written | Statically checked | Verified by execution |
| --- | --- | --- | --- |
| Authentication, sessions, lockout, password rules | Yes | Yes | No |
| Password hashing (SHA-256, HMAC, PBKDF2) | Yes | Yes | No (known-answer vectors exist, not yet run against the code) |
| Customers and properties | Yes | Yes | No |
| Rating and worksheet | Yes | Yes | No |
| Policies (quote, bind, endorse, cancel, reinstate, renew) | Yes | Yes | No |
| Underwriting referrals and moratoriums | Yes | Yes | No |
| Claims, reserves, payments, recoveries | Yes | Yes | No |
| Fraud scoring | Yes | Yes | No |
| Billing, refunds, commissions | Yes | Yes | No |
| Reinsurance (treaties and cessions) | Yes | Yes | No |
| Documents (upload, verify, remove) | Yes | Yes | No |
| Templates and letters | Yes | Yes | No |
| Tasks and diaries | Yes | Yes | No |
| Reports and CSV export | Yes | Yes | No |
| Administration, audit search, config | Yes | Yes | No |
| Synthetic seed with typed phrases | Yes | Yes | No |
| Five batch jobs | Yes | Yes | No |
| Desktop views (Flex MXML) | Yes | Structure and ids only | No |
| App descriptor and build script | Yes | XML parse only | No |

"Statically checked" for the views means only well-formed XML, unique ids, and calls to services that exist with matching arity. It does not check MXML property names or the Flex 3.5 component set.

## 4. Test status

Test files exist for every area above. The test runner (`src/pi/test/TestMain.as`) has never run. The expected values in the tests were worked out by hand and have not been checked against a run. Declared test count: 402 (`add("name", function` declarations, counted by regex in `docs/loc-measurement.json`). A declared test is not a passing test.

## 5. Known gaps and limits

- Nothing has been compiled. The first compile will show errors in code written from memory.
- Flex 3.5 and AIR 2.x API names are unverified. Some may not exist or may have different signatures.
- PBKDF2 at 1,000 iterations is weak by current standards.
- Self-written cryptography has not been reviewed.
- Application checks cannot stop direct access to the database file.
- Scheduled jobs run only while the application is open.
- Synchronous database access blocks the window during long operations.
- Test expectation values were worked by hand. Some expected numbers may be wrong.
- A narrow `Sha256` length issue exists above 256 MB. Documents are capped at 512 KB, so it cannot be reached through the application.
- A denied permission is audited only outside a transaction, by design, because the rollback would remove the row.

## 6. Next step

Follow `docs/BRING-UP.md`. Record the first compiler error, the test report counts and any launch result in this file.
