using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Spotify 桌面栏")]
[assembly: AssemblyDescription("Spotify 任务栏播放控件")]
[assembly: AssemblyVersion("2.6.0.0")]

internal static class Launcher
{
    private static readonly string[] Files = {
        "Bar.xaml", "Lyrics.cs", "Media.ps1", "Placement.ps1", "SpotifyBar.ps1",
        "Panel.html", "Panel.ps1", "PanelHost.dll", "Microsoft.Web.WebView2.Core.dll",
        "Microsoft.Web.WebView2.Wpf.dll", "WebView2-LICENSE.txt", "WebView2-NOTICE.txt", "WebView2Loader.dll"
    };
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string RunValue = "SpotifyBar";
    static readonly string Prefix = @"Local\SpotifyBar.Follow." + WindowsIdentity.GetCurrent().User.Value + ".";

    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            var self = Assembly.GetExecutingAssembly().Location;
            if (args.Length == 1 && args[0] == "/watch") return Watch(self);
            bool disable = args.Length == 1 && args[0] == "/disable-follow";
            if (args.Length > 0 && !disable) return 2;
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            using (var configure = new Mutex(false, Prefix + "Configure"))
            {
                if (!TakeMutex(configure, 15000)) throw new IOException("启动设置正忙，请稍后重试。");
                try
                {
                    if (disable)
                    {
                        using (var startup = Registry.CurrentUser.OpenSubKey(RunKey, true))
                            if (startup != null) startup.DeleteValue(RunValue, false);
                        StopPrevious();
                        return 0;
                    }
                    var runtime = InstallRuntime(Path.Combine(local, "SpotifyBar", "runtime"), self);
                    var installed = Path.Combine(runtime, "SpotifyBar.exe");
                    using (var startup = Registry.CurrentUser.CreateSubKey(RunKey))
                        startup.SetValue(RunValue, WatchCommand(installed), RegistryValueKind.String);
                    string wake = WakeName(installed);
                    if (SignalExisting(wake)) return 0;
                    StopPrevious();
                    var start = new ProcessStartInfo(installed, "/watch") {
                        UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = runtime
                    };
                    using (var monitor = Process.Start(start))
                    {
                        for (int i = 0; i < 100 && !monitor.HasExited; i++)
                        {
                            if (SignalExisting(wake)) return 0;
                            Thread.Sleep(50);
                        }
                    }
                    throw new IOException("未能启动 Spotify 跟随模式，请重新打开桌面栏。");
                }
                finally { configure.ReleaseMutex(); }
            }
        }
        catch (Exception error)
        {
            MessageBox.Show("Spotify 桌面栏未能启动。\r\n\r\n" + error.GetBaseException().Message,
                "Spotify 桌面栏", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    static bool TakeMutex(Mutex mutex, int timeout)
    {
        try { return mutex.WaitOne(timeout); } catch (AbandonedMutexException) { return true; }
    }
    static string WatchCommand(string installed) { return "\"" + installed + "\" /watch"; }
    static string WakeName(string installed)
    {
        return Prefix + "Open." + new DirectoryInfo(Path.GetDirectoryName(installed)).Name;
    }
    static bool SignalExisting(string name)
    {
        EventWaitHandle existing;
        if (!EventWaitHandle.TryOpenExisting(name, out existing)) return false;
        using (existing) return existing.Set();
    }
    static void StopPrevious()
    {
        using (var owner = new Mutex(false, Prefix + "Owner"))
        {
            for (int i = 0; i < 75; i++)
            {
                if (TakeMutex(owner, 80)) { owner.ReleaseMutex(); return; }
                SignalExisting(Prefix + "Stop");
            }
            throw new IOException("上一个桌面栏仍在退出，请稍后重试。");
        }
    }

    // Each bundle is immutable. A new build can be unpacked without disturbing
    // the copy used by an older running window.
    private static string InstallRuntime(string root, string self)
    {
        var resources = new Dictionary<string, byte[]>();
        string hash;
        using (var contents = new MemoryStream())
        using (var writer = new BinaryWriter(contents, Encoding.UTF8, true))
        using (var sha = SHA256.Create())
        {
            foreach (var name in Files)
            {
                string arch = Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE");
                string platform = !Environment.Is64BitProcess ? "x86" : (arch == "ARM64" ? "arm64" : "x64");
                string resource = name == "WebView2Loader.dll" ? "WebView2Loader." + platform + ".dll" : name;
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(resource))
                using (var file = new MemoryStream())
                {
                    if (stream == null) throw new InvalidDataException("安装包缺少 " + name + "。请重新获取完整的程序。");
                    stream.CopyTo(file);
                    byte[] bytes = file.ToArray();
                    resources.Add(name, bytes);
                    writer.Write(name);
                    writer.Write(bytes.Length);
                    writer.Write(bytes);
                }
            }
            byte[] binary = File.ReadAllBytes(self);
            resources.Add("SpotifyBar.exe", binary);
            writer.Write(binary.Length);
            writer.Write(binary);
            writer.Flush();
            contents.Position = 0;
            hash = BitConverter.ToString(sha.ComputeHash(contents)).Replace("-", "").ToLowerInvariant();
        }

        string target = Path.Combine(root, hash);
        string sid = WindowsIdentity.GetCurrent().User.Value;
        using (var gate = new Mutex(false, @"Local\SpotifyBar.Install." + sid + "." + hash))
        {
            bool acquired;
            try { acquired = gate.WaitOne(TimeSpan.FromSeconds(15)); }
            catch (AbandonedMutexException) { acquired = true; }
            if (!acquired) throw new IOException("另一个桌面栏启动程序正在解包。请稍后再试。");
            try
            {
                Directory.CreateDirectory(root);
                if (Directory.Exists(target))
                {
                    foreach (var pair in resources)
                    {
                        string path = Path.Combine(target, pair.Key);
                        if (Matches(path, pair.Value)) continue;
                        string temp = Path.Combine(target, "." + Guid.NewGuid().ToString("N") + ".tmp");
                        try
                        {
                            File.WriteAllBytes(temp, pair.Value);
                            if (File.Exists(path)) File.Replace(temp, path, null);
                            else File.Move(temp, path);
                        }
                        finally { if (File.Exists(temp)) File.Delete(temp); }
                    }
                }
                else
                {
                    string staging = Path.Combine(root, ".unpack-" + Guid.NewGuid().ToString("N"));
                    Directory.CreateDirectory(staging);
                    try
                    {
                        foreach (var pair in resources) File.WriteAllBytes(Path.Combine(staging, pair.Key), pair.Value);
                        Directory.Move(staging, target);
                    }
                    finally { if (Directory.Exists(staging)) Directory.Delete(staging, true); }
                }
            }
            finally { gate.ReleaseMutex(); }
        }
        return target;
    }

    private static bool Matches(string path, byte[] expected)
    {
        var info = new FileInfo(path);
        if (!info.Exists || info.Length != expected.Length) return false;
        byte[] actual = File.ReadAllBytes(path);
        if (actual.Length != expected.Length) return false;
        for (int i = 0; i < expected.Length; i++) if (actual[i] != expected[i]) return false;
        return true;
    }

    private static Process StartWidget(string runtime, string stopEventName)
    {
        string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
        string shell = Path.Combine(system, @"WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(shell)) throw new FileNotFoundException("请在 Windows 中启用 Windows PowerShell 5.1。", shell);
        string script = Path.Combine(runtime, "SpotifyBar.ps1");
        var start = new ProcessStartInfo(shell,
            "-NoLogo -NoProfile -NonInteractive -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + script + "\"");
        start.UseShellExecute = false;
        start.CreateNoWindow = true;
        start.WindowStyle = ProcessWindowStyle.Hidden;
        start.WorkingDirectory = runtime;
        start.EnvironmentVariables["SPOTIFYBAR_LAUNCHER"] = Path.Combine(runtime, "SpotifyBar.exe");
        start.EnvironmentVariables["SPOTIFYBAR_STOP_EVENT"] = stopEventName;
        using (var self = Process.GetCurrentProcess())
            start.EnvironmentVariables["SPOTIFYBAR_WATCHER_PID"] = self.Id.ToString();
        Process widget = Process.Start(start);
        // Only the first widget of an interactive trial should expand on startup.
        Environment.SetEnvironmentVariable("SPOTIFYBAR_OPEN_PANEL", null);
        return widget;
    }

    delegate bool EnumWindowCallback(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowCallback callback, IntPtr data);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out int processId);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextLength(IntPtr hwnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder name, int capacity);

    internal static int FindPlayerWindowProcess(HashSet<int> playerPids)
    {
        if (playerPids.Count == 0) return 0;
        const uint GW_OWNER = 4;
        const int GWL_EXSTYLE = -20, WS_EX_TOOLWINDOW = 0x80;
        int found = 0;
        var name = new StringBuilder(128);
        EnumWindows(delegate(IntPtr hwnd, IntPtr data) {
            int pid;
            GetWindowThreadProcessId(hwnd, out pid);
            // Spotify keeps its main window when minimized or sent to the system tray.
            // Its lifetime, including time spent hidden, identifies the player session.
            if (!playerPids.Contains(pid) || GetWindow(hwnd, GW_OWNER) != IntPtr.Zero ||
                (GetWindowLong(hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW) != 0 ||
                GetWindowTextLength(hwnd) == 0) return true;
            name.Length = 0;
            if (GetClassName(hwnd, name, name.Capacity) == 0) return true;
            string windowClass = name.ToString();
            if (windowClass != "Chrome_WidgetWin_1" && windowClass != "Chrome_WidgetWin_0") return true;
            found = pid;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    internal static int SpotifyWindowProcess(int session)
    {
        var playerPids = new HashSet<int>();
        foreach (var process in Process.GetProcessesByName("Spotify"))
        {
            using (process)
                try { if (process.SessionId == session && !process.HasExited) playerPids.Add(process.Id); }
                catch (InvalidOperationException) { } // Exited during enumeration.
                catch (Win32Exception) { }
        }
        return FindPlayerWindowProcess(playerPids);
    }
    static void StopWidget(ref Process widget, EventWaitHandle stopWidget)
    {
        if (widget == null) return;
        try
        {
            if (widget.HasExited) return;
            stopWidget.Set();
            widget.CloseMainWindow();
            if (!widget.WaitForExit(2500))
            {
                // This handle belongs only to the PowerShell child we launched.
                widget.Kill();
                widget.WaitForExit(1500);
            }
        }
        catch (InvalidOperationException) { }
        finally { widget.Dispose(); widget = null; }
    }

    // Only the widget's explicit "hide this time" action returns this exit code.
    const int UserDismissed = 42;
    internal static void Follow(string runtime, Func<int> playerWindowProcess, string childStop,
        EventWaitHandle stop, EventWaitHandle wake)
    {
        using (var stopWidget = new EventWaitHandle(false, EventResetMode.ManualReset, childStop))
        {
            Process widget = null;
            int lastPlayer = 0, failures = 0;
            bool dismissed = false;
            var timer = Stopwatch.StartNew();
            long restartAt = 0, startedAt = 0;
            var signals = new WaitHandle[] { stop, wake };
            int signal = WaitHandle.WaitTimeout;
            try
            {
                while (signal != 0)
                {
                    int player = playerWindowProcess();
                    long now = timer.ElapsedMilliseconds;
                    if (widget != null && widget.HasExited)
                    {
                        dismissed = widget.ExitCode == UserDismissed;
                        widget.Dispose();
                        widget = null;
                        if (now - startedAt > 30000) failures = 0;
                        if (!dismissed) restartAt = now + RetryDelay(ref failures);
                    }
                    if (player != lastPlayer || signal == 1)
                    {
                        dismissed = false;
                        failures = 0;
                        restartAt = 0;
                    }
                    lastPlayer = player;
                    if (player == 0) StopWidget(ref widget, stopWidget);
                    else if (!dismissed && widget == null && now >= restartAt)
                    {
                        stopWidget.Reset();
                        try
                        {
                            widget = StartWidget(runtime, childStop);
                            startedAt = now;
                        }
                        catch (Win32Exception) { restartAt = now + RetryDelay(ref failures); }
                        catch (IOException) { restartAt = now + RetryDelay(ref failures); }
                    }
                    signal = WaitHandle.WaitAny(signals, 1000);
                }
            }
            finally { StopWidget(ref widget, stopWidget); }
        }
    }

    static int RetryDelay(ref int failures)
    {
        failures = Math.Min(6, failures + 1);
        return Math.Min(30000, 1000 << (failures - 1));
    }

    static int Watch(string self)
    {
        string runtime = Path.GetDirectoryName(self);
        int session;
        using (var current = Process.GetCurrentProcess()) session = current.SessionId;
        using (var owner = new Mutex(false, Prefix + "Owner"))
        {
            if (!TakeMutex(owner, 0)) return 0;
            try
            {
                using (var startup = Registry.CurrentUser.OpenSubKey(RunKey))
                {
                    if (startup == null || !String.Equals(startup.GetValue(RunValue) as string,
                        WatchCommand(self), StringComparison.OrdinalIgnoreCase)) return 0;
                }
                string childStop = Prefix + "Window." + Guid.NewGuid().ToString("N");
                using (var stop = new EventWaitHandle(false, EventResetMode.AutoReset, Prefix + "Stop"))
                using (var wake = new EventWaitHandle(false, EventResetMode.AutoReset, WakeName(self)))
                    Follow(runtime, delegate { return SpotifyWindowProcess(session); }, childStop, stop, wake);
                return 0;
            }
            finally { owner.ReleaseMutex(); }
        }
    }
}
