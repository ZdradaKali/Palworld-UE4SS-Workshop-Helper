# Suspect-mod detector. It does not claim a mod is broken: every finding carries its reason and a
# confidence level. Static checks need no game launch; log checks reuse the crash diagnosis.

$script:PakIgnoredAssets = '(?i)(AssetRegistry\.bin$|\.ushaderbytecode$|ShaderArchive|\.ushadercode$|/Plugins/.+\.uplugin$)'
$script:CommonHooks = @('/Script/Engine.PlayerController:ClientRestart', '/Script/Engine.PlayerController:ServerAcknowledgePossession', '/Script/Engine.Actor:ReceiveBeginPlay')

function New-ModFinding {
    param(
        [ValidateSet('Broken', 'Conflict', 'Setup')][string]$Category,
        [ValidateSet('High', 'Medium', 'Low')][string]$Confidence,
        [string[]]$Packages, [string]$Reason, [string[]]$Details = @(), [string]$Advice = ''
    )
    return [pscustomobject]@{ Category = $Category; Confidence = $Confidence; Packages = $Packages; Reason = $Reason; Details = $Details; Advice = $Advice }
}

function Get-PackageFiles {
    # Files of a package for one install rule type, from the Workshop source folder (preferred) or the deployed copy.
    param([object]$Target, [object]$Package, [string[]]$Types, [string]$Filter, [string]$DeployedFolder)
    $files = New-Object Collections.Generic.List[string]
    if ($Package.SourceFolder) {
        foreach ($rule in @($Package.Rules | Where-Object { $_.Type -in $Types })) {
            foreach ($ruleTarget in $rule.Targets) {
                $clean = $ruleTarget.Trim().TrimStart('.').TrimStart('/', '\')
                $path = Join-HelperPath $Package.SourceFolder $clean
                if (Test-File $path) { if ($path -like $Filter) { $files.Add($path) } }
                elseif (Test-Directory $path) { foreach ($file in Get-ChildItem -LiteralPath $path -Filter $Filter -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 300) { $files.Add($file.FullName) } }
            }
        }
    }
    if ($files.Count -eq 0 -and $DeployedFolder -and (Test-Directory $DeployedFolder)) {
        foreach ($file in Get-ChildItem -LiteralPath $DeployedFolder -Filter $Filter -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 300) { $files.Add($file.FullName) }
    }
    return @($files | Sort-Object -Unique)
}

function Find-OverlapGroups {
    # $Claims: list of @{ Key; Owner }. Returns @{ Owners (sorted); Keys } groups for keys claimed by 2+ owners.
    param([object[]]$Claims)
    $byKey = @{}
    foreach ($claim in $Claims) {
        if (-not $byKey.ContainsKey($claim.Key)) { $byKey[$claim.Key] = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase) }
        [void]$byKey[$claim.Key].Add($claim.Owner)
    }
    $groups = @{}
    foreach ($key in $byKey.Keys) {
        if ($byKey[$key].Count -lt 2) { continue }
        $owners = @($byKey[$key] | Sort-Object)
        $id = $owners -join '|'
        if (-not $groups.ContainsKey($id)) { $groups[$id] = [pscustomobject]@{ Owners = $owners; Keys = (New-Object Collections.Generic.List[string]) } }
        $groups[$id].Keys.Add($key)
    }
    return @($groups.Values)
}

