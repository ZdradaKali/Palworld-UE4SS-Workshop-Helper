# Every operation that changes the runtime. Each one runs inside Invoke-HelperTransaction,
# so a failure or Ctrl+C restores the previous state.

function Enable-WorkshopRuntime {
    # Workshop mode fix: turn mods on globally and tick the UE4SS package in PalModSettings.ini.
    param([object]$Target)
    [void](Invoke-HelperTransaction $Target 'Enable-Workshop-UE4SS' {
        param($tx)
        Set-TxStep $tx 'Updating PalModSettings.ini'
        Set-PalModSettings $tx $true @($script:WorkshopUe4ssPackage)
    })
    Write-Host 'UE4SS is now enabled in PalModSettings.ini.' -ForegroundColor Green
    if ($Target.Kind -eq 'Client') { Write-Note 'Start Palworld: it deploys the Workshop UE4SS on launch and may ask for one restart.' }
    else { Write-Note 'Start the server once so it deploys UE4SS.' }
}

function Remove-StrayProxies {
    param([object]$Target, [string[]]$Proxies)
    $tx = Invoke-HelperTransaction $Target 'Remove-Stray-Proxies' {
        param($tx)
        foreach ($proxy in $Proxies) {
            Set-TxStep $tx "Moving $proxy to the backup"
            [void](Move-TxToBackup $tx $proxy (Join-HelperPath 'RemovedProxies' ([IO.Path]::GetFileName($proxy))))
        }
    }
    Write-Host "Moved $($Proxies.Count) proxy DLL(s) to the backup: $($tx.BackupRoot)" -ForegroundColor Green
}

