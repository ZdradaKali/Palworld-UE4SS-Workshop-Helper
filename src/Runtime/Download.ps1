# Downloads and verifies a pinned Experimental UE4SS archive.

function Get-ExperimentalRelease {
    param([object]$Build)
    $api = "https://api.github.com/repos/$($Build.Owner)/$($Build.Repository)/releases/tags/$($Build.Tag)"
    $headers = @{ Accept = 'application/vnd.github+json'; 'User-Agent' = "Palworld-UE4SS-Helper/$($script:HelperVersion)" }
    $release = Invoke-RestMethod -Uri $api -Headers $headers -UseBasicParsing -TimeoutSec 30
    if ([string]$release.tag_name -ne $Build.Tag) { throw "GitHub returned an unexpected tag: $($release.tag_name)" }
    $expectedUrl = "https://github.com/$($Build.Owner)/$($Build.Repository)/releases/download/$($Build.Tag)/$($Build.AssetName)"
    $assets = @($release.assets | Where-Object { [string]$_.name -ceq $Build.AssetName -and [string]$_.browser_download_url -ceq $expectedUrl })
    if ($assets.Count -ne 1) { throw "Expected exactly one $($Build.AssetName) asset, found $($assets.Count). The release changed; nothing was downloaded." }
    return [pscustomobject]@{ Release = $release; Asset = $assets[0] }
}

function Test-ZipEntries {
    param([string]$ZipPath)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $total = [int64]0
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.Replace('\', '/')
            if ($name.StartsWith('/') -or $name -match '^[A-Za-z]:' -or '..' -in @($name.Split('/'))) { throw "Unsafe path inside the ZIP: $name" }
            $total += [int64]$entry.Length
            if ($total -gt 2GB) { throw 'The ZIP expands beyond the 2 GB safety limit.' }
        }
    } finally { $archive.Dispose() }
}

function Get-ArchiveLayout {
    # The archive must contain exactly one folder pair: <Win64>\dwmapi.dll and <Win64>\ue4ss\UE4SS.dll.
    param([string]$ExtractedRoot)
    $layouts = @(Get-ChildItem -LiteralPath $ExtractedRoot -Filter 'UE4SS.dll' -File -Recurse |
        Where-Object { $_.Directory.Name -ieq 'ue4ss' -and (Test-File (Join-HelperPath $_.Directory.Parent.FullName 'dwmapi.dll')) } |
        ForEach-Object { [pscustomobject]@{ Ue4ssSource = $_.Directory.FullName; ProxySource = (Join-HelperPath $_.Directory.Parent.FullName 'dwmapi.dll') } })
    if ($layouts.Count -ne 1) { throw "The archive does not contain exactly one dwmapi.dll + ue4ss\UE4SS.dll layout (found $($layouts.Count))." }
    return $layouts[0]
}

function Get-ExperimentalPackage {
    # Downloads into a temporary folder. The caller deletes TempRoot when done.
    param([object]$Build)
    Write-Host "Checking $($Build.DisplayName)..."
    $info = Get-ExperimentalRelease $Build
    $temp = Join-HelperPath ([IO.Path]::GetTempPath()) "Palworld-UE4SS-Helper-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $temp | Out-Null
    try {
        $zip = Join-HelperPath $temp $Build.AssetName
        Write-Host "Downloading $($Build.AssetName)..."
        $previousProgress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'   # the 5.1 progress bar slows downloads 10x or more
        try {
            Invoke-WebRequest -Uri ([string]$info.Asset.browser_download_url) -OutFile $zip -UseBasicParsing -TimeoutSec 300 `
                -Headers @{ 'User-Agent' = "Palworld-UE4SS-Helper/$($script:HelperVersion)" }
        } finally { $ProgressPreference = $previousProgress }
        $length = (Get-Item -LiteralPath $zip).Length
        if ($length -ne [int64]$info.Asset.size) { throw "Download size mismatch: expected $($info.Asset.size), got $length bytes." }
        $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToUpperInvariant()
        if ($hash -ne $Build.TrustedSha256) {
            throw "This archive changed since the helper was reviewed (SHA-256 $hash, expected $($Build.TrustedSha256)). Get an updated helper instead."
        }
        Test-ZipEntries $zip
        $extracted = Join-HelperPath $temp 'extracted'
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, $extracted)
        return [pscustomobject]@{
            TempRoot = $temp; Build = $Build; Sha256 = $hash; Size = $length
            DownloadUrl = [string]$info.Asset.browser_download_url; Layout = (Get-ArchiveLayout $extracted)
        }
    } catch {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
}
