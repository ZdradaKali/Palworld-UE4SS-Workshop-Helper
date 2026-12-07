# Finds Palworld client and server installations and remembers the last choice.

function Get-SteamLibraries {
    $roots = New-Object Collections.Generic.List[string]
    foreach ($registryPath in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $key = Get-ItemProperty -LiteralPath $registryPath -ErrorAction Stop
            foreach ($name in @('SteamPath', 'InstallPath')) {
                $property = $key.PSObject.Properties[$name]
                if ($null -eq $property) { continue }
                $value = ConvertTo-NormalizedPath ([string]$property.Value)
                if (Test-Directory $value) { $roots.Add($value) }
            }
        } catch { }
    }
    foreach ($steamRoot in @($roots.ToArray())) {
        $vdf = Join-HelperPath $steamRoot 'steamapps\libraryfolders.vdf'
        if (-not (Test-File $vdf)) { continue }
        try {
            foreach ($match in [regex]::Matches((Read-TextFile $vdf).Text, '"path"\s+"([^"]+)"')) {
                $library = ConvertTo-NormalizedPath ($match.Groups[1].Value -replace '\\\\', '\')
                if (Test-Directory $library) { $roots.Add($library) }
            }
        } catch { }
    }
    return @($roots | Sort-Object -Unique)
}

function Get-SteamAppFolder {
    # Returns the install folder of a Steam app in one library, or $null.
    param([string]$Library, [string]$AppId, [string]$DefaultFolder)
    $steamApps = if ((Split-Path -Leaf $Library) -ieq 'steamapps') { $Library } else { Join-HelperPath $Library 'steamapps' }
    $results = New-Object Collections.Generic.List[string]
    $manifest = Join-HelperPath $steamApps "appmanifest_$AppId.acf"
    if (Test-File $manifest) {
        try {
            $match = [regex]::Match((Read-TextFile $manifest).Text, '"installdir"\s+"([^"]+)"')
            if ($match.Success) { $results.Add((Join-HelperPath $steamApps 'common' $match.Groups[1].Value)) }
        } catch { }
    }
    $results.Add((Join-HelperPath $steamApps 'common' $DefaultFolder))
    return @($results)
}

function Get-RootFromLocation {
    # Walks up from a file or folder until a target root is found.
    param([string]$Kind, [string]$Path)
    $current = ConvertTo-NormalizedPath $Path
    if (-not $current) { return $null }
    if (Test-File $current) { $current = Split-Path -Parent $current }
    for ($depth = 0; $depth -lt 7 -and $current; $depth++) {
        if (Test-TargetRoot $Kind $current) { return $current }
        $parent = Split-Path -Parent $current
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) { break }
        $current = $parent
    }
    return $null
}

function Find-TargetRoots {
    param([ValidateSet('Client', 'Server')][string]$Kind)
    $found = New-Object Collections.Generic.List[string]
    $add = {
        param([string]$Candidate)
        $normalized = ConvertTo-NormalizedPath $Candidate
        if ($normalized -and (Test-TargetRoot $Kind $normalized)) { $found.Add($normalized) }
    }
    foreach ($location in @($env:PALWORLD_HELPER_FILE, [Environment]::CurrentDirectory)) {
        $root = Get-RootFromLocation $Kind $location
        if ($root) { & $add $root }
    }
    $processNames = if ($Kind -eq 'Client') { $script:ClientProcessNames } else { $script:ServerProcessNames }
    foreach ($process in @(Get-RunningProcesses $processNames)) {
        try { $root = Get-RootFromLocation $Kind $process.Path; if ($root) { & $add $root } } catch { }
    }
    $appId = if ($Kind -eq 'Client') { $script:PalworldAppId } else { $script:PalServerAppId }
    $folder = if ($Kind -eq 'Client') { 'Palworld' } else { 'PalServer' }
    foreach ($library in Get-SteamLibraries) {
        foreach ($candidate in Get-SteamAppFolder $library $appId $folder) { & $add $candidate }
    }
    if ($Kind -eq 'Server') {
        if ($env:PALSERVER_ROOT) { & $add $env:PALSERVER_ROOT }
        foreach ($drive in [IO.DriveInfo]::GetDrives()) {
            if (-not $drive.IsReady -or $drive.DriveType -ne [IO.DriveType]::Fixed) { continue }
            foreach ($relative in @('PalServer', 'Servers\PalServer', 'Games\PalServer', 'SteamCMD\PalServer', 'SteamCMD\steamapps\common\PalServer')) {
                & $add (Join-HelperPath $drive.RootDirectory.FullName $relative)
            }
        }
    }
    return @($found | Sort-Object -Unique)
}

function Get-SelectionFile {
    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { return $null }
    return Join-HelperPath $env:LOCALAPPDATA 'Palworld-UE4SS-Helper\selection.json'
}

function Get-SavedSelection {
    $file = Get-SelectionFile
    if (-not (Test-File $file)) { return $null }
    try {
        $saved = Read-JsonFile $file
        $kind = [string]$saved.kind
        $root = ConvertTo-NormalizedPath ([string]$saved.root)
        if ($kind -in @('Client', 'Server') -and (Test-TargetRoot $kind $root)) { return New-HelperTarget $kind $root }
    } catch { }
    return $null
}

function Save-Selection {
    param([object]$Target)
    $file = Get-SelectionFile
    if (-not $file) { return }
    try { Write-JsonFile $file ([ordered]@{ kind = $Target.Kind; root = $Target.Root }) } catch { }
}

function Select-TargetRoot {
    # Interactive choice among detected folders, with a manual path as fallback.
    param([ValidateSet('Client', 'Server')][string]$Kind)
    $label = if ($Kind -eq 'Client') { 'Palworld' } else { 'Palworld dedicated server' }
    $found = @(Find-TargetRoots $Kind)
    if ($found.Count -gt 0) {
        Write-Host "Detected $label installation(s):"
        for ($i = 0; $i -lt $found.Count; $i++) { Write-Host "  $($i + 1). $($found[$i])" }
        Write-Host '  M. Enter a path manually'
        while ($true) {
            $choice = Read-HelperInput 'Choose an installation'
            if ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $found.Count) { return $found[[int]$choice - 1] }
            if ($choice -match '^(?i)m$') { break }
            Write-Host 'Invalid selection.' -ForegroundColor Yellow
        }
    }
    while ($true) {
        Write-Host ''
        if ($Kind -eq 'Client') { Write-Note 'In Steam: Library > right-click Palworld > Manage > Browse local files.' }
        else { Write-Note 'Select the folder that contains PalServer.exe (SteamCMD installs included).' }
        $manual = ConvertTo-NormalizedPath (Read-HelperInput "Paste the $label folder path (or leave empty to cancel)")
        if (-not $manual) { return $null }
        if (Test-TargetRoot $Kind $manual) { return $manual }
        Write-Host 'That folder is not a recognized installation. Please try again.' -ForegroundColor Yellow
    }
}
