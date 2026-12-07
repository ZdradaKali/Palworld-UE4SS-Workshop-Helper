# Menu screens. Each screen previews what it will change and asks before touching any file.

function Write-RuntimeIssues {
    param([object]$Runtime)
    if ($Runtime.Issues.Count -eq 0) { Write-Host 'No problem found.' -ForegroundColor Green; return }
    foreach ($issue in $Runtime.Issues) {
        $color = if ($issue.Severity -eq 'Error') { 'Red' } else { 'Yellow' }
        Write-Host "  - $($issue.Text)" -ForegroundColor $color
    }
}

function Show-SetupScreen {
    # Status of the runtime plus the fixes the helper can apply.
    param([object]$Target)
    $settings = Get-PalModSettings $Target
    $runtime = Get-RuntimeState $Target $settings
    $p = $Target.Paths
    Write-Heading 'UE4SS setup'
    Write-StatusLine 'Installation' $Target.Root
    Write-StatusLine 'UE4SS runtime' $runtime.Summary $(if ($runtime.Mode -eq 'Workshop') { 'Good' } elseif ($runtime.Mode -eq 'Experimental') { 'Warning' } else { 'Bad' })
    Write-StatusLine 'Mods enabled (bGlobalEnableMod)' $(if ($null -eq $settings.GlobalEnabled) { 'Unknown' } else { $settings.GlobalEnabled }) $(if ($settings.GlobalEnabled -eq $true) { 'Good' } else { 'Bad' })
    Write-StatusLine 'UE4SS ticked in Mod Manager' $runtime.RuntimeActiveInSettings $(if ($runtime.RuntimeActiveInSettings) { 'Good' } elseif ($runtime.Mode -eq 'Experimental') { 'Neutral' } else { 'Bad' })
    Write-StatusLine 'Workshop UE4SS.dll active' $runtime.WorkshopDll $(if ($runtime.Mode -eq 'Experimental') { if ($runtime.WorkshopDll) { 'Bad' } else { 'Good' } } elseif ($runtime.WorkshopDll) { 'Good' } else { 'Bad' })
    if ($runtime.Mode -eq 'Experimental') {
        Write-StatusLine 'Experimental dwmapi.dll' $runtime.ExternalProxy $(if ($runtime.ExternalProxy) { 'Good' } else { 'Bad' })
        if ($Target.Kind -eq 'Client') { Write-StatusLine 'Workshop Mods junction' $runtime.ModsKind $(if ($runtime.ModsKind -eq 'Junction') { 'Good' } else { 'Bad' }) }
    }
    if ($Target.Kind -eq 'Server') { Write-StatusLine 'bAllowClientMod' (Get-AllowClientMod $Target) }
    Write-StatusLine 'UE4SS log' $(if (Test-File $runtime.LogFile) { (Get-Item -LiteralPath $runtime.LogFile).LastWriteTime.ToString('g') } else { 'Not found' })
    Write-Host ''
    Write-RuntimeIssues $runtime

    $fixes = @($runtime.Issues | Where-Object { $_.Fix } | ForEach-Object { $_.Fix } | Select-Object -Unique)
    foreach ($fix in $fixes) {
        Write-Host ''
        switch ($fix) {
            'EnableRuntime' {
                if ($runtime.Mode -eq 'None' -and $Target.Kind -eq 'Client' -and -not (Test-Directory $p.WorkshopRuntime)) {
                    Write-Host "Open https://steamcommunity.com/sharedfiles/filedetails/?id=$($script:WorkshopUe4ssItemId), subscribe, then come back." -ForegroundColor Cyan
                    if (-not (Read-YesNo 'Already subscribed? Enable UE4SS in PalModSettings.ini anyway')) { continue }
                } elseif (-not (Read-YesNo 'Enable mods and tick UE4SS in PalModSettings.ini now')) { continue }
                Enable-WorkshopRuntime $Target
            }
            'RemoveProxies' {
                $proxies = @($runtime.StrayProxies)
                Write-Host "Leftover proxy DLL(s): $($proxies -join ', ')"
                if (Read-YesNo 'Move them to a backup folder (not deleted)') { Remove-StrayProxies $Target $proxies }
            }
            'Repair' {
                Write-Host 'Repair keeps your Experimental build, merges any redeployed mods, recreates the junction and disables the Workshop DLL again.'
                if (Read-YesNo 'Repair now') { Repair-ExperimentalRuntime $Target; Invoke-SyncScreen $Target -Quiet }
            }
            'Reinstall' { Write-Host 'Use "Experimental UE4SS" in the main menu to reinstall the build or go back to the Workshop UE4SS.' -ForegroundColor Cyan }
            'ConfigureServer' { Write-Host 'Use "Configure server mods" in the main menu.' -ForegroundColor Cyan }
        }
    }
}

