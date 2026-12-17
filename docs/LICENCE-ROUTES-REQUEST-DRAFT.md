# Draft request template: obtaining the build tools (NOT SENT)

**Status: template only. Nothing was sent, submitted or registered.** Placeholders in square brackets are for you to fill in. Do not add personal or
company details until you decide to use a route.

## What is needed to build and run this project

| Item | Purpose | Route to check |
| --- | --- | --- |
| A Java runtime | Runs the Flex and AIR compiler tools | Any current vendor's official download. |
| An AIR SDK with compiler (`amxmlc`), debug launcher (`adl`) and packager (`adt`) | Build, run and package | The current AIR SDK from its present publisher (Harman). Check the licence terms on its download page. |
| A Flex SDK (Apache Flex) | Provides the `mx:` MXML components | The Apache Flex project's official release page. Check the licence there. |
| A code-signing certificate | Needed by `adt` to package an `.air` file | A self-signed certificate made by `adt` is enough for local testing (unverified). A commercial certificate is only needed to distribute. |
| A Windows machine | Runs the application | The machine you already use. |

Use only official download pages. Do not use cracked or mirrored copies. Treat everything downloaded as untrusted until checked, and unpack it in its own empty folder.

## Draft message (for a licensing or support contact, if your organisation requires one)

> Subject: Licence question for training use of the AIR SDK
>
> Hello,
>
> I am [YOUR NAME] at [COMPANY]. I would like to confirm that the current AIR SDK and the Apache Flex SDK may be used in an internal, non-production training
> project that builds a desktop sample application with synthetic data. The project will not be distributed outside [COMPANY].
>
> Please tell me:
> 1. whether the AIR SDK licence permits this use, and for how many developers;
> 2. which AIR runtime version the SDK produces and for which Windows versions;
> 3. whether a self-signed certificate is acceptable for internal packaging.
>
> You can reach me at [EMAIL].
>
> Thank you,
> [YOUR NAME]

## Before sending anything

- Read the licence on the official download page first. The answer may already be there.
- Do not include customer data, the project source, or credentials.
- Keep a record of who you asked and the date: [DATE SENT] / [REPLY RECEIVED].
