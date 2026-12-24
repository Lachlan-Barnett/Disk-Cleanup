# Disk Cleanup

A PowerShell script for Windows that finds files you probably don't need, lists them by size and asks before deleting each one.

It checks caches and temp files, old installers and archives in Downloads, abandoned Steam downloads, the Recycle Bin, the hibernation file, services whose program is gone, and an editable list of unwanted programs.

## Run it

Use an admin PowerShell for the full scan. Start with a report, which deletes nothing:

```
powershell -ExecutionPolicy Bypass -File .\disk-cleanup.ps1 -ReportOnly
```

Leave off `-ReportOnly` to clean up. `-MinMB 100` ignores anything under 100 MB (the default is 50).

- Files from Downloads go to the Recycle Bin. **Everything else is deleted for good.**
- Answering `a` deletes everything left in the list without asking again.
- Edit `$UnwantedApps` near the top to choose which programs it offers to uninstall.