function Invoke-SyncScreen {
    param([object]$Target, [switch]$Quiet)
    $runtime = Get-RuntimeState $Target
    if ($runtime.Mode -ne 'Experimental') {
        if (-not $Quiet) { Write-Host 'The Workshop UE4SS is in use: Palworld manages mod activation itself. Nothing to sync.' -ForegroundColor Green }
        return
    }
    if (-not $runtime.Healthy) { Write-RuntimeIssues $runtime; throw 'Fix the setup first (Check and fix UE4SS setup).' }
    $settings = Get-PalModSettings $Target
    if ($settings.State -ne 'Ok' -or $null -eq $settings.GlobalEnabled) {
        throw 'PalModSettings.ini is missing or unreadable. Choose your mods in the Mod Manager (or Configure server mods) first.'
    }
    $plan = @(Get-SyncPlan $Target (Get-ModCatalog $Target $settings))
    Write-Heading 'Mod activation: Palworld Mod Manager vs UE4SS'
    Write-SyncPlan $plan
    $pending = @($plan | Where-Object { $_.Action -ne 'None' })
    $dllBack = ($Target.Kind -eq 'Server' -and (Test-File $Target.Paths.WorkshopDll))
    if ($pending.Count -eq 0 -and -not $dllBack) { Write-Host ''; Write-Host 'Everything already matches.' -ForegroundColor Green; return }
    Write-Host ''
    Write-Note 'mods.txt entries are your manual overrides and are never edited. Removed enabled.txt files go to the backup.'
    if (Read-YesNo "Apply $($pending.Count) change(s) now") { Invoke-ActivationSync $Target $plan }
}

function Invoke-ServerConfigScreen {
    param([object]$Target)
    $settings = Get-PalModSettings $Target
    $catalog = Get-ModCatalog $Target $settings
    $serverPackages = @($catalog.Packages | Where-Object { $_.ServerTypes.Count -gt 0 -or $_.IsRuntime })
    Write-Heading 'Server mods'
    if ($serverPackages.Count -eq 0) {
        throw "No server-compatible Workshop package was found. Copy the Workshop item folders into $($Target.Paths.WorkshopStages[0]) first."
    }
    for ($i = 0; $i -lt $serverPackages.Count; $i++) {
        $package = $serverPackages[$i]
        $color = if ($package.IsActive) { 'Green' } else { 'Gray' }
        Write-Host ('{0,3}. [{1}] {2} ({3})' -f ($i + 1), $(if ($package.IsActive) { 'x' } else { ' ' }), $package.ModName, $package.Package) -ForegroundColor $color
    }
    Write-Host ''
    Write-Note 'Enter A to activate every listed package, numbers separated by commas to add only those, or nothing to cancel.'
    $answer = Read-HelperInput 'Packages to activate'
    if (-not $answer) { return }
    $chosen = if ($answer -match '^(?i)a$') { $serverPackages } else {
        @($answer -split '[,; ]+' | Where-Object { $_ -match '^\d+$' -and [int]$_ -ge 1 -and [int]$_ -le $serverPackages.Count } | ForEach-Object { $serverPackages[[int]$_ - 1] })
    }
    $names = @($chosen | ForEach-Object { $_.Package } | Sort-Object -Unique)
    if ($names.Count -eq 0) { Write-Host 'Nothing selected.'; return }
    $allowClient = Read-YesNo 'Also set bAllowClientMod=True in PalWorldSettings.ini (lets players join with client mods)'
    Write-Host "Will set bGlobalEnableMod=true and add: $($names -join ', ')"
    if (Read-YesNo 'Apply') { Set-ServerModConfiguration $Target $names $allowClient }
}

