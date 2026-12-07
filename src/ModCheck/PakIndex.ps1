# Lists the asset paths inside an Unreal .pak file (pak versions 10 and 11, used by UE 5.x / Palworld),
# by reading the footer and the full directory index. Encrypted indexes and other versions are
# reported as unreadable instead of guessed. Nothing is decompressed: only the index is read.

$script:PakMagic = [uint32]0x5A6F12E1

function Read-PakString {
    param([IO.BinaryReader]$Reader)
    $length = $Reader.ReadInt32()
    if ($length -eq 0) { return '' }
    if ($length -gt 0) {
        if ($length -gt 4096) { throw 'Invalid string in pak index.' }
        $bytes = $Reader.ReadBytes($length)
        return [Text.Encoding]::UTF8.GetString($bytes, 0, [Math]::Max(0, $length - 1))
    }
    $chars = -$length
    if ($chars -gt 4096) { throw 'Invalid string in pak index.' }
    $bytes = $Reader.ReadBytes($chars * 2)
    return [Text.Encoding]::Unicode.GetString($bytes, 0, [Math]::Max(0, ($chars - 1) * 2))
}

function Find-PakFooter {
    # Returns @{ Version; IndexOffset; IndexSize; Encrypted } or throws.
    param([IO.FileStream]$Stream, [IO.BinaryReader]$Reader)
    $tailSize = [int][Math]::Min([long]512, $Stream.Length)
    $Stream.Position = $Stream.Length - $tailSize
    $tail = $Reader.ReadBytes($tailSize)
    for ($i = $tail.Length - 24; $i -ge 1; $i--) {
        if ([BitConverter]::ToUInt32($tail, $i) -ne $script:PakMagic) { continue }
        $version = [BitConverter]::ToInt32($tail, $i + 4)
        if ($version -lt 1 -or $version -gt 20) { continue }
        return [pscustomobject]@{
            Version     = $version
            IndexOffset = [BitConverter]::ToInt64($tail, $i + 8)
            IndexSize   = [BitConverter]::ToInt64($tail, $i + 16)
            Encrypted   = ($tail[$i - 1] -ne 0)
        }
    }
    throw 'No pak footer found.'
}

function Get-PakAssetPaths {
    # Returns @{ Paths; Error }. Paths are relative game paths such as Pal/Content/Pal/DataTable/X.uasset.
    param([string]$Path)
    $stream = $null
    $reader = $null
    try {
        $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $reader = New-Object IO.BinaryReader($stream)
        $footer = Find-PakFooter $stream $reader
        if ($footer.Encrypted) { throw 'The pak index is encrypted.' }
        if ($footer.Version -lt 10) { throw "Pak version $($footer.Version) is not supported (10 or newer expected)." }
        if ($footer.IndexOffset -lt 0 -or ($footer.IndexOffset + $footer.IndexSize) -gt $stream.Length) { throw 'Invalid pak index location.' }

        $stream.Position = $footer.IndexOffset
        $mount = Read-PakString $reader
        [void]$reader.ReadInt32()            # entry count
        [void]$reader.ReadUInt64()           # path hash seed
        if ($reader.ReadUInt32() -ne 0) { [void]$reader.ReadInt64(); [void]$reader.ReadInt64(); [void]$reader.ReadBytes(20) }
        if ($reader.ReadUInt32() -eq 0) { throw 'The pak has no full directory index.' }
        $directoryOffset = $reader.ReadInt64()
        $directorySize = $reader.ReadInt64()
        if ($directoryOffset -lt 0 -or ($directoryOffset + $directorySize) -gt $stream.Length) { throw 'Invalid directory index location.' }

        $stream.Position = $directoryOffset
        $directoryCount = $reader.ReadInt32()
        if ($directoryCount -lt 0 -or $directoryCount -gt 200000) { throw 'Invalid directory count.' }
        $mount = ($mount -replace '^(\.\./)+', '').TrimStart('/')
        $paths = New-Object Collections.Generic.List[string]
        for ($d = 0; $d -lt $directoryCount; $d++) {
            $directory = (Read-PakString $reader).TrimStart('/')
            $fileCount = $reader.ReadInt32()
            if ($fileCount -lt 0 -or $fileCount -gt 1000000) { throw 'Invalid file count.' }
            for ($f = 0; $f -lt $fileCount; $f++) {
                $name = Read-PakString $reader
                [void]$reader.ReadInt32()    # encoded entry offset
                $paths.Add(($mount + $directory + $name))
            }
        }
        return [pscustomobject]@{ Paths = $paths.ToArray(); Error = $null }
    } catch {
        return [pscustomobject]@{ Paths = @(); Error = $_.Exception.Message }
    } finally {
        if ($reader) { $reader.Dispose() } elseif ($stream) { $stream.Dispose() }
    }
}
