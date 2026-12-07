# Console input and output helpers. Every prompt goes through Read-HelperInput so tests can replace it.

function Read-HelperInput {
    param([string]$Prompt)
    # Read-Host returns $null when input is closed; StrictMode would then fail on .Trim().
    return ([string](Read-Host $Prompt)).Trim()
}

function Read-YesNo {
    param([string]$Prompt)
    while ($true) {
        $answer = Read-HelperInput "$Prompt [Y/N]"
        if ($answer -match '^(?i)y(?:es)?$') { return $true }
        if ($answer -match '^(?i)n(?:o)?$') { return $false }
        Write-Host 'Please enter Y or N.' -ForegroundColor Yellow
    }
}

function Write-Heading {
    param([string]$Text)
    Write-Host ''
    Write-Host $Text -ForegroundColor Cyan
    Write-Host ('-' * $Text.Length) -ForegroundColor DarkCyan
}

function Write-Note {
    param([string]$Text, [string]$Color = 'DarkGray')
    Write-Host $Text -ForegroundColor $Color
}

function Get-StateColor {
    param([string]$State)
    switch ($State) {
        'Good' { return 'Green' }
        'Bad' { return 'Red' }
        'Warning' { return 'Yellow' }
        default { return 'Gray' }
    }
}

function Write-StatusLine {
    param([string]$Label, [object]$Value, [ValidateSet('Good', 'Bad', 'Warning', 'Neutral')][string]$State = 'Neutral')
    Write-Host ('{0,-34}: ' -f $Label) -NoNewline
    Write-Host ([string]$Value) -ForegroundColor (Get-StateColor $State)
}

function Format-Cell {
    param([object]$Value, [int]$Width)
    $text = if ($null -eq $Value) { '' } else { [string]$Value }
    if ($text.Length -gt $Width) {
        if ($Width -le 3) { return $text.Substring(0, $Width) }
        $text = $text.Substring(0, $Width - 3) + '...'
    }
    return $text.PadRight($Width)
}

function Write-Table {
    # Columns: objects with Name, Label, Width and an optional Color scriptblock ($value -> color name).
    param([object[]]$Rows, [object[]]$Columns)
    foreach ($column in $Columns) { Write-Host ((Format-Cell $column.Label $column.Width) + ' ') -NoNewline -ForegroundColor Cyan }
    Write-Host ''
    foreach ($column in $Columns) { Write-Host (('-' * $column.Width) + ' ') -NoNewline -ForegroundColor DarkCyan }
    Write-Host ''
    foreach ($row in @($Rows)) {
        foreach ($column in $Columns) {
            $value = $row.($column.Name)
            $color = 'Gray'
            if ($column.PSObject.Properties['Color'] -and $null -ne $column.Color) { $color = & $column.Color $value }
            Write-Host ((Format-Cell $value $column.Width) + ' ') -NoNewline -ForegroundColor $color
        }
        Write-Host ''
    }
}

function Wait-ForMenu {
    Write-Host ''
    Write-Host 'Press Enter to return to the menu.' -ForegroundColor DarkGray
    [void](Read-Host)
}

function Invoke-MenuAction {
    param([scriptblock]$Action)
    Clear-Host
    try { & $Action }
    catch {
        Write-Host ''
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    }
    Wait-ForMenu
}

function Show-Menu {
    # Items: objects with Key, Text and optional Hint. Returns the chosen key.
    param([string]$Title, [object[]]$Items, [string]$Prompt = 'Choose an option')
    while ($true) {
        Clear-Host
        Write-Heading $Title
        foreach ($item in $Items) {
            if ($item.Key -eq '') { Write-Host ''; if ($item.Text) { Write-Host $item.Text -ForegroundColor Cyan }; continue }
            Write-Host "$($item.Key). $($item.Text)"
            if ($item.PSObject.Properties['Hint'] -and $item.Hint) { Write-Host "   $($item.Hint)" -ForegroundColor DarkGray }
        }
        Write-Host ''
        $choice = Read-HelperInput $Prompt
        foreach ($item in $Items) { if ($item.Key -ne '' -and $item.Key -ieq $choice) { return $item.Key } }
    }
}
