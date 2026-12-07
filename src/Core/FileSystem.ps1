# File operations used inside transactions.

function Copy-DirectoryContent {
    # Copies a folder tree with robocopy. Existing files that differ are overwritten.
    param([string]$Source, [string]$Destination, [string[]]$ExcludeFiles = @())
    if (-not (Test-Directory $Source)) { return }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    $arguments = @($Source, $Destination, '/E', '/COPY:DAT', '/DCOPY:DAT', '/R:2', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP')
    if ($ExcludeFiles.Count -gt 0) { $arguments += '/XF'; $arguments += $ExcludeFiles }
    & robocopy.exe @arguments | Out-Null
    $code = $LASTEXITCODE
    if ($code -ge 8) { throw "Robocopy failed with exit code $code while copying '$Source'." }
}

function Test-IsJunction {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    return ($null -ne $item -and $item.PSObject.Properties['LinkType'] -and $item.LinkType -eq 'Junction')
}

function Get-JunctionTarget {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $target = [string]@($item.Target)[0]
    if (-not [IO.Path]::IsPathRooted($target)) { $target = [IO.Path]::Combine((Split-Path -Parent $Path), $target) }
    return [IO.Path]::GetFullPath($target).TrimEnd('\')
}

function Get-FolderKind {
    # Missing, Junction (correct target), WrongJunction, Directory or File.
    param([string]$Path, [string]$ExpectedTarget)
    if (Test-IsJunction $Path) {
        if ($ExpectedTarget -and (Get-JunctionTarget $Path) -ieq [IO.Path]::GetFullPath($ExpectedTarget).TrimEnd('\')) { return 'Junction' }
        return 'WrongJunction'
    }
    if (Test-Directory $Path) { return 'Directory' }
    if (Test-Path -LiteralPath $Path) { return 'File' }
    return 'Missing'
}

function New-Junction {
    param([string]$Path, [string]$Target)
    New-Item -ItemType Junction -Path $Path -Target $Target -ErrorAction Stop | Out-Null
    if ((Get-FolderKind $Path $Target) -ne 'Junction') { throw "The junction was created but does not point to '$Target': $Path" }
}

function Remove-Junction {
    # Deletes only the link, never the target content.
    param([string]$Path, [string]$ExpectedTarget)
    if ((Get-FolderKind $Path $ExpectedTarget) -ne 'Junction') { throw "Refusing to remove '$Path': it is not a junction to '$ExpectedTarget'." }
    [IO.Directory]::Delete($Path, $false)
    if (Test-Path -LiteralPath $Path) { throw "The junction could not be removed: $Path" }
    if (-not (Test-Directory $ExpectedTarget)) { throw 'The junction target disappeared. Stop and restore from the backup.' }
}

function Test-JunctionSupport {
    # Creates and deletes a probe junction. Returns $null when supported, otherwise the reason.
    param([string]$LinkFolder, [string]$TargetFolder)
    $storage = Get-StorageInfo $LinkFolder
    if ($storage.IsNetwork -or ($storage.FileSystem -ne 'Unknown' -and $storage.FileSystem -ine 'NTFS')) {
        return "Directory junctions need an NTFS drive. Detected: $($storage.Summary). Move Palworld to an NTFS Steam library."
    }
    $id = [guid]::NewGuid().ToString('N')
    $probeTarget = Join-HelperPath $TargetFolder ".helper-probe-target-$id"
    $probeLink = Join-HelperPath $LinkFolder ".helper-probe-link-$id"
    $failure = $null
    try {
        New-Item -ItemType Directory -Path $probeTarget -Force -ErrorAction Stop | Out-Null
        New-Junction $probeLink $probeTarget
    } catch {
        $failure = "Directory junctions cannot be created here ($($storage.Summary)): $($_.Exception.Message)"
    } finally {
        if (Test-IsJunction $probeLink) { [IO.Directory]::Delete($probeLink, $false) }
        elseif (Test-Directory $probeLink) { Remove-Item -LiteralPath $probeLink -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Directory $probeTarget) { Remove-Item -LiteralPath $probeTarget -Recurse -Force -ErrorAction SilentlyContinue }
    }
    return $failure
}

function Get-RunningProcesses {
    param([string[]]$Names)
    return @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -in $Names })
}
