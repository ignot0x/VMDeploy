// VMDeploy.exe - kleiner Starter fuer das PowerShell-GUI.
// Fordert per Manifest Administratorrechte an und startet VMDeploy.ps1 aus dem eigenen Ordner ohne Konsolenfenster.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("VMDeploy")]
[assembly: AssemblyDescription("Windows-Test-VMs auf Hyper-V in Minuten bereitstellen")]
[assembly: AssemblyProduct("VMDeploy")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

internal static class Program
{
    [STAThread]
    private static int Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "VMDeploy.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("VMDeploy.ps1 wurde nicht gefunden:\n" + script +
                            "\n\nDie EXE muss im selben Ordner wie die Skripte liegen.",
                            "VMDeploy", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }

        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
                                 @"WindowsPowerShell\v1.0\powershell.exe");
        var psi = new ProcessStartInfo(ps,
            "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File \"" + script + "\"")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = dir
        };
        try
        {
            Process.Start(psi);
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show("PowerShell konnte nicht gestartet werden:\n" + ex.Message,
                            "VMDeploy", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 2;
        }
    }
}
