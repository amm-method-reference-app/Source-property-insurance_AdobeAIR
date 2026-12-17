# Operations, troubleshooting, backup and acceptance

**What has and has not happened.** Nothing in this document has been executed. The application has not been compiled, installed, launched, backed up or restored. The steps below describe what the application is designed to do, and each must be checked by you on a real build. Record every result in `docs/STATUS.md`. The workflows in `docs/STATUS.md` are **Not run** until then.

## 1. Installation

Follow `docs/BRING-UP.md`. There is no installer. The packaged `.air` file, once built, installs like any AIR 2.x application. It requests no network permission and uses only local files.

## 2. Files the application writes

| Item | Location | Notes |
| --- | --- | --- |
| Database | `pi-demo.db` in the application storage directory | SQLite. Contains everything, including audit and error logs. Synthetic data only. |
| Documents | A `documents` folder beside the database | Uploaded files are stored under generated names (`DOC-000001.ext`), never under the names the user supplied. The database records the SHA-256 of each file. |
| Exports | Chosen by the user through the save dialog | CSV files. Formula-like cells are prefixed with an apostrophe. |

The application storage directory is shown in the status bar. Use it to find the files.

## 3. Daily operation

- Sign in. The idle timeout (20 minutes by default, `SESSION_IDLE_MINUTES`) signs you out. Five failed logins lock the account for 15 minutes (`LOCKOUT_THRESHOLD`, `LOCKOUT_MINUTES`). Both are set in the `app_config` table.
- The scheduler runs the five batch jobs (renewal, expiration, fraud, payment, reserve) once per day (`JOB_INTERVAL_MINUTES`, default 1440). **It runs only while the application is open.** There is no background service. Use the Jobs tab to run a job by hand.
- Long reports and seeding block the window while they run. The database is synchronous. Wait for them to finish.

## 4. Troubleshooting

| Symptom | Likely cause | What to do |
| --- | --- | --- |
| "Database is unavailable" at start | The database file cannot be opened or the schema is missing | Check the path in the status bar. Use Retry. If the file is damaged, restore it from backup (section 5). |
| Login refused, "invalid username or password" | Wrong password, or the account is locked | The message is generic on purpose. Wait 15 minutes, or ask an administrator to reset the password. |
| Account keeps locking | Repeated failed logins | Check the audit log for `auth.login` denied entries. |
| A job shows "Failed" | One or more items failed | Read the job's message and the error log. Failed items are logged and skipped; the others still run. |
| A seed or reset refuses to run | Wrong marker, non-demo file name, non-empty target, or wrong phrase | Read the message. Seeding is designed to refuse these cases. Do not work around it. |
| Screen freezes during a report | Synchronous database access | Wait. A very large report is capped at 5,000 rows. |
| Compile fails at the first build | Written from memory, never compiled | See `docs/BRING-UP.md` section 4. Report the first error. |

## 5. Backup and restore (designed, not run)

**Back up** while the application is closed:

```powershell
Copy-Item "$env:APPDATA\<AIR application storage path>\pi-demo.db" "D:\backup\pi-demo-$(Get-Date -Format yyyyMMdd-HHmm).db"
Copy-Item "<documents folder>" "D:\backup\documents-$(Get-Date -Format yyyyMMdd-HHmm)" -Recurse
```

Replace the bracketed paths with the paths shown in the status bar. Copying the database while it is open can capture an incomplete write, so close the application first.

**Restore:** close the application, copy the backup database and the documents folder back over the originals, then start the application and sign in. Check the Dashboard counts against the backup you took.

Backups contain every password hash and the audit history. Treat them as sensitive, even though the data is synthetic.

## 6. Test and acceptance

Acceptance means every item below has a recorded result, with the date, the build and the observed outcome. An item left blank is not accepted.

| Area | Check | Result (fill in) |
| --- | --- | --- |
| Build | `build\build.bat compile` produces `PiApp.swf` | |
| Tests | `build\build.bat test` report with pass and fail counts | |
| Security | Known-answer tests for SHA-256, HMAC and PBKDF2 pass | |
| Login | First admin created; wrong password refused; lockout after 5 failures | |
| Customers | Create, search, edit; duplicate warning | |
| Policies | Quote, refer, bind, endorse, cancel, reinstate, renew | |
| Claims | First notice of loss, reserve, payment approval, four-eyes refusal, close | |
| Billing | Invoice, payment, refund approval, overdue marking | |
| Documents | Upload, read back, SHA-256 verified, remove | |
| Reports | CSV export opens in a spreadsheet with escaped cells | |
| Jobs | Each of the five jobs runs and writes a `job_run` row | |
| Seed | Load on a fresh demo file; refuse a second load; reset with the phrase | |

## 7. Limits you should expect

- Application checks cannot stop anyone who can read or write the SQLite file directly.
- The password hash is weak by current standards (1,000 iterations).
- No encryption at rest. No audit of direct file access.
- The application has no multi-user server. Two copies on the same file are not safe.
