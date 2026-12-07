# PalModSettings.ini (Palworld's Mod Manager state) and PalWorldSettings.ini (server options).
# A single parser is used for the client and the server.

$script:ActiveModPattern = '^\s*\+?ActiveModList\s*=\s*"?([^";#]*?)"?\s*(?:[;#].*)?$'
$script:GlobalEnablePattern = '^\s*bGlobalEnableMod\s*=\s*"?(\w+)"?\s*$'

function ConvertFrom-PalModSettingsText {
    param([string]$Text)
    $active = New-Object 'Collections.Generic.List[string]'
    $seen = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $global = $null
    $workshopRoot = $null
    foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match $script:GlobalEnablePattern) {
            if ($Matches[1] -ieq 'true') { $global = $true } elseif ($Matches[1] -ieq 'false') { $global = $false }
        } elseif ($line -match $script:ActiveModPattern) {
            $name = $Matches[1].Trim()
            if ($name -and $seen.Add($name)) { $active.Add($name) }
        } elseif ($line -match '^\s*WorkshopRootDir\s*=\s*"?([^"]*?)"?\s*$') {
            $workshopRoot = ConvertTo-NormalizedPath $Matches[1]
        }
    }
    return [pscustomobject]@{ GlobalEnabled = $global; Active = $active.ToArray(); ActiveSet = $seen; WorkshopRoot = $workshopRoot }
}

function Get-PalModSettings {
    # State: Missing, Unreadable, or Ok. GlobalEnabled is $null when the key is absent.
    param([object]$Target)
    $path = $Target.Paths.PalModSettings
    $empty = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-File $path)) {
        return [pscustomobject]@{ State = 'Missing'; GlobalEnabled = $null; Active = @(); ActiveSet = $empty; WorkshopRoot = $null; Error = $null }
    }
    try {
        $parsed = ConvertFrom-PalModSettingsText (Read-TextFile $path).Text
        $parsed | Add-Member -NotePropertyName State -NotePropertyValue 'Ok'
        $parsed | Add-Member -NotePropertyName Error -NotePropertyValue $null
        return $parsed
    } catch {
        return [pscustomobject]@{ State = 'Unreadable'; GlobalEnabled = $null; Active = @(); ActiveSet = $empty; WorkshopRoot = $null; Error = $_.Exception.Message }
    }
}

function Test-PackageActive {
    # True only when Palworld would load the package: mods enabled globally and package in ActiveModList.
    param([object]$Settings, [string]$Package)
    return ($Settings.State -eq 'Ok' -and $Settings.GlobalEnabled -eq $true -and $Settings.ActiveSet.Contains($Package))
}

function Get-PackageActivationText {
    param([object]$Settings, [string]$Package)
    if ($Settings.State -ne 'Ok' -or $null -eq $Settings.GlobalEnabled) { return 'Unknown' }
    if (-not $Settings.GlobalEnabled) { return 'All mods off' }
    if ($Settings.ActiveSet.Contains($Package)) { return 'Active' }
    return 'Inactive'
}

function Update-PalModSettingsText {
    # Returns the new file text. Unrelated lines and sections are kept in place.
    param([string]$Text, [Nullable[bool]]$GlobalEnabled, [string[]]$Add = @(), [string[]]$Remove = @(), [string]$NewLine = "`r`n")
    $lines = New-Object Collections.Generic.List[string]
    if ($Text) { foreach ($line in ($Text -split '\r?\n')) { $lines.Add($line) } }
    while ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }

    $header = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*\[PalModSettings\]\s*$') { $header = $i; break } }
    if ($header -lt 0) {
        if ($lines.Count -gt 0) { $lines.Add('') }
        $lines.Add('[PalModSettings]')
        $header = $lines.Count - 1
    }
    $end = $lines.Count
    for ($i = $header + 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*\[.+\]\s*$') { $end = $i; break } }

    $removeSet = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $Remove) { [void]$removeSet.Add($name) }
    $present = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $section = New-Object Collections.Generic.List[string]
    $globalWritten = $false
    $lastActive = -1
    for ($i = $header + 1; $i -lt $end; $i++) {
        $line = $lines[$i]
        if ($line -match $script:GlobalEnablePattern) {
            if ($null -ne $GlobalEnabled) {
                if ($globalWritten) { continue }
                $line = 'bGlobalEnableMod=' + $(if ($GlobalEnabled) { 'true' } else { 'false' })
            }
            $globalWritten = $true
        } elseif ($line -match $script:ActiveModPattern) {
            $name = $Matches[1].Trim()
            if ($removeSet.Contains($name) -or -not $present.Add($name)) { continue }
            $section.Add($line)
            $lastActive = $section.Count - 1
            continue
        }
        $section.Add($line)
    }
    if ($null -ne $GlobalEnabled -and -not $globalWritten) {
        $section.Insert(0, 'bGlobalEnableMod=' + $(if ($GlobalEnabled) { 'true' } else { 'false' }))
        if ($lastActive -ge 0) { $lastActive++ }
    }
    $insertAt = if ($lastActive -ge 0) { $lastActive + 1 } else {
        $position = $section.Count
        while ($position -gt 0 -and [string]::IsNullOrWhiteSpace($section[$position - 1])) { $position-- }
        $position
    }
    foreach ($name in $Add) {
        if ($removeSet.Contains($name) -or -not $present.Add($name)) { continue }
        $section.Insert($insertAt, "ActiveModList=$name")
        $insertAt++
    }

    $output = New-Object Collections.Generic.List[string]
    for ($i = 0; $i -le $header; $i++) { $output.Add($lines[$i]) }
    $output.AddRange($section)
    for ($i = $end; $i -lt $lines.Count; $i++) { $output.Add($lines[$i]) }
    return (($output.ToArray() -join $NewLine) + $NewLine)
}

