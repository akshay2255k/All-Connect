# All Connect - Native Windows Audio Engine (AllConnectAudioAPO.dll) Unregistrar (Admin)
param(
    [string]$BackupPath = "",
    [switch]$Silent
)
$ErrorActionPreference = 'Continue'

$Clsid = '{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}'
$LogDir = Join-Path $env:LOCALAPPDATA 'AllConnect\additional_packs\volume_booster'
$LogFile = Join-Path $LogDir 'apo_setup.log'
if (-not $BackupPath) {
    $BackupPath = Join-Path $LogDir 'fx_backup.json'
}
$InstallDir = Join-Path $env:ProgramData 'AllConnect\audio_apo'
$DllDest = Join-Path $InstallDir 'AllConnectAudioAPO.dll'

function Write-Log([string]$msg) {
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $msg"
    if (-not $Silent) { Write-Host $line }
    if (Test-Path $LogDir) { Add-Content -Path $LogFile -Value $line }
}

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class TokenPrivHelperUnreg {
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr ProcessHandle, uint DesiredAccess, out IntPtr TokenHandle);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool LookupPrivilegeValue(string lpSystemName, string lpName, out long lpLuid);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool AdjustTokenPrivileges(IntPtr TokenHandle, bool DisableAll, ref TOKEN_PRIVILEGES NewState, uint BufferLength, IntPtr Prev, IntPtr RetLen);
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    struct TOKEN_PRIVILEGES {
        public uint PrivilegeCount;
        public long Luid;
        public uint Attributes;
    }
    public static bool EnablePrivilege(string name) {
        IntPtr hTok;
        if (!OpenProcessToken(System.Diagnostics.Process.GetCurrentProcess().Handle, 0x20 | 0x08, out hTok)) return false;
        long luid;
        if (!LookupPrivilegeValue(null, name, out luid)) return false;
        TOKEN_PRIVILEGES tp = new TOKEN_PRIVILEGES { PrivilegeCount = 1, Luid = luid, Attributes = 0x2 };
        return AdjustTokenPrivileges(hTok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
    }
}
"@ -ErrorAction SilentlyContinue | Out-Null

function Ensure-FxWrite([string]$subKeyPath) {
    [void][TokenPrivHelperUnreg]::EnablePrivilege('SeTakeOwnershipPrivilege')
    [void][TokenPrivHelperUnreg]::EnablePrivilege('SeRestorePrivilege')
    $admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        $subKeyPath,
        [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
        [System.Security.AccessControl.RegistryRights]::TakeOwnership
    )
    if ($null -eq $key) { return }
    try {
        $acl = $key.GetAccessControl([System.Security.AccessControl.AccessControlSections]::Owner)
        $acl.SetOwner($admins)
        $key.SetAccessControl($acl)
    } finally { $key.Close() }
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        $subKeyPath,
        [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
        [System.Security.AccessControl.RegistryRights]::ChangePermissions
    )
    if ($null -eq $key) { return }
    try {
        $acl = $key.GetAccessControl([System.Security.AccessControl.AccessControlSections]::Access)
        $rule = New-Object System.Security.AccessControl.RegistryAccessRule(
            $admins,
            [System.Security.AccessControl.RegistryRights]::FullControl,
            [System.Security.AccessControl.InheritanceFlags]::ContainerInherit,
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow
        )
        $acl.SetAccessRule($rule)
        $key.SetAccessControl($acl)
    } finally { $key.Close() }
}

Write-Log 'Starting AllConnectAudioAPO clean uninstall...'

$audioWasRunning = $false
$svc = Get-Service -Name audiosrv -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq 'Running') {
    $audioWasRunning = $true
    Stop-Service -Name audiosrv -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
}

