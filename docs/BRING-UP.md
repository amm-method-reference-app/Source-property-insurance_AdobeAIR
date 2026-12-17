# Bring-up guide

**What has and has not happened.** The source was written and passed the local static cross-reference check (`tools/static_check.js`). It has **not** been compiled, packaged, launched or tested. No Flex SDK, AIR SDK, Java or SQLite engine was on the build machine, so no ActionScript or MXML has been executed. Expect compiler errors on the first build. Treat every step below as **Not run** until you have done it yourself and recorded the result.

This guide assumes Windows 10 or 11 and PowerShell. Every SDK must come from its official download page. Do not use cracked or mirrored copies. Unpack downloads into their own empty folders, and treat them as untrusted until checked.

## 1. Prerequisites (check each; nothing is installed by this project)

| Item | Why | Source |
| --- | --- | --- |
| Java runtime | Runs the Flex compiler (`mxmlc`/`amxmlc`) | Official Java download page |
| Flex SDK, 3.5 era | Provides the `mx:` MXML components and `amxmlc` | Apache Flex archive (official) |
| AIR SDK, 2.x era | Provides `adl` (debug launcher) and `adt` (packager), overlaid on the Flex SDK | Official AIR SDK download page |
| Node.js (any current LTS) | Runs the project's tooling only (`tools/*.js`) | nodejs.org |

Versions are the ones the research note describes as plausible for 2008 to 2012. **Which exact builds are compatible has not been verified.** See `docs/RESEARCH-NOTE.md`.

Check the local state first:

```powershell
node --version
java -version
```

## 2. Set the SDK locations (for this session only)

```powershell
$env:FLEX_HOME = "C:\sdk\flex"
$env:AIR_SDK_HOME = "C:\sdk\air"
```

Replace the paths with your unpacked folders. `FLEX_HOME` must contain `bin\amxmlc.bat`. `AIR_SDK_HOME` must contain `bin\adl.exe` and `bin\adt.bat`.

## 3. Check the tooling (no SDK needed)

From the project root:

```powershell
powershell -File scripts\check-all.ps1
```

This regenerates `src/pi/db/SchemaSql.as` from `sql/schema.sql`, runs the static cross-reference check, measures line counts, rebuilds the two HTML pages and checks their tags and links. It does not compile or run the application. The last step prints the static check result. A non-zero exit means a check failed, and the script stops.

## 4. Compile the application (first real test; expect errors)

```powershell
build\build.bat compile
```

Output goes to `build\out\PiApp.swf`. If it fails, copy the **first** compiler error here, with the file and line. That first error is the most useful thing to send back. Do not fix several at once; fix the first, rebuild, and repeat.

## 5. Compile the test runner

```powershell
build\build.bat test
```

This compiles `src\pi\test\TestMain.as` only. The test report goes to `trace()`. To read it you need a debugger or a log, because the class does not draw anything. Record the pass and fail counts. A test that was never executed is not a pass.

## 6. Launch the application

```powershell
build\build.bat run
```

On first start the application asks you to create the first administrator. The demo database is `pi-demo.db` in the application storage directory (the path is shown in the status bar). The app never stores or logs the password you type.

## 7. Load the synthetic demo data (optional, typed confirmation)

Seeding is allowed only on the labelled demo database. The app refuses a database whose marker is not `PI-DEMO-AIR`, refuses a target that already holds customers, and asks you to type the phrase `LOAD DEMO DATA`. Reset asks for `DELETE DEMO DATA`. Both phrases are shown on the Admin tab.

## 8. Packaging (optional)

```powershell
build\build.bat package
```

If `build\out\demo-cert.p12` does not exist, the script prints the `adt -certificate` command for you to run yourself. Choose your own certificate password when adt asks for it. Do not save the password in a file.

## 9. Record your result

Copy `docs/STATUS.md`'s table and fill in what you actually observed: SDK names and versions, the first error, the test counts, and whether the app started. Nothing counts as verified until that record exists.

## Known first-run risks

- The attribute and class names for the Flex 3.5 components and AIR 2.x APIs were written from memory. Expect a few missing or renamed members.
- The app descriptor namespace and element names are unverified (see `src/PiApp-app.xml`).
- The password hash uses a self-written SHA-256 and PBKDF2 with 1,000 iterations. It is correct only if the known-answer tests pass; see `docs/ARCHITECTURE.md`.
