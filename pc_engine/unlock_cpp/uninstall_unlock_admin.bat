@echo off
setlocal
set "DLL_DST=C:\ProgramData\AllConnect\AllConnectUnlock.dll"
set "VAULT_DIR=C:\ProgramData\AllConnect\unlock"

echo Stopping and removing AllConnectUnlockService...
sc stop AllConnectUnlockService >nul 2>&1
timeout /t 1 /nobreak >nul
sc delete AllConnectUnlockService >nul 2>&1

echo Removing firewall rule...
netsh advfirewall firewall delete rule name="All Connect Biometric Unlock LAN 8769" >nul 2>&1

echo Unregistering Credential Provider V2 DLL...
if exist "%DLL_DST%" (
    regsvr32 /u /s "%DLL_DST%"
)
reg delete "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{A11C0002-7D2B-4E91-9A4C-AC0000000002}" /f >nul 2>&1
reg delete "HKCR\CLSID\{A11C0002-7D2B-4E91-9A4C-AC0000000002}" /f >nul 2>&1

if exist "%DLL_DST%" del /f /q "%DLL_DST%" >nul 2>&1
if exist "%VAULT_DIR%" rmdir /s /q "%VAULT_DIR%" >nul 2>&1

echo [OK] All Connect Biometric Unlock cleanly uninstalled.