function Copy-Ue4ssArchive {
    # Copies the archive's ue4ss folder over a prepared runtime, keeping UE4SS-settings.ini and merging mods.txt.
    param([string]$Source, [string]$Destination)
    $sourceFull = [IO.Path]::GetFullPath($Source).TrimEnd('\')
    foreach ($item in Get-ChildItem -LiteralPath $Source -Force -Recurse) {
        $relative = $item.FullName.Substring($sourceFull.Length).TrimStart('\')
        $target = Join-HelperPath $Destination $relative
        if ($item.PSIsContainer) { New-Item -ItemType Directory -Path $target -Force | Out-Null; continue }
        if ($relative -ieq 'UE4SS-settings.ini' -and (Test-File $target)) { Write-Note 'Kept your UE4SS-settings.ini.'; continue }
        if ($relative -ieq 'Mods\mods.txt' -and (Test-File $target)) {
            $merged = Merge-ModsTxtText (Read-TextFile $target).Text (Read-TextFile $item.FullName).Text
            Write-TextFile $target $merged.Text
            Write-Note "Kept your mods.txt$(if ($merged.Added.Count) { " and added $($merged.Added.Count) new built-in entries" })."
            continue
        }
        Copy-Item -LiteralPath $item.FullName -Destination $target -Force
    }
}

function Merge-ModsFolder {
    # Copies a Mods folder into another without overwriting the destination mods.txt (its entries are merged).
    param([string]$Source, [string]$Destination)
    if (-not (Test-Directory $Source)) { return }
    $sourceModsTxt = Join-HelperPath $Source 'mods.txt'
    $destinationModsTxt = Join-HelperPath $Destination 'mods.txt'
    $hadModsTxt = Test-File $destinationModsTxt
    Copy-DirectoryContent $Source $Destination @('mods.txt')
    if (Test-File $sourceModsTxt) {
        if ($hadModsTxt) {
            Write-TextFile $destinationModsTxt (Merge-ModsTxtText (Read-TextFile $destinationModsTxt).Text (Read-TextFile $sourceModsTxt).Text).Text
        } else {
            Copy-Item -LiteralPath $sourceModsTxt -Destination $destinationModsTxt
        }
    }
}

function Disable-WorkshopDll {
    param([object]$Transaction)
    $dll = $Transaction.Target.Paths.WorkshopDll
    if (-not (Test-File $dll)) { return }
    Set-TxStep $Transaction 'Disabling the Workshop UE4SS.dll (renamed, not deleted)'
    Move-TxItem $Transaction $dll (Get-UniquePath "$dll.workshop-disabled-$(Get-Date -Format 'yyyyMMdd-HHmmss')")
}

function Install-ExperimentalRuntime {
    param([object]$Target, [object]$Package)
    $p = $Target.Paths
    $state = Get-RuntimeState $Target
    if ($Target.Kind -eq 'Client' -and -not (Test-Directory $p.WorkshopRuntime)) {
        throw 'The Workshop UE4SS is not installed. Subscribe to it and launch Palworld once first: the Experimental setup reuses its Mods folder.'
    }
    if ($Target.Kind -eq 'Client' -and $state.ModsKind -in @('WrongJunction', 'File')) {
        throw "The Workshop Mods path is not a normal folder or the expected junction: $($p.WorkshopMods)"
    }

    $tx = Invoke-HelperTransaction $Target 'Install-Experimental' -Data @{ build = $Package.Build.Key; sha256 = $Package.Sha256 } -Body {
        param($tx)
        if ($Target.Kind -eq 'Client' -and $state.ModsKind -ne 'Junction') {
            Set-TxStep $tx 'Testing directory junction support'
            $problem = Test-JunctionSupport $p.WorkshopRuntime $tx.BackupRoot
            if ($problem) { throw $problem }
        }

        Set-TxStep $tx 'Preparing a clean runtime'
        $prepared = Join-HelperPath $tx.BackupRoot 'PreparedRuntime'
        $preparedMods = Join-HelperPath $prepared 'Mods'
        New-Item -ItemType Directory -Path $preparedMods -Force | Out-Null
        if ($Target.Kind -eq 'Client' -and $state.ModsKind -eq 'Directory') {
            Set-TxStep $tx 'Merging the Workshop Mods folder'
            Merge-ModsFolder $p.WorkshopMods $preparedMods
        }
        if (Test-Directory $p.ExternalRoot) {
            Set-TxStep $tx 'Keeping your current mods and settings'
            Merge-ModsFolder $p.ExternalMods $preparedMods
            $settingsFile = Join-HelperPath $p.ExternalRoot 'UE4SS-settings.ini'
            if (Test-File $settingsFile) { Copy-Item -LiteralPath $settingsFile -Destination (Join-HelperPath $prepared 'UE4SS-settings.ini') }
        }
        Set-TxStep $tx 'Copying the verified archive'
        Copy-Ue4ssArchive $Package.Layout.Ue4ssSource $prepared
        $layout = Join-HelperPath $prepared 'MemberVariableLayout.ini'
        if (-not (Test-File $layout)) {
            $layoutSource = @($p.WorkshopLayout, $p.ExternalLayout) | Where-Object { Test-File $_ } | Select-Object -First 1
            if (-not $layoutSource) { throw 'MemberVariableLayout.ini is missing from the archive, the Workshop UE4SS and the current runtime.' }
            Copy-Item -LiteralPath $layoutSource -Destination $layout
        }
        Write-JsonFile (Join-HelperPath $prepared 'Palworld-UE4SS-Helper-runtime.json') ([ordered]@{
            helperVersion = $script:HelperVersion; installedUtc = [DateTime]::UtcNow.ToString('o'); buildKey = $Package.Build.Key
            buildName = $Package.Build.DisplayName; tag = $Package.Build.Tag; assetName = $Package.Build.AssetName; sha256 = $Package.Sha256
        })

        if (Test-Path -LiteralPath $p.ExternalRoot) {
            Set-TxStep $tx 'Moving the previous runtime to the backup'
            [void](Move-TxToBackup $tx $p.ExternalRoot 'PreviousRuntime')
        }
        if (Test-File $p.ExternalProxy) {
            Set-TxStep $tx 'Moving the previous dwmapi.dll to the backup'
            [void](Move-TxToBackup $tx $p.ExternalProxy 'Previous-dwmapi.dll')
        }
        Set-TxStep $tx 'Installing the new runtime'
        Move-TxItem $tx $prepared $p.ExternalRoot
        Copy-TxFile $tx $Package.Layout.ProxySource $p.ExternalProxy

        if ($Target.Kind -eq 'Client') {
            Set-TxStep $tx 'Linking the Workshop Mods folder to the new runtime'
            $kind = Get-FolderKind $p.WorkshopMods $p.ExternalMods
            if ($kind -eq 'Directory') { [void](Move-TxToBackup $tx $p.WorkshopMods 'OriginalWorkshopMods'); $kind = 'Missing' }
            if ($kind -eq 'Missing') { New-TxJunction $tx $p.WorkshopMods $p.ExternalMods }
        }
        Disable-WorkshopDll $tx

        Set-TxStep $tx 'Checking the result'
        $after = Get-RuntimeState $Target
        if ($after.Mode -ne 'Experimental') { throw "Verification failed: the runtime is '$($after.Summary)'." }
        $blocking = @($after.Issues | Where-Object { $_.Severity -eq 'Error' })
        if ($blocking.Count -gt 0) { throw "Verification failed: $($blocking[0].Text)" }
    }
    Write-Host ''
    Write-Host "$($Package.Build.DisplayName) installed." -ForegroundColor Green
    Write-Note "Backup: $($tx.BackupRoot)"
}

function Repair-ExperimentalRuntime {
    # Fixes what a Workshop resync breaks: Workshop DLL back, Mods junction replaced, layout missing.
    param([object]$Target)
    $p = $Target.Paths
    $state = Get-RuntimeState $Target
    if ($state.Mode -ne 'Experimental') { throw 'Repair applies to the Experimental runtime only.' }
    $unfixable = @($state.Issues | Where-Object { $_.Severity -eq 'Error' -and $_.Fix -ne 'Repair' })
    if ($unfixable.Count -gt 0) { throw "This cannot be repaired automatically: $($unfixable[0].Text) Reinstall or switch back to Workshop." }

    $tx = Invoke-HelperTransaction $Target 'Repair-Experimental' {
        param($tx)
        if ($Target.Kind -eq 'Client' -and $state.ModsKind -ne 'Junction') {
            if ($state.ModsKind -eq 'Directory') {
                Set-TxStep $tx 'Merging the redeployed Workshop Mods folder'
                $merged = Join-HelperPath $tx.BackupRoot 'MergedMods'
                New-Item -ItemType Directory -Path $merged -Force | Out-Null
                Merge-ModsFolder $p.WorkshopMods $merged
                Merge-ModsFolder $p.ExternalMods $merged
                if (Test-Directory $p.ExternalMods) { [void](Move-TxToBackup $tx $p.ExternalMods 'PreviousExternalMods') }
                Move-TxItem $tx $merged $p.ExternalMods
                [void](Move-TxToBackup $tx $p.WorkshopMods 'RedeployedWorkshopMods')
            } elseif (-not (Test-Directory $p.ExternalMods)) {
                New-TxDirectory $tx $p.ExternalMods
            }
            Set-TxStep $tx 'Recreating the Mods junction'
            New-TxJunction $tx $p.WorkshopMods $p.ExternalMods
        }
        if (-not (Test-File $p.ExternalLayout) -and (Test-File $p.WorkshopLayout)) {
            Set-TxStep $tx 'Restoring MemberVariableLayout.ini'
            Copy-TxFile $tx $p.WorkshopLayout $p.ExternalLayout
        }
        Disable-WorkshopDll $tx
        $after = Get-RuntimeState $Target
        if (-not $after.Healthy) { throw "Verification failed: $(@($after.Issues | Where-Object Severity -eq 'Error')[0].Text)" }
    }
    Write-Host 'Repair completed.' -ForegroundColor Green
    Write-Note "Backup: $($tx.BackupRoot)"
}

function Restore-WorkshopRuntime {
    # Leaves Experimental mode: back to the normal Workshop UE4SS.
    param([object]$Target)
    $p = $Target.Paths
    $state = Get-RuntimeState $Target
    if ($state.Mode -notin @('Experimental', 'Incomplete')) { throw 'No Experimental runtime is installed.' }
    if ($Target.Kind -eq 'Client' -and $state.ModsKind -in @('WrongJunction', 'File')) {
        throw "The Workshop Mods path is not the junction the helper created: $($p.WorkshopMods). Fix it by hand first."
    }
    $disabled = @($state.DisabledWorkshopDlls)
    $tx = Invoke-HelperTransaction $Target 'Restore-Workshop' {
        param($tx)
        $runtimeBackup = $null
        if (Test-Path -LiteralPath $p.ExternalRoot) {
            Set-TxStep $tx 'Moving the Experimental runtime to the backup'
            if ($Target.Kind -eq 'Client' -and $state.ModsKind -eq 'Junction') {
                # Remove the link first so the move cannot drag the Workshop path along.
                Remove-Junction $p.WorkshopMods $p.ExternalMods
                Add-TxChange $tx 'RemovedJunction' $p.WorkshopMods $p.ExternalMods
            }
            $runtimeBackup = Move-TxToBackup $tx $p.ExternalRoot 'ExperimentalRuntime'
        }
        if (Test-File $p.ExternalProxy) { [void](Move-TxToBackup $tx $p.ExternalProxy 'Experimental-dwmapi.dll') }
        if ($Target.Kind -eq 'Client') {
            Set-TxStep $tx 'Restoring a normal Workshop Mods folder'
            $resynced = $null
            if (Test-Directory $p.WorkshopMods) { $resynced = Move-TxToBackup $tx $p.WorkshopMods 'ResyncedWorkshopMods' }
            New-TxDirectory $tx $p.WorkshopMods
            if ($resynced) { Merge-ModsFolder $resynced $p.WorkshopMods }
            if ($runtimeBackup) { Merge-ModsFolder (Join-HelperPath $runtimeBackup 'Mods') $p.WorkshopMods }
        }
        if (-not (Test-File $p.WorkshopDll) -and $disabled.Count -gt 0) {
            Set-TxStep $tx 'Re-enabling the Workshop UE4SS.dll'
            Move-TxItem $tx $disabled[0].FullName $p.WorkshopDll
        }
    }
    Write-Host 'Back on the Workshop UE4SS.' -ForegroundColor Green
    Write-Note "The Experimental runtime and your mods are kept in: $($tx.BackupRoot)"
    if (-not (Test-File $p.WorkshopDll)) {
        Write-Host 'No Workshop UE4SS.dll is present yet: launch the game (or server) once so Palworld deploys it.' -ForegroundColor Yellow
    }
}

function Invoke-ActivationSync {
    param([object]$Target, [object[]]$Plan)
    $tx = Invoke-HelperTransaction $Target 'Activation-Sync' {
        param($tx)
        if ($Target.Kind -eq 'Server') { Disable-WorkshopDll $tx }
        Invoke-SyncPlan $tx $Plan
    }
    Write-SyncPlan @($Plan | Where-Object { $_.Action -ne 'None' })
    Write-Note "Backup: $($tx.BackupRoot)"
}

function Set-ServerModConfiguration {
    param([object]$Target, [string[]]$Packages, [bool]$AllowClientMods)
    $tx = Invoke-HelperTransaction $Target 'Configure-Server' -Data @{ packages = $Packages } -Body {
        param($tx)
        Set-TxStep $tx 'Updating PalModSettings.ini'
        Set-PalModSettings $tx $true $Packages
        if ($AllowClientMods) {
            Set-TxStep $tx 'Setting bAllowClientMod=True'
            Set-AllowClientMod $tx $true
        }
    }
    Write-Host 'Server mod configuration saved.' -ForegroundColor Green
    Write-Note "Backup: $($tx.BackupRoot)"
}
