# Reads the parts of a Windows minidump that matter for a crash report: the exception,
# the faulting module and the UE4SS C++ mods that were loaded or seen on the crashing stack.

function Read-MinidumpString {
    param([IO.BinaryReader]$Reader, [uint32]$Rva)
    if ($Rva -eq 0 -or ([long]$Rva + 4) -gt $Reader.BaseStream.Length) { return '' }
    $Reader.BaseStream.Position = [long]$Rva
    $length = $Reader.ReadUInt32()
    if ($length -gt 1048576 -or ([long]$Rva + 4 + $length) -gt $Reader.BaseStream.Length) { return '' }
    return [Text.Encoding]::Unicode.GetString($Reader.ReadBytes([int]$length))
}

function Get-ExceptionName {
    param([string]$Code)
    switch ($Code) {
        '0xC0000005' { return 'Access violation' }
        '0xC0000017' { return 'Out of memory' }
        '0xC000001D' { return 'Illegal instruction' }
        '0xC0000094' { return 'Integer divide by zero' }
        '0xC00000FD' { return 'Stack overflow' }
        '0xC0000409' { return 'Stack buffer overrun (fail fast)' }
        '0xE06D7363' { return 'Unhandled C++ exception' }
        default { return 'Native exception' }
    }
}

function Get-MinidumpSummary {
    param([string]$Path)
    $summary = [ordered]@{
        Path = $Path; Parsed = $false; Error = $null; ExceptionCode = $null; ExceptionName = $null; AccessOperation = $null
        AccessAddress = $null; FaultAddress = $null; FaultingModule = $null; FaultingModulePath = $null; FaultOffset = $null
        Classification = 'Unknown native crash'; LoadedUe4ssDllMods = @(); StackModules = @(); Ue4ssModsOnStack = @()
    }
    $stream = $null
    $reader = $null
    try {
        $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $reader = New-Object IO.BinaryReader($stream)
        if ($stream.Length -lt 32 -or $reader.ReadUInt32() -ne 0x504D444D) { throw 'Not a complete Windows minidump.' }
        [void]$reader.ReadUInt32()
        $streamCount = $reader.ReadUInt32()
        $directoryRva = $reader.ReadUInt32()
        if ($streamCount -gt 128 -or ([long]$directoryRva + [long]$streamCount * 12) -gt $stream.Length) { throw 'Invalid stream directory.' }
        $directories = @{}
        for ($i = 0; $i -lt $streamCount; $i++) {
            $reader.BaseStream.Position = [long]$directoryRva + $i * 12
            $type = [int]$reader.ReadUInt32(); $size = $reader.ReadUInt32(); $rva = $reader.ReadUInt32()
            if (([long]$rva + $size) -le $stream.Length) { $directories[$type] = [pscustomobject]@{ Size = $size; Rva = $rva } }
        }

        # Stream 4: module list (108 bytes per MINIDUMP_MODULE).
        $modules = New-Object Collections.Generic.List[object]
        if ($directories.ContainsKey(4)) {
            $list = $directories[4]
            $reader.BaseStream.Position = [long]$list.Rva
            $count = $reader.ReadUInt32()
            if ($count -gt 4096 -or (4 + [long]$count * 108) -gt $list.Size) { throw 'Invalid module list.' }
            for ($i = 0; $i -lt $count; $i++) {
                $entry = [long]$list.Rva + 4 + [long]$i * 108
                $reader.BaseStream.Position = $entry
                $base = $reader.ReadUInt64(); $imageSize = $reader.ReadUInt32()
                $reader.BaseStream.Position = $entry + 20
                $nameRva = $reader.ReadUInt32()
                $modulePath = Read-MinidumpString $reader $nameRva
                $package = $null
                if ($modulePath -match '(?i)\\Mods\\([^\\]+)\\dlls\\main\.dll$') { $package = $Matches[1] }
                $modules.Add([pscustomobject]@{ Base = $base; End = ($base + [uint64]$imageSize); Path = $modulePath; Name = [IO.Path]::GetFileName($modulePath); Package = $package })
            }
        }

        # Stream 6: exception record and the thread context (for the stack pointer).
        $faultAddress = [uint64]0
        $stackPointer = [uint64]0
        if ($directories.ContainsKey(6)) {
            $exception = $directories[6]
            if ($exception.Size -lt 168) { throw 'Incomplete exception stream.' }
            $reader.BaseStream.Position = [long]$exception.Rva + 8
            $code = $reader.ReadUInt32(); [void]$reader.ReadUInt32(); [void]$reader.ReadUInt64()
            $faultAddress = $reader.ReadUInt64()
            $parameterCount = $reader.ReadUInt32(); [void]$reader.ReadUInt32()
            $parameters = @(for ($i = 0; $i -lt [Math]::Min([int]$parameterCount, 15); $i++) { $reader.ReadUInt64() })
            $summary.ExceptionCode = '0x{0:X8}' -f $code
            $summary.ExceptionName = Get-ExceptionName $summary.ExceptionCode
            $summary.FaultAddress = '0x{0:X}' -f $faultAddress
            if ($summary.ExceptionCode -eq '0xC0000005' -and $parameters.Count -ge 2) {
                $summary.AccessOperation = switch ($parameters[0]) { 0 { 'Read' } 1 { 'Write' } 8 { 'Execute' } default { 'Unknown' } }
                $summary.AccessAddress = '0x{0:X}' -f $parameters[1]
            }
            $reader.BaseStream.Position = [long]$exception.Rva + 160
            $contextSize = $reader.ReadUInt32(); $contextRva = $reader.ReadUInt32()
            if ($contextSize -ge 160 -and ([long]$contextRva + $contextSize) -le $stream.Length) {
                $reader.BaseStream.Position = [long]$contextRva + 152   # CONTEXT.Rsp on x64
                $stackPointer = $reader.ReadUInt64()
            }
        }

        $sorted = @($modules | Sort-Object Base)
        $bases = [uint64[]]@($sorted | ForEach-Object { $_.Base })
        $findModule = {
            param([uint64]$Address)
            if ($bases.Count -eq 0) { return $null }
            $slot = [Array]::BinarySearch($bases, $Address)
            if ($slot -lt 0) { $slot = (-bnot $slot) - 1 }
            if ($slot -lt 0 -or $Address -ge $sorted[$slot].End) { return $null }
            return $sorted[$slot]
        }

        $faulting = & $findModule $faultAddress
        if ($faulting) {
            $summary.FaultingModule = $faulting.Name
            $summary.FaultingModulePath = $faulting.Path
            $summary.FaultOffset = '0x{0:X}' -f ($faultAddress - $faulting.Base)
            $summary.Classification =
                if ($faulting.Name -match '(?i)^(nvwgf2umx|nvoglv64|atidxx64|amdxx64|amdvlk64|igd10iumd64|igc64|d3d1[12]|dxgi|nvngx[^.]*)\.dll$') { 'Graphics driver crash' }
                elseif ($faulting.Package) { 'UE4SS C++ mod crash' }
                elseif ($faulting.Name -ieq 'UE4SS.dll' -or ($faulting.Name -ieq 'dwmapi.dll' -and $faulting.Path -notmatch '(?i)\\Windows\\System32\\')) { 'UE4SS runtime crash' }
                elseif ($faulting.Name -match '(?i)^(Palworld|PalServer)') { 'Game executable crash' }
                else { 'Native module crash' }
        }
        $summary.LoadedUe4ssDllMods = @($modules | Where-Object { $_.Package } | ForEach-Object { $_.Package } | Sort-Object -Unique)

        # Stream 5: memory list. Scan the captured stack once and count return addresses per module.
        if ($stackPointer -ne 0 -and $directories.ContainsKey(5)) {
            $memory = $directories[5]
            $reader.BaseStream.Position = [long]$memory.Rva
            $count = $reader.ReadUInt32()
            if ($count -le 100000 -and (4 + [long]$count * 16) -le $memory.Size) {
                for ($i = 0; $i -lt $count; $i++) {
                    $reader.BaseStream.Position = [long]$memory.Rva + 4 + [long]$i * 16
                    $start = $reader.ReadUInt64(); $size = $reader.ReadUInt32(); $rva = $reader.ReadUInt32()
                    if ($stackPointer -lt $start -or $stackPointer -ge ($start + $size) -or ([long]$rva + $size) -gt $stream.Length) { continue }
                    $offset = [long]($stackPointer - $start)
                    $reader.BaseStream.Position = [long]$rva + $offset
                    $bytes = $reader.ReadBytes([int][Math]::Min([long]$size - $offset, 1048576))
                    $counts = @{}
                    for ($o = 0; $o -le $bytes.Length - 8; $o += 8) {
                        $module = & $findModule ([BitConverter]::ToUInt64($bytes, $o))
                        if ($module) { $counts[$module.Path] = 1 + $(if ($counts.ContainsKey($module.Path)) { $counts[$module.Path] } else { 0 }) }
                    }
                    $summary.StackModules = @($counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 12 |
                        ForEach-Object { [pscustomobject]@{ Module = [IO.Path]::GetFileName([string]$_.Key); References = [int]$_.Value } })
                    $summary.Ue4ssModsOnStack = @($modules | Where-Object { $_.Package -and $counts.ContainsKey($_.Path) } | ForEach-Object { $_.Package } | Sort-Object -Unique)
                    break
                }
            }
        }
        $summary.Parsed = $true
    } catch {
        $summary.Error = $_.Exception.Message
    } finally {
        if ($reader) { $reader.Dispose() } elseif ($stream) { $stream.Dispose() }
    }
    return [pscustomobject]$summary
}
