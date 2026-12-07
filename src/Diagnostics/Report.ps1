# Screen output and the shareable text report for diagnoses and mod checks.

function Get-ConfidenceColor {
    param([string]$Confidence)
    switch ($Confidence) { 'High' { return 'Red' } 'Medium' { return 'Yellow' } default { return 'DarkGray' } }
}

function Write-ModFindings {
    param([object]$Check)
    $findings = @($Check.Findings)
    if ($findings.Count -eq 0) { Write-Host 'No suspect mod found.' -ForegroundColor Green }
    foreach ($category in @('Broken', 'Conflict', 'Setup')) {
        $group = @($findings | Where-Object { $_.Category -eq $category })
        if ($group.Count -eq 0) { continue }
        $title = switch ($category) { 'Broken' { 'Probably broken or incompatible' } 'Conflict' { 'Mods that interfere with each other' } default { 'Setup problems' } }
        Write-Heading $title
        foreach ($finding in $group) {
            Write-Host ("[{0,-6}] " -f $finding.Confidence) -NoNewline -ForegroundColor (Get-ConfidenceColor $finding.Confidence)
            Write-Host $finding.Mods -ForegroundColor White
            Write-Host "         $($finding.Reason)"
            foreach ($detail in @($finding.Details | Select-Object -First 3)) { Write-Host "           $detail" -ForegroundColor DarkGray }
            if ($finding.Advice) { Write-Host "         -> $($finding.Advice)" -ForegroundColor Cyan }
        }
    }
    if ($Check.UnreadablePaks.Count -gt 0) {
        Write-Host ''
        Write-Note "$($Check.UnreadablePaks.Count) pak file(s) could not be inspected (encrypted, IoStore-only or older format); conflicts inside them are not checked."
    }
    Write-Host ''
    Write-Note 'High = strong evidence. Medium = likely. Low = only a hint. Nothing is changed automatically.'
}

function Write-Diagnosis {
    param([object]$Diagnosis)
    Write-Heading 'Sources read'
    if ($Diagnosis.Sources.Count -eq 0) { Write-Note "No log or crash file was written since $($Diagnosis.Since.ToString('g'))." }
    foreach ($source in $Diagnosis.Sources) { Write-Host "  $($source.LastWriteTime.ToString('g'))  $($source.Label)" -ForegroundColor DarkGray }
    foreach ($dump in $Diagnosis.Dumps) {
        Write-Host "  $($dump.Time.ToString('g'))  Minidump: $(if ($dump.Parsed) { "$($dump.ExceptionName) in $($dump.FaultingModule)" } else { "unreadable ($($dump.Error))" })" -ForegroundColor DarkGray
    }

    Write-Heading 'Mods named by errors or crashes'
    if ($Diagnosis.Suspects.Count -eq 0) { Write-Host 'No mod could be linked to an error.' -ForegroundColor Green }
    foreach ($suspect in $Diagnosis.Suspects) {
        $color = if ($suspect.Fatal -gt 0) { 'Red' } else { 'Yellow' }
        Write-Host "$($suspect.ModName) [$($suspect.Package)] - $($suspect.Confidence), fatal $($suspect.Fatal), errors $($suspect.Errors)" -ForegroundColor $color
        foreach ($line in @($suspect.Lines | Select-Object -First 3)) { Write-Host "    $line" -ForegroundColor DarkGray }
    }

    if ($Diagnosis.Hints.Count -gt 0) {
        Write-Heading 'Findings'
        foreach ($hint in $Diagnosis.Hints) { Write-Host "  - $hint" }
    }
    $unmatched = @($Diagnosis.Unmatched | Where-Object { $_.Severity -eq 'Fatal' } | Select-Object -First 5)
    if ($unmatched.Count -gt 0) {
        Write-Heading 'Fatal lines not linked to a mod'
        foreach ($entry in $unmatched) { Write-Host "  [$($entry.Label)] $($entry.Line)" -ForegroundColor DarkGray }
    }
    foreach ($winEvent in @($Diagnosis.Events | Select-Object -First 3)) { Write-Host "  Windows: $($winEvent.Line)" -ForegroundColor DarkGray }
}