function Get-PakConflicts {
    param([object]$Target, [object[]]$Packages)
    $claims = New-Object Collections.Generic.List[object]
    $unreadable = New-Object Collections.Generic.List[string]
    foreach ($package in $Packages) {
        $deployed = Join-HelperPath $Target.Paths.PaksRoot '~WorkshopMods' $package.Package
        foreach ($pak in Get-PackageFiles $Target $package @('Paks', 'LogicMods') '*.pak' $deployed) {
            $index = Get-PakAssetPaths $pak
            if ($index.Error) { $unreadable.Add("$($package.ModName): $([IO.Path]::GetFileName($pak)) ($($index.Error))"); continue }
            foreach ($asset in $index.Paths) { if ($asset -notmatch $script:PakIgnoredAssets) { $claims.Add([pscustomobject]@{ Key = $asset; Owner = $package.Package }) } }
        }
    }
    $manual = Join-HelperPath $Target.Paths.PaksRoot '~mods'
    if (Test-Directory $manual) {
        foreach ($pak in Get-ChildItem -LiteralPath $manual -Filter '*.pak' -File -Recurse -ErrorAction SilentlyContinue) {
            $index = Get-PakAssetPaths $pak.FullName
            if ($index.Error) { continue }
            foreach ($asset in $index.Paths) { if ($asset -notmatch $script:PakIgnoredAssets) { $claims.Add([pscustomobject]@{ Key = $asset; Owner = "~mods\$($pak.Name)" }) } }
        }
    }
    $findings = foreach ($group in Find-OverlapGroups $claims.ToArray()) {
        $sample = @($group.Keys | Sort-Object | Select-Object -First 6)
        $more = if ($group.Keys.Count -gt 6) { @("... and $($group.Keys.Count - 6) more") } else { @() }
        New-ModFinding 'Conflict' 'High' $group.Owners "They replace the same $($group.Keys.Count) game file(s); only one version can win." ($sample + $more) 'Keep one of them, or check whether one is meant as a patch for the other.'
    }
    return [pscustomobject]@{ Findings = @($findings); Unreadable = $unreadable.ToArray() }
}

function Get-LuaFacts {
    # Hotkeys and hooked functions registered with literal values in a package's Lua scripts.
    param([string[]]$Files)
    $keys = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $hooks = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $Files) {
        try { $text = (Read-TextFile $file).Text } catch { continue }
        $text = [regex]::Replace($text, '(?m)--(?!\[\[).*$', '')
        foreach ($match in [regex]::Matches($text, 'RegisterKeyBind\s*\(\s*Key\.(\w+)\s*(?:,\s*\{([^}]*)\})?')) {
            $modifiers = @([regex]::Matches($match.Groups[2].Value, 'ModifierKey\.(\w+)') | ForEach-Object { $_.Groups[1].Value.ToUpperInvariant() } | Sort-Object)
            [void]$keys.Add((@($modifiers) + $match.Groups[1].Value.ToUpperInvariant()) -join '+')
        }
        foreach ($match in [regex]::Matches($text, 'RegisterHook\s*\(\s*["'']([^"'']+)["'']')) { [void]$hooks.Add($match.Groups[1].Value) }
    }
    return [pscustomobject]@{ Keys = @($keys); Hooks = @($hooks) }
}

function Get-PalSchemaClaims {
    # Paths such as raw/DT_ItemDataTable/Wood/Weight edited by a package. Folder name + three JSON levels.
    param([string[]]$Files, [string]$Owner)
    $claims = New-Object Collections.Generic.List[object]
    foreach ($file in $Files) {
        try {
            $text = [regex]::Replace((Read-TextFile $file).Text, '(?m)^\s*//.*$', '')
            $json = $text | ConvertFrom-Json
        } catch { continue }
        $category = Split-Path -Leaf (Split-Path -Parent $file)
        foreach ($level1 in @($json.PSObject.Properties)) {
            if ($level1.Value -isnot [Management.Automation.PSCustomObject]) { $claims.Add([pscustomobject]@{ Key = "$category/$($level1.Name)"; Owner = $Owner }); continue }
            foreach ($level2 in @($level1.Value.PSObject.Properties)) {
                if ($level2.Value -isnot [Management.Automation.PSCustomObject]) { $claims.Add([pscustomobject]@{ Key = "$category/$($level1.Name)/$($level2.Name)"; Owner = $Owner }); continue }
                foreach ($level3 in @($level2.Value.PSObject.Properties)) { $claims.Add([pscustomobject]@{ Key = "$category/$($level1.Name)/$($level2.Name)/$($level3.Name)"; Owner = $Owner }) }
            }
        }
    }
    return $claims.ToArray()
}

