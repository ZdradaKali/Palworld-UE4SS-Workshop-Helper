# Combines every source into one analysis: which packages are named by errors, what the
# minidumps say, and plain-language findings.

$script:HintRules = @(
    @{ Pattern = '(?i)out of memory|ran out of memory|memory allocation.*failed'; Text = 'Memory exhaustion is mentioned. This may be a system resource problem rather than one mod.' }
    @{ Pattern = '(?i)access[_ ]violation|0xc0000005'; Text = 'A native access violation is reported. A runtime, a C++ mod or an interaction between mods may be involved.' }
    @{ Pattern = '(?i)missing (?:file|module)|module.*not found|dependency.*(?:missing|not found)'; Text = 'A missing file, module or dependency is mentioned.' }
    @{ Pattern = '(?i)DXGI_ERROR_DEVICE|D3D device (?:lost|removed)|GPU crash|nvwgf2umx|atidxx64|amdxx64'; Text = 'A graphics-driver failure is mentioned. This is often unrelated to mods.' }
    @{ Pattern = '(?i)UE4SS\.dll|dwmapi\.dll'; Text = 'The UE4SS runtime itself is named. It is involved, but this alone does not identify a mod.' }
)

# Error shapes that usually mean "this mod does not work with the current game or UE4SS version".
$script:BreakageSignatures = @(
    @{ Pattern = '(?i)(function|property|class|object|UFunction).{0,60}(not found|was not found|could not be found|doesn''t exist|does not exist)|RegisterHook.{0,80}(fail|not found)|No function found'; Kind = 'Game API changed'; Text = 'A function or object the mod expects no longer exists. Typical after a Palworld update.' }
    @{ Pattern = '(?i)attempt to (index|call) a nil value'; Kind = 'Lua error'; Text = 'The mod''s Lua script hit a nil value, often because a game object it uses changed.' }
    @{ Pattern = '(?i)(LoadLibrary|failed to load|could not load).{0,80}(\.dll|main\.dll)|main\.dll.{0,60}(fail|error)'; Kind = 'C++ mod failed to load'; Text = 'The C++ mod DLL could not load. It may be built for a different UE4SS version.' }
    @{ Pattern = '(?i)\[PalSchema\].{0,120}(error|failed|invalid|not found|unknown)'; Kind = 'PalSchema data error'; Text = 'PalSchema rejected part of the mod''s data. Table or row names may have changed in a game update.' }
    @{ Pattern = '(?i)stack traceback|lua.{0,40}error'; Kind = 'Lua error'; Text = 'The mod''s Lua script raised an error.' }
)

function Get-BreakageKind {
    param([string]$Text)
    foreach ($signature in $script:BreakageSignatures) { if ($Text -match $signature.Pattern) { return $signature } }
    return $null
}

function Get-DefaultSince {
    # Without a session start, look at the 6 hours before the newest source.
    param([object]$Target)
    $sources = @(Get-DiagnosticSources $Target ([DateTime]::Now.AddDays(-14)))
    if ($sources.Count -eq 0) { return [DateTime]::Now.AddDays(-1) }
    return $sources[0].LastWriteTime.AddHours(-6)
}

