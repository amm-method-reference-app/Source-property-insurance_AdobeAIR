@echo off
rem NOT RUN. This script has never been executed: no Flex or AIR SDK was available where it was written.
rem Check every flag and path against the SDK you install before relying on it.
rem
rem Required environment (set before running):
rem   FLEX_HOME     folder of the Flex SDK that contains bin\amxmlc.bat   (the AIR SDK is usually overlaid onto it)
rem   AIR_SDK_HOME  folder of the AIR SDK that contains bin\adl.exe and bin\adt.bat
rem
rem Usage:  build\build.bat [compile|test|run|package]      (default: compile)

setlocal
cd /d "%~dp0.."

if "%FLEX_HOME%"=="" goto :noenv
if "%AIR_SDK_HOME%"=="" goto :noenv
goto :start

:noenv
echo ERROR: FLEX_HOME and AIR_SDK_HOME must both be set to your SDK folders.
echo        Example:  set FLEX_HOME=C:\sdk\flex3.5
echo                  set AIR_SDK_HOME=C:\sdk\air2
echo        See build\README-build.txt. Nothing was built.
exit /b 1

:start
if not exist "build\out" mkdir "build\out"
set TARGET=%1
if "%TARGET%"=="" set TARGET=compile
if /i "%TARGET%"=="compile" goto :compile
if /i "%TARGET%"=="test" goto :test
if /i "%TARGET%"=="run" goto :run
if /i "%TARGET%"=="package" goto :package
echo Unknown target "%TARGET%". Use compile, test, run or package.
exit /b 2

:compile
echo Not run before: the next command is untested.
call "%FLEX_HOME%\bin\amxmlc.bat" -source-path=src -output=build\out\PiApp.swf src\pi\ui\PiApp.mxml
if errorlevel 1 exit /b 1
copy /y "src\PiApp-app.xml" "build\out\PiApp-app.xml" >nul
goto :done

:test
echo Not run before: the next command is untested.
call "%FLEX_HOME%\bin\amxmlc.bat" -source-path=src -output=build\out\TestMain.swf src\pi\test\TestMain.as
if errorlevel 1 exit /b 1
echo Compiled TestMain.swf. Running it needs an AIR descriptor for it; see build\README-build.txt.
goto :done

:run
echo Not run before: the adl command below is untested.
"%AIR_SDK_HOME%\bin\adl.exe" "build\out\PiApp-app.xml" "build\out"
goto :done

:package
if exist "build\out\demo-cert.p12" goto :havecert
echo No certificate found at build\out\demo-cert.p12. Create a self-signed one yourself, once, in this console.
echo Not run before: this adt -certificate command. Replace ^<STOREPASS^> with a password you choose; do not save it in any file:
echo     "%AIR_SDK_HOME%\bin\adt.bat" -certificate -cn PiDemo -validityPeriod 2 2048-RSA build\out\demo-cert.p12 ^<STOREPASS^>
echo Then run this script again with the package target.
exit /b 3

:havecert
echo Not run before: the adt -package command below. adt asks for the store password; type it at the prompt.
call "%AIR_SDK_HOME%\bin\adt.bat" -package -storetype pkcs12 -keystore build\out\demo-cert.p12 build\out\PiApp.air build\out\PiApp-app.xml -C build\out PiApp.swf
goto :done

:done
echo Finished target %TARGET%. This only means the commands returned; it says nothing about the result being correct.
endlocal
exit /b 0