function Get-StaticModFindings {
    param([object]$Target, [object]$Catalog, [object]$Runtime, [object]$GameBuild)
    $findings = New-Object Collections.Generic.List[object]
    $all = @($Catalog.Packages | Where-Object { -not $_.IsRuntime })
    $active = @($all | Where-Object { $_.IsActive })
    $byName = @{}
    foreach ($package in $Catalog.Packages) { $byName[$package.Package] = $package }

    foreach ($problem in $Catalog.Problems) {
        $findings.Add((New-ModFinding 'Broken' 'High' @($problem.Package) $problem.Problem @($problem.Folder) 'Unsubscribe and resubscribe, or report it to the author.'))
    }
    foreach ($package in $all) {
        if ($package.WorkshopIds.Count -gt 1) {
            $findings.Add((New-ModFinding 'Conflict' 'Medium' @($package.Package) "Several Workshop items use the same package name ($($package.WorkshopIds -join ', ')); only one can be deployed." @() 'Keep only one of these Workshop items.'))
        }
    }
    foreach ($package in $active) {
        foreach ($dependency in $package.Dependencies) {
            if (-not $byName.ContainsKey($dependency)) {
                $findings.Add((New-ModFinding 'Broken' 'High' @($package.Package) "Requires '$dependency', which is not installed." @() 'Subscribe to the missing dependency.'))
            } elseif (-not $byName[$dependency].IsActive) {
                $findings.Add((New-ModFinding 'Broken' 'High' @($package.Package) "Requires '$dependency', which is turned off in the Mod Manager." @() "Enable $dependency too."))
            }
        }
        if ($null -ne $package.MinRevision -and $null -ne $GameBuild.Revision -and $package.MinRevision -gt $GameBuild.Revision) {
            $findings.Add((New-ModFinding 'Broken' 'High' @($package.Package) "Built for a newer game version (MinRevision $($package.MinRevision), game $($GameBuild.Revision))." @() 'Update Palworld (or the server).'))
        }
        if (-not $package.Deployed) {
            $findings.Add((New-ModFinding 'Setup' 'Medium' @($package.Package) 'Active but not deployed yet.' @() "Launch $($Target.GameName) once so it installs the mod."))
        }
        if ($package.DebugMode) {
            $findings.Add((New-ModFinding 'Setup' 'Low' @($package.Package) 'Published in debug mode: it is redeployed on every launch.' @() 'Harmless, but tell the author.'))
        }
        if ($Target.Kind -eq 'Server' -and $package.ServerTypes.Count -eq 0) {
            $findings.Add((New-ModFinding 'Setup' 'Medium' @($package.Package) 'Active on the server but it has no server install rule (IsServer), so the server will not install it.' @() 'Client-only mod: remove it from the server list.'))
        }
        if ($GameBuild.LastUpdated -and $package.Updated -and $package.Updated -lt $GameBuild.LastUpdated -and
            @($package.Types | Where-Object { $_ -in @('Lua', 'UE4SS', 'PalSchema', 'Paks', 'LogicMods') }).Count -gt 0) {
            $findings.Add((New-ModFinding 'Broken' 'Low' @($package.Package) "Not updated since the last game update ($($GameBuild.LastUpdated.ToString('yyyy-MM-dd'))); last mod update $($package.Updated.ToString('yyyy-MM-dd'))." @() 'Only a hint: many mods keep working. Check its Workshop page if it misbehaves.'))
        }
    }

    $paks = Get-PakConflicts $Target @($active | Where-Object { @($_.Types | Where-Object { $_ -in @('Paks', 'LogicMods') }).Count -gt 0 })
    foreach ($finding in $paks.Findings) { $findings.Add($finding) }

    $modsFolder = $Runtime.ActiveModsFolder
    $keyClaims = New-Object Collections.Generic.List[object]
    $hookClaims = New-Object Collections.Generic.List[object]
    foreach ($package in @($active | Where-Object { 'Lua' -in $_.Types })) {
        $facts = Get-LuaFacts (Get-PackageFiles $Target $package @('Lua') '*.lua' (Join-HelperPath $modsFolder $package.Package))
        foreach ($key in $facts.Keys) { $keyClaims.Add([pscustomobject]@{ Key = $key; Owner = $package.Package }) }
        foreach ($hook in $facts.Hooks) { if ($hook -notin $script:CommonHooks) { $hookClaims.Add([pscustomobject]@{ Key = $hook; Owner = $package.Package }) } }
    }
    foreach ($group in Find-OverlapGroups $keyClaims.ToArray()) {
        $findings.Add((New-ModFinding 'Conflict' 'Medium' $group.Owners "Same hotkey: $(@($group.Keys) -join ', ')." @() 'Change the key in one mod''s config, if it has one.'))
    }
    foreach ($group in Find-OverlapGroups $hookClaims.ToArray()) {
        $findings.Add((New-ModFinding 'Conflict' 'Low' $group.Owners "Both hook the same game function(s)." @($group.Keys | Select-Object -First 4) 'Usually fine. Suspect it only if they misbehave together.'))
    }

    $schemaClaims = New-Object Collections.Generic.List[object]
    foreach ($package in @($active | Where-Object { 'PalSchema' -in $_.Types })) {
        $files = Get-PackageFiles $Target $package @('PalSchema') '*.json' (Join-HelperPath $modsFolder 'PalSchema\mods' $package.Package)
        foreach ($claim in Get-PalSchemaClaims $files $package.Package) { $schemaClaims.Add($claim) }
    }
    foreach ($group in Find-OverlapGroups $schemaClaims.ToArray()) {
        $sample = @($group.Keys | Sort-Object | Select-Object -First 5)
        $findings.Add((New-ModFinding 'Conflict' 'Medium' $group.Owners "They change the same PalSchema data ($($group.Keys.Count) value(s)); the last one loaded wins." $sample 'Check the values you expect, or keep one of them.'))
    }
    return [pscustomobject]@{ Findings = $findings.ToArray(); UnreadablePaks = $paks.Unreadable }
}

