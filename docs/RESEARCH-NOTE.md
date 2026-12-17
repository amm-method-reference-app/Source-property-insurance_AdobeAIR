# Technology and era research note: Adobe AIR, 2008 to 2012

**Status: limited research. Web search was unavailable in this session** (the search tool was rejected by the model gateway). One reference page
was fetched directly. Everything below is labelled by how it is known. Nothing here was tested on a machine, because no AIR or Flex tooling is installed.

## 1. Confirmed from a fetched page

Source: the English Wikipedia article "Adobe AIR", fetched once in this session. Wikipedia is a secondary source, not vendor documentation.

| Fact | Notes |
| --- | --- |
| AIR 1.0 was released on 25 February 2008 | Start of the requested era. |
| AIR applications are built mainly with ActionScript 3, with Flex (MXML) and with HTML/JavaScript on WebKit | Supports the language choice. |
| AIR includes a built-in SQLite database | Supports the "local SQLite, no server" architecture. |
| Desktop Linux support ended in June 2011 with AIR 2.6 | The app targets Windows only, so this does not constrain it. |
| Adobe handed AIR to Harman in 2019; support for version 32 and earlier ended at the end of 2020 | Support status today. The page names Wipro as the current developer and lists AIR 51.5.1.2 as current. |

## 2. From memory, not verified in this session

These shaped the design but must be checked against Adobe's archived release notes before anyone relies on them.

- AIR 1.5 (about late 2008), AIR 2.0 (about 2010), AIR 2.5 to 2.7 (2010 to 2011), AIR 3.0 (late 2011). **Release dates were not confirmed.**
- Flex 3.x used the MXML 2006 namespace (`xmlns:mx="http://www.adobe.com/2006/mxml"`) and the `mx:` component set. Flex 4 added Spark (`s:`, `fx:`) in 2010.
  The source uses only `mx:` components so it matches Flex 3.5 style. **Unverified.**
- Flex was donated to the Apache Software Foundation in 2011 to 2012. **Unverified.**
- The AIR application descriptor namespace for 2.x was `http://ns.adobe.com/air/application/2.0`. **Unverified.**
- `flash.data.SQLConnection` and `SQLStatement` offer synchronous and asynchronous modes. The code uses synchronous mode through `openMemory()` and `open(File)`. **API names unverified against the SDK.**
- `flash.crypto.generateRandomBytes` exists (AIR 1.5+). **Unverified**; `PasswordHasher.newSalt()` depends on it.
- Typical build: `mxmlc` / `amxmlc` compile, `adl` runs a debug copy, `adt` packages and signs an `.air` file with a certificate. **Command syntax unverified.**

## 3. Choices made

| Choice | Reason |
| --- | --- |
| ActionScript 3 plus Flex 3.5 style MXML (`mx:` only) | Chosen by the user; the dominant AIR style for 2008 to 2010 business clients. |
| AIR 2.x desktop runtime, Windows | The mainstream AIR 2 era; Windows was the usual enterprise desktop. |
| Local SQLite file, no application server | AIR clients commonly used the embedded SQLite file or called remote services. A local file is the only data store that needs no extra install. |
| Self-written SHA-256 and PBKDF2 | The era's AIR runtime had no password-derivation API that this project could confirm. See the limitation below. |
| Tests run inside AIR through a small in-house runner (`TestMain`) | FlexUnit was the usual choice; it is a separate download that could not be checked, so none was assumed. |

## 4. Known limitations of the choices

- **Password hashing is weak by modern standards.** PBKDF2-HMAC-SHA-256 with 1,000 iterations (configurable through `PW_ITERATIONS`) is far below current guidance. It is
  kept low because the self-written hash runs in ActionScript and blocks the UI. Raise it after measuring on a real build.
- **Application checks cannot stop direct file access.** Anyone who can read or write `pi-demo.db` can bypass the role checks.
- **Synchronous SQLite blocks the UI.** Long reports and seeding will freeze the window while they run.
- **The scheduler runs only while the application is open.** There is no service or background process.
- **A modern host is a deviation.** AIR is end-of-life, and current Adobe AIR from Harman is a different product line from the 2008 to 2012 runtime.

## 5. Open items

1. Fetch Adobe's archived AIR and Flex release notes and confirm each date and API in section 2.
2. Confirm whether the Harman AIR SDK can compile this source unchanged, and record the first real compiler error.
3. Confirm the descriptor namespace and the `adt` signing options.