function Save-HelperReport {
    # Writes a plain-text report to _UE4SS-Helper\Diagnostics and returns its path.
    param([object]$Target, [object]$Check, [object]$Diagnosis)
    $lines = New-Object Collections.Generic.List[string]
    $runtime = $Check.Runtime
    $lines.Add("$($script:HelperName) v$($script:HelperVersion) report")
    $lines.Add("Created: $([DateTime]::Now.ToString('s'))")
    $lines.Add("Target: $($Target.Label) - $($Target.Root)")
    $lines.Add("Game version: $(if ($Check.GameBuild.Version) { $Check.GameBuild.Version } else { 'unknown' }) (revision $($Check.GameBuild.Revision), Steam build $($Check.GameBuild.BuildId))")
    $lines.Add("UE4SS: $($runtime.Summary)")
    foreach ($issue in $runtime.Issues) { $lines.Add("  [$($issue.Severity)] $($issue.Text)") }
    $lines.Add('')
    $lines.Add('Packages')
    $lines.Add('--------')
    foreach ($package in $Check.Catalog.Packages) {
        $lines.Add(('{0} | {1} | Workshop {2} | v{3} | {4} | {5} | deployed {6}' -f $package.ModName, $package.Package, $package.WorkshopId, $package.Version, ($package.Types -join ','), $package.Activation, $package.Deployed))
    }
    $lines.Add('')
    $lines.Add('Suspect mods')
    $lines.Add('------------')
    if ($Check.Findings.Count -eq 0) { $lines.Add('None.') }
    foreach ($finding in $Check.Findings) {
        $lines.Add("[$($finding.Confidence)] $($finding.Category): $($finding.Mods) - $($finding.Reason)")
        foreach ($detail in $finding.Details) { $lines.Add("    $detail") }
    }
    if ($Diagnosis) {
        $lines.Add('')
        $lines.Add("Last session (since $($Diagnosis.Since.ToString('s')))")
        $lines.Add('-----------------------------------')
        foreach ($source in $Diagnosis.Sources) { $lines.Add("Source: $($source.Label) | $($source.LastWriteTime.ToString('s')) | $($source.Path)") }
        foreach ($hint in $Diagnosis.Hints) { $lines.Add("Finding: $hint") }
        foreach ($dump in $Diagnosis.Dumps) {
            $lines.Add("Minidump: $($dump.Path)")
            if ($dump.Parsed) {
                $lines.Add("    $($dump.ExceptionCode) $($dump.ExceptionName) $($dump.AccessOperation) $($dump.AccessAddress) in $($dump.FaultingModule)+$($dump.FaultOffset) [$($dump.Classification)]")
                $lines.Add("    UE4SS C++ mods loaded: $(@($dump.LoadedUe4ssDllMods) -join ', ')")
                $lines.Add("    On stack: $(@($dump.StackModules | ForEach-Object { "$($_.Module) x$($_.References)" }) -join ', ')")
            } else { $lines.Add("    Unreadable: $($dump.Error)") }
        }
        foreach ($entry in @($Diagnosis.Errors | Select-Object -First 80)) { $lines.Add("[$($entry.Severity)] [$($entry.Label)] $($entry.Line)") }
        foreach ($winEvent in $Diagnosis.Events) { $lines.Add("Windows event $($winEvent.Time.ToString('s')): $($winEvent.Line)") }
    }
    $path = Get-UniquePath (Join-HelperPath $Target.Paths.DiagnosticsRoot "Report-$(Get-Date -Format 'yyyyMMdd-HHmmss').txt")
    Write-TextFile $path (($lines.ToArray() -join "`r`n") + "`r`n")
    return $path
}
