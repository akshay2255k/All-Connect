# All Connect - Universal OEM Audio Restoration & Unregistrar (Admin)
param(
    [string]$BackupPath = "",
    [string]$LogFile = "",
    [switch]$Silent,
    [switch]$DetachOnly
)
$ErrorActionPreference = 'Continue'

# Elevation guard: must run as Administrator or LocalSystem
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($id)
if (-not ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or $id.IsSystem)) {
    Write-Error 'Administrator or SYSTEM privileges required.'
    exit 1
}

$Clsid = '{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}'
$InstallDir = Join-Path $env:ProgramData 'AllConnect\audio_apo'
$DllDest = Join-Path $InstallDir 'AllConnectAudioAPO.dll'
if (-not $LogFile) {
    $LogDir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'AllConnect\additional_packs\volume_booster' } else { $InstallDir }
    $LogFile = Join-Path $LogDir 'apo_setup.log'
} else {
    $LogDir = Split-Path -Parent $LogFile
    if ($LogDir) { New-Item -ItemType Directory -Force -Path $LogDir | Out-Null }
}
if (-not $BackupPath) {
    $BackupPath = Join-Path $InstallDir 'oem_audio_original_backup.json'
}

function Write-Log([string]$msg) {
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $msg"
    if (-not $Silent) { Write-Host $line }
    if (Test-Path $LogDir) { Add-Content -Path $LogFile -Value $line -Encoding UTF8 }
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

Write-Log 'Starting universal OEM audio restoration...'

$audioWasRunning = $false
$svc = Get-Service -Name audiosrv -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq 'Running') {
    $audioWasRunning = $true
    Stop-Service -Name audiosrv -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
}

# 1. Restore complete immutable OEM snapshot (exact keys & exact registry types)
if (Test-Path $BackupPath) {
    try {
        $snapshot = Get-Content -Raw -Path $BackupPath -Encoding UTF8 | ConvertFrom-Json
        $audioGlobalKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Audio'

        # Restore DisableProtectedAudioDG to exact pre-install state (DELETE if existed == false or value == 1!)
        if ($null -ne $snapshot.disable_protected_audio_dg) {
            if ($snapshot.disable_protected_audio_dg.existed -eq $true -and [int]$snapshot.disable_protected_audio_dg.value -ne 1) {
                New-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -PropertyType DWord -Value ([int]$snapshot.disable_protected_audio_dg.value) -Force | Out-Null
                Write-Log "Restored DisableProtectedAudioDG=$($snapshot.disable_protected_audio_dg.value)."
            } else {
                Remove-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -ErrorAction SilentlyContinue
                Write-Log 'Deleted DisableProtectedAudioDG (restored Protected AudioDG PPL).'
            }
        } else {
            Remove-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -ErrorAction SilentlyContinue
        }

        if ($null -ne $snapshot.endpoints) {
            foreach ($epProp in $snapshot.endpoints.PSObject.Properties) {
                $entry = $epProp.Value
                $fxPath = [string]$entry.fx_path
                $fxRelPath = [string]$entry.fx_rel_path
                if (-not $fxPath) { continue }

                if ($entry.had_fx -eq $false) {
                    if (Test-Path $fxPath) {
                        if ($fxRelPath) { Ensure-FxWrite $fxRelPath }
                        Remove-Item -Path $fxPath -Recurse -Force -ErrorAction SilentlyContinue
                    }
                    continue
                }

                if (-not (Test-Path $fxPath)) { continue }
                if ($fxRelPath) { Ensure-FxWrite $fxRelPath }
                $saved = $entry.values
                $savedNames = @{}
                foreach ($p in $saved.PSObject.Properties) {
                    $savedNames[$p.Name] = $true
                }

                # Delete any newly created keys that did not exist originally
                $curItem = Get-Item -Path $fxPath
                foreach ($existingName in @($curItem.GetValueNames())) {
                    if (-not $savedNames.ContainsKey($existingName)) {
                        Remove-ItemProperty -Path $fxPath -Name $existingName -ErrorAction SilentlyContinue
                    }
                }

                # Restore every original FxProperties key with exact RegistryValueKind
                foreach ($p in $saved.PSObject.Properties) {
                    try {
                        $k = $p.Name
                        $kind = [string]$p.Value.kind
                        $val = $p.Value.value
                        switch ($kind) {
                            'MultiString' {
                                $arr = @()
                                if ($null -ne $val) { $arr = [string[]]@($val) }
                                New-ItemProperty -Path $fxPath -Name $k -PropertyType MultiString -Value $arr -Force | Out-Null
                            }
                            'DWord' {
                                $dwVal = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]$val), 0)
                                New-ItemProperty -Path $fxPath -Name $k -PropertyType DWord -Value $dwVal -Force | Out-Null
                            }
                            'QWord' {
                                $qwVal = [BitConverter]::ToInt64([BitConverter]::GetBytes([uint64]$val), 0)
                                New-ItemProperty -Path $fxPath -Name $k -PropertyType QWord -Value $qwVal -Force | Out-Null
                            }
                            'Binary' {
                                $bytes = [Convert]::FromBase64String([string]$val)
                                New-ItemProperty -Path $fxPath -Name $k -PropertyType Binary -Value $bytes -Force | Out-Null
                            }
                            'ExpandString' {
                                New-ItemProperty -Path $fxPath -Name $k -PropertyType ExpandString -Value ([string]$val) -Force | Out-Null
                            }
                            default {
                                New-ItemProperty -Path $fxPath -Name $k -PropertyType String -Value ([string]$val) -Force | Out-Null
                            }
                        }
                    } catch {
                        Write-Log "Property restore note ($k): $($_.Exception.Message)"
                    }
                }
            }
        }
        Write-Log "Restored complete OEM snapshot from $BackupPath."
    } catch {
        Write-Log "Snapshot restore note: $($_.Exception.Message)"
    }
    if (-not $DetachOnly) {
        Remove-Item -Path $BackupPath -Force -ErrorAction SilentlyContinue
    }
}