function Invoke-Diagnosis {
    param([object]$Target, [object]$Catalog, [DateTime]$Since, [string[]]$ExtraFiles = @(), [switch]$IncludeWindowsEvents)
    $aliasTable = @($Catalog.Packages | Where-Object { -not $_.IsRuntime } | ForEach-Object { [pscustomobject]@{ Package = $_.Package; Aliases = @(Get-PackageAliases $_) } })
    $sources = @(Get-DiagnosticSources $Target $Since $ExtraFiles)
    $errors = New-Object Collections.Generic.List[object]
    foreach ($source in $sources) {
        try { foreach ($entry in Get-LogErrors $source.Path $source.Label $aliasTable) { $errors.Add($entry) } }
        catch { $errors.Add([pscustomobject]@{ Source = $source.Path; Label = $source.Label; Severity = 'Error'; Line = "Could not read this source: $($_.Exception.Message)"; Context = ''; Packages = @(); Evidence = 'Unmatched' }) }
    }

    $suspects = @{}
    $addSuspect = {
        param([string]$Package, [string]$Evidence, [string]$Severity, [string]$Line, [string]$Label)
        if (-not $suspects.ContainsKey($Package)) {
            $suspects[$Package] = [pscustomobject]@{ Package = $Package; Fatal = 0; Errors = 0; Direct = $false; Lines = (New-Object Collections.Generic.List[string]); Breakage = (New-Object Collections.Generic.List[string]) }
        }
        $entry = $suspects[$Package]
        if ($Severity -eq 'Fatal') { $entry.Fatal++ } else { $entry.Errors++ }
        if ($Evidence -ne 'Loaded just before the error') { $entry.Direct = $true }
        $decorated = "[$Label] $Line"
        if ($entry.Lines.Count -lt 8 -and -not $entry.Lines.Contains($decorated)) { $entry.Lines.Add($decorated) }
        $kind = Get-BreakageKind $Line
        if ($kind -and -not $entry.Breakage.Contains($kind.Kind)) { $entry.Breakage.Add($kind.Kind) }
    }
    foreach ($entry in $errors) { foreach ($package in $entry.Packages) { & $addSuspect $package $entry.Evidence $entry.Severity $entry.Line $entry.Label } }

    $dumps = @(Get-CrashDumps $Target $Since | ForEach-Object { $summary = Get-MinidumpSummary $_.FullName; $summary | Add-Member -NotePropertyName Time -NotePropertyValue $_.LastWriteTime -PassThru })
    foreach ($dump in @($dumps | Where-Object { $_.Parsed })) {
        if ($dump.Classification -eq 'UE4SS C++ mod crash') {
            $package = ([regex]::Match([string]$dump.FaultingModulePath, '(?i)\\Mods\\([^\\]+)\\dlls\\')).Groups[1].Value
            if ($package) { & $addSuspect $package 'Crash inside its DLL' 'Fatal' "Crash inside $($dump.FaultingModule) ($($dump.ExceptionName))" 'Minidump' }
        }
        foreach ($package in $dump.Ue4ssModsOnStack) { & $addSuspect $package 'On the crashing stack' 'Fatal' 'Its DLL was on the crashing thread''s stack' 'Minidump' }
    }

    $events = if ($IncludeWindowsEvents) { @(Get-WindowsCrashEvents $Target $Since) } else { @() }
    $hints = New-Object Collections.Generic.List[string]
    $allText = (@($errors | ForEach-Object { $_.Context }) + @($events | ForEach-Object { $_.Line })) -join "`n"
    foreach ($rule in $script:HintRules) { if ($allText -match $rule.Pattern) { $hints.Add($rule.Text) } }
    foreach ($dump in @($dumps | Where-Object { $_.Parsed })) {
        $text = switch ($dump.Classification) {
            'Graphics driver crash' { "Minidump: the crash is inside the graphics driver ($($dump.FaultingModule)). Usually not a mod." }
            'UE4SS C++ mod crash' { "Minidump: the crash is inside a UE4SS C++ mod ($($dump.FaultingModulePath))." }
            'UE4SS runtime crash' { "Minidump: the crash is inside $($dump.FaultingModule). UE4SS is involved; the mod that triggered it may not be identifiable." }
            'Unknown native crash' { "Minidump: the fault address $($dump.FaultAddress) is outside every loaded module." }
            default { "Minidump: the crash is inside $($dump.FaultingModule) ($($dump.ExceptionName))." }
        }
        if (-not $hints.Contains($text)) { $hints.Add($text) }
    }

    $catalogNames = @{}
    foreach ($package in $Catalog.Packages) { $catalogNames[$package.Package] = $package }
    $suspectList = @($suspects.Values | ForEach-Object {
        $known = if ($catalogNames.ContainsKey($_.Package)) { $catalogNames[$_.Package] } else { $null }
        [pscustomobject]@{
            Package = $_.Package; ModName = $(if ($known) { $known.ModName } else { $_.Package }); WorkshopId = $(if ($known) { $known.WorkshopId } else { '' })
            Fatal = $_.Fatal; Errors = $_.Errors; Confidence = $(if ($_.Direct) { 'Named directly' } else { 'Nearby only' })
            Breakage = $_.Breakage.ToArray(); Lines = $_.Lines.ToArray()
        }
    } | Sort-Object @{ Expression = 'Fatal'; Descending = $true }, @{ Expression = 'Errors'; Descending = $true }, Package)

    return [pscustomobject]@{
        Since = $Since; Sources = $sources; Errors = $errors.ToArray(); Unmatched = @($errors | Where-Object { $_.Packages.Count -eq 0 })
        Suspects = $suspectList; Dumps = $dumps; Events = $events; Hints = $hints.ToArray()
    }
}
