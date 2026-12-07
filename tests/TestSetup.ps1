# Shared test setup: loads every module and provides fake Palworld installations in a temp folder.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$sourceRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
foreach ($relative in (& (Join-Path $sourceRoot 'SourceFiles.ps1'))) { . (Join-Path $sourceRoot $relative) }

# Tests never prompt and never wait for a game process.
function Read-HelperInput { param([string]$Prompt) throw "Unexpected prompt in a test: $Prompt" }
function Get-RunningProcesses { param([string[]]$Names) return @() }

function New-TestRoot {
    $path = Join-Path ([IO.Path]::GetTempPath()) "PUH-Tests-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $path | Out-Null
    return $path
}

function Remove-TestRoot {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return }
    # Delete junctions first so Remove-Item never follows them.
    Get-ChildItem -LiteralPath $Path -Recurse -Force -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.LinkType -eq 'Junction' } | ForEach-Object { [IO.Directory]::Delete($_.FullName, $false) }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
}

function Set-TestFile {
    param([string]$Path, [string]$Text = '')
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}

function New-FakeInstall {
    # Client: <tmp>\steamapps\common\Palworld with the Workshop UE4SS deployed.
    # Server: <tmp>\PalServer with Mods\Workshop staging.
    param([string]$TestRoot, [ValidateSet('Client', 'Server')][string]$Kind = 'Client', [switch]$NoWorkshopRuntime)
    if ($Kind -eq 'Client') {
        $root = Join-Path $TestRoot 'steamapps\common\Palworld'
        Set-TestFile (Join-Path $root 'Palworld.exe')
        Set-TestFile (Join-Path $TestRoot "steamapps\appmanifest_1623730.acf") "`"AppState`"`n{`n`t`"buildid`"`t`t`"100`"`n`t`"LastUpdated`"`t`t`"1700000000`"`n}"
        New-Item -ItemType Directory -Path (Join-Path $TestRoot 'steamapps\workshop\content\1623730') -Force | Out-Null
    } else {
        $root = Join-Path $TestRoot 'PalServer'
        Set-TestFile (Join-Path $root 'PalServer.exe')
        New-Item -ItemType Directory -Path (Join-Path $root 'Mods\Workshop') -Force | Out-Null
    }
    New-Item -ItemType Directory -Path (Join-Path $root 'Pal\Binaries\Win64') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $root 'Mods\ManagedMods') -Force | Out-Null
    if (-not $NoWorkshopRuntime) {
        $runtime = Join-Path $root 'Mods\NativeMods\UE4SS'
        Set-TestFile (Join-Path $runtime 'UE4SS.dll') 'workshop dll'
        Set-TestFile (Join-Path $runtime 'MemberVariableLayout.ini') 'layout'
        Set-TestFile (Join-Path $runtime 'Mods\mods.txt') "BPModLoaderMod : 1`r`nMyManualMod : 0`r`nKeybinds : 1`r`n"
    }
    Set-TestFile (Join-Path $root 'Mods\PalModSettings.ini') "[PalModSettings]`r`nbGlobalEnableMod=true`r`nActiveModList=UE4SSExperimentalPW`r`n"
    return New-HelperTarget $Kind $root
}

function Add-FakePackage {
    # Stages a Workshop item and, with -Deploy, the files Palworld would deploy.
    param(
        [object]$Target, [string]$Id, [string]$Package, [string[]]$Types = @('Lua'), [switch]$Deploy, [switch]$Active,
        [string[]]$Dependencies = @(), [switch]$Server, [string]$ModsFolder
    )
    $stage = @($Target.Paths.WorkshopStages)[0]
    $folder = Join-Path $stage $Id
    $rules = @($Types | ForEach-Object {
        $targets = switch ($_) { 'Lua' { @('./Scripts') } 'PalSchema' { @('./PalSchema') } 'Paks' { @('./Paks') } default { @('./Other') } }
        [ordered]@{ Type = $_; Targets = $targets; IsServer = [bool]$Server }
    })
    $info = [ordered]@{ ModName = "$Package Mod"; PackageName = $Package; Version = '1.0'; Dependencies = $Dependencies; InstallRule = $rules }
    Set-TestFile (Join-Path $folder 'Info.json') ($info | ConvertTo-Json -Depth 6)
    if ('Lua' -in $Types) { Set-TestFile (Join-Path $folder 'Scripts\main.lua') 'print("hi")' }
    if ($Deploy) {
        Set-TestFile (Join-Path $Target.Paths.ManagedRoot "$Package\Info.json") ($info | ConvertTo-Json -Depth 6)
        if (-not $ModsFolder) { $ModsFolder = $Target.Paths.WorkshopMods }
        if ('Lua' -in $Types) { Set-TestFile (Join-Path $ModsFolder "$Package\Scripts\main.lua") 'print("hi")' }
    }
    if ($Active) {
        $text = [IO.File]::ReadAllText($Target.Paths.PalModSettings) + "ActiveModList=$Package`r`n"
        Set-TestFile $Target.Paths.PalModSettings $text
    }
    return $folder
}

