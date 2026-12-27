<#
  Disk cleanup: finds files you probably don't need and asks before deleting each one.

  Usage (from an ADMIN PowerShell for the full scan):
    powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\Downloads\Disk-Cleanup\disk-cleanup.ps1"
    ... -ReportOnly          just list what it finds, delete nothing
    ... -MinMB 100           ignore anything smaller than 100 MB (default 50)
    ... -Drive D             scan one drive without being asked (-Drive All for every drive)

  What it looks for:
    - Caches and temp files (Windows, NVIDIA, browsers, Discord, Spotify, npm, pip)
    - Downloads, other drives, USB sticks and phones: disk images, archives you already extracted,
      big files untouched for months. On a phone, every file over -MinMB is listed.
      Installers are never listed.
    - Abandoned Steam downloads, the Recycle Bin
    - Services pointing at programs that no longer exist
    - Programs on the "unwanted" list below

  Safety:
    - Nothing is deleted without a "y", or Enter after picking several items by number.
    - Type an item's number in the list to see what deleting it would do.
    - Type several numbers (2 3 5) to delete only those items.
    - Files from Downloads and other drives go to the Recycle Bin (you're offered to empty it at the end).
    - USB sticks have no Recycle Bin, so files there are deleted for good. The list says so.
    - Phone files are copied to this PC and checked before they're deleted from the phone.
    - Cache folders are emptied, not removed. Files in use are skipped.
    - If an app owning a cache is open, it asks before closing it.
#>
param(
    [switch]$ReportOnly,
    [double]$MinMB = 50,
    [int]$ArchiveAgeDays = 90,
    [int]$BigFileAgeDays = 180,
    [double]$BigFileMB = 500,
    [string]$UserProfile = $env:USERPROFILE,
    [string]$Drive
)

# Programs to offer for uninstall (matched against name or publisher). Edit as you like.
$UnwantedApps = @('^Nero ', 'Nero AG', 'Eternity Backup', 'Dropbox Redeem Launcher', 'AiPPT', '^Bonjour$')

# Folders on other drives that belong to Windows, programs or games, or that you keep on purpose. Edit as you like.
$SkipFolders = '^(Installers|Windows|Program Files.*|ProgramData|WindowsApps|SteamLibrary|steamapps|Epic Games|XboxGames|CurseForge|AppData|Portable.*|node_modules|Recovery|System Volume Information|\$.*|\..*)$'

$ErrorActionPreference = 'SilentlyContinue'
$options = @{} + $PSBoundParameters   # reused when going back to the drive question
$options.Remove('Drive')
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
# Shows the folder being read on one line that keeps changing. An empty path clears the line.
function Show-Reading([string]$path) {
    if ([Console]::IsOutputRedirected) { return }
    $width = [Console]::WindowWidth - 1
    $text = if ($path) { "Reading: $path" } else { '' }
    if ($text.Length -gt $width) { $text = $text.Substring(0, $width - 3) + '...' }
    Write-Host ("`r" + $text.PadRight($width) + "`r") -NoNewline -ForegroundColor DarkGray
}
function Resolve-Paths([string[]]$patterns) {
    foreach ($p in $patterns) { Get-Item -Path $p -Force | Where-Object PSIsContainer | ForEach-Object FullName | Where-Object { Test-Chosen $_ } }
}
function Test-Chosen([string]$path) { $allDrives -or $path.Substring(0, 1) -in $drives }
function Show-WhatHappens($f) {
    Write-Host "`n  If you delete '$($f.Name)' ($(Format-Size $f.Bytes)):" -ForegroundColor White
    switch ($f.Kind) {
        'clear'      { '  - Everything inside the folders below is deleted for good, not sent to the Recycle Bin.'; '  - The folders stay, and files in use are skipped.' }
        'remove'     { '  - The folder below is deleted for good, not sent to the Recycle Bin.' }
        'recycle'    { '  - The file below goes to the Recycle Bin, so you can restore it.'; '  - The space is only freed once the bin is emptied.' }
        'erase'      { '  - The file below is deleted for good, not sent to the Recycle Bin.' }
        'phone'      { '  - The file is copied to a folder on this PC and checked, then deleted from the phone.'; "  - If the copy isn't complete, the file stays on the phone." }
        'recyclebin' { "  - Everything in the Recycle Bin on $($f.Extra): is gone for good. Biggest items:"
                       $rbItems | Where-Object { $_.Path.Substring(0, 1) -eq $f.Extra } | Sort-Object Size -Descending | Select-Object -First 5 | ForEach-Object { "      $($_.Name) ($(Format-Size $_.Size))" } }
        'service'    { "  - Windows forgets the service '$($f.Extra)'. No files are deleted. There is no undo." }
        'uninstall'  { "  - The program's own uninstaller opens. You can still cancel there." }
    }
    if ($f.Note) { "  - $($f.Note)" }
    if ($f.Proc -and (Get-Process -Name $f.Proc)) { "  - $($f.Proc) is open. You will be asked before it is closed, and unsaved work in it would be lost." }
    if ($f.Admin -and -not $isAdmin) { '  - It will be skipped this time, because it needs admin.' }
    foreach ($p in $f.Paths) {
        $count = @(Get-ChildItem -LiteralPath $p -Recurse -Force -File).Count
        if (Test-Path -LiteralPath $p -PathType Leaf) { "      $p" } else { "      $p ($count files, $(Format-Size (Get-Bytes @($p))))" }
    }
}
# Turns "2 3 5" or "2, 3, 5" into numbers. Returns nothing if any of them isn't in the list.
function Get-Picks([string]$text, [int]$count) {
    if ($text -notmatch '^\s*\d{1,4}([\s,]+\d{1,4})*[\s,]*$') { return }
    $numbers = @([regex]::Matches($text, '\d+') | ForEach-Object { [int]$_.Value } | Select-Object -Unique)
    if (@($numbers | Where-Object { $_ -lt 1 -or $_ -gt $count }).Count -eq 0) { $numbers }
}
function Show-Items([int[]]$numbers) {
    foreach ($n in $numbers) {
        $f = $list[$n - 1]
        $flag = if ($f.Admin -and -not $isAdmin) { ' [needs admin]' } else { '' }
        '{0,3}. {1,-9} {2,9}  {3}{4}' -f $n, $f.Category, (Format-Size $f.Bytes), $f.Name, $flag
    }
}
function Test-Installer([string]$name) { $name -match '\.(exe|msi|msix|msixbundle|appx|appxbundle|apk|apks|apkm|xapk)$' }
function Get-Reason([string]$name, [double]$bytes, [datetime]$modified, [string]$folder) {
    if (Test-Installer $name) { return }
    $age = ((Get-Date) - $modified).Days
    $ext = [IO.Path]::GetExtension($name).ToLower()
    if ($ext -in '.iso', '.img') { return "Disk image, $age days old" }
    if ($ext -in '.zip', '.rar', '.7z', '.gz', '.tgz', '.tar') {
        $base = [IO.Path]::GetFileNameWithoutExtension($name) -replace '\.tar$', ''
        if ($folder -and (Test-Path -LiteralPath (Join-Path $folder $base) -PathType Container)) { return "Archive already extracted to '$base'" }
        if ($age -ge $ArchiveAgeDays) { return "Archive, $age days old" }
    }
    if ($bytes -ge $BigFileMB * 1MB -and $age -ge $BigFileAgeDays) { "Big file not changed in $age days" }
}
function Get-UserFiles([IO.DirectoryInfo]$folder, [bool]$top = $true) {
    Show-Reading $folder.FullName
    try { $files = $folder.GetFiles(); $subs = $folder.GetDirectories() } catch { return }
    # .dll files or an uninstaller mean an installed program, and .git means a code project
    if (-not $top -and (($files | Where-Object { $_.Extension -eq '.dll' -or $_.Name -like 'unins*.exe' }) -or $subs.Name -contains '.git')) { return }
    $files | Where-Object { $_.Length -ge $MinMB * 1MB }
    foreach ($sub in $subs) {
        if ($sub.Name -notmatch $SkipFolders -and -not ($sub.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Get-UserFiles $sub $false }
    }
}
function Get-PhoneFiles($folder, [string]$path) {
    Show-Reading "$($phone.Name)\$path"
    foreach ($item in $folder.Items()) {
        if ($item.IsFolder) {
            if ($item.Name -notmatch '^(Android$|\.)') { Get-PhoneFiles $item.GetFolder "$path$($item.Name)\" }
            continue
        }
        $bytes = [double]$item.ExtendedProperty('System.Size')
        if ($bytes -ge $MinMB * 1MB) {
            $modified = $item.ExtendedProperty('System.DateModified')
            [pscustomobject]@{ Item = $item; Name = [string]$item.ExtendedProperty('System.FileName'); Path = $path; Bytes = $bytes
                               Modified = $(if ($modified) { ([datetime]$modified).ToLocalTime() } else { Get-Date }) }
        }
    }
}
# Copies a phone file to the PC, checks its size, then deletes it from the phone. Returns what happened.
function Move-OffPhone($file, [string]$folder) {
    $part = Join-Path $folder ([guid]::NewGuid().ToString('N'))   # own folder, so nothing is overwritten and a half copy is easy to spot
    [void](New-Item -ItemType Directory -Path $part -Force)
    $shell.Namespace($part).CopyHere($file.Item, 0x0614)   # no questions, no error pop-ups
    $seen = -1; $since = Get-Date
    while ($true) {   # the copy can still be running when CopyHere returns
        $copy = Get-ChildItem -LiteralPath $part -File -Force | Select-Object -First 1
        $size = if ($copy) { $copy.Length } else { 0 }
        if ($size -eq $file.Bytes) { break }
        if ($size -ne $seen) { $seen = $size; $since = Get-Date }
        elseif (((Get-Date) - $since).TotalSeconds -ge 20) { break }
        Start-Sleep -Milliseconds 500
    }
    if ($size -ne $file.Bytes) {
        Remove-Item -LiteralPath $part -Recurse -Force
        return "Kept on the phone: the copy was $(Format-Size $size), but the phone says the file is $(Format-Size $file.Bytes)."
    }
    $target = Join-Path $folder $copy.Name
    for ($n = 1; Test-Path -LiteralPath $target; $n++) { $target = Join-Path $folder ("{0} ({1}){2}" -f $copy.BaseName, $n, $copy.Extension) }
    Move-Item -LiteralPath $copy.FullName -Destination $target
    if ((Get-Item -LiteralPath $target -Force).Length -ne $file.Bytes) { return "Kept on the phone: the copy couldn't be saved to $target." }
    Remove-Item -LiteralPath $part -Force
    $parent = $file.Item.Parent
    $file.Item.InvokeVerb('delete')   # Windows asks once more here
    for ($n = 0; $n -lt 20; $n++) {
        if (-not ($parent.Items() | Where-Object { $_.Path -eq $file.Item.Path })) { return "Saved to $target and deleted from the phone." }
        Start-Sleep -Milliseconds 500
    }
    "Saved to $target, but it's still on the phone."
}
function Clear-Folder([string]$p) {
    Get-ChildItem -LiteralPath $p -Force | Remove-Item -Recurse -Force
}
function Invoke-NextDrive {
    if ((Read-Host "`nType b to pick another drive or phone, or press Enter to finish") -match '^b') { & $PSCommandPath @options }
}
function Free-Bytes { if ($drives) { (Get-PSDrive -Name $drives | Measure-Object Free -Sum).Sum } else { 0 } }

# ---------- choose drives ----------
$shell = New-Object -ComObject Shell.Application
$disks = @(Get-CimInstance Win32_LogicalDisk -Filter '(DriveType=3 OR DriveType=2) AND Size>0')
$usbSticks = @($disks | Where-Object DriveType -eq 2 | ForEach-Object { $_.DeviceID.Substring(0, 1) })
$phones = @($shell.Namespace(17).Items() | Where-Object { -not $_.IsFileSystem -and $_.Path -like '*\\?\*' })
$phone = $null
$letters = @($disks | ForEach-Object { $_.DeviceID.Substring(0, 1) })
if (-not $Drive) {
    Write-Host 'Which drive do you want to check?' -ForegroundColor Cyan
    for ($n = 0; $n -lt $disks.Count; $n++) { Write-Host ("  {0}. {1} {2}  ({3} free of {4})" -f ($n + 1), $disks[$n].DeviceID, $disks[$n].VolumeName, (Format-Size $disks[$n].FreeSpace), (Format-Size $disks[$n].Size)) }
    for ($n = 0; $n -lt $phones.Count; $n++) { Write-Host ("  {0}. {1}  (phone)" -f ($disks.Count + $n + 1), $phones[$n].Name) }
    if (-not $phones) { Write-Host '     To check a phone, plug it in, unlock it, choose File transfer (iPhone: Trust), then open this again.' -ForegroundColor DarkGray }
    Write-Host '  A. All drives (not phones)'
}
while ($true) {
    $pick = if ($Drive) { $Drive } else { Read-Host 'Number, letter, or Enter for all' }
    $pick = "$pick".Trim().TrimEnd(':', '\')
    $allDrives = $pick -in '', 'a', 'all'
    if ($allDrives) { $drives = $letters; break }
    if ($pick -match '^\d{1,3}$' -and [int]$pick -gt $disks.Count -and [int]$pick -le $disks.Count + $phones.Count) { $phone = $phones[[int]$pick - $disks.Count - 1]; $drives = @(); break }
    if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $letters.Count) { $pick = $letters[[int]$pick - 1] }
    if ($pick -in $letters) { $drives = @($pick.ToUpper()); break }
    Write-Host "There is no drive '$pick'." -ForegroundColor Yellow
    if ($Drive) { return }
}

$where = if ($phone) { $phone.Name } else { ($drives | ForEach-Object { "${_}:" }) -join ', ' }
Write-Host "Scanning $where... (this can take a minute)" -ForegroundColor Cyan

# ---------- 1. caches and temp files ----------
$caches = @(
    @{ N = 'Your temp files';                P = @("$L\Temp"); T = 'Working files that programs left behind. Close other programs first.' }
    @{ N = 'Windows temp files';             P = @('C:\Windows\Temp'); A = $true; T = 'Working files that Windows and installers left behind.' }
    @{ N = 'Crash dumps';                    P = @("$L\CrashDumps"); T = 'Only useful for working out why a program crashed.' }
    @{ N = 'Windows error reports';          P = @('C:\ProgramData\Microsoft\Windows\WER\ReportArchive', 'C:\ProgramData\Microsoft\Windows\WER\ReportQueue'); A = $true; T = 'Only useful for working out why a program crashed.' }
    @{ N = 'NVIDIA shader cache';            P = @("$L\NVIDIA\DXCache", "$L\NVIDIA\GLCache", "$UserProfile\AppData\LocalLow\NVIDIA\PerDriverVersion\DXCache"); T = 'Games rebuild it; first launch of each game may stutter. Close games first.' }
    @{ N = 'DirectX shader cache';           P = @("$L\D3DSCache"); T = 'Games rebuild it; the first launch of each game may stutter.' }
    @{ N = 'Chrome cache';                   P = @("$L\Google\Chrome\User Data\*\Cache", "$L\Google\Chrome\User Data\*\Code Cache"); Pr = 'chrome'; T = 'Saved copies of website files. Passwords, bookmarks, history and logins are kept. Sites load a bit slower the first time.' }
    @{ N = 'Edge cache';                     P = @("$L\Microsoft\Edge\User Data\*\Cache", "$L\Microsoft\Edge\User Data\*\Code Cache"); Pr = 'msedge'; T = 'Saved copies of website files. Passwords, bookmarks, history and logins are kept. Sites load a bit slower the first time.' }
    @{ N = 'Opera GX cache';                 P = @("$L\Opera Software\Opera GX Stable\Cache", "$L\Opera Software\Opera GX Stable\*\Cache", "$R\Opera Software\Opera GX Stable\Code Cache"); Pr = 'opera'; T = 'Saved copies of website files. Passwords, bookmarks, history and logins are kept. Sites load a bit slower the first time.' }
    @{ N = 'Opera cache';                    P = @("$L\Opera Software\Opera Stable\Cache", "$R\Opera Software\Opera Stable\Code Cache"); Pr = 'opera'; T = 'Saved copies of website files. Passwords, bookmarks, history and logins are kept. Sites load a bit slower the first time.' }
    @{ N = 'Discord cache';                  P = @("$R\discord\Cache", "$R\discord\Code Cache"); Pr = 'Discord'; T = 'Saved copies of images and files. You stay logged in, and messages are kept.' }
    @{ N = 'Spotify cache';                  P = @("$L\Spotify\Storage", "$L\Spotify\Data"); Pr = 'Spotify'; T = 'Songs re-download when played. Songs saved for offline may need re-downloading.' }
    @{ N = 'npm cache';                      P = @("$L\npm-cache"); T = 'npm downloads packages again when a project needs them.' }
    @{ N = 'pip cache';                      P = @("$L\pip\Cache"); T = 'pip downloads packages again when needed. Installed packages stay.' }
)
foreach ($c in $caches) {
    $paths = @(Resolve-Paths $c.P)
    if (-not $paths) { continue }
    $b = 0
    foreach ($p in $paths) { Show-Reading $p; $b += Get-Bytes @($p) }
    if ($b -ge $MinMB * 1MB) { Add-Finding 'Cache' $c.N 'clear' $b $c.T $paths $c.Pr ([bool]$c.A) }
}

# ---------- 2. Downloads ----------
$dl = Join-Path $UserProfile 'Downloads'
$dlFiles = if (Test-Chosen $dl) { Get-ChildItem -LiteralPath $dl -Recurse -File -Force | ForEach-Object { if ($_.DirectoryName -ne $reading) { $reading = $_.DirectoryName; Show-Reading $reading }; $_ } | Where-Object { $_.FullName -notmatch '\\\.git\\' -and $_.Length -ge $MinMB * 1MB } }
foreach ($f in $dlFiles) {
    $why = Get-Reason $f.Name $f.Length $f.LastWriteTime $f.DirectoryName
    if ($why) { Add-Finding 'Downloads' $f.FullName.Substring($dl.Length + 1) 'recycle' $f.Length $why @($f.FullName) }
}

# ---------- other drives and phones ----------
foreach ($d in $drives | Where-Object { "${_}:" -ne $env:SystemDrive }) {
    foreach ($f in Get-UserFiles "${d}:\") {
        $why = Get-Reason $f.Name $f.Length $f.LastWriteTime $f.DirectoryName
        if (-not $why -or $f.FullName.StartsWith("$dl\", 'OrdinalIgnoreCase')) { continue }
        if ($d -in $usbSticks) { Add-Finding 'USB' $f.FullName 'erase' $f.Length "$why. Deleted for good: USB sticks have no Recycle Bin." @($f.FullName) }
        else { Add-Finding 'Files' $f.FullName 'recycle' $f.Length $why @($f.FullName) }
    }
}
if ($phone) {
    $phoneFiles = @(Get-PhoneFiles $phone.GetFolder '')
    foreach ($f in $phoneFiles) {
        if (Test-Installer $f.Name) { continue }
        $why = Get-Reason $f.Name $f.Bytes $f.Modified
        if (-not $why) { $why = "Big file, $(((Get-Date) - $f.Modified).Days) days old" }
        Add-Finding 'Phone' "$($f.Path)$($f.Name)" 'phone' $f.Bytes $why @() $null $false $f
    }
}

# ---------- 3. Steam leftovers ----------
$libs = New-Object System.Collections.ArrayList
foreach ($vdf in 'C:\Steam\steamapps\libraryfolders.vdf', 'C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf') {
    if (Test-Path $vdf) {
        [void]$libs.Add((Split-Path (Split-Path $vdf)))
        Select-String -LiteralPath $vdf -Pattern '"path"\s+"(.+?)"' | ForEach-Object { [void]$libs.Add(($_.Matches[0].Groups[1].Value -replace '\\\\', '\')) }
    }
}
foreach ($lib in ($libs | Sort-Object -Unique | Where-Object { Test-Chosen $_ })) {
    $sa = Join-Path $lib 'steamapps'
    Show-Reading $sa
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
$rbItems = @($shell.Namespace(10).Items())
foreach ($bin in ($rbItems | Group-Object { $_.Path.Substring(0, 1) } | Where-Object { $_.Name -in $drives })) {
    $b = ($bin.Group | Measure-Object -Property Size -Sum).Sum
    Add-Finding 'System' "Recycle Bin on $($bin.Name): ($($bin.Count) items)" 'recyclebin' $b 'Permanently deletes what is already in the bin.' @() $null $false $bin.Name
}

# ---------- 5. Broken services ----------
foreach ($s in Get-CimInstance Win32_Service) {
    $pn = [Environment]::ExpandEnvironmentVariables([string]$s.PathName)
    if (-not $pn) { continue }
    if ($pn.StartsWith('"')) { $exe = $pn.Substring(1, $pn.IndexOf('"', 1) - 1) }
    elseif ($pn -match '^(.+?\.exe)') { $exe = $Matches[1] }
    else { continue }
    if ($exe -match '\\Windows\\' -or $exe -match '^\\SystemRoot' -or -not (Test-Chosen $exe)) { continue }
    if (-not (Test-Path -LiteralPath $exe)) {
        Add-Finding 'Leftover' "Service '$($s.Name)' ($($s.DisplayName))" 'service' 0 "Its program is gone: $exe" @() $null $true $s.Name
    }
}

# ---------- 6. Unwanted programs ----------
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
$apps = Get-ItemProperty $keys | Where-Object { $_.UninstallString -and $_.DisplayName } | Where-Object {
    $a = $_; ($UnwantedApps | Where-Object { $a.DisplayName -match $_ -or $a.Publisher -match $_ }).Count -gt 0 -and (Test-Chosen "$($a.InstallLocation.Trim('"'))C")   # no install folder recorded: treat as C:
} | Sort-Object DisplayName -Unique
foreach ($a in $apps) {
    $b = if ($a.EstimatedSize) { [double]$a.EstimatedSize * 1KB } else { 0 }
    Add-Finding 'Program' $a.DisplayName 'uninstall' $b 'On your unwanted list. Opens its own uninstaller.' @() $null $true $a.UninstallString
}

# ---------- report ----------
Show-Reading ''
if ($findings.Count -eq 0) {
    Write-Host "Nothing found to clean up." -ForegroundColor Green
    Invoke-NextDrive
    return
}
$list = @($findings | Sort-Object @{ e = { $_.Kind -eq 'uninstall' } }, @{ e = 'Bytes'; Descending = $true })
Write-Host ""
Show-Items (1..$list.Count) | Out-Host
$total = ($list | Measure-Object Bytes -Sum).Sum
Write-Host ("`nTotal found: {0}" -f (Format-Size $total)) -ForegroundColor Cyan
if (-not $isAdmin) { Write-Host "Not running as admin: items marked [needs admin] will be skipped." -ForegroundColor Yellow }
$next = if ($ReportOnly) { 'finish' } else { 'start cleaning (asks about each one)' }
$yesAll = $false
while ($true) {
    $ans = Read-Host "`nType a number to see what deleting it does, several (2 3 5) to pick only those, Enter to $next, b to go back and pick another drive, or q to quit"
    if (-not $ans) { break }
    if ($ans -match '^q') { return }
    if ($ans -match '^b') { & $PSCommandPath @options; return }
    $picks = @(Get-Picks $ans $list.Count)
    if (-not $picks) { Write-Host "Pick numbers from 1 to $($list.Count)." -ForegroundColor Yellow; continue }
    $picked = @($picks | ForEach-Object { $list[$_ - 1] })
    if ($picks.Count -eq 1) { Show-WhatHappens $picked[0] | Out-Host; continue }
    Write-Host ("`nYou picked {0} items ({1}):" -f $picks.Count, (Format-Size ($picked | Measure-Object Bytes -Sum).Sum)) -ForegroundColor Cyan
    Show-Items $picks | Out-Host
    $enter = if ($ReportOnly) { 'finish' } else { 'delete only these' }
    do {
        $ans = Read-Host "`nw to see what will happen, Enter to $enter, or b to go back to the list"
        if ($ans -match '^w') { $picked | ForEach-Object { Show-WhatHappens $_ } | Out-Host }
    } while ($ans -and $ans -notmatch '^b')
    if (-not $ans) { $list = $picked; $yesAll = $true; break }
}
if ($ReportOnly) { Write-Host "Report only - nothing deleted." ; return }

# ---------- ask and delete ----------
Add-Type -AssemblyName Microsoft.VisualBasic
$before = Free-Bytes
$recycled = @()
$saveTo = $null
$offPhone = 0
$i = 0
foreach ($f in $list) {
    $i++
    if ($f.Admin -and -not $isAdmin) { continue }
    Write-Host ("`n[{0}/{1}] {2}  ({3})" -f $i, $list.Count, $f.Name, (Format-Size $f.Bytes)) -ForegroundColor White
    if ($f.Note) { Write-Host "      $($f.Note)" -ForegroundColor DarkGray }
    if (-not $yesAll) {
        while (($ans = Read-Host '      Delete? [y]es / [n]o / [w]hat happens / [a]ll remaining / [q]uit') -match '^w') { Show-WhatHappens $f | Out-Host }
        if ($ans -match '^q') { break }
        if ($ans -match '^a') { $yesAll = $true }
        elseif ("$ans" -notmatch '^y') { continue }
    }
    if ($f.Proc -and (Get-Process -Name $f.Proc)) {
        $c = Read-Host "      $($f.Proc) is running. Close it now? [y/N]"
        if ("$c" -notmatch '^y') { Write-Host '      Skipped.' -ForegroundColor Yellow; continue }
        Get-Process -Name $f.Proc | Stop-Process -Force
        Start-Sleep -Seconds 2
    }
    if ($f.Kind -eq 'phone' -and -not $saveTo) {
        $saveTo = Join-Path ([Environment]::GetFolderPath('MyPictures')) 'From phone'
        $other = Read-Host "      Folder on this PC to save phone files in (Enter for $saveTo)"
        if ($other) { $saveTo = $other.Trim('" ') }
        [void](New-Item -ItemType Directory -Path $saveTo -Force)
        if (-not (Test-Path -LiteralPath $saveTo -PathType Container)) { Write-Host "      Can't use that folder. Skipped." -ForegroundColor Yellow; $saveTo = $null; continue }
        $saveTo = (Resolve-Path -LiteralPath $saveTo).ProviderPath
    }
    switch ($f.Kind) {
        'phone'      { $result = Move-OffPhone $f.Extra $saveTo; Write-Host "      $result"; if ($result -like '*deleted from the phone.') { $offPhone += $f.Bytes } }
        'erase'      { $f.Paths | ForEach-Object { Remove-Item -LiteralPath $_ -Force } }
        'clear'      { $f.Paths | ForEach-Object { Clear-Folder $_ } }
        'remove'     { $f.Paths | ForEach-Object { Remove-Item -LiteralPath $_ -Recurse -Force } }
        'recycle'    { $f.Paths | ForEach-Object { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($_, 'OnlyErrorDialogs', 'SendToRecycleBin') }; $recycled += $f.Paths | ForEach-Object { $_.Substring(0, 1) } }
        'recyclebin' { Clear-RecycleBin -DriveLetter $f.Extra -Force }
        'service'    { sc.exe delete $f.Extra | Out-Null }
        'uninstall'  {
            $cmd = $f.Extra
            if ($cmd -match 'msiexec' -and $cmd -match '(\{[0-9A-Fa-f-]+\})') { Start-Process msiexec.exe -ArgumentList "/x $($Matches[1])" -Wait }
            else { Start-Process cmd.exe -ArgumentList "/c `"$cmd`"" -Wait }
        }
    }
    if ($f.Kind -ne 'phone') { Write-Host '      Done.' -ForegroundColor Green }
}

if ($recycled) {
    if ((Read-Host "`nFiles went to the Recycle Bin. Empty it now to free the space? [y/N]") -match '^y') { $recycled | Sort-Object -Unique | ForEach-Object { Clear-RecycleBin -DriveLetter $_ -Force } }
}
$freed = if ($phone) { $offPhone } else { (Free-Bytes) - $before }
Write-Host ("`nFreed {0} on {1}." -f (Format-Size ([math]::Max($freed, 0))), $where) -ForegroundColor Cyan
Invoke-NextDrive
