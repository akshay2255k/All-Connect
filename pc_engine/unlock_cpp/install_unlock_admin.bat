@echo off
setlocal
set "CPP_DIR=%~dp0"
set "PC_DIR=%~dp0.."
set "DLL_SRC=%CPP_DIR%AllConnectUnlock.dll"
set "HOST_SRC=%CPP_DIR%AllConnectUnlockSvcHost.exe"
set "PY_SVC_SRC=%PC_DIR%\unlock_service.py"
set "PY_EXE=%PC_DIR%\venv\Scripts\python.exe"

set "BASE_PD=C:\ProgramData\AllConnect"
set "VAULT_DIR=%BASE_PD%\unlock"
set "DLL_DST=%BASE_PD%\AllConnectUnlock.dll"
set "HOST_DST=%VAULT_DIR%\AllConnectUnlockSvcHost.exe"
set "PY_SVC_DST=%VAULT_DIR%\unlock_service.py"

if not exist "%DLL_SRC%" (
    echo [ERROR] AllConnectUnlock.dll not found. Run build_unlock.bat first!
    exit /b 1
)
if not exist "%HOST_SRC%" (
    echo [ERROR] AllConnectUnlockSvcHost.exe not found. Run build_unlock.bat first!
    exit /b 1
)

if not exist "%BASE_PD%" mkdir "%BASE_PD%"
if not exist "%VAULT_DIR%" mkdir "%VAULT_DIR%"

copy /Y "%DLL_SRC%" "%DLL_DST%" >nul
if errorlevel 1 (
    echo [ERROR] Run as Administrator to install All Connect Biometric Unlock!
    exit /b 1
)

icacls "%BASE_PD%" /grant "NT AUTHORITY\SYSTEM:(OI)(CI)(RX)" >nul 2>&1
icacls "%BASE_PD%" /grant "Users:(OI)(CI)(RX)" >nul 2>&1

rem Lock vault & service binary folder strictly to SYSTEM and Administrators (remove Users)
icacls "%VAULT_DIR%" /inheritance:r /grant:r "NT AUTHORITY\SYSTEM:(OI)(CI)F" /grant:r "BUILTIN\Administrators:(OI)(CI)F" >nul
if errorlevel 1 (
    echo [ERROR] Failed to secure ACL on %VAULT_DIR%.
    exit /b 1
)

copy /Y "%HOST_SRC%" "%HOST_DST%" >nul
copy /Y "%PY_SVC_SRC%" "%PY_SVC_DST%" >nul
> "%VAULT_DIR%\service_host.cmd.txt" echo "%PY_EXE%" -u "%PY_SVC_DST%" --service

regsvr32 /s "%DLL_DST%"
if errorlevel 1 (
    echo [ERROR] regsvr32 failed on AllConnectUnlock.dll!
    exit /b 1
)

sc stop AllConnectUnlockService >nul 2>&1
timeout /t 1 /nobreak >nul
sc delete AllConnectUnlockService >nul 2>&1
timeout /t 1 /nobreak >nul

sc create AllConnectUnlockService binPath= "\"%HOST_DST%\"" start= auto obj= LocalSystem DisplayName= "All Connect Biometric Unlock Service" >nul
if errorlevel 1 (
    echo [ERROR] Failed to create AllConnectUnlockService!
    exit /b 1
)
sc description AllConnectUnlockService "Zero-trust Session 0 biometric unlock listener for All Connect." >nul
netsh advfirewall firewall delete rule name="All Connect Biometric Unlock LAN 8769" >nul 2>&1
netsh advfirewall firewall add rule name="All Connect Biometric Unlock LAN 8769" dir=in action=allow protocol=TCP localport=8769 profile=private >nul 2>&1
sc start AllConnectUnlockService >nul

echo [OK] AllConnectUnlock.dll & AllConnectUnlockService installed!
echo [NEXT] Run: "%PY_EXE%" "%PC_DIR%\setup_unlock_admin.py" to enroll your Windows login password.
