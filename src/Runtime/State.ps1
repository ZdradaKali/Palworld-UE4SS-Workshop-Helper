# Detects which UE4SS runtime a target uses and what is wrong with it.
#
# Workshop mode (recommended): Palworld deploys the Workshop UE4SS item into Mods\NativeMods\UE4SS.
# Experimental mode (advanced): a pinned GitHub build in Pal\Binaries\Win64\ue4ss, loaded by dwmapi.dll.
#   The Workshop UE4SS.dll is renamed so it does not load twice. On the client, the Workshop Mods
#   folder becomes a junction to the external Mods folder so Palworld keeps deploying Lua mods there.
#   On the server (no junction), deployed packages are copied by the synchronization step.

function Get-DisabledWorkshopDlls {
    param([object]$Target)
    if (-not (Test-Directory $Target.Paths.WorkshopRuntime)) { return @() }
    return @(Get-ChildItem -LiteralPath $Target.Paths.WorkshopRuntime -Filter 'UE4SS.dll.workshop-disabled*' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending)
}

function Get-RuntimeRecord {
    param([object]$Target)
    if (-not (Test-File $Target.Paths.RuntimeRecord)) { return $null }
    try { return Read-JsonFile $Target.Paths.RuntimeRecord } catch { return $null }
}

function New-RuntimeIssue {
    param([string]$Id, [ValidateSet('Error', 'Warning')][string]$Severity, [string]$Text, [string]$Fix = '')
    return [pscustomobject]@{ Id = $Id; Severity = $Severity; Text = $Text; Fix = $Fix }
}

