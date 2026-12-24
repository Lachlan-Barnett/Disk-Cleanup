// Starts disk-cleanup.ps1 from the same folder, as admin (see launcher.manifest).
using System;
using System.Diagnostics;
using System.IO;

class Launcher
{
    static int Main(string[] args)
    {
        Console.Title = "Disk Cleanup";
        string script = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "disk-cleanup.ps1");
        int code = 1;
        if (!File.Exists(script)) Console.WriteLine("Can't find disk-cleanup.ps1. Keep it in the same folder as this program.");
        else
        {
            var start = new ProcessStartInfo("powershell.exe", "-NoProfile -ExecutionPolicy Bypass -File \"" + script + "\" " + string.Join(" ", args));
            start.UseShellExecute = false;
            using (var run = Process.Start(start)) { run.WaitForExit(); code = run.ExitCode; }
        }
        Console.Write("\nPress Enter to close.");
        Console.ReadLine();
        return code;
    }
}
