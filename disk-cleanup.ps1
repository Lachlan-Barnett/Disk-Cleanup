<#
  Disk cleanup: finds files you probably don't need and asks before deleting each one.

  Usage (from an ADMIN PowerShell for the full scan):
    powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\Downloads\Disk-Cleanup\disk-cleanup.ps1"
    ... -ReportOnly          just list what it finds, delete nothing
    ... -MinMB 100           ignore anything smaller than 100 MB (default 50)

  What it looks for:
    - Caches and temp files (Windows, NVIDIA, browsers, Discord, Spotify, npm, pip, old installers)
    - Downloads: disk images, old installers, archives you already extracted, big files untouched for months
    - Abandoned Steam downloads, the Recycle Bin, the hibernation file
    - Services pointing at programs that no longer exist
    - Programs on the "unwanted" list below

  Safety:
    - Nothing is deleted without a "y".
    - Files from Downloads go to the Recycle Bin (you're offered to empty it at the end).
    - Cache folders are emptied, not removed. Files in use are skipped.
    - If an app owning a cache is open, it asks before closing it.
#>
param(
    [switch]$ReportOnly,
    [double]$MinMB = 50,
    [int]$InstallerAgeDays = 30,
    [int]$ArchiveAgeDays = 90,
    [int]$BigFileAgeDays = 180,
    [double]$BigFileMB = 500,
    [string]$UserProfile = $env:USERPROFILE
)

# Programs to offer for uninstall (matched against name or publisher). Edit as you like.
$UnwantedApps = @('^Nero ', 'Nero AG', 'Eternity Backup', '^Java 8', 'Dropbox Redeem Launcher', 'AiPPT', '^Bonjour$')

$ErrorActionPreference = 'SilentlyContinue'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$L = Join-Path $UserProfile 'AppData\Local'
$R = Join-Path $UserProfile 'AppData\Roaming'
$findings = New-Object System.Collections.ArrayList

# ---------- helpers ----------
function Get-Bytes([string[]]$paths) {
    $sum = 0
    foreach ($p in $paths) {
        if (Test-Path -LiteralPath $p -PathType Leaf) { $sum += (Get-Item -LiteralPath $p -Force).Length }
        elseif (Test-Path -LiteralPath $p) { $sum += (Get-ChildItem -LiteralPath $p -Recurse -Force -File | Measure-Object Length -Sum).Sum }
    }
    [double]$sum
}
function Format-Size([double]$b) {
    if ($b -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) } elseif ($b -ge 1MB) { '{0:N0} MB' -f ($b / 1MB) } elseif ($b -gt 0) { '<1 MB' } else { '-' }
}
function Add-Finding($category, $name, $kind, $bytes, $note, [string[]]$paths = @(), $proc = $null, $admin = $false, $extra = $null) {
    [void]$findings.Add([pscustomobject]@{
        Category = $category; Name = $name; Kind = $kind; Bytes = $bytes; Note = $note
        Paths = $paths; Proc = $proc; Admin = $admin; Extra = $extra
    })
}
function Resolve-Paths([string[]]$patterns) {
    foreach ($p in $patterns) { Get-Item -Path $p -Force | Where-Object PSIsContainer | ForEach-Object FullName }
}
function Clear-Folder([string]$p) {
    Get-ChildItem -LiteralPath $p -Force | Remove-Item -Recurse -Force
}
function Free-Bytes { (Get-PSDrive -PSProvider FileSystem | Where-Object Used | Measure-Object Free -Sum).Sum }

Write-Host "Scanning... (this can take a minute)" -ForegroundColor Cyan

