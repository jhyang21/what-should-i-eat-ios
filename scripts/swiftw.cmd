@echo off
rem Run the Windows Swift toolchain inside the MSVC build environment.
rem Usage (from Packages\WSIEKit): ..\..\scripts\swiftw.cmd test
setlocal
set "PF86=%ProgramFiles(x86)%"
set "VSROOT="
for /f "usebackq delims=" %%i in (`"%PF86%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSROOT=%%i"
if not defined VSROOT echo swiftw: Visual Studio C++ build tools not found 1>&2
if not defined VSROOT exit /b 1
call "%VSROOT%\VC\Auxiliary\Build\vcvars64.bat" >nul
set "SWIFTROOT=%LOCALAPPDATA%\Programs\Swift"
set "PATH=%SWIFTROOT%\Toolchains\6.2.4+Asserts\usr\bin;%SWIFTROOT%\Runtimes\6.2.4\usr\bin;%PATH%"
if not defined SDKROOT set "SDKROOT=%SWIFTROOT%\Platforms\6.2.4\Windows.platform\Developer\SDKs\Windows.sdk\"
swift %*
exit /b %ERRORLEVEL%
