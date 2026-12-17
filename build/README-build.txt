BUILD NOTES (nothing here has been run)

No Flex or AIR SDK was available when this project was written, so no compile, test run, launch or package step
has ever been executed. Expect compile errors on the first attempt and fix them from the compiler output.

1. Install a Flex 3.5-era SDK with an AIR 2.x SDK overlaid (or the SDK pair you have), plus a Java runtime.
2. Set FLEX_HOME (contains bin\amxmlc.bat) and AIR_SDK_HOME (contains bin\adl.exe and bin\adt.bat).
3. build\build.bat compile   builds build\out\PiApp.swf from src\pi\ui\PiApp.mxml.
   build\build.bat test      compiles src\pi\test\TestMain.as only (needs its own descriptor to run).
   build\build.bat run       starts the app with adl.
   build\build.bat package   if build\out\demo-cert.p12 is missing it prints the adt -certificate command for you to
                             run yourself (replace <STOREPASS> with a password you choose; never save it in a file),
                             otherwise builds build\out\PiApp.air and adt asks for the password at its prompt.
4. Check src\PiApp-app.xml against the descriptor schema of your SDK: namespace and element names are from memory.
5. The database file pi-demo.db and the documents folder are created in the application storage directory at run time.