function Get-LogModFindings {
    param([object]$Diagnosis)
    return @(foreach ($suspect in $Diagnosis.Suspects) {
        $confidence = if ($suspect.Confidence -eq 'Named directly' -and ($suspect.Breakage.Count -gt 0 -or $suspect.Fatal -gt 0)) { 'High' }
                      elseif ($suspect.Confidence -eq 'Named directly') { 'Medium' } else { 'Low' }
        $reason = if ($suspect.Breakage.Count -gt 0) { "$($suspect.Breakage -join ', ') in the last session" } else { "Named by $($suspect.Fatal) fatal and $($suspect.Errors) other error line(s) in the last session" }
        $advice = if ($suspect.Breakage -contains 'Game API changed') { 'Likely broken by a game update. Disable it and check for an update.' } else { 'Disable it, test again, and compare.' }
        New-ModFinding 'Broken' $confidence @($suspect.Package) $reason $suspect.Lines $advice
    })
}

function Invoke-ModCheck {
    param([object]$Target, [switch]$IncludeLogs)
    $settings = Get-PalModSettings $Target
    $catalog = Get-ModCatalog $Target $settings
    $runtime = Get-RuntimeState $Target $settings
    $build = Get-GameBuildInfo $Target
    $static = Get-StaticModFindings $Target $catalog $runtime $build
    $findings = New-Object Collections.Generic.List[object]
    $findings.AddRange([object[]]$static.Findings)
    $diagnosis = $null
    if ($IncludeLogs) {
        $diagnosis = Invoke-Diagnosis $Target $catalog (Get-DefaultSince $Target)
        foreach ($finding in Get-LogModFindings $diagnosis) { $findings.Add($finding) }
    }
    $rank = @{ High = 0; Medium = 1; Low = 2 }
    $names = @{}
    foreach ($package in $catalog.Packages) { $names[$package.Package] = $package.ModName }
    $sorted = @($findings | Sort-Object @{ Expression = { $rank[$_.Confidence] } }, Category | ForEach-Object {
        $_ | Add-Member -NotePropertyName Mods -NotePropertyValue (@($_.Packages | ForEach-Object { if ($names.ContainsKey($_)) { $names[$_] } else { $_ } }) -join ' + ') -PassThru
    })
    return [pscustomobject]@{ Findings = $sorted; UnreadablePaks = $static.UnreadablePaks; GameBuild = $build; Catalog = $catalog; Runtime = $runtime; Diagnosis = $diagnosis }
}