function Get-RuntimeState {
    param([object]$Target, [object]$Settings = $null)
    $p = $Target.Paths
    if ($null -eq $Settings) { $Settings = Get-PalModSettings $Target }
    $externalDll = Test-File $p.ExternalDll
    $externalProxy = Test-File $p.ExternalProxy
    $workshopDll = Test-File $p.WorkshopDll
    $disabledDlls = @(Get-DisabledWorkshopDlls $Target)
    $strayProxies = @($script:StrayProxyNames | ForEach-Object { Join-HelperPath $p.Win64 $_ } | Where-Object { Test-File $_ })
    $modsKind = Get-FolderKind $p.WorkshopMods $p.ExternalMods
    $runtimeActive = Test-PackageActive $Settings $script:WorkshopUe4ssPackage
    $record = Get-RuntimeRecord $Target
    $issues = New-Object Collections.Generic.List[object]

    $mode = 'None'
    if ($externalDll -and $externalProxy) { $mode = 'Experimental' }
    elseif ($externalDll -or ($externalProxy -and (Test-Directory $p.ExternalRoot))) { $mode = 'Incomplete' }
    elseif ($workshopDll) { $mode = 'Workshop' }

    switch ($mode) {
        'Experimental' {
            if ($workshopDll) {
                $issues.Add((New-RuntimeIssue 'WorkshopDllBack' 'Error' 'The Workshop UE4SS.dll is active again: two UE4SS runtimes would load.' 'Repair'))
            }
            if ($Target.Kind -eq 'Client' -and $modsKind -ne 'Junction') {
                $text = switch ($modsKind) {
                    'Directory' { 'Palworld replaced the Mods junction with a normal folder (Workshop resync).' }
                    'Missing' { 'The Workshop Mods junction is missing.' }
                    default { "The Workshop Mods path is not the expected junction ($modsKind)." }
                }
                $fix = if ($modsKind -in @('Directory', 'Missing')) { 'Repair' } else { '' }
                $issues.Add((New-RuntimeIssue 'ModsJunction' 'Error' $text $fix))
            }
            if (-not (Test-File $p.ExternalLayout)) {
                $fix = if (Test-File $p.WorkshopLayout) { 'Repair' } else { '' }
                $issues.Add((New-RuntimeIssue 'LayoutMissing' 'Error' 'MemberVariableLayout.ini is missing from the Experimental runtime.' $fix))
            }
            $otherProxies = @($strayProxies | Where-Object { $_ -ine $p.ExternalProxy })
            foreach ($proxy in $otherProxies) {
                $issues.Add((New-RuntimeIssue 'StrayProxy' 'Warning' "Extra proxy DLL found: $proxy. It may load another mod loader." ''))
            }
        }
        'Incomplete' {
            $issues.Add((New-RuntimeIssue 'Incomplete' 'Error' 'The Experimental runtime is incomplete (UE4SS.dll and dwmapi.dll are not both present).' 'Reinstall'))
        }
        'Workshop' {
            foreach ($proxy in $strayProxies) {
                $issues.Add((New-RuntimeIssue 'StrayProxy' 'Error' "Leftover manual UE4SS proxy: $proxy. It loads a second UE4SS next to the Workshop one and can crash the game." 'RemoveProxies'))
            }
            if (-not $runtimeActive) {
                $text = if ($Settings.State -ne 'Ok') { 'PalModSettings.ini was not found or could not be read; the Workshop UE4SS may not be enabled.' }
                elseif ($Settings.GlobalEnabled -ne $true) { 'Mods are turned off globally (bGlobalEnableMod is not true).' }
                else { "UE4SS ($($script:WorkshopUe4ssPackage)) is not ticked in the Mod Manager." }
                $issues.Add((New-RuntimeIssue 'RuntimeInactive' 'Error' $text 'EnableRuntime'))
            }
            if (-not (Test-File $p.WorkshopLayout)) {
                $issues.Add((New-RuntimeIssue 'LayoutMissing' 'Warning' 'MemberVariableLayout.ini is missing from the Workshop UE4SS folder; some UE4SS features may crash.' ''))
            }
        }
        'None' {
            foreach ($proxy in $strayProxies) {
                $issues.Add((New-RuntimeIssue 'StrayProxy' 'Warning' "Proxy DLL without a UE4SS runtime: $proxy." 'RemoveProxies'))
            }
            $hint = if ($Target.Kind -eq 'Client') { "Subscribe to the UE4SS Workshop item ($($script:WorkshopUe4ssItemId)), tick it in Options > Mod Management, then restart Palworld." }
            else { "Copy the UE4SS Workshop item into Mods\Workshop, enable it in PalModSettings.ini (Configure server mods), then start the server once." }
            $issues.Add((New-RuntimeIssue 'NoRuntime' 'Error' "No UE4SS runtime is installed. $hint" $(if ($Target.Kind -eq 'Server') { 'ConfigureServer' } else { 'EnableRuntime' })))
        }
    }

    $errors = @($issues | Where-Object { $_.Severity -eq 'Error' }).Count
    $summary = switch ($mode) {
        'Workshop' { 'Workshop UE4SS (recommended)' }
        'Experimental' {
            $name = if ($record -and $record.PSObject.Properties['buildName']) { [string]$record.buildName } else { 'Experimental build (provider unknown)' }
            "$name [advanced]"
        }
        'Incomplete' { 'Incomplete Experimental runtime' }
        default { 'No UE4SS runtime' }
    }
    return [pscustomobject]@{
        Mode = $mode; Summary = $summary; Healthy = ($errors -eq 0); Issues = $issues.ToArray()
        ExternalDll = $externalDll; ExternalProxy = $externalProxy; WorkshopDll = $workshopDll
        DisabledWorkshopDlls = $disabledDlls; StrayProxies = $strayProxies; ModsKind = $modsKind
        RuntimeActiveInSettings = $runtimeActive; Record = $record
        ActiveModsFolder = $(if ($mode -eq 'Experimental') { $p.ExternalMods } else { $p.WorkshopMods })
        LogFile = $(if ($mode -eq 'Experimental') { Join-HelperPath $p.ExternalRoot 'UE4SS.log' } else { Join-HelperPath $p.WorkshopRuntime 'UE4SS.log' })
    }
}