# 1. Restore exact FxProperties backup if present
if (Test-Path $BackupPath) {
    try {
        $backup = Get-Content -Raw -Path $BackupPath | ConvertFrom-Json
        foreach ($entry in @($backup)) {
            $fxPath = [string]$entry.fx_path
            if (-not $fxPath -or -not (Test-Path $fxPath)) { continue }
            $fxRelPath = [string]$entry.fx_rel_path
            if ($fxRelPath) { Ensure-FxWrite $fxRelPath }
            $saved = $entry.values
            foreach ($k in @(
                '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13',
                '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14',
                '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15',
                '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},6',
                '{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5'
            )) {
                $prop = $saved.PSObject.Properties[$k]
                if ($null -ne $prop) {
                    $kind = [string]$prop.Value.kind
                    $val = $prop.Value.value
                    if ($kind -eq 'MultiString') {
                        New-ItemProperty -Path $fxPath -Name $k -PropertyType MultiString -Value ([string[]]@($val)) -Force | Out-Null
                    } elseif ($kind -eq 'DWord') {
                        New-ItemProperty -Path $fxPath -Name $k -PropertyType DWord -Value ([int]$val) -Force | Out-Null
                    } else {
                        New-ItemProperty -Path $fxPath -Name $k -PropertyType String -Value ([string]$val) -Force | Out-Null
                    }
                } else {
                    Remove-ItemProperty -Path $fxPath -Name $k -ErrorAction SilentlyContinue
                }
            }
        }
        Write-Log "Restored FxProperties backup from $BackupPath."
    } catch {
        Write-Log "Backup restore note: $($_.Exception.Message)"
    }
    Remove-Item -Path $BackupPath -Force -ErrorAction SilentlyContinue
} else {
    $renderRelRoot = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
    $renderRoot = "HKLM:\$renderRelRoot"
    Get-ChildItem -Path $renderRoot -ErrorAction SilentlyContinue | ForEach-Object {
        $fxPath = Join-Path $_.PSPath 'FxProperties'
        if (-not (Test-Path $fxPath)) { return }
        Ensure-FxWrite "$renderRelRoot\$($_.PSChildName)\FxProperties"
        $item = Get-Item -Path $fxPath
        foreach ($k in @(
            '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13',
            '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14',
            '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
        )) {
            $val = $item.GetValue($k, $null)
            if ($val -is [string[]]) {
                $filtered = @($val | Where-Object { $_.ToUpperInvariant() -ne $Clsid.ToUpperInvariant() })
                if ($filtered.Count -ne $val.Count) {
                    if ($filtered.Count -gt 0) {
                        New-ItemProperty -Path $fxPath -Name $k -PropertyType MultiString -Value $filtered -Force | Out-Null
                    } else {
                        Remove-ItemProperty -Path $fxPath -Name $k -ErrorAction SilentlyContinue
                    }
                }
            }
        }
    }
}

# Restore DisableProtectedAudioDG original value
$dgBackupPath = "$BackupPath.dg"
if (Test-Path $dgBackupPath) {
    try {
        $dg = Get-Content -Raw -Path $dgBackupPath | ConvertFrom-Json
        $audioGlobalKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Audio'
        if ($dg.had_value -eq $true) {
            New-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -PropertyType DWord -Value ([int]$dg.value) -Force | Out-Null
        } else {
            Remove-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -ErrorAction SilentlyContinue
        }
    } catch {}
    Remove-Item -Path $dgBackupPath -Force -ErrorAction SilentlyContinue
}

# 2. Unregister COM server & remove DLL folder
if (Test-Path $DllDest) {
    Start-Process -FilePath 'regsvr32.exe' -ArgumentList "/u /s `"$DllDest`"" -Wait | Out-Null
}
Remove-Item -Path "Registry::HKEY_CLASSES_ROOT\CLSID\$Clsid" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path "Registry::HKEY_CLASSES_ROOT\AudioEngine\AudioProcessingObjects\$Clsid" -Recurse -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
Remove-Item -Path $InstallDir -Recurse -Force -ErrorAction SilentlyContinue

if ($audioWasRunning) {
    Restart-Service -Name AudioEndpointBuilder -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 600
    Start-Service -Name audiosrv -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}

Write-Log 'AllConnectAudioAPO uninstalled cleanly.'
exit 0
