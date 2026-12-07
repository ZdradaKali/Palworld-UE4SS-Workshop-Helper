# Builds dist\Palworld-UE4SS-Helper.cmd: the CMD launcher followed by every module from src\.
# Usage (Windows PowerShell 5.1 or PowerShell 7):  powershell -NoProfile -File build\Build.ps1
[CmdletBinding()]
param([string]$OutputPath)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$src = Join-Path $root 'src'
if (-not $OutputPath) { $OutputPath = Join-Path $root 'dist\Palworld-UE4SS-Helper.cmd' }

$marker = '### POWERSHELL ' + 'PAYLOAD ###'   # split so this script never contains the marker itself
$parts = New-Object System.Collections.Generic.List[string]
$parts.Add(([IO.File]::ReadAllText((Join-Path $src 'Launcher.cmd'))).TrimEnd())
$parts.Add($marker)
$parts.Add('# Generated file. Source: https://github.com/ZdradaKali/Palworld-UE4SS-Workshop-Helper (src folder).')
foreach ($relative in (& (Join-Path $src 'SourceFiles.ps1'))) {
    $text = [IO.File]::ReadAllText((Join-Path $src $relative))
    if ($text.Contains($marker)) { throw "$relative contains the payload marker." }
    $parts.Add("# ---- $relative ----")
    $parts.Add($text.TrimEnd())
}
$parts.Add('Start-Helper')

$content = (($parts.ToArray() -join "`n") -replace "`r`n", "`n") -replace "`n", "`r`n"
$content += "`r`n"
for ($i = 0; $i -lt $content.Length; $i++) {
    if ([int]$content[$i] -gt 127) {
        $line = ($content.Substring(0, $i) -split "`n").Count
        throw "Non-ASCII character at output line $line. The CMD file must stay ASCII."
    }
}
# Parse check: the payload must be valid PowerShell.
$payload = $content.Substring($content.LastIndexOf($marker) + $marker.Length)
$tokens = $null; $errors = $null
[void][Management.Automation.Language.Parser]::ParseInput($payload, [ref]$tokens, [ref]$errors)
if ($errors.Count -gt 0) { throw "Payload parse error: $($errors[0].Message) at line $($errors[0].Extent.StartLineNumber)" }

New-Item -ItemType Directory -Path (Split-Path -Parent $OutputPath) -Force | Out-Null
[IO.File]::WriteAllText($OutputPath, $content, (New-Object Text.ASCIIEncoding))
Write-Host "Built $OutputPath ($([Math]::Round($content.Length / 1KB)) KB)"
