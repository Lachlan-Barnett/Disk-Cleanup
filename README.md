# Disk Cleanup

A PowerShell script for Windows that finds files you probably don't need, lists them by size and asks before deleting each one.

It checks caches and temp files, archives and big files in Downloads, on other drives, USB sticks and phones, abandoned Steam downloads, the Recycle Bin, services whose program is gone, and an editable list of unwanted programs.

## Run it

Open `Disk Cleanup.exe`. It asks for admin, then runs `disk-cleanup.ps1` from the same folder.

1. Pick a drive or phone, or press Enter for all drives.
2. Type an item's number to see what deleting it would do. Nothing is deleted at this step. Type `b` to go back and pick another drive.
    - Type several numbers, such as `2 3 5`, to pick only those items. It lists them, `w` shows what will happen, and Enter deletes them without asking about each one.
3. Press Enter to start cleaning. It asks about each item, and `w` shows what would happen.
4. When it's done, type `b` to clean another drive or phone, or press Enter to finish.

To only see the list, run it from an admin PowerShell:

```
powershell -ExecutionPolicy Bypass -File .\disk-cleanup.ps1 -ReportOnly
```

`-Drive D` skips the drive question, and `-MinMB 100` ignores anything under 100 MB (the default is 50).

- Caches, Downloads and Windows files are on C:. On other drives it checks for disk images, old or already extracted archives and big files untouched for 6 months, plus the Recycle Bin, Steam, and services or unwanted programs installed there.
- Installers (such as `.exe`, `.msi` and `.apk`) are never listed.
- Program, game, app data and code folders are skipped, and so is any folder called `Installers` on a drive other than C:. Edit `$SkipFolders` near the top to change which.
- Files from Downloads and other drives go to the Recycle Bin. **Everything else is deleted for good**, including files on USB sticks.
- Answering `a` deletes everything left in the list without asking again.
- Edit `$UnwantedApps` near the top to choose which programs it offers to uninstall.

## Phones

Plug the phone in by USB and unlock it. On Android, choose **File transfer**. On an iPhone, tap **Trust**. Then open Disk Cleanup and pick the phone.

- It lists every file over 50 MB, such as videos, except app installers. `-MinMB 20` shows smaller ones too.
- Each file you say yes to is copied to a folder on the PC, checked, then deleted from the phone. If the copy isn't complete, the file stays on the phone.
- App data and caches can't be reached over USB. Clear those in the phone's own settings.

## Test

```
powershell -ExecutionPolicy Bypass -File .\test-cleanup.ps1
```

## Build the exe

The exe is in the repo. It only starts the script, so rebuild it only if `launcher.cs` or `icon.ico` changes:

```
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /win32manifest:launcher.manifest /win32icon:icon.ico "/out:Disk Cleanup.exe" launcher.cs
```
