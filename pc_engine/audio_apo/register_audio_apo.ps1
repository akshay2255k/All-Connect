# All Connect - Native Windows Audio Engine (AllConnectAudioAPO.dll) Registrar (Admin)
param(
    [string]$DllSource = "",
    [string]$BackupPath = "",
    [switch]$Silent
)
$ErrorActionPreference = 'Stop'

$Clsid = '{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}'
$LogDir = Join-Path $env:LOCALAPPDATA 'AllConnect\additional_packs\volume_booster'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$LogFile = Join-Path $LogDir 'apo_setup.log'

if (-not $BackupPath) {
    $BackupPath = Join-Path $LogDir 'fx_backup.json'
}
if (-not $DllSource) {
    $ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
    $candidates = @(
        (Join-Path $ScriptRoot '..\AllConnectAudioAPO.dll'),
        (Join-Path $ScriptRoot 'AllConnectAudioAPO.dll'),
        (Join-Path $LogDir 'AllConnectAudioAPO.dll')
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { $DllSource = (Resolve-Path $c).Path; break }
    }
}

function Write-Log([string]$msg) {
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $msg"
    if (-not $Silent) { Write-Host $line }
    Add-Content -Path $LogFile -Value $line
}

# Enable SeTakeOwnershipPrivilege + SeRestorePrivilege so Administrators can update MMDevices\...\FxProperties
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class TokenPrivHelper {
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

function Grant-FxKeyWriteAccess([string]$subKeyPath) {
    [void][TokenPrivHelper]::EnablePrivilege('SeTakeOwnershipPrivilege')
    [void][TokenPrivHelper]::EnablePrivilege('SeRestorePrivilege')
    $admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')

    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        $subKeyPath,
        [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
        [System.Security.AccessControl.RegistryRights]::TakeOwnership
    )
    if ($null -eq $key) { return $false }
    try {
        $acl = $key.GetAccessControl([System.Security.AccessControl.AccessControlSections]::Owner)
        $acl.SetOwner($admins)
        $key.SetAccessControl($acl)
    } finally {
        $key.Close()
    }

    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        $subKeyPath,
        [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
        [System.Security.AccessControl.RegistryRights]::ChangePermissions
    )
    if ($null -eq $key) { return $false }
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
    } finally {
        $key.Close()
    }
    return $true
}

Write-Log "Starting AllConnectAudioAPO registration (source=$DllSource)..."
if (-not $DllSource -or -not (Test-Path $DllSource)) {
    Write-Log "ERROR: AllConnectAudioAPO.dll not found."
    exit 1
}

$InstallDir = Join-Path $env:ProgramData 'AllConnect\audio_apo'
$DllDest = Join-Path $InstallDir 'AllConnectAudioAPO.dll'
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

# Safely stop audiosrv before replacing a possibly loaded DLL
$audioWasRunning = $false
try {
    $svc = Get-Service -Name audiosrv -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') {
        $audioWasRunning = $true
        Write-Log 'Stopping audiosrv briefly to install DLL...'
        Stop-Service -Name audiosrv -Force -ErrorAction Stop
        Start-Sleep -Milliseconds 600
    }
} catch {
    Write-Log "Note stopping audiosrv: $($_.Exception.Message)"
}

