BeforeAll { . (Join-Path $PSScriptRoot 'TestSetup.ps1') }

Describe 'Pak index reader' {
    BeforeEach { $script:root = New-TestRoot }
    AfterEach { Remove-TestRoot $script:root }

    It 'lists asset paths from a v11 pak' {
        $pak = Join-Path $script:root 'test.pak'
        New-TestPak $pak @('Pal/Content/Pal/DataTable/DT_Items.uasset', 'Pal/Content/Pal/DataTable/DT_Items.uexp', 'Pal/Content/UI/Icon.uasset')
        $result = Get-PakAssetPaths $pak
        $result.Error | Should -BeNullOrEmpty
        $result.Paths | Should -Contain 'Pal/Content/Pal/DataTable/DT_Items.uasset'
        @($result.Paths).Count | Should -Be 3
    }

    It 'refuses a file that is not a pak' {
        $file = Join-Path $script:root 'bad.pak'
        Set-TestFile $file 'not a pak'
        (Get-PakAssetPaths $file).Error | Should -Not -BeNullOrEmpty
    }
}

Describe 'Suspect mod detection' {
    BeforeEach { $script:root = New-TestRoot; $script:target = New-FakeInstall $script:root }
    AfterEach { Remove-TestRoot $script:root }

    It 'finds missing and disabled dependencies' {
        [void](Add-FakePackage $script:target '1' 'Needy' -Deploy -Active -Dependencies @('Gone', 'Off'))
        [void](Add-FakePackage $script:target '2' 'Off' -Deploy)
        $check = Invoke-ModCheck $script:target
        $reasons = @($check.Findings | Where-Object { $_.Packages -contains 'Needy' } | ForEach-Object Reason)
        ($reasons -join ' ') | Should -BeLike "*'Gone', which is not installed*"
        ($reasons -join ' ') | Should -BeLike "*'Off', which is turned off*"
    }

    It 'finds two pak mods replacing the same asset' {
        $a = Add-FakePackage $script:target '1' 'PakA' -Types @('Paks') -Deploy -Active
        $b = Add-FakePackage $script:target '2' 'PakB' -Types @('Paks') -Deploy -Active
        New-TestPak (Join-Path $a 'Paks\PakA_P.pak') @('Pal/Content/Pal/DataTable/DT_Items.uasset', 'Pal/Content/A.uasset')
        New-TestPak (Join-Path $b 'Paks\PakB_P.pak') @('Pal/Content/Pal/DataTable/DT_Items.uasset', 'Pal/Content/B.uasset')
        $conflicts = @((Invoke-ModCheck $script:target).Findings | Where-Object Category -eq 'Conflict')
        $conflicts.Count | Should -Be 1
        $conflicts[0].Confidence | Should -Be 'High'
        $conflicts[0].Packages | Should -Be @('PakA', 'PakB')
        $conflicts[0].Details | Should -Contain 'Pal/Content/Pal/DataTable/DT_Items.uasset'
    }

    It 'finds the same hotkey in two Lua mods but ignores comments' {
        $a = Add-FakePackage $script:target '1' 'LuaA' -Deploy -Active
        $b = Add-FakePackage $script:target '2' 'LuaB' -Deploy -Active
        $c = Add-FakePackage $script:target '3' 'LuaC' -Deploy -Active
        Set-TestFile (Join-Path $a 'Scripts\main.lua') 'RegisterKeyBind(Key.F5, { ModifierKey.CONTROL }, function() end)'
        Set-TestFile (Join-Path $b 'Scripts\main.lua') 'RegisterKeyBind(Key.F5, {ModifierKey.CONTROL}, Toggle)'
        Set-TestFile (Join-Path $c 'Scripts\main.lua') '-- RegisterKeyBind(Key.F5, {ModifierKey.CONTROL}, Old)'
        $keys = @((Invoke-ModCheck $script:target).Findings | Where-Object { $_.Reason -like 'Same hotkey*' })
        $keys.Count | Should -Be 1
        $keys[0].Packages | Should -Be @('LuaA', 'LuaB')
        $keys[0].Reason | Should -BeLike '*CONTROL+F5*'
    }

    It 'finds two PalSchema mods changing the same value' {
        $a = Add-FakePackage $script:target '1' 'SchemaA' -Types @('PalSchema') -Deploy -Active
        $b = Add-FakePackage $script:target '2' 'SchemaB' -Types @('PalSchema') -Deploy -Active
        Set-TestFile (Join-Path $a 'PalSchema\raw\items.json') '{ "DT_ItemDataTable": { "Wood": { "Weight": 0, "Price": 5 } } }'
        Set-TestFile (Join-Path $b 'PalSchema\raw\weight.json') "// lighter`n{ `"DT_ItemDataTable`": { `"Wood`": { `"Weight`": 0.1 } } }"
        $schema = @((Invoke-ModCheck $script:target).Findings | Where-Object { $_.Reason -like '*PalSchema*' })
        $schema.Count | Should -Be 1
        $schema[0].Details | Should -Be @('raw/DT_ItemDataTable/Wood/Weight')
    }

    It 'links a log error to the mod and classifies it as a game API change' {
        [void](Add-FakePackage $script:target '1' 'BrokenMod' -Deploy -Active)
        Set-TestFile (Join-Path $script:target.Paths.WorkshopRuntime 'UE4SS.log') @"
[2026-12-07 10:00:00] Starting mods (from mods.txt load order)...
[2026-12-07 10:00:01] Starting Lua mod 'BrokenMod'
[2026-12-07 10:00:02] [Lua] [BrokenMod] Error: function /Script/Pal.PalPlayerCharacter:OldFunction was not found
"@
        $catalog = Get-ModCatalog $script:target
        $diagnosis = Invoke-Diagnosis $script:target $catalog ([DateTime]::Now.AddHours(-1))
        $diagnosis.Suspects[0].Package | Should -Be 'BrokenMod'
        $diagnosis.Suspects[0].Confidence | Should -Be 'Named directly'
        $diagnosis.Suspects[0].Breakage | Should -Contain 'Game API changed'
        $finding = @(Get-LogModFindings $diagnosis)[0]
        $finding.Confidence | Should -Be 'High'
    }

    It 'reports an unreadable minidump without failing' {
        $dump = Join-Path $script:root 'x.dmp'
        Set-TestFile $dump 'MDMP?'
        $summary = Get-MinidumpSummary $dump
        $summary.Parsed | Should -BeFalse
        $summary.Error | Should -Not -BeNullOrEmpty
    }

    It 'saves a report' {
        [void](Add-FakePackage $script:target '1' 'ModA' -Deploy -Active)
        $check = Invoke-ModCheck $script:target -IncludeLogs
        $path = Save-HelperReport $script:target $check $check.Diagnosis
        Get-Content -LiteralPath $path -Raw | Should -BeLike '*ModA Mod | ModA | Workshop 1*'
    }
}

Describe 'Build' {
    It 'produces an ASCII CMD file whose payload parses' {
        $out = Join-Path ([IO.Path]::GetTempPath()) "PUH-build-$([guid]::NewGuid().ToString('N')).cmd"
        try {
            & (Join-Path (Split-Path -Parent $PSScriptRoot) 'build\Build.ps1') -OutputPath $out
            $bytes = [IO.File]::ReadAllBytes($out)
            @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
            [Text.Encoding]::ASCII.GetString($bytes) | Should -BeLike "@echo off`r`n*Start-Helper`r`n"
        } finally { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue }
    }
}
