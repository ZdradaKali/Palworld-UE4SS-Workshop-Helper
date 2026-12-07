# Collects log and crash sources and extracts error lines from them.

$script:ErrorLinePattern = '(?i)(\[(?:error|fatal)\]|\berror\b|\bfatal\b|\bexception\b|\bfailed\b|\bfailure\b|\bcrash(?:ed)?\b|\bcould not\b|\bunable to\b|timed out|access[_ ]violation|stack traceback|assertion failed|attempt to (?:index|call|perform|compare|concatenate))'
$script:IgnoredLinePattern = '(?i)(gpu_init\.cc.*Passthrough is not supported|(?<!\d)0 errors?\b|without errors|no errors)'
$script:FatalLinePattern = '(?i)(\[fatal\]|\bfatal\b|access[_ ]violation|unhandled exception|\bcrash(?:ed)?\b)'
$script:GenericAliases = @('Error', 'Fatal', 'Client', 'Server', 'Palworld', 'PalServer', 'Windows', 'Win64', 'UE4SS', 'dwmapi', 'Scripts', 'Content', 'main', 'Mods', 'Paks', 'LogicMods', 'Lua', 'PalSchema', 'mods', 'enabled')

function Get-DiagnosticSources {
    # Text sources modified since $Since: UE4SS logs, game/server logs, Unreal crash text, guided session logs.
    param([object]$Target, [DateTime]$Since, [string[]]$ExtraFiles = @())
    $p = $Target.Paths
    $files = New-Object Collections.Generic.List[object]
    $seen = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $add = {
        param([string]$Path, [string]$Label)
        if (-not (Test-File $Path)) { return }
        $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
        if ($null -eq $item -or $item.LastWriteTime -lt $Since -or -not $seen.Add($item.FullName)) { return }
        $files.Add([pscustomobject]@{ Path = $item.FullName; Label = $Label; LastWriteTime = $item.LastWriteTime })
    }
    & $add (Join-HelperPath $p.ExternalRoot 'UE4SS.log') 'UE4SS log (Experimental)'
    & $add (Join-HelperPath $p.WorkshopRuntime 'UE4SS.log') 'UE4SS log (Workshop)'
    foreach ($root in @(@{ Path = $p.SavedLogs; Label = "$($Target.GameName) log"; Filter = { $_.Extension -in @('.log', '.txt') } },
                        @{ Path = $p.CrashRoot; Label = 'Unreal crash report'; Filter = { $_.Extension -in @('.log', '.txt', '.xml') -or $_.Name -ieq 'CrashContext.runtime-xml' } },
                        @{ Path = $p.SessionLogs; Label = 'Guided session console'; Filter = { $_.Extension -eq '.log' } })) {
        if (-not (Test-Directory $root.Path)) { continue }
        $filter = $root.Filter
        foreach ($file in @(Get-ChildItem -LiteralPath $root.Path -File -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -ge $Since } | Where-Object $filter | Sort-Object LastWriteTime -Descending | Select-Object -First 15)) {
            & $add $file.FullName $root.Label
        }
    }
    foreach ($extra in $ExtraFiles) { & $add $extra 'Guided session console' }
    return @($files.ToArray() | Sort-Object LastWriteTime -Descending)
}

function Get-CrashDumps {
    param([object]$Target, [DateTime]$Since)
    $p = $Target.Paths
    $dumps = foreach ($root in @($p.ExternalRoot, $p.WorkshopRuntime, $p.CrashRoot)) {
        if (-not (Test-Directory $root)) { continue }
        Get-ChildItem -LiteralPath $root -Filter '*.dmp' -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $Since }
    }
    return @($dumps | Sort-Object FullName -Unique | Sort-Object LastWriteTime -Descending | Select-Object -First 6)
}

function Get-WindowsCrashEvents {
    param([object]$Target, [DateTime]$Since)
    $pattern = if ($Target.Kind -eq 'Client') { '(?i)Palworld(-Win64-Shipping|-WinGDK-Shipping)?\.exe' } else { '(?i)PalServer(-Win64-Shipping(-Cmd)?)?\.exe' }
    try {
        return @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $Since; Id = @(1000, 1001, 1026) } -MaxEvents 200 -ErrorAction Stop |
            Where-Object { $_.Message -match $pattern } | Select-Object -First 8 |
            ForEach-Object { [pscustomobject]@{ Time = $_.TimeCreated; Line = ([regex]::Replace([string]$_.Message, '\s+', ' ').Trim()) } })
    } catch { return @() }
}