# ---------- 1. caches and temp files ----------
$caches = @(
    @{ N = 'Your temp files';                P = @("$L\Temp") }
    @{ N = 'Windows temp files';             P = @('C:\Windows\Temp'); A = $true }
    @{ N = 'Crash dumps';                    P = @("$L\CrashDumps") }
    @{ N = 'Windows error reports';          P = @('C:\ProgramData\Microsoft\Windows\WER\ReportArchive', 'C:\ProgramData\Microsoft\Windows\WER\ReportQueue'); A = $true }
    @{ N = 'NVIDIA shader cache';            P = @("$L\NVIDIA\DXCache", "$L\NVIDIA\GLCache", "$UserProfile\AppData\LocalLow\NVIDIA\PerDriverVersion\DXCache"); T = 'Games rebuild it; first launch of each game may stutter. Close games first.' }
    @{ N = 'DirectX shader cache';           P = @("$L\D3DSCache") }
    @{ N = 'NVIDIA driver installer cache';  P = @('C:\ProgramData\NVIDIA Corporation\Downloader'); A = $true }
    @{ N = 'AMD driver installer leftovers'; P = @('C:\AMD'); A = $true; T = 'Extracted copies of old AMD driver installers.' }
    @{ N = 'Old installer leftovers (SquirrelTemp)'; P = @("$L\SquirrelTemp") }
    @{ N = 'Chrome cache';                   P = @("$L\Google\Chrome\User Data\*\Cache", "$L\Google\Chrome\User Data\*\Code Cache"); Pr = 'chrome' }
    @{ N = 'Edge cache';                     P = @("$L\Microsoft\Edge\User Data\*\Cache", "$L\Microsoft\Edge\User Data\*\Code Cache"); Pr = 'msedge' }
    @{ N = 'Opera GX cache';                 P = @("$L\Opera Software\Opera GX Stable\Cache", "$L\Opera Software\Opera GX Stable\*\Cache", "$R\Opera Software\Opera GX Stable\Code Cache"); Pr = 'opera' }
    @{ N = 'Opera cache';                    P = @("$L\Opera Software\Opera Stable\Cache", "$R\Opera Software\Opera Stable\Code Cache"); Pr = 'opera' }
    @{ N = 'Discord cache';                  P = @("$R\discord\Cache", "$R\discord\Code Cache"); Pr = 'Discord' }
    @{ N = 'Spotify cache';                  P = @("$L\Spotify\Storage", "$L\Spotify\Data"); Pr = 'Spotify'; T = 'Songs re-download when played. Songs saved for offline may need re-downloading.' }
    @{ N = 'npm cache';                      P = @("$L\npm-cache") }
    @{ N = 'pip cache';                      P = @("$L\pip\Cache") }
)
foreach ($c in $caches) {
    $paths = @(Resolve-Paths $c.P)
    if (-not $paths) { continue }
    $b = Get-Bytes $paths
    if ($b -ge $MinMB * 1MB) { Add-Finding 'Cache' $c.N 'clear' $b $c.T $paths $c.Pr ([bool]$c.A) }
}

# ---------- 2. Downloads ----------
$dl = Join-Path $UserProfile 'Downloads'
$now = Get-Date
$dlFiles = Get-ChildItem -LiteralPath $dl -Recurse -File -Force | Where-Object { $_.FullName -notmatch '\\\.git\\' -and $_.Length -ge $MinMB * 1MB }
foreach ($f in $dlFiles) {
    $age = ($now - $f.LastWriteTime).Days
    $ext = $f.Extension.ToLower()
    $why = $null
    if ($ext -in '.iso', '.img') { $why = "Disk image, $age days old" }
    elseif ($ext -in '.exe', '.msi', '.msix') { if ($age -ge $InstallerAgeDays) { $why = "Installer, $age days old" } }
    elseif ($ext -in '.zip', '.rar', '.7z', '.gz', '.tgz', '.tar') {
        $base = $f.BaseName -replace '\.tar$', ''
        $extracted = Join-Path $f.DirectoryName $base
        if (Test-Path -LiteralPath $extracted -PathType Container) { $why = "Archive already extracted to '$base'" }
        elseif ($age -ge $ArchiveAgeDays) { $why = "Archive, $age days old" }
    }
    if (-not $why -and $f.Length -ge $BigFileMB * 1MB -and $age -ge $BigFileAgeDays) { $why = "Big file not changed in $age days" }
    if ($why) { Add-Finding 'Downloads' $f.FullName.Substring($dl.Length + 1) 'recycle' $f.Length $why @($f.FullName) }
}

