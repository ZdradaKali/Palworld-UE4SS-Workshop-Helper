# Text files are read as bytes so their encoding is kept on write.
# PowerShell 5.1 reads BOM-less UTF-8 as ANSI and Set-Content -Encoding UTF8 adds a BOM, which
# corrupts accented server names in PalWorldSettings.ini. Never use Get-Content/Set-Content for ini files.

function Get-TextEncoding {
    param([byte[]]$Bytes)
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [pscustomobject]@{ Encoding = (New-Object Text.UTF8Encoding($true)); Preamble = 3 }
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return [pscustomobject]@{ Encoding = (New-Object Text.UnicodeEncoding($false, $true)); Preamble = 2 }
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        return [pscustomobject]@{ Encoding = (New-Object Text.UnicodeEncoding($true, $true)); Preamble = 2 }
    }
    try {
        [void](New-Object Text.UTF8Encoding($false, $true)).GetString($Bytes)
        return [pscustomobject]@{ Encoding = (New-Object Text.UTF8Encoding($false)); Preamble = 0 }
    } catch {
        return [pscustomobject]@{ Encoding = [Text.Encoding]::Default; Preamble = 0 }
    }
}

function Read-TextFile {
    # Returns Text, Encoding and NewLine so Write-TextFile can reproduce the original file format.
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $detected = Get-TextEncoding $bytes
    $text = $detected.Encoding.GetString($bytes, $detected.Preamble, $bytes.Length - $detected.Preamble)
    $newLine = if ($text.Contains("`r`n") -or -not $text.Contains("`n")) { "`r`n" } else { "`n" }
    return [pscustomobject]@{ Text = $text; Encoding = $detected.Encoding; NewLine = $newLine }
}

function Read-TextLines {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    $text = (Read-TextFile $Path).Text
    if ($text.Length -eq 0) { return @() }
    $lines = @($text -split '\r?\n')
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines = @($lines[0..($lines.Count - 2)]) }
    return $lines
}

function Write-TextFile {
    # Writes atomically through a temporary file next to the target.
    param([string]$Path, [string]$Text, [Text.Encoding]$Encoding = (New-Object Text.UTF8Encoding($false)))
    $directory = Split-Path -Parent $Path
    if ($directory -and -not (Test-Path -LiteralPath $directory -PathType Container)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $temporary = "$Path.helper-tmp"
    [IO.File]::WriteAllText($temporary, $Text, $Encoding)
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        # File.Replace is atomic on NTFS; fall back to a plain copy where it is not supported.
        try { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        catch { [IO.File]::Copy($temporary, $Path, $true); [IO.File]::Delete($temporary) }
    } else {
        [IO.File]::Move($temporary, $Path)
    }
}

function Read-JsonFile {
    param([string]$Path)
    $text = (Read-TextFile $Path).Text
    return ($text | ConvertFrom-Json)
}

function Write-JsonFile {
    param([string]$Path, [object]$Value)
    Write-TextFile $Path ($Value | ConvertTo-Json -Depth 8)
}
