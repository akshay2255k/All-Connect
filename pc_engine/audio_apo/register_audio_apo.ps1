# All Connect - Native Windows Audio Engine (AllConnectAudioAPO.dll) Registrar (Admin)
param(
    [string]$DllSource = "",
    [string]$BackupPath = "",
    [string]$LogFile = "",
    [switch]$Silent
)
$ErrorActionPreference = 'Stop'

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
    New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
    $LogFile = Join-Path $LogDir 'apo_setup.log'
} else {
    $lp = Split-Path -Parent $LogFile
    if ($lp) { New-Item -ItemType Directory -Force -Path $lp | Out-Null }
}
if (-not $BackupPath) {
    $BackupPath = Join-Path $InstallDir 'oem_audio_original_backup.json'
}
if (-not $DllSource) {
    $ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
    $candidates = @(
        (Join-Path $ScriptRoot '..\AllConnectAudioAPO.dll'),
        (Join-Path $ScriptRoot 'AllConnectAudioAPO.dll'),
        $DllDest
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { $DllSource = (Resolve-Path $c).Path; break }
    }
}

function Test-IsBluetoothCallEndpoint($epKey) {
    try {
        $propsPath = Join-Path $epKey.PSPath 'Properties'
        if (-not (Test-Path $propsPath)) { return $false }
        $p = Get-ItemProperty -Path $propsPath -ErrorAction SilentlyContinue
        $friendly = [string]$p.'{a45c254e-df1c-4efd-8020-67d146a850e0},2'
        $iface = [string]$p.'{b3f8fa53-0004-438e-9003-51a46e139b9c},6'
        $combined = "$friendly $iface".ToLowerInvariant()
        if ($combined -match '(hands-free|\bhfp\b|\bag audio\b|bluetooth render|bthhf|headset \(.*bluetooth)') {
            return $true
        }
    } catch {}
    return $false
}

function Write-Log([string]$msg) {
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $msg"
    if (-not $Silent) { Write-Host $line }
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
}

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

function Endpoint-HasOurClsid($regItem) {
    if ($null -eq $regItem) { return $false }
    foreach ($valName in $regItem.GetValueNames()) {
        $val = $regItem.GetValue($valName, $null)
        if ($val -is [string[]]) {
            foreach ($s in $val) {
                if ([string]$s -and ([string]$s).ToUpperInvariant().Contains($Clsid.ToUpperInvariant())) { return $true }
            }
        } elseif ($val -is [string]) {
            if ($val.ToUpperInvariant().Contains($Clsid.ToUpperInvariant())) { return $true }
        }
    }
    return $false
}

