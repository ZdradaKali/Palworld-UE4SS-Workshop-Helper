BeforeAll { . (Join-Path $PSScriptRoot 'TestSetup.ps1') }

Describe 'Transactions' {
    BeforeEach { $script:root = New-TestRoot; $script:target = New-FakeInstall $script:root }
    AfterEach { Remove-TestRoot $script:root }

    It 'undoes moves, new files and edits when the body fails' {
        $p = $script:target.Paths
        $moved = Join-Path $p.Root 'moved.txt'
        Set-TestFile $moved 'move me'
        $created = Join-Path $p.Root 'created.txt'
        $before = [IO.File]::ReadAllText($p.PalModSettings)
        { Invoke-HelperTransaction $script:target 'Test' {
                param($tx)
                [void](Move-TxToBackup $tx $moved 'Moved')
                New-TxFile $tx $created
                Set-PalModSettings $tx $true @('Extra')
                throw 'boom'
            } } | Should -Throw '*Test was not completed*'
        Test-Path -LiteralPath $moved | Should -BeTrue
        Test-Path -LiteralPath $created | Should -BeFalse
        [IO.File]::ReadAllText($p.PalModSettings) | Should -Be $before
        $backup = @(Get-ChildItem -LiteralPath $p.BackupsRoot -Directory)[0].FullName
        Test-Path -LiteralPath (Join-Path $backup 'operation-error.txt') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $backup 'backup-manifest.json') -Raw | ConvertFrom-Json).status | Should -Be 'rolled-back'
    }
}

Describe 'Catalog and runtime state' {
    BeforeEach { $script:root = New-TestRoot; $script:target = New-FakeInstall $script:root }
    AfterEach { Remove-TestRoot $script:root }

    It 'merges Workshop items and deployed packages, with activation from PalModSettings.ini' {
        [void](Add-FakePackage $script:target '111' 'ModA' -Deploy -Active)
        [void](Add-FakePackage $script:target '222' 'ModB' -Deploy)
        Set-TestFile (Join-Path @($script:target.Paths.WorkshopStages)[0] '333\Info.json') '{ "PackageName": "..\\evil" }'
        $catalog = Get-ModCatalog $script:target
        (Find-CatalogPackage $catalog 'ModA').IsActive | Should -BeTrue
        (Find-CatalogPackage $catalog 'ModA').WorkshopId | Should -Be '111'
        (Find-CatalogPackage $catalog 'ModB').Activation | Should -Be 'Inactive'
        @($catalog.Problems).Count | Should -Be 1
    }

    It 'reports the Workshop runtime as healthy, and a leftover dwmapi.dll as an error' {
        (Get-RuntimeState $script:target).Healthy | Should -BeTrue
        Set-TestFile (Join-Path $script:target.Paths.Win64 'dwmapi.dll')
        $state = Get-RuntimeState $script:target
        $state.Mode | Should -Be 'Workshop'
        @($state.Issues | Where-Object Id -eq 'StrayProxy').Count | Should -Be 1
        Remove-StrayProxies $script:target @($state.StrayProxies)
        (Get-RuntimeState $script:target).Healthy | Should -BeTrue
    }

    It 'flags UE4SS not ticked in the Mod Manager and fixes it' {
        Set-TestFile $script:target.Paths.PalModSettings "[PalModSettings]`r`nbGlobalEnableMod=false`r`n"
        @((Get-RuntimeState $script:target).Issues | Where-Object Id -eq 'RuntimeInactive').Count | Should -Be 1
        Enable-WorkshopRuntime $script:target
        (Get-RuntimeState $script:target).Healthy | Should -BeTrue
    }
}