try {
    if (Test-Path $DllDest) {
        try {
            Copy-Item -Path $DllSource -Destination $DllDest -Force -ErrorAction Stop
        } catch {
            $oldTmp = "$DllDest.old.$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
            Rename-Item -Path $DllDest -NewName (Split-Path -Leaf $oldTmp) -Force -ErrorAction Stop
            Copy-Item -Path $DllSource -Destination $DllDest -Force -ErrorAction Stop
        }
    } else {
        Copy-Item -Path $DllSource -Destination $DllDest -Force -ErrorAction Stop
    }

    # Grant read+execute to SYSTEM, LOCAL SERVICE, NETWORK SERVICE, ALL APPLICATION PACKAGES, Users
    icacls $InstallDir /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-19:(OI)(CI)RX' '*S-1-5-20:(OI)(CI)RX' '*S-1-15-2-1:(OI)(CI)RX' '*S-1-5-32-545:(OI)(CI)RX' /T /C | Out-Null

    Write-Log "Registering COM APO server: $DllDest"
    $regProc = Start-Process -FilePath 'regsvr32.exe' -ArgumentList "/s `"$DllDest`"" -Wait -PassThru
    if ($regProc.ExitCode -ne 0) {
        throw "regsvr32 failed with exit code $($regProc.ExitCode)"
    }

    # Backup active Render endpoint FxProperties BEFORE modifying anything
    $renderRelRoot = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
    $renderRoot = "HKLM:\$renderRelRoot"
    $backup = @()
    $fxKeysToUpdate = @(
        '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13', # Composite SFX
        '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14', # Composite MFX
        '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15', # Composite EFX
        '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},6',  # Legacy PostMix
        '{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5'   # Disable_SysFx
    )

    if (-not (Test-Path $BackupPath)) {
        Get-ChildItem -Path $renderRoot -ErrorAction SilentlyContinue | ForEach-Object {
            $devState = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).DeviceState
            if ($devState -ne 1) { return }
            $fxPath = Join-Path $_.PSPath 'FxProperties'
            $hadFx = Test-Path $fxPath
            $savedValues = @{}
            if ($hadFx) {
                $item = Get-Item -Path $fxPath
                foreach ($k in $fxKeysToUpdate) {
                    $val = $item.GetValue($k, $null)
                    if ($null -ne $val) {
                        $kind = $item.GetValueKind($k).ToString()
                        $savedValues[$k] = @{ kind = $kind; value = $val }
                    }
                }
            }
            $backup += @{
                endpoint_id = $_.PSChildName
                fx_path = $fxPath
                fx_rel_path = "$renderRelRoot\$($_.PSChildName)\FxProperties"
                had_fx = $hadFx
                values = $savedValues
            }
        }
        $backup | ConvertTo-Json -Depth 6 | Set-Content -Path $BackupPath -Encoding UTF8
        Write-Log "Saved FxProperties backup to $BackupPath ($($backup.Count) endpoints)."
    }

    # Also record original DisableProtectedAudioDG value and allow non-WHQL signed custom APOs on Win11
    $audioGlobalKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Audio'
    $dgBackupPath = "$BackupPath.dg"
    if (-not (Test-Path $dgBackupPath)) {
        $existingDg = (Get-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -ErrorAction SilentlyContinue).DisableProtectedAudioDG
        @{ had_value = ($null -ne $existingDg); value = $(if ($null -ne $existingDg) { [int]$existingDg } else { 0 }) } | ConvertTo-Json | Set-Content -Path $dgBackupPath -Encoding UTF8
    }
    New-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -PropertyType DWord -Value 1 -Force | Out-Null
    Write-Log 'Configured DisableProtectedAudioDG=1 for custom Windows Audio Engine.'

    # Append our CLSID cleanly to active render endpoints while preserving OEM APOs
    $updatedCount = 0
    Get-ChildItem -Path $renderRoot -ErrorAction SilentlyContinue | ForEach-Object {
        $devState = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).DeviceState
        if ($devState -ne 1) { return }
        $epId = $_.PSChildName
        $fxRelPath = "$renderRelRoot\$epId\FxProperties"
        $fxPath = Join-Path $_.PSPath 'FxProperties'
        if (-not (Test-Path $fxPath)) {
            [void](Grant-FxKeyWriteAccess "$renderRelRoot\$epId")
            New-Item -Path $fxPath -Force | Out-Null
        } else {
            [void](Grant-FxKeyWriteAccess $fxRelPath)
        }
        $item = Get-Item -Path $fxPath
        $key15 = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},15'
        $key14 = '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14'
        $keySysFx = '{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5'

        # Pick Composite EFX (15) if present; otherwise Composite MFX (14); otherwise create Composite EFX (15).
        $targetKey = $key15
        if ($null -eq $item.GetValue($key15, $null) -and $null -ne $item.GetValue($key14, $null)) {
            $targetKey = $key14
        }

        $existing = $item.GetValue($targetKey, $null)
        $list = New-Object System.Collections.Generic.List[string]
        if ($existing -is [string[]]) {
            foreach ($e in $existing) { if ($e) { [void]$list.Add([string]$e) } }
        } elseif ($existing -is [string] -and $existing) {
            [void]$list.Add($existing)
        }
        if (-not ($list | Where-Object { $_.ToUpperInvariant() -eq $Clsid.ToUpperInvariant() })) {
            [void]$list.Add($Clsid)
            New-ItemProperty -Path $fxPath -Name $targetKey -PropertyType MultiString -Value $list.ToArray() -Force | Out-Null
        }
        # Ensure Windows audio enhancements are enabled (0 = enabled)
        New-ItemProperty -Path $fxPath -Name $keySysFx -PropertyType DWord -Value 0 -Force | Out-Null
        $updatedCount++
        Write-Log "Attached AllConnectAudioAPO ($targetKey) to endpoint $epId."
    }
    Write-Log "Updated $updatedCount active render endpoint(s)."
} finally {
    if ($audioWasRunning) {
        Write-Log 'Restarting AudioEndpointBuilder and audiosrv...'
        Restart-Service -Name AudioEndpointBuilder -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 600
        Start-Service -Name audiosrv -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}

Write-Log 'AllConnectAudioAPO registration complete!'
exit 0
