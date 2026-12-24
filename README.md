# Disk Cleanup

A PowerShell script for Windows that finds files you probably don't need, lists them by size and asks before deleting each one.

It checks caches and temp files, old installers and archives in Downloads, abandoned Steam downloads, the Recycle Bin, the hibernation file, services whose program is gone, and an editable list of unwanted programs.

## Run it

Open `Disk Cleanup.exe`. It asks for admin, then runs `disk-cleanup.ps1` from the same folder.

1. Pick a drive, or press Enter for all of them.
2. Type an item's number to see what deleting it would do. Nothing is deleted at this step. Type `b` to go back and pick another drive.
3. Press Enter to start cleaning. It asks about each item, and `w` shows what would happen.

To only see the list, run it from an admin PowerShell:

```
powershell -ExecutionPolicy Bypass -File .\disk-cleanup.ps1 -ReportOnly
```

`-Drive D` skips the drive question, and `-MinMB 100` ignores anything under 100 MB (the default is 50).

- Caches, Downloads and Windows files are on C:. On other drives it checks the Recycle Bin, Steam, and services or unwanted programs installed there.
- Files from Downloads go to the Recycle Bin. **Everything else is deleted for good.**
- Answering `a` deletes everything left in the list without asking again.
- Edit `$UnwantedApps` near the top to choose which programs it offers to uninstall.

## Build the exe

The exe isn't in the repo. It only starts the script, so rebuild it only if `launcher.cs` changes:

```
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /win32manifest:launcher.manifest "/out:Disk Cleanup.exe" launcher.cs
```
