
// Instant Replay Checker host executable.
// Runs the PowerShell scripts stored next to it (or embedded copies) inside this process,
// so no console window appears. Read-only toward NVIDIA.
//   InstantReplayChecker.exe                 -> opens the checker window
//   InstantReplayChecker.exe --watch         -> runs the background game watcher
//   InstantReplayChecker.exe --watch <args>  -> watcher with -TestNotify / -DetectOnly / -SimulateGamePath
//   InstantReplayChecker.exe --status        -> prints the status text (attaches to the caller's console)
using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;

static class Program
{
    [DllImport("kernel32.dll")] static extern bool AttachConsole(int pid);
    [DllImport("kernel32.dll")] static extern bool FreeConsole();

    [STAThread]
    static int Main(string[] args)
    {
        string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        Environment.SetEnvironmentVariable("IR_APPDIR", dir);

        bool watch = false, status = false, console = false, notify = false;
        var forwarded = new System.Collections.Generic.List<string>();
        foreach (string a in args)
        {
            string k = a.TrimStart('-', '/').ToLowerInvariant();
            if (k == "watch") { watch = true; continue; }
            if (k == "notify") { notify = true; continue; }
            if (k == "status" || k == "statusonly") { status = true; console = true; continue; }
            if (k == "detectonly" || k == "testnotify") console = true;
            forwarded.Add(a);
        }

        if (console && AttachConsole(-1))
        {
            Console.SetOut(new StreamWriter(Console.OpenStandardOutput()) { AutoFlush = true });
            Console.WriteLine();
        }

        string scriptName = notify ? "InstantReplayNotify.ps1" : (watch ? "InstantReplayWatcher.ps1" : "InstantReplayChecker.ps1");
        string script;
        try { script = LoadScript(dir, scriptName); }
        catch (Exception ex) { LogError(dir, "Could not load " + scriptName + ": " + ex.Message); return 2; }

        try
        {
            var iss = InitialSessionState.CreateDefault();
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                rs.ApartmentState = ApartmentState.STA;
                rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
                rs.Open();
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    // Set the script path so $MyInvocation / $PSScriptRoot behave like a file launch.
                    rs.SessionStateProxy.SetVariable("IR_HOST_SCRIPT_DIR", dir);
                    string prelude = "";
                    ps.AddScript(prelude + script, false);

                    if (!watch && status) ps.AddParameter("StatusOnly", true);
                    for (int i = 0; i < forwarded.Count; i++)
                    {
                        string a = forwarded[i];
                        if (a.StartsWith("-") || a.StartsWith("/"))
                        {
                            string name = a.TrimStart('-', '/');
                            if (i + 1 < forwarded.Count && !forwarded[i + 1].StartsWith("-"))
                            {
                                ps.AddParameter(name, forwarded[i + 1]);
                                i++;
                            }
                            else ps.AddParameter(name, true);
                        }
                    }

                    var output = ps.Invoke();
                    foreach (var o in output) if (o != null) { Console.WriteLine(o.ToString()); if (Environment.GetEnvironmentVariable("IR_OUTPUT_FILE") != null) { try { File.AppendAllText(Environment.GetEnvironmentVariable("IR_OUTPUT_FILE"), o.ToString() + Environment.NewLine); } catch { } } }
                    if (ps.Streams.Error.Count > 0)
                        foreach (var e in ps.Streams.Error) LogError(dir, scriptName + ": " + e.ToString());
                }
            }
        }
        catch (Exception ex)
        {
            LogError(dir, scriptName + " failed: " + ex);
            return 1;
        }
        if (console) FreeConsole();
        return 0;
    }

    static string LoadScript(string dir, string name)
    {
        // Self-contained: always use the scripts embedded in the exe.
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        {
            if (s != null) { using (var r = new StreamReader(s)) return r.ReadToEnd(); }
        }
        string p = Path.Combine(dir, name);
        if (File.Exists(p)) return File.ReadAllText(p);
        throw new FileNotFoundException(name);
    }

    static void LogError(string dir, string msg)
    {
        try { File.AppendAllText(Path.Combine(dir, "exe-errors.log"), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + Environment.NewLine); } catch { }
    }
}
