# Run: powershell -ExecutionPolicy Bypass -File test-cleanup.ps1    Uses only a temp folder and a pretend phone.
$ErrorActionPreference = 'Stop'
$tree = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot\disk-cleanup.ps1", [ref]$null, [ref]$null)
$tree.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
. ([scriptblock]::Create(($tree.EndBlock.Statements | Where-Object { $_.Extent.Text -like '$SkipFolders*' }).Extent.Text))
$MinMB = 0; $InstallerAgeDays = 30; $ArchiveAgeDays = 90; $BigFileAgeDays = 180; $BigFileMB = 500
function Assert($ok, $what) { if (-not $ok) { throw "FAILED: $what" } }
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid())
try {
    foreach ($f in 'keep\old.iso', 'keep\pack.zip', 'keep\pack\a.txt', 'app\x.dll', 'app\setup.exe', 'code\.git\config', 'code\old.iso', 'AppData\old.iso') {
        [void](New-Item -ItemType File -Force -Path (Join-Path $root $f) -Value 'x')
    }
    $seen = @(Get-UserFiles $root | ForEach-Object Name) -join ','
    Assert ($seen -eq 'old.iso,pack.zip,a.txt') "programs, code and app data are skipped, got $seen"

    $old = (Get-Date).AddDays(-400); $new = (Get-Date).AddDays(-1)
    Assert ((Get-Reason 'pack.zip' 1 $new "$root\keep") -like 'Archive already extracted*') 'extracted archive'
    Assert (-not (Get-Reason 'other.zip' 1 $new "$root\keep")) 'new archive'
    Assert (Get-Reason 'setup.exe' 1 $old '') 'old installer'
    Assert (-not (Get-Reason 'setup.exe' 1 $new '')) 'new installer'
    Assert (Get-Reason 'film.mkv' 600MB $old '') 'big old file'
    Assert (-not (Get-Reason 'film.mkv' 600MB $new '')) 'big new file'

    # Pretend phone: sends $sent bytes, and forgets the file when asked to delete it.
    $script:sent = 10; $script:onPhone = $true
    $item = [pscustomobject]@{ Path = 'id'; Parent = [pscustomobject]@{} }
    $item.Parent | Add-Member ScriptMethod Items { if ($script:onPhone) { [pscustomobject]@{ Path = 'id' } } }
    $item | Add-Member ScriptMethod InvokeVerb { param($verb) $script:onPhone = $false }
    $shell = [pscustomobject]@{}
    $shell | Add-Member ScriptMethod Namespace { param($to)
        $script:to = $to
        $target = [pscustomobject]@{}
        $target | Add-Member ScriptMethod CopyHere { param($what, $flags) [IO.File]::WriteAllBytes("$script:to\v.mp4", (New-Object byte[] $script:sent)) }
        $target
    }
    $file = [pscustomobject]@{ Item = $item; Bytes = 10 }
    [void](New-Item -ItemType Directory "$root\saved")
    Assert ((Move-OffPhone $file "$root\saved") -like '*deleted from the phone.' -and -not $script:onPhone) 'full copy, then delete'
    $script:onPhone = $true
    Assert ((Move-OffPhone $file "$root\saved") -like '*v (1).mp4*') 'nothing is overwritten'
    $script:onPhone = $true; $script:sent = 4
    Assert ((Move-OffPhone $file "$root\saved") -like 'Kept on the phone*' -and $script:onPhone) 'a short copy never deletes'
    Assert (@(Get-ChildItem "$root\saved" -Recurse).Count -eq 2) 'half copies are cleaned up'
    'All checks passed'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