# ---------- 3. Steam leftovers ----------
$libs = New-Object System.Collections.ArrayList
foreach ($vdf in 'C:\Steam\steamapps\libraryfolders.vdf', 'C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf') {
    if (Test-Path $vdf) {
        [void]$libs.Add((Split-Path (Split-Path $vdf)))
        Select-String -LiteralPath $vdf -Pattern '"path"\s+"(.+?)"' | ForEach-Object { [void]$libs.Add(($_.Matches[0].Groups[1].Value -replace '\\\\', '\')) }
    }
}
foreach ($lib in ($libs | Sort-Object -Unique)) {
    $sa = Join-Path $lib 'steamapps'
    Get-ChildItem -LiteralPath (Join-Path $sa 'downloading') -Directory | ForEach-Object {
        if (-not (Test-Path (Join-Path $sa "appmanifest_$($_.Name).acf"))) {
            $b = Get-Bytes @($_.FullName)
            if ($b -ge $MinMB * 1MB) { Add-Finding 'Steam' "Abandoned download (app $($_.Name)) in $lib" 'remove' $b 'Game is no longer installed; this download will never finish.' @($_.FullName) 'steam' }
        }
    }
    $tmp = Join-Path $sa 'temp'
    if (Test-Path $tmp) { $b = Get-Bytes @($tmp); if ($b -ge $MinMB * 1MB) { Add-Finding 'Steam' "Steam temp files in $lib" 'clear' $b $null @($tmp) 'steam' } }
}

# ---------- 4. Recycle Bin ----------
$shell = New-Object -ComObject Shell.Application
$rbItems = @($shell.Namespace(10).Items())
if ($rbItems.Count -gt 0) {
    $b = ($rbItems | Measure-Object -Property Size -Sum).Sum
    Add-Finding 'System' "Recycle Bin ($($rbItems.Count) items)" 'recyclebin' $b 'Permanently deletes what is already in the bin.'
}

# ---------- 5. Hibernation file ----------
$hib = Get-ChildItem 'C:\' -Force -File -Filter 'hiberfil.sys'   # Get-Item is denied on this file without admin
if ($hib) {
    $fast = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power').HiberbootEnabled
    $note = if ($fast -eq 1) { 'Also turns off Fast Startup. Sleep still works. Undo: powercfg /h on' } else { 'Removes the Hibernate option. Sleep still works. Undo: powercfg /h on' }
    Add-Finding 'System' 'Hibernation file (C:\hiberfil.sys)' 'hibernate' $hib.Length $note @() $null $true
}

# ---------- 6. Broken services ----------
foreach ($s in Get-CimInstance Win32_Service) {
    $pn = [Environment]::ExpandEnvironmentVariables([string]$s.PathName)
    if (-not $pn) { continue }
    if ($pn.StartsWith('"')) { $exe = $pn.Substring(1, $pn.IndexOf('"', 1) - 1) }
    elseif ($pn -match '^(.+?\.exe)') { $exe = $Matches[1] }
    else { continue }
    if ($exe -match '\\Windows\\' -or $exe -match '^\\SystemRoot') { continue }
    if (-not (Test-Path -LiteralPath $exe)) {
        Add-Finding 'Leftover' "Service '$($s.Name)' ($($s.DisplayName))" 'service' 0 "Its program is gone: $exe" @() $null $true $s.Name
    }
}

# ---------- 7. Unwanted programs ----------
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
$apps = Get-ItemProperty $keys | Where-Object { $_.UninstallString -and $_.DisplayName } | Where-Object {
    $a = $_; ($UnwantedApps | Where-Object { $a.DisplayName -match $_ -or $a.Publisher -match $_ }).Count -gt 0
} | Sort-Object DisplayName -Unique
foreach ($a in $apps) {
    $b = if ($a.EstimatedSize) { [double]$a.EstimatedSize * 1KB } else { 0 }
    Add-Finding 'Program' $a.DisplayName 'uninstall' $b 'On your unwanted list. Opens its own uninstaller.' @() $null $true $a.UninstallString
}

# ---------- report ----------
if ($findings.Count -eq 0) { Write-Host "Nothing found to clean up." -ForegroundColor Green; return }
$list = @($findings | Sort-Object @{ e = { $_.Kind -eq 'uninstall' } }, @{ e = 'Bytes'; Descending = $true })
Write-Host ""
$i = 0
$list | ForEach-Object {
    $i++
    $flag = if ($_.Admin -and -not $isAdmin) { ' [needs admin]' } else { '' }
    '{0,3}. {1,-9} {2,9}  {3}{4}' -f $i, $_.Category, (Format-Size $_.Bytes), $_.Name, $flag
}
$total = ($list | Measure-Object Bytes -Sum).Sum
Write-Host ("`nTotal found: {0}" -f (Format-Size $total)) -ForegroundColor Cyan
if (-not $isAdmin) { Write-Host "Not running as admin: items marked [needs admin] will be skipped." -ForegroundColor Yellow }
if ($ReportOnly) { Write-Host "Report only - nothing deleted." ; return }

# ---------- ask and delete ----------
Add-Type -AssemblyName Microsoft.VisualBasic
$before = Free-Bytes
$yesAll = $false
$recycled = $false
$i = 0
foreach ($f in $list) {
    $i++
    if ($f.Admin -and -not $isAdmin) { continue }
    Write-Host ("`n[{0}/{1}] {2}  ({3})" -f $i, $list.Count, $f.Name, (Format-Size $f.Bytes)) -ForegroundColor White
    if ($f.Note) { Write-Host "      $($f.Note)" -ForegroundColor DarkGray }
    if (-not $yesAll) {
        $ans = Read-Host '      Delete? [y]es / [n]o / [a]ll remaining / [q]uit'
        if ($ans -match '^q') { break }
        if ($ans -match '^a') { $yesAll = $true }
        elseif ($ans -notmatch '^y') { continue }
    }
    if ($f.Proc -and (Get-Process -Name $f.Proc)) {
        $c = Read-Host "      $($f.Proc) is running. Close it now? [y/N]"
        if ($c -notmatch '^y') { Write-Host '      Skipped.' -ForegroundColor Yellow; continue }
        Get-Process -Name $f.Proc | Stop-Process -Force
        Start-Sleep -Seconds 2
    }
    switch ($f.Kind) {
        'clear'      { $f.Paths | ForEach-Object { Clear-Folder $_ } }
        'remove'     { $f.Paths | ForEach-Object { Remove-Item -LiteralPath $_ -Recurse -Force } }
        'recycle'    { $f.Paths | ForEach-Object { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($_, 'OnlyErrorDialogs', 'SendToRecycleBin') }; $recycled = $true }
        'recyclebin' { Clear-RecycleBin -Force }
        'hibernate'  { powercfg /h off }
        'service'    { sc.exe delete $f.Extra | Out-Null }
        'uninstall'  {
            $cmd = $f.Extra
            if ($cmd -match 'msiexec' -and $cmd -match '(\{[0-9A-Fa-f-]+\})') { Start-Process msiexec.exe -ArgumentList "/x $($Matches[1])" -Wait }
            else { Start-Process cmd.exe -ArgumentList "/c `"$cmd`"" -Wait }
        }
    }
    Write-Host '      Done.' -ForegroundColor Green
}

if ($recycled) {
    if ((Read-Host "`nDownloads files went to the Recycle Bin. Empty it now to free the space? [y/N]") -match '^y') { Clear-RecycleBin -Force }
}
$freed = (Free-Bytes) - $before
Write-Host ("`nFreed {0} across all drives." -f (Format-Size ([math]::Max($freed, 0)))) -ForegroundColor Cyan
