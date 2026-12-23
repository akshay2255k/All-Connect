@echo off
setlocal
call "C:\Program Files\Microsoft Visual Studio\18\Insiders\VC\Auxiliary\Build\vcvars64.bat"
if errorlevel 1 exit /b 1

pushd "%~dp0"
cl /nologo /O2 /MT /std:c++20 /EHsc /LD /DUNICODE /D_UNICODE /I. audio_apo.cpp /Fe:AllConnectAudioAPO.dll /link /DEF:AllConnectAudioAPO.def ole32.lib oleaut32.lib advapi32.lib uuid.lib
set ERR=%ERRORLEVEL%
popd
if %ERR% NEQ 0 exit /b %ERR%

echo Built: %~dp0AllConnectAudioAPO.dll
