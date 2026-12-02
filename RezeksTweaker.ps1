# REZEKS tweaker — личный твикер Windows
# Запуск: двойной клик по "Rezeks Tweaker.cmd" (сам попросит права администратора)
# Проверка без изменений: powershell -ExecutionPolicy Bypass -File RezeksTweaker.ps1 -Status

param([switch]$Status)

$Nick = 'REZEKS'
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- права админа
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not $Status -and -not (Test-Admin)) {
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    } catch {
        Write-Host 'Нужны права администратора — запуск отменён.' -ForegroundColor Red
        Start-Sleep 3
    }
    exit
}

try {
    Add-Type -Namespace RezeksTweaker -Name Native -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true)]
public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, int[] pvParam, uint fWinIni);
'@
} catch {}

$Build   = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber
$IsWin11 = $Build -ge 22000
$HasWT   = $IsWin11 -or [bool](Get-AppxPackage -Name 'Microsoft.WindowsTerminal*' -ErrorAction SilentlyContinue)

# ---------------------------------------------------------------- хелперы
function Get-Reg([string]$Path, [string]$Name) {
    try { (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop).$Name } catch { $null }
}

function Set-Reg([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Remove-Reg([string]$Path, [string]$Name) {
    if (Test-Path -LiteralPath $Path) { Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue }
}

# --- электропитание
$PlanHigh     = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$PlanBalanced = '381b4222-f694-41f0-9685-ff5bb260df2e'
$PlanSaver    = 'a1841308-3541-4fab-bc81-f71556f20b4a'

function Get-ActivePlan {
    $out  = (powercfg /getactivescheme) -join ' '
    $guid = if ($out -match '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}') { $Matches[0].ToLower() } else { '' }
    $name = if ($out -match '\(([^)]*)\)\s*$') { $Matches[1] } else { '?' }
    [pscustomobject]@{ Guid = $guid; Name = $name }
}

# --- заблокированные расширения контекстного меню
$BlockedKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked'

function Get-CtxHandlerClsids([string]$Pattern) {
    $found = @()
    foreach ($base in 'Directory\Background', 'Directory', 'Folder', 'Drive', 'DesktopBackground', '*') {
        $p = "Registry::HKEY_CLASSES_ROOT\$base\shellex\ContextMenuHandlers"
        if (-not (Test-Path -LiteralPath $p)) { continue }
        foreach ($k in Get-ChildItem -LiteralPath $p -ErrorAction SilentlyContinue) {
            $name  = $k.PSChildName
            $clsid = if ($name -match '^\{[0-9A-Fa-f-]{36}\}$') { $name } else { [string]$k.GetValue('') }
            if ($clsid -notmatch '^\{[0-9A-Fa-f-]{36}\}$') { continue }
            $friendly = ''
            $ck = Get-Item -LiteralPath "Registry::HKEY_CLASSES_ROOT\CLSID\$clsid" -ErrorAction SilentlyContinue
            if ($ck) { $friendly = [string]$ck.GetValue('') }
            if ("$name | $friendly" -match $Pattern) { $found += $clsid.ToUpper() }
        }
    }
    $found | Sort-Object -Unique
}

function Test-AllBlocked($List) {
    $List = @($List)
    if ($List.Count -eq 0) { return $false }
    foreach ($c in $List) { if ($null -eq (Get-Reg $BlockedKey $c)) { return $false } }
    $true
}
function Block-Clsids($List)   { foreach ($c in @($List)) { Set-Reg $BlockedKey $c '' 'String' } }
function Unblock-Clsids($List) { foreach ($c in @($List)) { Remove-Reg $BlockedKey $c } }

# --- Git в контекстном меню
$GitVerbs = 'Directory\shell\git_gui', 'Directory\shell\git_shell',
            'Directory\Background\shell\git_gui', 'Directory\Background\shell\git_shell',
            'LibraryFolder\background\shell\git_gui', 'LibraryFolder\background\shell\git_shell'

function Get-GitKeys {
    foreach ($k in $GitVerbs) {
        $p = "Registry::HKEY_CLASSES_ROOT\$k"
        if (Test-Path -LiteralPath $p) { $p }
    }
}

# --- левая панель проводника
function Test-NavHidden([string]$Clsid) {
    (Get-Reg "HKCU:\Software\Classes\CLSID\$Clsid" 'System.IsPinnedToNameSpaceTree') -eq 0
}
function Set-NavHidden([string]$Clsid, [bool]$Hide) {
    $k = "HKCU:\Software\Classes\CLSID\$Clsid"
    if ($Hide) {
        if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null; Set-Reg $k 'RezeksCreated' 1 }
        Set-Reg $k 'System.IsPinnedToNameSpaceTree' 0
    } elseif ((Get-Reg $k 'RezeksCreated') -eq 1) {
        Remove-Item -LiteralPath $k -Recurse -Force
    } elseif (Test-Path -LiteralPath $k) {
        Set-Reg $k 'System.IsPinnedToNameSpaceTree' 1
    }
}

# --- панель быстрого доступа
$QuickAccess = 'shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}'

function Get-QAItem([string]$Path) {
    $sh = New-Object -ComObject Shell.Application
    foreach ($i in $sh.Namespace($QuickAccess).Items()) { if ($i.Path -eq $Path) { return $i } }
}
function Test-QAPinned([string]$Path) {
    $i = Get-QAItem $Path
    if (-not $i) { return $false }
    $p = $i.ExtendedProperty('System.Home.IsPinned')
    if ($p -is [bool]) { $p } else { $true }
}

# ---------------------------------------------------------------- список твиков
$Pages = [ordered]@{
    System   = New-Object System.Collections.ArrayList
    Explorer = New-Object System.Collections.ArrayList
}

function Add-Tweak {
    param([string]$Page, [string]$Name, $Desc, [scriptblock]$Test, [scriptblock]$On, [scriptblock]$Off,
          [scriptblock]$Available = { $true }, $Arg = $null)
    [void]$Pages[$Page].Add([pscustomobject]@{
        Name = $Name; Desc = $Desc; Test = $Test; On = $On; Off = $Off; Available = $Available; Arg = $Arg
    })
}

# ===== System
Add-Tweak -Page System -Name 'Power Plan: High Performance' `
    -Desc { 'максимум производительности, сейчас: ' + (Get-ActivePlan).Name } `
    -Test { (Get-ActivePlan).Guid -notin @($PlanBalanced, $PlanSaver) } `
    -On {
        if (-not (((powercfg /list) -join ' ') -match $PlanHigh)) { powercfg -duplicatescheme $PlanHigh $PlanHigh | Out-Null }
        powercfg /setactive $PlanHigh | Out-Null
    } `
    -Off { powercfg /setactive $PlanBalanced | Out-Null }

Add-Tweak -Page System -Name 'Background UWP Apps: Disabled' -Desc 'фоновые приложения Windows не работают' `
    -Test { (Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled') -eq 1 } `
    -On {
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BackgroundAppGlobalToggle' 0
    } `
    -Off {
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 0
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BackgroundAppGlobalToggle' 1
    }

Add-Tweak -Page System -Name 'Delivery Optimization: Disabled' -Desc 'ПК не раздаёт обновления чужим компьютерам' `
    -Test { (Get-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode') -eq 0 } `
    -On {
        Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0
        Restart-Service DoSvc -Force -ErrorAction SilentlyContinue
    } `
    -Off {
        Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode'
        Restart-Service DoSvc -Force -ErrorAction SilentlyContinue
    }

$CdmValues = 'SubscribedContent-338387Enabled', 'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled',
             'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled', 'SystemPaneSuggestionsEnabled',
             'SilentInstalledAppsEnabled', 'SoftLandingEnabled'
Add-Tweak -Page System -Name 'Telemetry & Ads: Disabled' -Desc 'телеметрия, рекламный ID, советы и реклама в системе' `
    -Test {
        ((Get-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry') -eq 0) -and
        ((Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled') -eq 0)
    } `
    -On {
        Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowSyncProviderNotifications' 0
        foreach ($v in $CdmValues) { Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' $v 0 }
        Stop-Service DiagTrack -Force -ErrorAction SilentlyContinue
        Set-Service DiagTrack -StartupType Disabled -ErrorAction SilentlyContinue
    } `
    -Off {
        Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry'
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 1
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 1
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowSyncProviderNotifications' 1
        foreach ($v in $CdmValues) { Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' $v 1 }
        Set-Service DiagTrack -StartupType Automatic -ErrorAction SilentlyContinue
        Start-Service DiagTrack -ErrorAction SilentlyContinue
    }

Add-Tweak -Page System -Name 'Menu Show Delay: 400ms -> 20ms' -Desc 'меню по правой кнопке открывается мгновенно' `
    -Test { $v = Get-Reg 'HKCU:\Control Panel\Desktop' 'MenuShowDelay'; ($null -ne $v) -and ([int]$v -le 20) } `
    -On  { Set-Reg 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '20' 'String';  [void][RezeksTweaker.Native]::SystemParametersInfo(0x006B, 20, $null, 3) } `
    -Off { Set-Reg 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '400' 'String'; [void][RezeksTweaker.Native]::SystemParametersInfo(0x006B, 400, $null, 3) }

Add-Tweak -Page System -Name 'Wallpaper Compression: Disabled' -Desc 'обои без сжатия качества (было 85%), поставь обои заново' `
    -Test { (Get-Reg 'HKCU:\Control Panel\Desktop' 'JPEGImportQuality') -eq 100 } `
    -On  { Set-Reg 'HKCU:\Control Panel\Desktop' 'JPEGImportQuality' 100 } `
    -Off { Remove-Reg 'HKCU:\Control Panel\Desktop' 'JPEGImportQuality' }

Add-Tweak -Page System -Name 'Mouse Acceleration: Disabled' -Desc '«повышенная точность указателя» выкл, мышь 1:1 для игр' `
    -Test { (Get-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed') -eq '0' } `
    -On {
        Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' 'String'
        Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' 'String'
        Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' 'String'
        [void][RezeksTweaker.Native]::SystemParametersInfo(0x0004, 0, [int[]](0, 0, 0), 3)
    } `
    -Off {
        Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '1' 'String'
        Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '6' 'String'
        Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '10' 'String'
        [void][RezeksTweaker.Native]::SystemParametersInfo(0x0004, 0, [int[]](6, 10, 1), 3)
    }

Add-Tweak -Page System -Name 'Game DVR: Disabled' -Desc 'фоновая запись Xbox Game Bar не жрёт FPS' `
    -Test { (Get-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled') -eq 0 } `
    -On {
        Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
    } `
    -Off {
        Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 1
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 1
    }

# ===== Explorer
Add-Tweak -Page Explorer -Name 'Context Menu: Git' -Desc 'убирает Open Git GUI here и Open Git Bash here' `
    -Available { @(Get-GitKeys).Count -gt 0 } `
    -Test { foreach ($k in Get-GitKeys) { if ($null -eq (Get-Reg $k 'LegacyDisable')) { return $false } }; $true } `
    -On  { foreach ($k in Get-GitKeys) { Set-Reg $k 'LegacyDisable' '' 'String' } } `
    -Off { foreach ($k in Get-GitKeys) { Remove-Reg $k 'LegacyDisable' } }

foreach ($gpu in @(
    @{ Name = 'Context Menu: AMD';    Desc = 'убирает AMD Radeon Software, AMD Link и Adrenalin'; Pattern = '^ACE \||AMD|Radeon|Adrenalin' },
    @{ Name = 'Context Menu: NVIDIA'; Desc = 'убирает NVIDIA Control Panel и NVIDIA App (открываются из Пуска)'; Pattern = '^Nv|NVIDIA' }
)) {
    Add-Tweak -Page Explorer -Name $gpu.Name -Desc $gpu.Desc -Arg $gpu.Pattern `
        -Available { param($a) @(Get-CtxHandlerClsids $a).Count -gt 0 } `
        -Test { param($a) Test-AllBlocked (Get-CtxHandlerClsids $a) } `
        -On  { param($a) Block-Clsids (Get-CtxHandlerClsids $a) } `
        -Off { param($a) Unblock-Clsids (Get-CtxHandlerClsids $a) }
}

Add-Tweak -Page Explorer -Name 'Context Menu: Open in Terminal' -Desc 'меню становится короче, терминал открывается и через Win+X' `
    -Arg @('{9F156763-7844-4DC4-B2B1-901F640F5155}', '{02DB545A-3E20-46DE-83A5-1329B1E88B6B}') `
    -Available { $HasWT } `
    -Test { param($a) Test-AllBlocked $a } `
    -On  { param($a) Block-Clsids $a } `
    -Off { param($a) Unblock-Clsids $a }

Add-Tweak -Page Explorer -Name 'Quick Access History: Disabled' -Desc 'проводник не подкидывает частые папки и недавние файлы' `
    -Test {
        ((Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer' 'ShowRecent') -eq 0) -and
        ((Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer' 'ShowFrequent') -eq 0)
    } `
    -On {
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer' 'ShowRecent' 0
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer' 'ShowFrequent' 0
    } `
    -Off {
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer' 'ShowRecent' 1
        Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer' 'ShowFrequent' 1
    }

Add-Tweak -Page Explorer -Name 'File Extensions: Shown' -Desc 'видно .exe, .txt, .png у всех файлов' `
    -Test { (Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt') -eq 0 } `
    -On  { Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' 0 } `
    -Off { Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' 1 }

foreach ($nav in @(
    @{ Name = 'Sidebar: Home';     Desc = 'убирает «Главную» из левой панели';  Clsid = '{f874310e-b6b7-47dc-bc84-b9e6b38f5903}'; Win11 = $true },
    @{ Name = 'Sidebar: Gallery';  Desc = 'убирает «Галерею» из левой панели';  Clsid = '{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}'; Win11 = $true },
    @{ Name = 'Sidebar: Network';  Desc = 'убирает «Сеть» из левой панели';     Clsid = '{F02C1A0D-BE21-4350-88B0-7367FC96EF3C}'; Win11 = $false },
    @{ Name = 'Sidebar: OneDrive'; Desc = 'убирает OneDrive из левой панели';   Clsid = '{018D5C66-4533-4307-9B53-224DE2ED1FE6}'; Win11 = $false }
)) {
    Add-Tweak -Page Explorer -Name $nav.Name -Desc $nav.Desc -Arg $nav `
        -Available { param($a) ((-not $a.Win11) -or $IsWin11) -and (Test-Path -LiteralPath "Registry::HKEY_CLASSES_ROOT\CLSID\$($a.Clsid)") } `
        -Test { param($a) Test-NavHidden $a.Clsid } `
        -On  { param($a) Set-NavHidden $a.Clsid $true } `
        -Off { param($a) Set-NavHidden $a.Clsid $false }
}

Add-Tweak -Page Explorer -Name 'This PC: 3D Objects' -Desc 'убирает пустую папку «Объёмные объекты» из «Этот компьютер»' `
    -Arg @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}',
           'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}') `
    -Available { -not $IsWin11 } `
    -Test { param($a) foreach ($k in $a) { if (Test-Path -LiteralPath $k) { return $false } }; $true } `
    -On  { param($a) foreach ($k in $a) { if (Test-Path -LiteralPath $k) { Remove-Item -LiteralPath $k -Recurse -Force } } } `
    -Off { param($a) foreach ($k in $a) { if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null } } }

foreach ($f in @(
    @{ Name = 'Unpin: Documents'; Folder = 'MyDocuments' },
    @{ Name = 'Unpin: Pictures';  Folder = 'MyPictures' },
    @{ Name = 'Unpin: Music';     Folder = 'MyMusic' },
    @{ Name = 'Unpin: Videos';    Folder = 'MyVideos' }
)) {
    Add-Tweak -Page Explorer -Name $f.Name -Desc 'убирает папку из закреплённых в левой панели' `
        -Arg ([Environment]::GetFolderPath($f.Folder)) `
        -Available { param($a) $a -and (Test-Path -LiteralPath $a) } `
        -Test { param($a) -not (Test-QAPinned $a) } `
        -On  { param($a) $i = Get-QAItem $a; if ($i) { $i.InvokeVerb('unpinfromhome') } } `
        -Off { param($a) (New-Object -ComObject Shell.Application).Namespace($a).Self.InvokeVerb('pintohome') }
}

# ---------------------------------------------------------------- логика
function Get-TweakState($t) {
    try { if (-not (& $t.Available $t.Arg)) { return 'na' } } catch { return 'na' }
    try { if (& $t.Test $t.Arg) { 'on' } else { 'off' } } catch { 'off' }
}

function Get-Visible([string]$Page) {
    foreach ($t in $Pages[$Page]) {
        $s = Get-TweakState $t
        if ($s -ne 'na') { [pscustomobject]@{ T = $t; State = $s } }
    }
}

function Invoke-Tweak($t, [bool]$Enable) {
    try {
        if ($Enable) { & $t.On $t.Arg | Out-Null } else { & $t.Off $t.Arg | Out-Null }
        $true
    } catch {
        $script:Msg = "Ошибка в «$($t.Name)»: $($_.Exception.Message)"
        $script:MsgColor = 'Red'
        $false
    }
}

function Restart-Explorer {
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 500
        if (Get-Process explorer -ErrorAction SilentlyContinue) { return }
    }
    Start-Process explorer.exe
}

# ---------------------------------------------------------------- отрисовка
$Font = @{
    'R' = '####.', '#...#', '####.', '#..#.', '#...#'
    'E' = '#####', '#....', '####.', '#....', '#####'
    'Z' = '#####', '...#.', '..#..', '.#...', '#####'
    'K' = '#...#', '#..#.', '###..', '#..#.', '#...#'
    'S' = '.####', '#....', '.###.', '....#', '####.'
}

function Get-LogoLines {
    for ($row = 0; $row -lt 5; $row++) {
        ($Nick.ToCharArray() | ForEach-Object {
            $g = $Font["$_"]
            if ($g) { $g[$row] -replace '#', '██' -replace '\.', '  ' } else { '          ' }
        }) -join '  '
    }
}

function Write-Badge([string]$State) {
    switch ($State) {
        'on'  { Write-Host ' ВКЛ  ' -BackgroundColor DarkGreen -ForegroundColor White -NoNewline }
        'off' { Write-Host ' ВЫКЛ ' -BackgroundColor DarkRed   -ForegroundColor White -NoNewline }
    }
}

function Show-Screen([string]$Page, $List) {
    Clear-Host
    Write-Host ''
    $sub = @(
        @{ T = $(if ($Page -eq 'System') { 'system tweaker' } else { 'explorer tweaker' }); C = 'Gray' },
        @{ T = 'Личный сетап Windows 2026'; C = 'DarkGray' }
    )
    $lines = @(Get-LogoLines)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        Write-Host ('  ' + $lines[$i]) -ForegroundColor Cyan -NoNewline
        if ($i -lt $sub.Count) { Write-Host ('   ' + $sub[$i].T) -ForegroundColor $sub[$i].C } else { Write-Host '' }
    }
    Write-Host ''
    Write-Host '  ' -NoNewline; Write-Badge 'off'; Write-Host ' = как в Windows по умолчанию    ' -ForegroundColor Gray -NoNewline
    Write-Badge 'on'; Write-Host ' = твик применён' -ForegroundColor Gray
    Write-Host ''

    $n = 0
    foreach ($item in $List) {
        $n++
        $num = if ($List.Count -ge 10) { '[{0,2}]' -f $n } else { "[$n]" }
        Write-Host "  $num " -ForegroundColor White -NoNewline
        Write-Badge $item.State
        $color = if ($item.State -eq 'on') { 'Green' } else { 'Red' }
        Write-Host ('  ' + $item.T.Name) -ForegroundColor $color
        $desc = $item.T.Desc
        if ($desc -is [scriptblock]) { try { $desc = & $desc } catch { $desc = '' } }
        Write-Host ((' ' * ($num.Length + 11)) + $desc) -ForegroundColor DarkGray
    }

    Write-Host ''
    Write-Host '  [A] ' -ForegroundColor White -NoNewline; Write-Host 'Включить все твики' -ForegroundColor Cyan
    Write-Host '  [D] ' -ForegroundColor White -NoNewline; Write-Host 'Вернуть всё как в Windows по умолчанию' -ForegroundColor Gray
    if ($Page -eq 'System') {
        Write-Host '  [E] ' -ForegroundColor White -NoNewline; Write-Host 'Explorer tweaker  →' -ForegroundColor Yellow
    } else {
        Write-Host '  [S] ' -ForegroundColor White -NoNewline; Write-Host '←  System tweaker' -ForegroundColor Yellow
        Write-Host '  [R] ' -ForegroundColor White -NoNewline; Write-Host 'Перезапустить проводник' -ForegroundColor Gray
    }
    Write-Host '  [Q] ' -ForegroundColor White -NoNewline; Write-Host 'Выход' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  Номер твика переключает его туда-обратно.' -ForegroundColor DarkGray
    if ($script:Msg) { Write-Host ''; Write-Host "  $script:Msg" -ForegroundColor $script:MsgColor }
    Write-Host ''
}

# ---------------------------------------------------------------- режим проверки
if ($Status) {
    foreach ($page in $Pages.Keys) {
        Write-Host "== $page" -ForegroundColor Cyan
        foreach ($t in $Pages[$page]) { '{0,-4} {1}' -f (Get-TweakState $t), $t.Name }
    }
    exit
}

# ---------------------------------------------------------------- главный цикл
$Host.UI.RawUI.WindowTitle = "$Nick tweaker"
try {
    $raw = $Host.UI.RawUI
    $buf = $raw.BufferSize
    if ($buf.Width -lt 112) { $buf.Width = 112; $raw.BufferSize = $buf }
    $win = $raw.WindowSize
    $win.Width  = [Math]::Min(112, $raw.MaxPhysicalWindowSize.Width)
    $win.Height = [Math]::Min(52, $raw.MaxPhysicalWindowSize.Height)
    $raw.WindowSize = $win
} catch {}

$Page = 'System'
$script:Msg = ''
$script:MsgColor = 'Yellow'

while ($true) {
    $list = @(Get-Visible $Page)
    Show-Screen $Page $list
    $choice = ([string](Read-Host '  Выбор')).Trim().ToUpper()
    $script:Msg = ''
    $script:MsgColor = 'Yellow'
    $hint = if ($Page -eq 'Explorer') { ' Нажми [R], чтобы перезапустить проводник.' } else { '' }

    if ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $list.Count) {
        $item = $list[[int]$choice - 1]
        $enable = $item.State -ne 'on'
        if (Invoke-Tweak $item.T $enable) {
            $script:Msg = "$($item.T.Name) → $(if ($enable) { 'ВКЛ' } else { 'ВЫКЛ' }).$hint"
        }
    }
    elseif ($choice -eq 'A') {
        $ok = 0
        foreach ($item in $list | Where-Object State -eq 'off') { if (Invoke-Tweak $item.T $true) { $ok++ } }
        if ($script:MsgColor -ne 'Red') { $script:Msg = "Включено твиков: $ok.$hint" }
    }
    elseif ($choice -eq 'D') {
        $confirm = ([string](Read-Host '  Вернуть все твики этой страницы по умолчанию? (y/n)')).Trim().ToLower()
        if ($confirm -in 'y', 'д', 'yes', 'да') {
            $ok = 0
            foreach ($item in $list | Where-Object State -eq 'on') { if (Invoke-Tweak $item.T $false) { $ok++ } }
            if ($script:MsgColor -ne 'Red') { $script:Msg = "Возвращено по умолчанию: $ok.$hint" }
        }
    }
    elseif ($choice -eq 'E') { $Page = 'Explorer' }
    elseif ($choice -eq 'S') { $Page = 'System' }
    elseif ($choice -eq 'R' -and $Page -eq 'Explorer') { Restart-Explorer; $script:Msg = 'Проводник перезапущен.' }
    elseif ($choice -eq 'Q') { break }
    elseif ($choice) { $script:Msg = 'Нет такого пункта.'; $script:MsgColor = 'DarkYellow' }
}
