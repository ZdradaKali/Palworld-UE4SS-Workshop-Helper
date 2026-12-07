# Matches UE4SS activation to Palworld's Mod Manager while an Experimental runtime is installed.
# Client: Palworld deploys Lua mods straight into the external Mods folder through the junction,
#         so only enabled.txt markers need to follow ActiveModList.
# Server: deployed packages are copied from the Workshop Mods folder into the external Mods folder.

function Get-SyncPlan {
    # Read-only. Returns one row per Lua/PalSchema package with the Action to take:
    # Enable, Disable, Copy (server), or None.
    param([object]$Target, [object]$Catalog = $null)
    if ($null -eq $Catalog) { $Catalog = Get-ModCatalog $Target }
    $p = $Target.Paths
    $modsTxt = Get-ModsTxtEntries $p.ExternalMods
    $rows = New-Object Collections.Generic.List[object]
    foreach ($package in $Catalog.Packages) {
        if ($package.IsRuntime -or $package.Package -in $script:BuiltInUe4ssMods) { continue }
        $types = if ($Target.Kind -eq 'Server') { $package.ServerTypes } else { $package.Types }
        foreach ($type in @($types | Where-Object { $_ -in @('Lua', 'PalSchema') })) {
            $relative = if ($type -eq 'Lua') { $package.Package } else { Join-HelperPath 'PalSchema\mods' $package.Package }
            $destination = Join-HelperPath $p.ExternalMods $relative
            $row = [pscustomobject]@{
                Mod = $package.ModName; Package = $package.Package; Type = $type; Activation = $package.Activation
                Source = (Join-HelperPath $p.WorkshopMods $relative); Destination = $destination; Action = 'None'; Result = ''
            }
            if ($Target.Kind -eq 'Server') {
                if (-not $package.IsActive) {
                    $row.Result = 'Inactive in PalModSettings.ini'
                    if ($type -eq 'Lua' -and (Test-File (Join-HelperPath $destination 'enabled.txt')) -and -not ($modsTxt.ContainsKey($package.Package) -and $modsTxt[$package.Package])) {
                        $row.Action = 'Disable'; $row.Result = 'Inactive: enabled.txt will be moved to the backup'
                    }
                } elseif (-not (Test-Directory $row.Source)) {
                    $row.Result = 'Not deployed yet: start the server once'
                } else {
                    $row.Action = 'Copy'; $row.Result = 'Will copy the deployed files'
                }
                $rows.Add($row)
                continue
            }
            if ($type -ne 'Lua') {
                $row.Result = $(if (Test-Directory $destination) { 'Deployed (PalSchema loads it)' } else { 'Not deployed yet: launch Palworld once' })
                $rows.Add($row)
                continue
            }
            $state = Get-Ue4ssModState $p.ExternalMods $package.Package $modsTxt
            if (-not $state.HasContent) { $row.Result = 'Not deployed yet: launch Palworld once' }
            elseif ($package.IsActive) {
                if ($state.Enabled) { $row.Result = "OK, $(Format-Ue4ssModState $state)" }
                elseif ($state.ModsTxtOff) { $row.Result = 'Active in Palworld but set to 0 in mods.txt (manual override kept)' }
                else { $row.Action = 'Enable'; $row.Result = 'Will create enabled.txt' }
            } else {
                if (-not $state.Enabled) { $row.Result = 'OK, off' }
                elseif ($state.Source -eq 'mods.txt') { $row.Result = 'Inactive in Palworld but set to 1 in mods.txt (manual override kept)' }
                else { $row.Action = 'Disable'; $row.Result = 'Will move enabled.txt to the backup' }
            }
            $rows.Add($row)
        }
    }
    return $rows.ToArray()
}

function Invoke-SyncPlan {
    # Applies a plan inside an existing transaction.
    param([object]$Transaction, [object[]]$Plan)
    $modsTxt = Get-ModsTxtEntries $Transaction.Target.Paths.ExternalMods
    foreach ($row in @($Plan | Where-Object { $_.Action -ne 'None' })) {
        Set-TxStep $Transaction "$($row.Action) $($row.Package) ($($row.Type))"
        $enabled = Join-HelperPath $row.Destination 'enabled.txt'
        switch ($row.Action) {
            'Copy' {
                if (Test-Path -LiteralPath $row.Destination) {
                    [void](Move-TxToBackup $Transaction $row.Destination (Join-HelperPath 'ReplacedMods' $row.Package $row.Type))
                }
                $staging = Join-HelperPath $Transaction.BackupRoot "Staging-$([guid]::NewGuid().ToString('N'))"
                Copy-DirectoryContent $row.Source $staging
                Move-TxItem $Transaction $staging $row.Destination
                if ($row.Type -eq 'Lua') {
                    $state = Get-Ue4ssModState $Transaction.Target.Paths.ExternalMods $row.Package $modsTxt
                    if ($state.HasContent -and -not $state.Enabled -and -not $state.ModsTxtOff) { New-TxFile $Transaction $enabled }
                }
                $row.Result = 'Copied'
            }
            'Enable' { New-TxFile $Transaction $enabled; $row.Result = 'enabled.txt created' }
            'Disable' {
                [void](Move-TxToBackup $Transaction $enabled (Join-HelperPath 'DisabledMarkers' $row.Package 'enabled.txt'))
                $row.Result = 'enabled.txt moved to the backup'
            }
        }
    }
}

function Write-SyncPlan {
    param([object[]]$Plan)
    if ($Plan.Count -eq 0) { Write-Note 'No Workshop UE4SS mod (Lua, C++ or PalSchema) was found.'; return }
    $columns = @(
        [pscustomobject]@{ Name = 'Mod'; Label = 'Mod'; Width = 30; Color = $null }
        [pscustomobject]@{ Name = 'Type'; Label = 'Type'; Width = 9; Color = $null }
        [pscustomobject]@{ Name = 'Activation'; Label = 'Mod Manager'; Width = 12; Color = { param($v) if ($v -eq 'Active') { 'Green' } elseif ($v -eq 'Unknown') { 'Yellow' } else { 'DarkGray' } } }
        [pscustomobject]@{ Name = 'Result'; Label = 'UE4SS'; Width = 58; Color = { param($v) if ($v -like 'Will*' -or $v -like '*created' -or $v -like 'Copied' -or $v -like '*moved*') { 'Yellow' } elseif ($v -like 'OK*' -or $v -like 'Deployed*') { 'Green' } else { 'Gray' } } }
    )
    Write-Table @($Plan | Sort-Object Mod) $columns
}
