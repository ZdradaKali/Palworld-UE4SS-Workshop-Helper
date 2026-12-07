# UE4SS decides which Lua/C++ mods run from Mods\mods.txt ("Name : 1") and per-mod enabled.txt files.
# Explicit mods.txt entries are the user's manual overrides: the helper never edits them.

$script:ModsTxtEntryPattern = '^\s*([^:;#\s][^:;#]*?)\s*:\s*([01])\s*(?:[;#].*)?$'

function Get-ModsTxtEntries {
    # Returns a case-insensitive hashtable: mod name -> $true / $false. Later lines win, as in UE4SS.
    param([string]$ModsFolder)
    $entries = New-Object 'Collections.Generic.Dictionary[string,bool]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($line in Read-TextLines (Join-HelperPath $ModsFolder 'mods.txt')) {
        if ($line -match $script:ModsTxtEntryPattern) { $entries[$Matches[1]] = ($Matches[2] -eq '1') }
    }
    return $entries
}

function Merge-ModsTxtText {
    # Keeps the user's mods.txt and adds only entries a newer UE4SS archive introduces, before Keybinds.
    param([string]$Existing, [string]$Incoming)
    $existingLines = @($Existing -split '\r?\n')
    while ($existingLines.Count -gt 0 -and $existingLines[$existingLines.Count - 1] -eq '') {
        $existingLines = @($existingLines | Select-Object -First ($existingLines.Count - 1))
    }
    $known = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($line in $existingLines) { if ($line -match $script:ModsTxtEntryPattern) { [void]$known.Add($Matches[1]) } }
    $added = New-Object Collections.Generic.List[string]
    foreach ($line in ($Incoming -split '\r?\n')) {
        if ($line -match $script:ModsTxtEntryPattern -and $known.Add($Matches[1])) { $added.Add($line.Trim()) }
    }
    $merged = New-Object Collections.Generic.List[string]
    $inserted = $false
    foreach ($line in $existingLines) {
        if (-not $inserted -and $added.Count -gt 0 -and $line -match '^\s*Keybinds\s*:') { $merged.AddRange($added); $inserted = $true }
        $merged.Add($line)
    }
    if (-not $inserted) { $merged.AddRange($added) }
    return [pscustomobject]@{ Text = (($merged.ToArray() -join "`r`n") + "`r`n"); Added = $added.ToArray() }
}

function Get-Ue4ssModState {
    # HasContent: main.lua or main.dll deployed. Enabled: UE4SS will start it. ModsTxtOff: "Name : 0" in mods.txt.
    param([string]$ModsFolder, [string]$Package, [object]$ModsTxt = $null)
    if ($null -eq $ModsTxt) { $ModsTxt = Get-ModsTxtEntries $ModsFolder }
    $folder = Join-HelperPath $ModsFolder $Package
    $hasContent = (Test-File (Join-HelperPath $folder 'Scripts\main.lua')) -or (Test-File (Join-HelperPath $folder 'dlls\main.dll'))
    $hasEnabledFile = Test-File (Join-HelperPath $folder 'enabled.txt')
    # UE4SS starts a mod listed with 1 in mods.txt, then any other mod folder that holds enabled.txt.
    # enabled.txt therefore wins even over a 0 in mods.txt.
    $listed = $ModsTxt.ContainsKey($Package)
    $source = 'None'
    $enabled = $false
    if ($hasEnabledFile) { $source = 'enabled.txt'; $enabled = $true }
    elseif ($listed) { $source = 'mods.txt'; $enabled = $ModsTxt[$Package] }
    $overrideOff = ($listed -and -not $ModsTxt[$Package])
    return [pscustomobject]@{ HasContent = $hasContent; HasEnabledFile = $hasEnabledFile; Enabled = $enabled; Source = $source; ModsTxtOff = $overrideOff }
}

function Format-Ue4ssModState {
    param([object]$State)
    if (-not $State.HasContent) { return 'Not deployed' }
    if ($State.Source -eq 'mods.txt') { return $(if ($State.Enabled) { 'On (mods.txt)' } else { 'Off (mods.txt)' }) }
    if ($State.Enabled) { return 'On (enabled.txt)' }
    return 'Off'
}
