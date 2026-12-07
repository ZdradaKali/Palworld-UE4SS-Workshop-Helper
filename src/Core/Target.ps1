# A target is one Palworld installation: the Steam client or a Windows dedicated server.
# Both share the same layout under Mods\ and Pal\Binaries\Win64, so every feature works on a target
# object and only reads the few fields that differ.

function Test-ClientRoot {
    param([string]$Path)
    $win64 = Join-HelperPath $Path 'Pal\Binaries\Win64'
    if (-not (Test-Directory $win64)) { return $false }
    return (Test-File (Join-HelperPath $Path 'Palworld.exe')) -or (Test-File (Join-HelperPath $win64 'Palworld-Win64-Shipping.exe'))
}

function Test-ServerRoot {
    param([string]$Path)
    $win64 = Join-HelperPath $Path 'Pal\Binaries\Win64'
    if (-not (Test-Directory $win64)) { return $false }
    foreach ($exe in @((Join-HelperPath $Path 'PalServer.exe'), (Join-HelperPath $win64 'PalServer-Win64-Shipping-Cmd.exe'), (Join-HelperPath $win64 'PalServer-Win64-Shipping.exe'))) {
        if (Test-File $exe) { return $true }
    }
    return $false
}

function Test-TargetRoot {
    param([string]$Kind, [string]$Path)
    if ($Kind -eq 'Server') { return Test-ServerRoot $Path }
    return Test-ClientRoot $Path
}

function New-HelperTarget {
    param([ValidateSet('Client', 'Server')][string]$Kind, [string]$Root)
    $root = ConvertTo-NormalizedPath $Root
    $win64 = Join-HelperPath $root 'Pal\Binaries\Win64'
    $nativeUe4ss = Join-HelperPath $root 'Mods\NativeMods\UE4SS'
    $externalRoot = Join-HelperPath $win64 'ue4ss'
    $helperRoot = Join-HelperPath $root '_UE4SS-Helper'
    $paths = @{
        Root              = $root
        Win64             = $win64
        ModsRoot          = Join-HelperPath $root 'Mods'
        ManagedRoot       = Join-HelperPath $root 'Mods\ManagedMods'
        PalModSettings    = Join-HelperPath $root 'Mods\PalModSettings.ini'
        WorkshopRuntime   = $nativeUe4ss
        WorkshopMods      = Join-HelperPath $nativeUe4ss 'Mods'
        WorkshopDll       = Join-HelperPath $nativeUe4ss 'UE4SS.dll'
        WorkshopLayout    = Join-HelperPath $nativeUe4ss 'MemberVariableLayout.ini'
        ExternalRoot      = $externalRoot
        ExternalMods      = Join-HelperPath $externalRoot 'Mods'
        ExternalDll       = Join-HelperPath $externalRoot 'UE4SS.dll'
        ExternalLayout    = Join-HelperPath $externalRoot 'MemberVariableLayout.ini'
        ExternalProxy     = Join-HelperPath $win64 'dwmapi.dll'
        RuntimeRecord     = Join-HelperPath $externalRoot 'Palworld-UE4SS-Helper-runtime.json'
        PaksRoot          = Join-HelperPath $root 'Pal\Content\Paks'
        HelperRoot        = $helperRoot
        BackupsRoot       = Join-HelperPath $helperRoot 'Backups'
        DiagnosticsRoot   = Join-HelperPath $helperRoot 'Diagnostics'
        SessionLogs       = Join-HelperPath $helperRoot 'Sessions'
        WorldSettings     = ''
        SavedLogs         = ''
        CrashRoot         = ''
        WorkshopStages    = @()
        WorkshopAcf       = ''
        AppManifest       = ''
    }

    if ($Kind -eq 'Client') {
        $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
        if ([string]::IsNullOrWhiteSpace($localAppData)) { $localAppData = $env:LOCALAPPDATA }
        $paths.SavedLogs = Join-HelperPath $localAppData 'Pal\Saved\Logs'
        $paths.CrashRoot = Join-HelperPath $localAppData 'Pal\Saved\Crashes'
        $common = Split-Path -Parent $root
        if ((Split-Path -Leaf $common) -ieq 'common') {
            $steamApps = Split-Path -Parent $common
            $paths.WorkshopStages = @(Join-HelperPath $steamApps "workshop\content\$($script:PalworldAppId)")
            $paths.WorkshopAcf = Join-HelperPath $steamApps "workshop\appworkshop_$($script:PalworldAppId).acf"
            $paths.AppManifest = Join-HelperPath $steamApps "appmanifest_$($script:PalworldAppId).acf"
        }
    } else {
        $paths.SavedLogs = Join-HelperPath $root 'Pal\Saved\Logs'
        $paths.CrashRoot = Join-HelperPath $root 'Pal\Saved\Crashes'
        $paths.WorldSettings = Join-HelperPath $root 'Pal\Saved\Config\WindowsServer\PalWorldSettings.ini'
        $paths.WorkshopStages = @(Join-HelperPath $root 'Mods\Workshop')
        $common = Split-Path -Parent $root
        if ((Split-Path -Leaf $common) -ieq 'common') {
            $paths.AppManifest = Join-HelperPath (Split-Path -Parent $common) "appmanifest_$($script:PalServerAppId).acf"
        }
    }

    return [pscustomobject]@{
        Kind         = $Kind
        Label        = $(if ($Kind -eq 'Client') { 'Palworld (Steam client)' } else { 'Palworld dedicated server' })
        Root         = $root
        Paths        = $paths
        ProcessNames = $(if ($Kind -eq 'Client') { $script:ClientProcessNames } else { $script:ServerProcessNames })
        GameName     = $(if ($Kind -eq 'Client') { 'Palworld' } else { 'PalServer' })
    }
}

function Get-TargetProcesses {
    param([object]$Target)
    return @(Get-RunningProcesses $Target.ProcessNames)
}

function Assert-TargetClosed {
    param([object]$Target)
    if (@(Get-TargetProcesses $Target).Count -gt 0) {
        throw "$($Target.GameName) is running. Close it completely (for a server, use a safe shutdown) and try again."
    }
}

function Get-ServerExecutable {
    param([object]$Target)
    foreach ($candidate in @((Join-HelperPath $Target.Root 'PalServer.exe'), (Join-HelperPath $Target.Paths.Win64 'PalServer-Win64-Shipping-Cmd.exe'), (Join-HelperPath $Target.Paths.Win64 'PalServer-Win64-Shipping.exe'))) {
        if (Test-File $candidate) { return $candidate }
    }
    throw 'No PalServer executable was found in the selected server folder.'
}