function New-FakeArchiveLayout {
    # What Get-ExperimentalPackage returns, without any download.
    param([string]$TestRoot, [string]$Key = 'Palworld')
    $win64 = Join-Path $TestRoot "archive-$Key\Win64"
    Set-TestFile (Join-Path $win64 'dwmapi.dll') 'proxy'
    Set-TestFile (Join-Path $win64 'ue4ss\UE4SS.dll') "experimental $Key"
    Set-TestFile (Join-Path $win64 'ue4ss\UE4SS-settings.ini') 'default settings'
    Set-TestFile (Join-Path $win64 'ue4ss\Mods\mods.txt') "BPModLoaderMod : 1`r`nNewBuiltIn : 1`r`nKeybinds : 1`r`n"
    Set-TestFile (Join-Path $win64 'ue4ss\Mods\BPModLoaderMod\Scripts\main.lua') 'new'
    return [pscustomobject]@{
        TempRoot = $win64; Build = $script:ExperimentalBuilds[$Key]; Sha256 = 'TEST'; Size = 1; DownloadUrl = ''
        Layout = [pscustomobject]@{ Ue4ssSource = (Join-Path $win64 'ue4ss'); ProxySource = (Join-Path $win64 'dwmapi.dll') }
    }
}

function New-TestPak {
    # Minimal pak v11: an index with a full directory index and no file data.
    param([string]$Path, [string[]]$Files, [string]$Mount = '../../../')
    $writeString = {
        param([IO.BinaryWriter]$Writer, [string]$Text)
        $bytes = [Text.Encoding]::ASCII.GetBytes($Text)
        $Writer.Write([int]($bytes.Length + 1)); $Writer.Write($bytes); $Writer.Write([byte]0)
    }
    $directories = [ordered]@{}
    foreach ($file in $Files) {
        $directory = $file.Substring(0, $file.LastIndexOf('/') + 1)
        if (-not $directories.Contains($directory)) { $directories[$directory] = New-Object Collections.Generic.List[string] }
        $directories[$directory].Add($file.Substring($file.LastIndexOf('/') + 1))
    }
    $directoryStream = New-Object IO.MemoryStream
    $directoryWriter = New-Object IO.BinaryWriter($directoryStream)
    $directoryWriter.Write([int]$directories.Count)
    foreach ($key in $directories.Keys) {
        & $writeString $directoryWriter $key
        $directoryWriter.Write([int]$directories[$key].Count)
        foreach ($name in $directories[$key]) { & $writeString $directoryWriter $name; $directoryWriter.Write([int]0) }
    }
    $directoryBytes = $directoryStream.ToArray()

    $indexStream = New-Object IO.MemoryStream
    $indexWriter = New-Object IO.BinaryWriter($indexStream)
    & $writeString $indexWriter $Mount
    $indexWriter.Write([int]$Files.Count)
    $indexWriter.Write([uint64]0)
    $indexWriter.Write([uint32]0)
    $indexWriter.Write([uint32]1)
    $fixedIndexLength = [int]$indexStream.Length + 8 + 8 + 20 + 4 + 4
    $indexWriter.Write([int64]$fixedIndexLength)       # directory index right after the main index
    $indexWriter.Write([int64]$directoryBytes.Length)
    $indexWriter.Write((New-Object byte[] 20))
    $indexWriter.Write([int]0)                         # encoded entries size
    $indexWriter.Write([int]0)                         # unencoded entries
    $indexBytes = $indexStream.ToArray()

    $out = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter($out)
    $writer.Write($indexBytes)
    $writer.Write($directoryBytes)
    $writer.Write((New-Object byte[] 16)); $writer.Write([byte]0)
    $writer.Write([uint32]0x5A6F12E1); $writer.Write([int]11)
    $writer.Write([int64]0); $writer.Write([int64]$indexBytes.Length)
    $writer.Write((New-Object byte[] 20)); $writer.Write((New-Object byte[] 160))
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    [IO.File]::WriteAllBytes($Path, $out.ToArray())
}
