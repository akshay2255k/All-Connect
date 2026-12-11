@echo off
setlocal
call "C:\Program Files\Microsoft Visual Studio\18\Insiders\VC\Auxiliary\Build\vcvars64.bat"
if errorlevel 1 exit /b 1

pushd "%~dp0"
cl /nologo /O2 /EHsc /LD /DUNICODE /D_UNICODE /I. vcam_source.cpp /Fe:AllConnectVCam.dll /link /DEF:AllConnectVCam.def mf.lib mfplat.lib mfuuid.lib ole32.lib oleaut32.lib advapi32.lib user32.lib gdi32.lib
set ERR=%ERRORLEVEL%
popd
if %ERR% NEQ 0 exit /b %ERR%

echo Built: %~dp0AllConnectVCam.dll
