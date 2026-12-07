# One transaction engine for every operation that changes files.
# Each change is recorded as data (not as a scriptblock) and undone in reverse order on failure.
# The body runs with Ctrl+C treated as input so an interrupt cannot skip the rollback.

function New-BackupFolder {
    param([object]$Target, [string]$Operation)
    New-Item -ItemType Directory -Path $Target.Paths.BackupsRoot -Force | Out-Null
    $path = Get-UniquePath (Join-HelperPath $Target.Paths.BackupsRoot "$(Get-Date -Format 'yyyyMMdd-HHmmss')-$Operation")
    New-Item -ItemType Directory -Path $path | Out-Null
    return $path
}

function Save-BackupManifest {
    param([object]$Transaction, [string]$Status)
    $manifest = [ordered]@{
        helperVersion = $script:HelperVersion
        operation     = $Transaction.Operation
        target        = $Transaction.Target.Kind
        root          = $Transaction.Target.Root
        status        = $Status
        createdUtc    = $Transaction.CreatedUtc
        updatedUtc    = [DateTime]::UtcNow.ToString('o')
        changes       = @($Transaction.Changes | ForEach-Object { [ordered]@{ kind = $_.Kind; path = $_.Path; other = $_.Other } })
    }
    foreach ($key in $Transaction.Data.Keys) { $manifest[$key] = $Transaction.Data[$key] }
    Write-JsonFile (Join-HelperPath $Transaction.BackupRoot 'backup-manifest.json') $manifest
}

function Set-TxStep {
    param([object]$Transaction, [string]$Step)
    $Transaction.Step = $Step
}

function Add-TxChange {
    param([object]$Transaction, [string]$Kind, [string]$Path, [string]$Other = '')
    $Transaction.Changes.Add([pscustomobject]@{ Kind = $Kind; Path = $Path; Other = $Other })
}