function Invoke-ModCheckScreen {
    param([object]$Target)
    Write-Heading 'Mod check'
    Write-Note 'Reading Workshop packages, pak contents, Lua scripts, PalSchema data and the last session logs...'
    $check = Invoke-ModCheck $Target -IncludeLogs
    Write-ModFindings $check
    Write-Host ''
    if (Read-YesNo 'Save a shareable report') { Write-Host "Saved: $(Save-HelperReport $Target $check $check.Diagnosis)" -ForegroundColor Green }
}

function Invoke-DiagnosisScreen {
    param([object]$Target, [Nullable[DateTime]]$Since = $null, [string[]]$ExtraFiles = @())
    $from = if ($null -ne $Since) { [DateTime]$Since } else { Get-DefaultSince $Target }
    $catalog = Get-ModCatalog $Target
    $diagnosis = Invoke-Diagnosis $Target $catalog $from $ExtraFiles -IncludeWindowsEvents
    Write-Diagnosis $diagnosis
    Write-Host ''
    if (Read-YesNo 'Save a shareable report (includes the mod check)') {
        $check = Invoke-ModCheck $Target
        Write-Host "Saved: $(Save-HelperReport $Target $check $diagnosis)" -ForegroundColor Green
    }
}

function Invoke-MonitoredSession {
    # Starts the game (through Steam) or the server, waits for it to close, then diagnoses only that session.
    param([object]$Target)
    Assert-TargetClosed $Target
    $runtime = Get-RuntimeState $Target
    if (-not $runtime.Healthy) { Write-RuntimeIssues $runtime; if (-not (Read-YesNo 'The setup has problems. Launch anyway')) { return } }
    $started = (Get-Date).AddSeconds(-5)
    if ($Target.Kind -eq 'Client') {
        Write-Host 'Asking Steam to start Palworld...'
        Start-Process "steam://rungameid/$($script:PalworldAppId)" -ErrorAction Stop
    } else {
        $exe = Get-ServerExecutable $Target
        Write-Host "Starting $exe in its own window..."
        Start-Process -FilePath $exe -WorkingDirectory $Target.Root -ErrorAction Stop | Out-Null
    }
    $deadline = (Get-Date).AddMinutes(2)
    while ((Get-Date) -lt $deadline -and @(Get-TargetProcesses $Target).Count -eq 0) { Start-Sleep -Milliseconds 750 }
    if (@(Get-TargetProcesses $Target).Count -eq 0) {
        Write-Host "$($Target.GameName) did not start within two minutes. Reading whatever was written anyway." -ForegroundColor Yellow
    } else {
        Write-Host "$($Target.GameName) is running. Play or test until the problem appears, then close it normally (server: safe shutdown)." -ForegroundColor Green
        Write-Note 'This window waits; the report starts automatically when it closes or crashes.'
        while (@(Get-TargetProcesses $Target).Count -gt 0) { Start-Sleep -Seconds 1 }
        Start-Sleep -Seconds 3
    }
    Invoke-DiagnosisScreen $Target $started
    if ($Target.Kind -eq 'Server' -and $runtime.Mode -eq 'Experimental') { Write-Host ''; Invoke-SyncScreen $Target -Quiet }
}

function Select-ExperimentalBuild {
    $choice = Show-Menu 'Choose the Experimental build' @(
        [pscustomobject]@{ Key = '1'; Text = $script:ExperimentalBuilds.Palworld.DisplayName; Hint = 'Best results in our client/server tests.' }
        [pscustomobject]@{ Key = '2'; Text = $script:ExperimentalBuilds.Official.DisplayName; Hint = 'Newest upstream build.' }
        [pscustomobject]@{ Key = '3'; Text = 'Back'; Hint = '' }
    )
    switch ($choice) { '1' { return $script:ExperimentalBuilds.Palworld } '2' { return $script:ExperimentalBuilds.Official } default { return $null } }
}