function Serialize-FxProperties($regItem) {
    $values = @{}
    if ($null -eq $regItem) { return $values }
    foreach ($valName in $regItem.GetValueNames()) {
        $kind = $regItem.GetValueKind($valName).ToString()
        $raw = $regItem.GetValue($valName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($kind -eq 'Binary' -and $raw -is [byte[]]) {
            $values[$valName] = @{ kind = $kind; value = [Convert]::ToBase64String($raw) }
        } elseif ($kind -eq 'MultiString') {
            $arr = @()
            if ($raw -is [string[]]) { $arr = @($raw) }
            elseif ($null -ne $raw) { $arr = @([string]$raw) }
            $values[$valName] = @{ kind = $kind; value = $arr }
        } else {
            $values[$valName] = @{ kind = $kind; value = $raw }
        }
    }
    return $values
}

Write-Log "Starting AllConnectAudioAPO registration (source=$DllSource)..."
if (-not $DllSource -or -not (Test-Path $DllSource)) {
    Write-Log "ERROR: AllConnectAudioAPO.dll not found."
    exit 1
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

# Ensure both register & unregister scripts live alongside the DLL for zero-UAC LocalSystem toggling
try {
    $selfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $selfReg = Join-Path $selfDir 'register_audio_apo.ps1'
    $selfUnreg = Join-Path $selfDir 'unregister_audio_apo.ps1'
    if (Test-Path $selfReg) {
        $dstReg = Join-Path $InstallDir 'register_audio_apo.ps1'
        if ((Resolve-Path $selfReg).Path -ne $dstReg) { Copy-Item -Path $selfReg -Destination $dstReg -Force }
    }
    if (Test-Path $selfUnreg) {
        $dstUnreg = Join-Path $InstallDir 'unregister_audio_apo.ps1'
        if ((Resolve-Path $selfUnreg).Path -ne $dstUnreg) { Copy-Item -Path $selfUnreg -Destination $dstUnreg -Force }
    }
} catch {}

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
    $sameFile = ($DllSource -eq $DllDest)
    if (-not $sameFile) {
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
    }

    icacls $InstallDir /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-19:(OI)(CI)RX' '*S-1-5-20:(OI)(CI)RX' '*S-1-15-2-1:(OI)(CI)RX' '*S-1-5-32-545:(OI)(CI)RX' /T /C | Out-Null

    Write-Log "Registering COM APO server: $DllDest"
    $regProc = Start-Process -FilePath 'regsvr32.exe' -ArgumentList "/s `"$DllDest`"" -Wait -PassThru
    if ($regProc.ExitCode -ne 0) {
        throw "regsvr32 failed with exit code $($regProc.ExitCode)"
    }

    # Load or initialize immutable pristine OEM snapshot (brand-agnostic!)
    $snapshot = $null
    if (Test-Path $BackupPath) {
        try {
            $loaded = Get-Content -Raw -Path $BackupPath -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $loaded -and $null -ne $loaded.endpoints) {
                $snapshot = @{
                    version = 2
                    disable_protected_audio_dg = @{
                        existed = [bool]$loaded.disable_protected_audio_dg.existed
                        value   = [int]$loaded.disable_protected_audio_dg.value
                    }
                    endpoints = @{}
                }
                foreach ($epProp in $loaded.endpoints.PSObject.Properties) {
                    $snapshot.endpoints[$epProp.Name] = $epProp.Value
                }
            }
        } catch {
            $snapshot = $null
        }
    }

    $audioGlobalKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Audio'
    if ($null -eq $snapshot) {
        $existingDg = (Get-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -ErrorAction SilentlyContinue).DisableProtectedAudioDG
        $validCustomDg = ($null -ne $existingDg -and [int]$existingDg -ne 1)
        $snapshot = @{
            version = 2
            disable_protected_audio_dg = @{
                existed = $validCustomDg
                value   = $(if ($validCustomDg) { [int]$existingDg } else { 0 })
            }
            endpoints = @{}
        }
    }

    $renderRelRoot = 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
    $renderRoot = "HKLM:\$renderRelRoot"
    $snapshotChanged = (-not (Test-Path $BackupPath))

    Get-ChildItem -Path $renderRoot -ErrorAction SilentlyContinue | ForEach-Object {
        $devState = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).DeviceState
        if ($devState -ne 1) { return }
        if (Test-IsBluetoothCallEndpoint $_) {
            Write-Log "Skipping Bluetooth HFP/call endpoint $($_.PSChildName) in snapshot."
            return
        }
        $epId = $_.PSChildName
        # Overwrite protection guard: NEVER overwrite an existing pristine endpoint snapshot,
        # and NEVER capture an endpoint that already contains our CLSID!
        if ($snapshot.endpoints.ContainsKey($epId)) { return }

        $fxPath = Join-Path $_.PSPath 'FxProperties'
        $hadFx = Test-Path $fxPath
        $values = @{}
        if ($hadFx) {
            $item = Get-Item -Path $fxPath
            if (Endpoint-HasOurClsid $item) {
                Write-Log "Skipping snapshot overwrite for $epId (AllConnectAudioAPO CLSID already present)."
                return
            }
            $values = Serialize-FxProperties $item
        }
        $snapshot.endpoints[$epId] = @{
            endpoint_id = $epId
            fx_path     = $fxPath
            fx_rel_path = "$renderRelRoot\$epId\FxProperties"
            had_fx      = $hadFx
            values      = $values
        }
        $snapshotChanged = $true
    }

    if ($snapshotChanged) {
        $snapshot | ConvertTo-Json -Depth 10 | Set-Content -Path $BackupPath -Encoding UTF8
        Write-Log "Saved immutable OEM snapshot to $BackupPath ($($snapshot.endpoints.Count) endpoint(s))."
    }

    New-ItemProperty -Path $audioGlobalKey -Name 'DisableProtectedAudioDG' -PropertyType DWord -Value 1 -Force | Out-Null
    Write-Log 'Configured DisableProtectedAudioDG=1 for AllConnectAudioAPO.'

    $updatedCount = 0
    Get-ChildItem -Path $renderRoot -ErrorAction SilentlyContinue | ForEach-Object {
        $devState = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).DeviceState
        if ($devState -ne 1) { return }
        if (Test-IsBluetoothCallEndpoint $_) {
            Write-Log "Skipping Bluetooth HFP/call endpoint $($_.PSChildName) during attach."
            return
        }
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
        for ($w = 0; $w -lt 16; $w++) {
            $asvc = Get-Service -Name audiosrv -ErrorAction SilentlyContinue
            if ($asvc -and $asvc.Status -eq 'Running') { break }
            Start-Sleep -Milliseconds 500
        }
    }
    try {
        $oemSvcs = Get-Service -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match '^(RtkAudioUniversalService|DtsApo4Service|DolbyDAXAPI|NahimicService|WavesSysSvc|AcerARTAIMMXService)$' -or
            ($_.StartType -eq 'Automatic' -and $_.Name -match '(RtkAudio|DtsApo|Dolby|Nahimic|Waves|Realtek|TrueHarmony|SonicStudio)')
        }
        foreach ($osvc in $oemSvcs) {
            try {
                if ($osvc.Status -ne 'Running') {
                    Start-Service -Name $osvc.Name -ErrorAction SilentlyContinue
                }
            } catch {}
        }
    } catch {}
}

Write-Log 'AllConnectAudioAPO registration complete!'
exit 0
