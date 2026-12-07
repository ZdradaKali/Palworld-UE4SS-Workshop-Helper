# Entry point: chooses the installation (client or server) and runs the main menu.

function Select-HelperTarget {
    # Asks which installation to manage. Returns a target or $null.
    param([switch]$Force)
    if (-not $Force) {
        $saved = Get-SavedSelection
        if ($saved) { return $saved }
        # A helper placed inside a server folder manages that server without asking.
        $serverHere = Get-RootFromLocation 'Server' $env:PALWORLD_HELPER_FILE
        if ($serverHere) { $target = New-HelperTarget 'Server' $serverHere; Save-Selection $target; return $target }
        $clients = @(Find-TargetRoots 'Client')
        if ($clients.Count -eq 1) { $target = New-HelperTarget 'Client' $clients[0]; Save-Selection $target; return $target }
    }
    $choice = Show-Menu 'What do you want to manage?' @(
        [pscustomobject]@{ Key = '1'; Text = 'Palworld on this PC (Steam client, solo or co-op host)'; Hint = '' }
        [pscustomobject]@{ Key = '2'; Text = 'A Palworld dedicated server (Windows)'; Hint = '' }
        [pscustomobject]@{ Key = 'Q'; Text = 'Quit'; Hint = '' }
    )
    if ($choice -eq 'Q') { return $null }
    $kind = if ($choice -eq '1') { 'Client' } else { 'Server' }
    $root = Select-TargetRoot $kind
    if (-not $root) { return $null }
    $target = New-HelperTarget $kind $root
    Save-Selection $target
    return $target
}

function Write-HomeHeader {
    param([object]$Target)
    Write-Host "$($script:HelperName) v$($script:HelperVersion)" -ForegroundColor Cyan
    Write-Host 'By ZdradaKali (GitHub) / Yani Neco (Steam) / sato.yaniko (Discord)' -ForegroundColor DarkMagenta
    Write-Host ''
    Write-Host "Managing: $($Target.Label)" -ForegroundColor White
    Write-Note "          $($Target.Root)"
    try {
        $runtime = Get-RuntimeState $Target
        $color = if ($runtime.Healthy) { if ($runtime.Mode -eq 'Workshop') { 'Green' } else { 'Yellow' } } else { 'Red' }
        Write-Host 'UE4SS:    ' -NoNewline
        Write-Host $runtime.Summary -ForegroundColor $color
        $errors = @($runtime.Issues | Where-Object { $_.Severity -eq 'Error' })
        if ($errors.Count -gt 0) {
            Write-Host "Problem:  $($errors[0].Text)" -ForegroundColor Red
            Write-Host '          Choose 1 to fix it.' -ForegroundColor Yellow
        } elseif (@(Get-TargetProcesses $Target).Count -gt 0) {
            Write-Host "Note:     $($Target.GameName) is running; changes are blocked until it closes." -ForegroundColor Yellow
        }
    } catch {
        Write-Host "Status could not be read: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

function Start-Helper {
    $ErrorActionPreference = 'Stop'
    Set-StrictMode -Version 2.0
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try { $Host.UI.RawUI.WindowTitle = "$($script:HelperName) v$($script:HelperVersion)" } catch { }

    $target = Select-HelperTarget
    while ($null -ne $target) {
        Clear-Host
        Write-HomeHeader $target
        Write-Host ''
        Write-Host 'SETUP' -ForegroundColor Cyan
        Write-Host '1. Check and fix UE4SS setup'
        if ($target.Kind -eq 'Server') { Write-Host '2. Configure server mods (PalModSettings.ini, bAllowClientMod)' }
        else { Write-Host '2. Sync mod activation (only needed with Experimental UE4SS)' }
        if ($target.Kind -eq 'Server') { Write-Host '3. Sync mod activation (only needed with Experimental UE4SS)' }
        Write-Host ''
        Write-Host 'MODS AND CRASHES' -ForegroundColor Cyan
        Write-Host '4. Check my mods (broken, incompatible or conflicting)'
        Write-Host '5. Diagnose the last crash or session'
        Write-Host "6. Launch $($target.GameName) and monitor a fresh session"
        Write-Host ''
        Write-Host 'OTHER' -ForegroundColor Cyan
        Write-Host '7. Experimental UE4SS (advanced: install, update, go back to Workshop)'
        Write-Host '8. Manage another installation (client or server)'
        Write-Host '9. Help and credits'
        Write-Host '0. Quit'
        Write-Host ''
        $currentTarget = $target
        switch (Read-HelperInput 'Choose an option') {
            '1' { Invoke-MenuAction { Show-SetupScreen $currentTarget } }
            '2' { if ($currentTarget.Kind -eq 'Server') { Invoke-MenuAction { Invoke-ServerConfigScreen $currentTarget } } else { Invoke-MenuAction { Invoke-SyncScreen $currentTarget } } }
            '3' { if ($currentTarget.Kind -eq 'Server') { Invoke-MenuAction { Invoke-SyncScreen $currentTarget } } }
            '4' { Invoke-MenuAction { Invoke-ModCheckScreen $currentTarget } }
            '5' { Invoke-MenuAction { Invoke-DiagnosisScreen $currentTarget } }
            '6' { Invoke-MenuAction { Invoke-MonitoredSession $currentTarget } }
            '7' { Invoke-MenuAction { Invoke-ExperimentalScreen $currentTarget } }
            '8' { $next = Select-HelperTarget -Force; if ($next) { $target = $next } }
            '9' { Invoke-MenuAction { Show-Help } }
            '0' { $target = $null }
        }
    }
}
