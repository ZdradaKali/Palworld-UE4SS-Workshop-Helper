# Path helpers. [IO.Path]::Combine is used instead of Join-Path because Join-Path throws
# on a drive letter that does not exist, and a typo must never abort a menu action.

function Join-HelperPath {
    param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
    $result = $Base
    foreach ($part in $Parts) { $result = [IO.Path]::Combine($result, $part) }
    return $result
}

function ConvertTo-NormalizedPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $clean = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"').TrimEnd('\', '/'))
    if ($clean -match '^[A-Za-z]:$') { $clean += '\' }
    try { return [IO.Path]::GetFullPath($clean) } catch { return $null }
}

function Test-File {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try { return Test-Path -LiteralPath $Path -PathType Leaf } catch { return $false }
}

function Test-Directory {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try { return Test-Path -LiteralPath $Path -PathType Container } catch { return $false }
}

function Get-UniquePath {
    # Returns $Path, or $Path-1, $Path-2... when it already exists.
    param([string]$Path)
    $candidate = $Path
    $suffix = 1
    while (Test-Path -LiteralPath $candidate) { $candidate = "$Path-$suffix"; $suffix++ }
    return $candidate
}

function Get-RelativePath {
    param([string]$Root, [string]$Path)
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $full = [IO.Path]::GetFullPath($Path)
    if ($full.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) { return $full.Substring($rootFull.Length) }
    return $full
}

function Get-StorageInfo {
    param([string]$Path)
    $unknown = [pscustomobject]@{ Root = ''; FileSystem = 'Unknown'; DriveType = 'Unknown'; IsNetwork = $false; Summary = 'filesystem unknown' }
    try {
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Path))
        if ([string]::IsNullOrWhiteSpace($root)) { return $unknown }
        if ($root.StartsWith('\\')) {
            return [pscustomobject]@{ Root = $root; FileSystem = 'Unknown'; DriveType = 'Network'; IsNetwork = $true; Summary = "network path $root" }
        }
        $drive = New-Object IO.DriveInfo($root)
        return [pscustomobject]@{
            Root = $drive.Name; FileSystem = $drive.DriveFormat; DriveType = [string]$drive.DriveType; IsNetwork = $false
            Summary = "drive $($drive.Name), $($drive.DriveFormat), $($drive.DriveType)"
        }
    } catch { return $unknown }
}

function Test-SafeFileName {
    # Workshop PackageName values become folder names, so they must be a single safe segment.
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -in @('.', '..') -or $Name -cne $Name.Trim() -or $Name.EndsWith('.')) { return $false }
    if ($Name.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $Name.Contains('\') -or $Name.Contains('/')) { return $false }
    if ((($Name -split '\.', 2)[0]) -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') { return $false }
    return $true
}