function Read-LogTail {
    # Last lines of a log, split on UE4SS timestamps, trimmed to the latest UE4SS session.
    param([string]$Path, [int]$Tail = 4000)
    $raw = @(Get-Content -LiteralPath $Path -Tail $Tail -ErrorAction Stop)
    $text = [regex]::Replace(($raw -join "`n"), '(?=\[\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})', "`n")
    $lines = @($text -split '\r?\n' | ForEach-Object { $_.TrimEnd() } | Where-Object { $_ })
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '(?i)Starting mods \(from mods\.txt') { $start = [Math]::Max(0, $i - 80) } }
    if ($start -gt 0) { $lines = $lines[$start..($lines.Count - 1)] }
    return $lines
}

function Get-PackageAliases {
    # Names that identify a package in a log line: package, mod name and its install target names.
    param([object]$Package)
    $aliases = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $candidates = New-Object Collections.Generic.List[string]
    $candidates.Add($Package.Package); $candidates.Add($Package.ModName)
    foreach ($rule in $Package.Rules) {
        foreach ($target in $rule.Targets) {
            $clean = $target.Trim().TrimStart('.', '/', '\').TrimEnd('/', '\')
            $candidates.Add([IO.Path]::GetFileName($clean)); $candidates.Add([IO.Path]::GetFileNameWithoutExtension($clean))
        }
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and $candidate.Length -ge 4 -and $candidate -notin $script:GenericAliases) { [void]$aliases.Add($candidate) }
    }
    return @($aliases)
}

function Test-AliasInText {
    param([string]$Text, [string]$Alias)
    return [regex]::IsMatch($Text, '(?i)(?<![A-Za-z0-9_])' + [regex]::Escape($Alias) + '(?![A-Za-z0-9_])')
}

function Find-PackagesInText {
    param([string]$Text, [object[]]$AliasTable)
    return @($AliasTable | Where-Object { $entry = $_; @($entry.Aliases | Where-Object { Test-AliasInText $Text $_ }).Count -gt 0 } | ForEach-Object { $_.Package })
}

function Get-LogErrors {
    # Error lines of one source, each matched to packages either directly or by the nearest
    # "Starting mod" line above it (weaker evidence).
    param([string]$Path, [string]$Label, [object[]]$AliasTable)
    $lines = @(Read-LogTail $Path)
    $isCrashFile = $Label -like 'Unreal crash*'
    $results = New-Object Collections.Generic.List[object]
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -notmatch $script:ErrorLinePattern -or $line -match $script:IgnoredLinePattern) { continue }
        $severity = if ($line -match $script:FatalLinePattern) { 'Fatal' } else { 'Error' }
        $context = if ($severity -eq 'Fatal' -or $isCrashFile) { ($lines[$i..([Math]::Min($i + 30, $lines.Count - 1))] -join ' | ') } else { $line }
        $packages = @(Find-PackagesInText $context $AliasTable)
        $evidence = 'Named in the error'
        if ($packages.Count -eq 0) {
            $evidence = 'Loaded just before the error'
            for ($c = $i - 1; $c -ge [Math]::Max(0, $i - 10) -and $packages.Count -eq 0; $c--) {
                if ($lines[$c] -match '(?i)(Starting Lua mod|Starting mod|Loading mod|\[Lua\]|\[PalSchema\])') { $packages = @(Find-PackagesInText $lines[$c] $AliasTable) }
            }
        }
        $results.Add([pscustomobject]@{
            Source = $Path; Label = $Label; Severity = $severity
            Line = [regex]::Replace($line, '^\[\d{4}-\d{2}-\d{2}\s+[^\]]+\]\s*', ''); Context = $context
            Packages = $packages; Evidence = $(if ($packages.Count) { $evidence } else { 'Unmatched' })
        })
    }
    return $results.ToArray()
}