# 2. Safety sweep: unconditionally strip only our CLSID from all render endpoints
$renderRelRoot = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
$renderRoot = "HKLM:\$renderRelRoot"
Get-ChildItem -Path $renderRoot -ErrorAction SilentlyContinue | ForEach-Object {
    $fxPath = Join-Path $_.PSPath 'FxProperties'
    if (-not (Test-Path $fxPath)) { return }
    Ensure-FxWrite "$renderRelRoot\$($_.PSChildName)\FxProperties"
    $item = Get-Item -Path $fxPath
    foreach ($valName in @($item.GetValueNames())) {
        $val = $item.GetValue($valName, $null)
        if ($val -is [string[]]) {
            $filtered = @($val | Where-Object { ([string]$_).ToUpperInvariant() -ne $Clsid.ToUpperInvariant() })
            if ($filtered.Count -ne $val.Count) {
                if ($filtered.Count -gt 0) {
                    New-ItemProperty -Path $fxPath -Name $valName -PropertyType MultiString -Value $filtered -Force | Out-Null
                } else {
                    Remove-ItemProperty -Path $fxPath -Name $valName -ErrorAction SilentlyContinue
                }
            }
        } elseif ($val -is [string] -and $val.ToUpperInvariant() -eq $Clsid.ToUpperInvariant()) {
            Remove-ItemProperty -Path $fxPath -Name $valName -ErrorAction SilentlyContinue
        }
    }
    # Guarantee Audio Enhancements (SysFx) are enabled for OEM APOs
    $sysFxVal = $item.GetValue('{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5', $null)
    if ($null -ne $sysFxVal -and [int]$sysFxVal -ne 0) {
        New-ItemProperty -Path $fxPath -Name '{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5' -PropertyType DWord -Value 0 -Force | Out-Null
    }
}
# Ensure DisableProtectedAudioDG is unconditionally removed if not backed up
if (-not (Test-Path $BackupPath)) {
    Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Audio' -Name 'DisableProtectedAudioDG' -ErrorAction SilentlyContinue
}

# 3. Full uninstall only if -DetachOnly is NOT set (preserves DLL & scripts for zero-UAC re-enable)
if (-not $DetachOnly) {
    if (Test-Path $DllDest) {
        Start-Process -FilePath 'regsvr32.exe' -ArgumentList "/u /s `"$DllDest`"" -Wait | Out-Null
    }
    Remove-Item -Path "Registry::HKEY_CLASSES_ROOT\CLSID\$Clsid" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "Registry::HKEY_CLASSES_ROOT\AudioEngine\AudioProcessingObjects\$Clsid" -Recurse -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
    Remove-Item -Path $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
}

if ($audioWasRunning) {
    Restart-Service -Name AudioEndpointBuilder -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 600
    Start-Service -Name audiosrv -ErrorAction SilentlyContinue
    for ($w = 0; $w -lt 16; $w++) {
        $asvc = Get-Service -Name audiosrv -ErrorAction SilentlyContinue
        if ($asvc -and $asvc.Status -eq 'Running') { break }
        Start-Sleep -Milliseconds 500
    }
}

# 4. Restart / ensure all installed OEM Audio APO services are Running (TrueHarmony, DTS, Dolby, Nahimic, Waves, Realtek)
try {
    $oemSvcs = Get-Service -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -match '^(RtkAudioUniversalService|DtsApo4Service|DolbyDAXAPI|NahimicService|WavesSysSvc|AcerARTAIMMXService)$' -or
        ($_.StartType -eq 'Automatic' -and $_.Name -match '(RtkAudio|DtsApo|Dolby|Nahimic|Waves|Realtek|TrueHarmony|SonicStudio)')
    }
    foreach ($osvc in $oemSvcs) {
        try {
            if ($osvc.Status -eq 'Running') {
                Restart-Service -Name $osvc.Name -Force -ErrorAction SilentlyContinue
            } else {
                Start-Service -Name $osvc.Name -ErrorAction SilentlyContinue
            }
            Write-Log "Ensured OEM audio service running: $($osvc.Name)"
        } catch {}
    }
} catch {}

Write-Log 'Universal OEM audio restoration complete.'
exit 0
