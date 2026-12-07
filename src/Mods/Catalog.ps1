# Builds one catalog of every Workshop package for a target: Info.json is parsed once per call,
# then every screen (status, sync, diagnostics, mod check) reads the same objects.

function Get-InfoProperty {
    param([object]$Info, [string]$Name)
    if ($null -eq $Info) { return $null }
    $property = $Info.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function ConvertFrom-ModInfo {
    # Turns a parsed Info.json into a flat, validated record. Throws on an unusable file.
    param([object]$Info, [string]$InfoPath)
    $package = [string](Get-InfoProperty $Info 'PackageName')
    if (-not (Test-SafeFileName $package)) { throw "Unsafe or missing PackageName '$package'." }
    $rules = New-Object Collections.Generic.List[object]
    foreach ($rule in @(Get-InfoProperty $Info 'InstallRule')) {
        if ($null -eq $rule) { continue }
        $isServer = Get-InfoProperty $rule 'IsServer'
        $rules.Add([pscustomobject]@{
            Type     = [string](Get-InfoProperty $rule 'Type')
            Targets  = @(@(Get-InfoProperty $rule 'Targets') | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
            IsServer = ($isServer -is [bool] -and $isServer)
        })
    }
    $minRevision = $null
    $rawRevision = Get-InfoProperty $Info 'MinRevision'
    if ($null -ne $rawRevision -and [string]$rawRevision -match '^\d{1,5}$') { $minRevision = [int][string]$rawRevision }
    $debug = Get-InfoProperty $Info 'DebugMode'
    return [pscustomobject]@{
        Package      = $package
        ModName      = $(if (Get-InfoProperty $Info 'ModName') { [string](Get-InfoProperty $Info 'ModName') } else { $package })
        Version      = [string](Get-InfoProperty $Info 'Version')
        Author       = [string](Get-InfoProperty $Info 'Author')
        MinRevision  = $minRevision
        DebugMode    = ($debug -is [bool] -and $debug)
        Dependencies = @(@(Get-InfoProperty $Info 'Dependencies') | Where-Object { $_ } | ForEach-Object { [string]$_ })
        Rules        = $rules.ToArray()
        InfoPath     = $InfoPath
    }
}

function Read-ModInfoFolder {
    # Returns @{ Record; Error } for one folder that holds an Info.json.
    param([string]$Folder)
    $infoPath = Join-HelperPath $Folder 'Info.json'
    try { return [pscustomobject]@{ Record = (ConvertFrom-ModInfo (Read-JsonFile $infoPath) $infoPath); Error = $null } }
    catch { return [pscustomobject]@{ Record = $null; Error = "Info.json unreadable: $($_.Exception.Message)" } }
}

function Get-WorkshopUpdateTimes {
    # Steam's per-item update time, from appworkshop_<appid>.acf (client only).
    param([object]$Target)
    $times = @{}
    $acf = $Target.Paths.WorkshopAcf
    if (-not (Test-File $acf)) { return $times }
    try {
        $text = (Read-TextFile $acf).Text
        foreach ($match in [regex]::Matches($text, '"(\d+)"\s*\{[^{}]*?"timeupdated"\s*"(\d+)"')) {
            $times[$match.Groups[1].Value] = [DateTimeOffset]::FromUnixTimeSeconds([long]$match.Groups[2].Value).LocalDateTime
        }
    } catch { }
    return $times
}

function Get-GameBuildInfo {
    # Last Steam update of the game and, when it can be read, the 5-digit revision used by MinRevision.
    param([object]$Target)
    $updated = $null
    $buildId = $null
    if (Test-File $Target.Paths.AppManifest) {
        try {
            $text = (Read-TextFile $Target.Paths.AppManifest).Text
            $match = [regex]::Match($text, '"LastUpdated"\s+"(\d+)"')
            if ($match.Success) { $updated = [DateTimeOffset]::FromUnixTimeSeconds([long]$match.Groups[1].Value).LocalDateTime }
            $match = [regex]::Match($text, '"buildid"\s+"(\d+)"')
            if ($match.Success) { $buildId = $match.Groups[1].Value }
        } catch { }
    }
    $revision = $null
    $version = $null
    $exeName = if ($Target.Kind -eq 'Client') { 'Palworld-Win64-Shipping.exe' } else { 'PalServer-Win64-Shipping-Cmd.exe' }
    foreach ($exe in @((Join-HelperPath $Target.Paths.Win64 $exeName), (Join-HelperPath $Target.Paths.Win64 'PalServer-Win64-Shipping.exe'))) {
        if (-not (Test-File $exe)) { continue }
        try {
            $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe)
            $version = [string]$info.ProductVersion
            # Palworld versions look like v0.6.1.82182: the last group is the revision.
            $match = [regex]::Match([string]$info.ProductVersion + ' ' + [string]$info.FileVersion, '(\d{5,})(?!.*\d{5,})')
            if ($match.Success) { $revision = [int]($match.Groups[1].Value.Substring($match.Groups[1].Value.Length - 5)) }
        } catch { }
        break
    }
    if ($null -eq $revision -and (Test-Directory $Target.Paths.SavedLogs)) {
        # Fallback: the game log prints its version at startup.
        $log = Get-ChildItem -LiteralPath $Target.Paths.SavedLogs -Filter 'Pal*.log' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($log) {
            try {
                foreach ($line in @(Get-Content -LiteralPath $log.FullName -TotalCount 400 -ErrorAction Stop)) {
                    $match = [regex]::Match([string]$line, '(?i)(?:game\s*version|build\s*version|version)\D{0,20}v?\d+\.\d+\.\d+\.(\d{5,})')
                    if ($match.Success) { $revision = [int]($match.Groups[1].Value.Substring($match.Groups[1].Value.Length - 5)); break }
                }
            } catch { }
        }
    }
    return [pscustomobject]@{ LastUpdated = $updated; BuildId = $buildId; Revision = $revision; Version = $version }
}

function Get-ModCatalog {
    param([object]$Target, [object]$Settings = $null)
    if ($null -eq $Settings) { $Settings = Get-PalModSettings $Target }
    $updateTimes = Get-WorkshopUpdateTimes $Target
    $byPackage = @{}
    $problems = New-Object Collections.Generic.List[object]

    $getEntry = {
        param([object]$Record)
        if (-not $byPackage.ContainsKey($Record.Package)) {
            $byPackage[$Record.Package] = [pscustomobject]@{
                Package = $Record.Package; Record = $Record; WorkshopIds = (New-Object Collections.Generic.List[string])
                SourceFolders = (New-Object Collections.Generic.List[string]); ManagedFolder = $null; Updated = $null
            }
        }
        return $byPackage[$Record.Package]
    }

    $stages = New-Object Collections.Generic.List[string]
    foreach ($stage in @($Target.Paths.WorkshopStages) + @($Settings.WorkshopRoot)) {
        if ($stage -and (Test-Directory $stage) -and -not $stages.Contains($stage)) { $stages.Add($stage) }
    }
    foreach ($stage in $stages) {
        foreach ($folder in Get-ChildItem -LiteralPath $stage -Directory -ErrorAction SilentlyContinue) {
            if (-not (Test-File (Join-HelperPath $folder.FullName 'Info.json'))) { continue }
            $read = Read-ModInfoFolder $folder.FullName
            if ($null -eq $read.Record) {
                $problems.Add([pscustomobject]@{ Package = $folder.Name; Folder = $folder.FullName; Problem = $read.Error })
                continue
            }
            $entry = & $getEntry $read.Record
            $id = if ($folder.Name -match '^\d+$') { $folder.Name } else { '' }
            if ($id -and -not $entry.WorkshopIds.Contains($id)) { $entry.WorkshopIds.Add($id) }
            $entry.SourceFolders.Add($folder.FullName)
            if ($id -and $updateTimes.ContainsKey($id)) { $entry.Updated = $updateTimes[$id] }
            elseif ($null -eq $entry.Updated) { $entry.Updated = $folder.LastWriteTime }
        }
    }

    if (Test-Directory $Target.Paths.ManagedRoot) {
        foreach ($folder in Get-ChildItem -LiteralPath $Target.Paths.ManagedRoot -Directory -ErrorAction SilentlyContinue) {
            if (-not (Test-File (Join-HelperPath $folder.FullName 'Info.json'))) { continue }
            $read = Read-ModInfoFolder $folder.FullName
            if ($null -eq $read.Record) {
                $problems.Add([pscustomobject]@{ Package = $folder.Name; Folder = $folder.FullName; Problem = $read.Error })
                continue
            }
            $entry = & $getEntry $read.Record
            $entry.ManagedFolder = $folder.FullName
        }
    }

    $packages = foreach ($entry in $byPackage.Values) {
        $record = $entry.Record
        $types = @($record.Rules | ForEach-Object { $_.Type } | Where-Object { $_ } | Sort-Object -Unique)
        $serverTypes = @($record.Rules | Where-Object { $_.IsServer } | ForEach-Object { $_.Type } | Where-Object { $_ } | Sort-Object -Unique)
        [pscustomobject]@{
            Package       = $entry.Package
            ModName       = $record.ModName
            Version       = $record.Version
            Author        = $record.Author
            MinRevision   = $record.MinRevision
            DebugMode     = $record.DebugMode
            Dependencies  = $record.Dependencies
            Rules         = $record.Rules
            Types         = $types
            ServerTypes   = $serverTypes
            WorkshopId    = (@($entry.WorkshopIds) -join ',')
            WorkshopIds   = $entry.WorkshopIds.ToArray()
            SourceFolders = $entry.SourceFolders.ToArray()
            SourceFolder  = $(if ($entry.SourceFolders.Count) { $entry.SourceFolders[0] } else { $null })
            ManagedFolder = $entry.ManagedFolder
            Deployed      = ($null -ne $entry.ManagedFolder)
            Updated       = $entry.Updated
            Activation    = (Get-PackageActivationText $Settings $entry.Package)
            IsActive      = (Test-PackageActive $Settings $entry.Package)
            IsRuntime     = ($entry.Package -ieq $script:WorkshopUe4ssPackage)
        }
    }
    return [pscustomobject]@{
        Target   = $Target
        Settings = $Settings
        Packages = @($packages | Sort-Object Package)
        Problems = $problems.ToArray()
    }
}

function Find-CatalogPackage {
    param([object]$Catalog, [string]$Package)
    foreach ($item in $Catalog.Packages) { if ($item.Package -ieq $Package) { return $item } }
    return $null
}