function Set-PalModSettings {
    # Transactional edit of PalModSettings.ini.
    param([object]$Transaction, [Nullable[bool]]$GlobalEnabled, [string[]]$Add = @(), [string[]]$Remove = @())
    $path = $Transaction.Target.Paths.PalModSettings
    $text = ''
    $encoding = New-Object Text.UTF8Encoding($false)
    $newLine = "`r`n"
    if (Test-File $path) { $file = Read-TextFile $path; $text = $file.Text; $encoding = $file.Encoding; $newLine = $file.NewLine }
    Save-TxFileCopy $Transaction $path
    Write-TextFile $path (Update-PalModSettingsText $text $GlobalEnabled $Add $Remove $newLine) $encoding
}

function Get-OptionSettingsBounds {
    # Finds the parentheses of OptionSettings=(...), skipping quoted text such as server names.
    param([string]$Text)
    $match = [regex]::Match($Text, '(?im)^\s*OptionSettings\s*=\s*\(')
    if (-not $match.Success) { throw 'OptionSettings=(...) was not found.' }
    $open = $Text.IndexOf('(', $match.Index)
    $depth = 0
    $quoted = $false
    for ($i = $open; $i -lt $Text.Length; $i++) {
        $character = $Text[$i]
        if ($character -eq '"' -and $Text[$i - 1] -ne '\') { $quoted = -not $quoted; continue }
        if ($quoted) { continue }
        if ($character -eq '(') { $depth++ }
        elseif ($character -eq ')') {
            $depth--
            if ($depth -eq 0) { return [pscustomobject]@{ Open = $open; Close = $i } }
        }
    }
    throw 'OptionSettings=(...) is malformed or incomplete.'
}

function Get-AllowClientMod {
    param([object]$Target)
    $path = $Target.Paths.WorldSettings
    if (-not (Test-File $path)) { return 'File missing' }
    try {
        $text = (Read-TextFile $path).Text
        $bounds = Get-OptionSettingsBounds $text
        $match = [regex]::Match($text.Substring($bounds.Open, $bounds.Close - $bounds.Open), '(?i)\bbAllowClientMod\s*=\s*(True|False)')
        if ($match.Success) { return $match.Groups[1].Value }
        return 'Not set'
    } catch { return 'Unreadable' }
}

function Update-AllowClientModText {
    param([string]$Text, [bool]$Value)
    $bounds = Get-OptionSettingsBounds $Text
    $content = $Text.Substring($bounds.Open + 1, $bounds.Close - $bounds.Open - 1)
    $setting = 'bAllowClientMod=' + $(if ($Value) { 'True' } else { 'False' })
    if ($content -match '(?i)\bbAllowClientMod\s*=\s*(True|False)') {
        $content = [regex]::Replace($content, '(?i)\bbAllowClientMod\s*=\s*(True|False)', $setting)
    } else {
        $separator = if ([string]::IsNullOrWhiteSpace($content) -or $content.TrimEnd().EndsWith(',')) { '' } else { ',' }
        $content = $content + $separator + $setting
    }
    return $Text.Substring(0, $bounds.Open + 1) + $content + $Text.Substring($bounds.Close)
}

function Set-AllowClientMod {
    param([object]$Transaction, [bool]$Value)
    $path = $Transaction.Target.Paths.WorldSettings
    if (-not (Test-File $path)) { throw "PalWorldSettings.ini was not found: $path. Start the server once so it creates the file." }
    $file = Read-TextFile $path
    Save-TxFileCopy $Transaction $path
    Write-TextFile $path (Update-AllowClientModText $file.Text $Value) $file.Encoding
}