function Invoke-ExperimentalScreen {
    param([object]$Target)
    $runtime = Get-RuntimeState $Target
    Clear-Host
    Write-Heading 'Experimental UE4SS (advanced)'
    Write-Host 'The Workshop UE4SS works and is the recommended setup. Use an Experimental build only when a mod needs it.'
    Write-Note 'The Experimental runtime is installed in Pal\Binaries\Win64\ue4ss, the Workshop UE4SS.dll is renamed (not deleted), and on the client the Workshop Mods folder becomes a junction so Palworld keeps deploying mods.'
    Write-Host ''
    Write-StatusLine 'Current runtime' $runtime.Summary
    Write-Host ''
    Write-Host '1. Install or update an Experimental build'
    if ($runtime.Mode -in @('Experimental', 'Incomplete')) { Write-Host '2. Go back to the Workshop UE4SS (recommended)' }
    Write-Host '0. Back'
    $choice = Read-HelperInput 'Choose an option'
    if ($choice -eq '1') {
        $build = Select-ExperimentalBuild
        if (-not $build) { return }
        Clear-Host
        $package = Get-ExperimentalPackage $build
        try {
            Write-Heading 'Installation preview'
            Write-Host "Build  : $($build.DisplayName) [$($build.Tag)]"
            Write-Host "Archive: $($build.AssetName), $([Math]::Round($package.Size / 1MB, 1)) MB, SHA-256 verified"
            Write-Host "Target : $($Target.Root)"
            Write-Note 'Your mods, mods.txt and UE4SS-settings.ini are kept. Everything replaced goes to a backup.'
            if (Read-YesNo 'Install now') {
                Install-ExperimentalRuntime $Target $package
                Invoke-SyncScreen $Target -Quiet
            }
        } finally { Remove-Item -LiteralPath $package.TempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    } elseif ($choice -eq '2' -and $runtime.Mode -in @('Experimental', 'Incomplete')) {
        Write-Note 'The Experimental runtime and its mods are moved to a backup; your mods are copied back to the Workshop folder.'
        if (Read-YesNo 'Go back to the Workshop UE4SS now') { Restore-WorkshopRuntime $Target }
    }
}

function Show-Help {
    Write-Heading 'How to use this helper'
    Write-Host 'RECOMMENDED SETUP (Workshop UE4SS)' -ForegroundColor Cyan
    Write-Host "  1. Subscribe to UE4SS on the Steam Workshop (item $($script:WorkshopUe4ssItemId))."
    Write-Host '  2. In Palworld: Options > Mod Management, Enable Mod ON, tick UE4SS, save, restart.'
    Write-Host '  3. Run "Check and fix UE4SS setup": it finds leftover manual installs (dwmapi.dll / xinput1_3.dll) and a disabled UE4SS.'
    Write-Host ''
    Write-Host 'WHEN A MOD MISBEHAVES' -ForegroundColor Cyan
    Write-Host '  "Check my mods" lists suspect mods: missing or disabled dependencies, mods built for another game version,'
    Write-Host '  mods replacing the same game files, same hotkeys, same PalSchema values, and mods named by errors in the last session.'
    Write-Host '  "Launch and monitor" is best for a crash you can reproduce: the report covers only that session.'
    Write-Host ''
    Write-Host 'DEDICATED SERVER' -ForegroundColor Cyan
    Write-Host '  Copy the Workshop item folders into <server>\Mods\Workshop, then "Configure server mods".'
    Write-Host '  Only packages with a server rule (IsServer) are installed by the server.'
    Write-Host ''
    Write-Host 'EXPERIMENTAL UE4SS (ADVANCED)' -ForegroundColor Cyan
    Write-Host '  Only when a mod requires it. After a Workshop resync, "Check and fix" offers a repair.'
    Write-Host '  You can always go back to the Workshop UE4SS from the same menu.'
    Write-Host ''
    Write-Note 'No administrator rights needed. Every change is backed up under _UE4SS-Helper\Backups in the game folder and undone if it fails.'
    Write-Heading 'Credits'
    Write-Host 'By ZdradaKali (GitHub) / Yani Neco (Steam) / sato.yaniko (Discord).'
    Write-Host 'Three names, still the same asshole.' -ForegroundColor DarkMagenta
    Write-Host "Official download: $($script:ProjectUrl)" -ForegroundColor Green
    Write-Host 'Copies from anywhere else are unverified and may have been modified.' -ForegroundColor Yellow
}
