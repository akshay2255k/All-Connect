@echo off
setlocal
call "C:\Program Files\Microsoft Visual Studio\18\Insiders\VC\Auxiliary\Build\vcvars64.bat"
if errorlevel 1 exit /b 1

pushd "%~dp0"
cl /nologo /O2 /W3 /EHsc /LD /DUNICODE /D_UNICODE /I. unlock_provider.cpp /Fe:AllConnectUnlock.dll /link /DEF:AllConnectUnlock.def ole32.lib shlwapi.lib advapi32.lib secur32.lib user32.lib gdi32.lib
set ERR1=%ERRORLEVEL%
if %ERR1% NEQ 0 (
    popd
    exit /b %ERR1%
)

cl /nologo /O2 /W3 /EHsc /DUNICODE /D_UNICODE service_host.cpp /Fe:AllConnectUnlockSvcHost.exe /link advapi32.lib
set ERR2=%ERRORLEVEL%
popd
if %ERR2% NEQ 0 exit /b %ERR2%

echo Built: %~dp0AllConnectUnlock.dll
echo Built: %~dp0AllConnectUnlockSvcHost.exe