Describe 'Experimental runtime on the client' {
    BeforeEach {
        $script:root = New-TestRoot
        $script:target = New-FakeInstall $script:root
        $script:p = $script:target.Paths
        [void](Add-FakePackage $script:target '111' 'ActiveMod' -Deploy -Active)
        [void](Add-FakePackage $script:target '222' 'InactiveMod' -Deploy)
        Set-TestFile (Join-Path $script:p.WorkshopMods 'InactiveMod\enabled.txt')
    }
    AfterEach { Remove-TestRoot $script:root }

    It 'installs, survives a Workshop resync with Repair, then goes back to Workshop' {
        Install-ExperimentalRuntime $script:target (New-FakeArchiveLayout $script:root)
        $state = Get-RuntimeState $script:target
        $state.Mode | Should -Be 'Experimental'
        $state.Healthy | Should -BeTrue
        $state.ModsKind | Should -Be 'Junction'
        Test-Path -LiteralPath $script:p.WorkshopDll | Should -BeFalse
        # mods.txt: user entries kept, new built-in entry added.
        $modsTxt = [IO.File]::ReadAllText((Join-Path $script:p.ExternalMods 'mods.txt'))
        $modsTxt | Should -BeLike '*MyManualMod : 0*'
        $modsTxt | Should -BeLike '*NewBuiltIn : 1*'
        Test-Path -LiteralPath (Join-Path $script:p.ExternalMods 'ActiveMod\Scripts\main.lua') | Should -BeTrue
        Test-Path -LiteralPath $script:p.ExternalLayout | Should -BeTrue

        # Activation sync: active mod gets enabled.txt, inactive mod loses it.
        $plan = @(Get-SyncPlan $script:target)
        ($plan | Where-Object Package -eq 'ActiveMod').Action | Should -Be 'Enable'
        ($plan | Where-Object Package -eq 'InactiveMod').Action | Should -Be 'Disable'
        Invoke-ActivationSync $script:target $plan
        Test-Path -LiteralPath (Join-Path $script:p.ExternalMods 'ActiveMod\enabled.txt') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:p.ExternalMods 'InactiveMod\enabled.txt') | Should -BeFalse

        # Simulate a Workshop resync: junction replaced by a folder with a new mod, DLL redeployed.
        [IO.Directory]::Delete($script:p.WorkshopMods, $false)
        Set-TestFile (Join-Path $script:p.WorkshopMods 'NewMod\Scripts\main.lua')
        Set-TestFile $script:p.WorkshopDll 'redeployed'
        $broken = Get-RuntimeState $script:target
        $broken.Healthy | Should -BeFalse
        @($broken.Issues | Where-Object Fix -eq 'Repair').Count | Should -Be 2
        Repair-ExperimentalRuntime $script:target
        (Get-RuntimeState $script:target).Healthy | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:p.ExternalMods 'NewMod\Scripts\main.lua') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:p.ExternalMods 'ActiveMod\enabled.txt') | Should -BeTrue

        Restore-WorkshopRuntime $script:target
        $restored = Get-RuntimeState $script:target
        $restored.Mode | Should -Be 'Workshop'
        $restored.ModsKind | Should -Be 'Directory'
        Test-Path -LiteralPath $script:p.ExternalRoot | Should -BeFalse
        Test-Path -LiteralPath $script:p.ExternalProxy | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:p.WorkshopMods 'NewMod\Scripts\main.lua') | Should -BeTrue
        [IO.File]::ReadAllText((Join-Path $script:p.WorkshopMods 'mods.txt')) | Should -BeLike '*MyManualMod : 0*'
    }

    It 'rolls back a failed install completely' {
        $package = New-FakeArchiveLayout $script:root
        Remove-Item -LiteralPath $package.Layout.ProxySource
        { Install-ExperimentalRuntime $script:target $package } | Should -Throw
        $state = Get-RuntimeState $script:target
        $state.Mode | Should -Be 'Workshop'
        $state.ModsKind | Should -Be 'Directory'
        Test-Path -LiteralPath $script:p.ExternalRoot | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:p.WorkshopMods 'ActiveMod\Scripts\main.lua') | Should -BeTrue
    }
}

Describe 'Experimental runtime on a dedicated server' {
    BeforeEach { $script:root = New-TestRoot; $script:target = New-FakeInstall $script:root -Kind Server }
    AfterEach { Remove-TestRoot $script:root }

    It 'copies only active server packages and disables the redeployed Workshop DLL' {
        [void](Add-FakePackage $script:target '1' 'ServerMod' -Deploy -Active -Server)
        [void](Add-FakePackage $script:target '2' 'OffMod' -Deploy -Server)
        [void](Add-FakePackage $script:target '3' 'ClientOnly' -Deploy -Active)
        Install-ExperimentalRuntime $script:target (New-FakeArchiveLayout $script:root)
        Set-TestFile $script:target.Paths.WorkshopDll 'redeployed at server start'
        $plan = @(Get-SyncPlan $script:target)
        ($plan | Where-Object Package -eq 'ServerMod').Action | Should -Be 'Copy'
        ($plan | Where-Object Package -eq 'OffMod').Action | Should -Be 'None'
        @($plan | Where-Object Package -eq 'ClientOnly').Count | Should -Be 0
        Invoke-ActivationSync $script:target $plan
        $p = $script:target.Paths
        Test-Path -LiteralPath (Join-Path $p.ExternalMods 'ServerMod\Scripts\main.lua') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $p.ExternalMods 'ServerMod\enabled.txt') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $p.ExternalMods 'OffMod') | Should -BeFalse
        Test-Path -LiteralPath $p.WorkshopDll | Should -BeFalse
    }

    It 'configures PalModSettings.ini and bAllowClientMod in one transaction' {
        Set-TestFile $script:target.Paths.WorldSettings "[/Script/Pal.PalGameWorldSettings]`r`nOptionSettings=(ServerName=`"X`",bAllowClientMod=False)`r`n"
        Set-ServerModConfiguration $script:target @('ServerMod') $true
        (Get-PalModSettings $script:target).ActiveSet.Contains('ServerMod') | Should -BeTrue
        Get-AllowClientMod $script:target | Should -Be 'True'
    }
}
