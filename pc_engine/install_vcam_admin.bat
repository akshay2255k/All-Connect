@echo off
setlocal
set "SRC=%~dp0vcam_cpp\AllConnectVCam.dll"
set "DST_DIR=C:\ProgramData\AllConnect"
set "DST=%DST_DIR%\AllConnectVCam.dll"

if not exist "%SRC%" (
    echo [ERROR] AllConnectVCam.dll not found at %SRC%
    exit /b 1
)

if not exist "%DST_DIR%" mkdir "%DST_DIR%"
copy /Y "%SRC%" "%DST%" >nul
if errorlevel 1 (
    echo [ERROR] Failed to copy DLL to %DST_DIR%. Run as Administrator!
    exit /b 1
)

icacls "%DST_DIR%" /grant "NT AUTHORITY\LOCAL SERVICE:(OI)(CI)(RX)" >nul 2>&1
icacls "%DST_DIR%" /grant "Users:(OI)(CI)(RX)" >nul 2>&1

regsvr32 /s "%DST%"
if errorlevel 1 (
    echo [ERROR] regsvr32 failed! Please right-click and "Run as administrator".
    exit /b 1
)

echo [OK] All Connect Virtual Camera COM DLL registered at %DST%!
