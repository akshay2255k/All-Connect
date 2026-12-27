; Inno Setup 6 Script for All Connect (Windows 11)
#define MyAppName "All Connect"
#define MyAppVersion "1.3.6"
#define MyAppPublisher "Across"
#define MyAppURL "https://github.com/akshay2255k/All-Connect"
#define MyAppExeName "AllConnect.exe"

[Setup]
AppId={{B9F2E8D4-4F62-4C9A-9D81-AC2026000001}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} v{#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}/releases
DefaultDirName={autopf}\All Connect
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\release\v{#MyAppVersion}
OutputBaseFilename=AllConnect_Setup_v{#MyAppVersion}
SetupIconFile=..\windows_app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=force
RestartApplications=no
VersionInfoVersion={#MyAppVersion}.0
VersionInfoCompany={#MyAppPublisher}
VersionInfoProductName={#MyAppName}
VersionInfoDescription=All Connect Windows Setup

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
; Windows Flutter Desktop Release Files -> {app}\
Source: "..\windows_app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

; Frozen All Connect PC Engine (with bundled cloudflared.exe) -> {app}\engine\
Source: "..\pc_engine_dist\AllConnectEngine\*"; DestDir: "{app}\engine"; Flags: ignoreversion recursesubdirs createallsubdirs

; Native Windows Credential Provider, Service Host & Virtual Camera DLL -> {app}\credential_provider\
Source: "..\pc_engine\unlock_cpp\AllConnectUnlock.dll"; DestDir: "{app}\credential_provider"; Flags: ignoreversion
Source: "..\pc_engine\unlock_cpp\AllConnectUnlockSvcHost.exe"; DestDir: "{app}\credential_provider"; Flags: ignoreversion
Source: "..\pc_engine\vcam_cpp\AllConnectVCam.dll"; DestDir: "{app}\credential_provider"; Flags: ignoreversion

; Native Windows 11 Share Target Handler & Signed Sparse MSIX Package -> {app}\
Source: "..\installer\share_target\out\AllConnectShareTarget.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\installer\share_target\out\AllConnectShareTarget.msix"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\installer\share_target\out\AllConnectShareTarget.cer"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\installer\share_target\out\Assets\*.png"; DestDir: "{app}\Assets"; Flags: ignoreversion

[Registry]
; Register Windows tel: and callto: protocol handlers (shows All Connect alongside Phone Link)
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel"; ValueType: string; ValueName: ""; ValueData: "URL:All Connect Tel Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel"; ValueType: string; ValueName: "FriendlyTypeName"; ValueData: "All Connect"
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel\Application"; ValueType: string; ValueName: "ApplicationName"; ValueData: "All Connect"
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel\Application"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Place phone calls via All Connect"
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel\Application"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: "{app}\{#MyAppExeName},0"
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#MyAppExeName},0"
Root: HKCU; Subkey: "Software\Classes\AllConnect.tel\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\tel\OpenWithProgids"; ValueType: string; ValueName: "AllConnect.tel"; ValueData: ""; Flags: uninsdeletevalue

Root: HKCU; Subkey: "Software\Classes\AllConnect.callto"; ValueType: string; ValueName: ""; ValueData: "URL:All Connect CallTo Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AllConnect.callto"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AllConnect.callto"; ValueType: string; ValueName: "FriendlyTypeName"; ValueData: "All Connect"
Root: HKCU; Subkey: "Software\Classes\AllConnect.callto\Application"; ValueType: string; ValueName: "ApplicationName"; ValueData: "All Connect"
Root: HKCU; Subkey: "Software\Classes\AllConnect.callto\Application"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Place phone calls via All Connect"
Root: HKCU; Subkey: "Software\Classes\AllConnect.callto\Application"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: "{app}\{#MyAppExeName},0"
Root: HKCU; Subkey: "Software\Classes\AllConnect.callto\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#MyAppExeName},0"
Root: HKCU; Subkey: "Software\Classes\AllConnect.callto\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\callto\OpenWithProgids"; ValueType: string; ValueName: "AllConnect.callto"; ValueData: ""; Flags: uninsdeletevalue

Root: HKCU; Subkey: "Software\All Connect\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "All Connect"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\All Connect\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "All Connect cross-device phone dialer & companion"
Root: HKCU; Subkey: "Software\All Connect\Capabilities\URLAssociations"; ValueType: string; ValueName: "tel"; ValueData: "AllConnect.tel"
Root: HKCU; Subkey: "Software\All Connect\Capabilities\URLAssociations"; ValueType: string; ValueName: "callto"; ValueData: "AllConnect.callto"
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "All Connect"; ValueData: "Software\All Connect\Capabilities"; Flags: uninsdeletevalue

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\{cm:UninstallProgram,{#MyAppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\engine\AllConnectEngine.exe"; Parameters: "--mode system-setup --apply-all"; StatusMsg: "Configuring Windows Firewall, Auto-Start, and Biometric Unlock Service..."; Flags: runhidden waituntilterminated
Filename: "{app}\engine\AllConnectEngine.exe"; Parameters: "--mode system-setup --register-user-share"; StatusMsg: "Registering Windows 11 Share Sheet target..."; Flags: runasoriginaluser runhidden waituntilterminated
Filename: "{app}\engine\AllConnectEngine.exe"; Parameters: "--mode server"; Flags: runasoriginaluser runhidden nowait
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: runasoriginaluser nowait postinstall skipifsilent

[UninstallRun]
Filename: "{app}\engine\AllConnectEngine.exe"; Parameters: "--mode system-setup --uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "AllConnectCleanUninstall"

[Code]
procedure StopRunningAllConnectProcesses();
var
  ResultCode: Integer;
begin
  Exec('sc.exe', 'stop AllConnectUnlockService', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM AllConnect.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM windows_app.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM AllConnectEngine.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM AllConnectServer.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM AllConnectShareTarget.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM AllConnectUnlockSvcHost.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM cloudflared.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(1200);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  StopRunningAllConnectProcesses();
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
  StopRunningAllConnectProcesses();
end;