function Move-TxItem {
    param([object]$Transaction, [string]$From, [string]$To)
    $parent = Split-Path -Parent $To
    if (-not (Test-Directory $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Move-Item -LiteralPath $From -Destination $To -ErrorAction Stop
    Add-TxChange $Transaction 'Move' $From $To
}

function Move-TxToBackup {
    # Moves a file or folder into the backup. Returns its new location.
    param([object]$Transaction, [string]$Path, [string]$Name)
    $destination = Get-UniquePath (Join-HelperPath $Transaction.BackupRoot $Name)
    Move-TxItem $Transaction $Path $destination
    return $destination
}

function New-TxDirectory {
    param([object]$Transaction, [string]$Path)
    if (Test-Directory $Path) { return }
    New-Item -ItemType Directory -Path $Path -Force -ErrorAction Stop | Out-Null
    Add-TxChange $Transaction 'Created' $Path
}

function New-TxFile {
    param([object]$Transaction, [string]$Path)
    if (Test-File $Path) { return }
    New-Item -ItemType File -Path $Path -Force -ErrorAction Stop | Out-Null
    Add-TxChange $Transaction 'Created' $Path
}

function New-TxJunction {
    param([object]$Transaction, [string]$Path, [string]$Target)
    New-Junction $Path $Target
    Add-TxChange $Transaction 'Junction' $Path $Target
}

function Save-TxFileCopy {
    # Call before editing a file in place: the rollback puts this copy back.
    param([object]$Transaction, [string]$Path)
    if (Test-File $Path) {
        $copy = Get-UniquePath (Join-HelperPath $Transaction.BackupRoot (Join-HelperPath 'Files' ([IO.Path]::GetFileName($Path))))
        New-Item -ItemType Directory -Path (Split-Path -Parent $copy) -Force | Out-Null
        Copy-Item -LiteralPath $Path -Destination $copy -ErrorAction Stop
        Add-TxChange $Transaction 'Edited' $Path $copy
    } else {
        Add-TxChange $Transaction 'Created' $Path
    }
}

function Copy-TxFile {
    param([object]$Transaction, [string]$Source, [string]$Destination)
    Save-TxFileCopy $Transaction $Destination
    $parent = Split-Path -Parent $Destination
    if (-not (Test-Directory $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop
}

function Undo-TxChange {
    param([object]$Transaction, [object]$Change)
    switch ($Change.Kind) {
        'Move' {
            if ((Test-Path -LiteralPath $Change.Other) -and -not (Test-Path -LiteralPath $Change.Path)) {
                Move-Item -LiteralPath $Change.Other -Destination $Change.Path -ErrorAction Stop
            }
        }
        'Junction' {
            if (Test-IsJunction $Change.Path) { [IO.Directory]::Delete($Change.Path, $false) }
        }
        'Created' {
            if (Test-IsJunction $Change.Path) { [IO.Directory]::Delete($Change.Path, $false) }
            elseif (Test-Path -LiteralPath $Change.Path) {
                # Keep what the failed operation produced, for inspection.
                $failed = Get-UniquePath (Join-HelperPath $Transaction.BackupRoot (Join-HelperPath 'FailedOutput' ([IO.Path]::GetFileName($Change.Path))))
                New-Item -ItemType Directory -Path (Split-Path -Parent $failed) -Force | Out-Null
                Move-Item -LiteralPath $Change.Path -Destination $failed -ErrorAction Stop
            }
        }
        'RemovedJunction' {
            if (-not (Test-Path -LiteralPath $Change.Path) -and (Test-Directory $Change.Other)) { New-Junction $Change.Path $Change.Other }
        }
        'Edited' {
            Copy-Item -LiteralPath $Change.Other -Destination $Change.Path -Force -ErrorAction Stop
        }
    }
}

function Save-FailureReport {
    param([object]$Transaction, [Management.Automation.ErrorRecord]$ErrorRecord, [string]$RollbackResult)
    $lines = New-Object Collections.Generic.List[string]
    $lines.Add("Helper version: $($script:HelperVersion)")
    $lines.Add("Target: $($Transaction.Target.Label)")
    $lines.Add("Root: $($Transaction.Target.Root)")
    $lines.Add("Storage: $((Get-StorageInfo $Transaction.Target.Root).Summary)")
    $lines.Add("Operation: $($Transaction.Operation)")
    $lines.Add("Failed step: $($Transaction.Step)")
    $lines.Add("Rollback: $RollbackResult")
    $lines.Add("Created UTC: $([DateTime]::UtcNow.ToString('o'))")
    $lines.Add("Error ID: $($ErrorRecord.FullyQualifiedErrorId)")
    $lines.Add("Position: $($ErrorRecord.InvocationInfo.PositionMessage)")
    $lines.Add("PowerShell stack: $($ErrorRecord.ScriptStackTrace)")
    $lines.Add('')
    $exception = $ErrorRecord.Exception
    $depth = 0
    while ($null -ne $exception) {
        $hresult = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$exception.HResult), 0)
        $lines.Add(('[{0}] {1} (0x{2:X8}): {3}' -f $depth, $exception.GetType().FullName, $hresult, $exception.Message))
        $exception = $exception.InnerException
        $depth++
    }
    $path = Join-HelperPath $Transaction.BackupRoot 'operation-error.txt'
    Write-TextFile $path (($lines.ToArray() -join "`r`n") + "`r`n")
    return $path
}

function Invoke-WithoutCtrlC {
    param([scriptblock]$Action)
    $previous = $null
    try { $previous = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch { $previous = $null }
    try { & $Action }
    finally { if ($null -ne $previous) { try { [Console]::TreatControlCAsInput = $previous } catch { } } }
}

function Invoke-HelperTransaction {
    # Runs $Body with a transaction object as its only argument. On failure every recorded change is
    # undone, operation-error.txt is written in the backup, and a short error is thrown.
    param(
        [object]$Target,
        [string]$Operation,
        [scriptblock]$Body,
        [hashtable]$Data = @{}
    )
    Assert-TargetClosed $Target
    $helperTx = [pscustomobject]@{
        Target     = $Target
        Operation  = $Operation
        BackupRoot = (New-BackupFolder $Target $Operation)
        CreatedUtc = [DateTime]::UtcNow.ToString('o')
        Step       = 'Starting'
        Changes    = (New-Object Collections.Generic.List[object])
        Data       = $Data
    }
    $helperBody = $Body
    Invoke-WithoutCtrlC {
        try {
            Save-BackupManifest $helperTx 'started'
            & $helperBody $helperTx
            Save-BackupManifest $helperTx 'completed'
        } catch {
            $helperFailure = $_
            Write-Host ''
            Write-Host "$Operation failed during: $($helperTx.Step)" -ForegroundColor Red
            Write-Host "Error: $($helperFailure.Exception.Message)" -ForegroundColor Red
            $rollback = 'Previous state restored.'
            $changes = $helperTx.Changes.ToArray()
            [Array]::Reverse($changes)
            $undoErrors = New-Object Collections.Generic.List[string]
            foreach ($change in $changes) {
                try { Undo-TxChange $helperTx $change }
                catch { $undoErrors.Add("$($change.Kind) $($change.Path): $($_.Exception.Message)") }
            }
            if ($undoErrors.Count -gt 0) { $rollback = 'Rollback incomplete: ' + ($undoErrors.ToArray() -join ' | ') }
            try { Save-BackupManifest $helperTx 'rolled-back' } catch { }
            $report = $null
            try { $report = Save-FailureReport $helperTx $helperFailure $rollback } catch { }
            if ($undoErrors.Count -gt 0) {
                Write-Host $rollback -ForegroundColor Red
                Write-Host "Do not launch the game or server. Inspect the backup: $($helperTx.BackupRoot)" -ForegroundColor Red
            } else {
                Write-Host 'Every change was undone. Nothing was left half-done.' -ForegroundColor Yellow
            }
            if ($report) { Write-Host "Technical details: $report" -ForegroundColor Yellow }
            throw "$Operation was not completed."
        }
    }
    return $helperTx
}
