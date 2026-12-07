# Global settings and pinned data shared by every module.

$script:HelperVersion = '3.0.0'
$script:HelperName = 'Palworld UE4SS Helper'
$script:ProjectUrl = 'https://github.com/ZdradaKali/Palworld-UE4SS-Workshop-Helper'
$script:PalworldAppId = '1623730'
$script:PalServerAppId = '2394010'

# Package name used by the Steam Workshop UE4SS item (id 3625223587).
$script:WorkshopUe4ssPackage = 'UE4SSExperimentalPW'
$script:WorkshopUe4ssItemId = '3625223587'

# Folders shipped by UE4SS itself. They are never treated as Workshop packages.
$script:BuiltInUe4ssMods = @(
    'UE4SSExperimentalPW', 'BPML_GenericFunctions', 'BPModLoaderMod', 'CheatManagerEnablerMod',
    'ConsoleCommandsMod', 'ConsoleEnablerMod', 'Keybinds', 'LineTraceMod', 'SplitScreenMod', 'shared',
    'PalSchema', 'jsbLuaProfilerMod'
)

# Experimental builds are an advanced option. Archives are pinned by SHA-256:
# a changed upstream file is refused instead of being installed silently.
$script:ExperimentalBuilds = [ordered]@{
    Palworld = [pscustomobject]@{
        Key           = 'Palworld'
        DisplayName   = 'Palworld-specific Experimental build (Okaetsu)'
        Owner         = 'Okaetsu'
        Repository    = 'RE-UE4SS'
        Tag           = 'experimental-palworld'
        AssetName     = 'UE4SS-Palworld.zip'
        TrustedSha256 = '768A45718FBB9E429AC5CC3CE4A139A1B7B468BFF31B4A136AE483D725ACA1CA'
    }
    Official = [pscustomobject]@{
        Key           = 'Official'
        DisplayName   = 'Official Experimental build (UE4SS-RE)'
        Owner         = 'UE4SS-RE'
        Repository    = 'RE-UE4SS'
        Tag           = 'experimental-latest'
        AssetName     = 'UE4SS_v3.0.1-1018-g662df915.zip'
        TrustedSha256 = '590AE4C6463DB61497123B9ED35373596C39FB27F736E2078A02B476599671BA'
    }
}

$script:ClientProcessNames = @('Palworld', 'Palworld-Win64-Shipping', 'Palworld-WinGDK-Shipping')
$script:ServerProcessNames = @('PalServer', 'PalServer-Win64-Shipping', 'PalServer-Win64-Shipping-Cmd')

# Proxy DLLs left by manual UE4SS installs. With the Workshop runtime they load a second UE4SS.
$script:StrayProxyNames = @('dwmapi.dll', 'xinput1_3.dll')
