BeforeAll { . (Join-Path $PSScriptRoot 'TestSetup.ps1') }

Describe 'PalModSettings.ini' {
    It 'parses quotes, the + prefix, comments and duplicates the same way for client and server' {
        $parsed = ConvertFrom-PalModSettingsText "[PalModSettings]`r`nbGlobalEnableMod=True`r`nActiveModList=`"ModA`"`r`n+ActiveModList=ModB ; note`r`nActiveModList=moda`r`n"
        $parsed.GlobalEnabled | Should -BeTrue
        $parsed.Active | Should -Be @('ModA', 'ModB')
        $parsed.ActiveSet.Contains('MODB') | Should -BeTrue
    }

    It 'adds and removes packages without touching other lines or sections' {
        $text = "[Other]`r`nKeep=1`r`n[PalModSettings]`r`nActiveModList=A`r`nActiveModList=B`r`nWorkshopRootDir=C:\W`r`n[After]`r`nX=2`r`n"
        $updated = Update-PalModSettingsText $text $true @('C', 'A') @('B')
        $updated | Should -Be "[Other]`r`nKeep=1`r`n[PalModSettings]`r`nbGlobalEnableMod=true`r`nActiveModList=A`r`nActiveModList=C`r`nWorkshopRootDir=C:\W`r`n[After]`r`nX=2`r`n"
    }

    It 'creates the section when the file is empty' {
        Update-PalModSettingsText '' $true @('UE4SSExperimentalPW') | Should -Be "[PalModSettings]`r`nbGlobalEnableMod=true`r`nActiveModList=UE4SSExperimentalPW`r`n"
    }

    It 'keeps a false global switch when $null is passed' {
        $updated = Update-PalModSettingsText "[PalModSettings]`nbGlobalEnableMod=false`n" $null @('A') @() "`n"
        $updated | Should -Be "[PalModSettings]`nbGlobalEnableMod=false`nActiveModList=A`n"
    }
}

Describe 'PalWorldSettings.ini' {
    It 'sets bAllowClientMod without breaking a quoted server name with parentheses' {
        $name = "Chez (Ren$([char]0xE9)e)"
        $text = "[/Script/Pal.PalGameWorldSettings]`r`nOptionSettings=(ServerName=`"$name`",bAllowClientMod=False,PublicPort=8211)`r`n"
        $updated = Update-AllowClientModText $text $true
        $updated | Should -BeLike '*bAllowClientMod=True,PublicPort=8211)*'
        $updated.Contains("ServerName=`"$name`"") | Should -BeTrue
    }

    It 'appends the option when it is missing' {
        Update-AllowClientModText 'OptionSettings=(A=1)' $true | Should -Be 'OptionSettings=(A=1,bAllowClientMod=True)'
    }
}

Describe 'Text encoding' {
    BeforeEach { $script:root = New-TestRoot }
    AfterEach { Remove-TestRoot $script:root }

    It 'keeps BOM-less UTF-8 with accents byte for byte' {
        $path = Join-Path $script:root 'PalWorldSettings.ini'
        $original = "OptionSettings=(ServerName=`"Caf$([char]0xE9) $([char]0x2764)`",bAllowClientMod=False)`r`n"
        [IO.File]::WriteAllText($path, $original, (New-Object Text.UTF8Encoding($false)))
        $file = Read-TextFile $path
        Write-TextFile $path (Update-AllowClientModText $file.Text $true) $file.Encoding
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Not -Be 0xEF
        [Text.Encoding]::UTF8.GetString($bytes) | Should -Be ($original -replace 'False', 'True')
    }

    It 'keeps UTF-16 files in UTF-16' {
        $path = Join-Path $script:root 'u16.ini'
        [IO.File]::WriteAllText($path, "[PalModSettings]`r`n", (New-Object Text.UnicodeEncoding($false, $true)))
        $file = Read-TextFile $path
        Write-TextFile $path (Update-PalModSettingsText $file.Text $true @('A') @() $file.NewLine) $file.Encoding
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Be 0xFF
        (Read-TextFile $path).Text | Should -BeLike '*ActiveModList=A*'
    }
}

Describe 'mods.txt' {
    It 'keeps user entries and adds only new built-in entries before Keybinds' {
        $merged = Merge-ModsTxtText "BPModLoaderMod : 1`r`nMyMod : 0`r`nKeybinds : 1`r`n" "BPModLoaderMod : 0`r`nNewMod : 1`r`nKeybinds : 1`r`n"
        $merged.Text | Should -Be "BPModLoaderMod : 1`r`nMyMod : 0`r`nNewMod : 1`r`nKeybinds : 1`r`n"
        $merged.Added | Should -Be @('NewMod : 1')
    }

    It 'treats enabled.txt as winning over a 0 in mods.txt' {
        $root = New-TestRoot
        try {
            Set-TestFile (Join-Path $root 'mods.txt') "ModA : 0`r`nModB : 1`r`n"
            Set-TestFile (Join-Path $root 'ModA\Scripts\main.lua')
            Set-TestFile (Join-Path $root 'ModA\enabled.txt')
            Set-TestFile (Join-Path $root 'ModB\Scripts\main.lua')
            $a = Get-Ue4ssModState $root 'ModA'
            $a.Enabled | Should -BeTrue
            $a.ModsTxtOff | Should -BeTrue
            (Get-Ue4ssModState $root 'ModB').Source | Should -Be 'mods.txt'
            (Get-Ue4ssModState $root 'ModC').HasContent | Should -BeFalse
        } finally { Remove-TestRoot $root }
    }
}
