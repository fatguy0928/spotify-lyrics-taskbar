using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

// A real Chromium-shaped HWND and a real second helper process, both owned
// by this test. Its window lives on a private, never-activated Windows desktop.
internal static class CheckWindowFollow
{
    delegate IntPtr WindowProc(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    static readonly WindowProc Proc = DefWindowProc;
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    struct WNDCLASS {
        public uint style; public WindowProc procedure; public int classExtra, windowExtra;
        public IntPtr instance, icon, cursor, background;
        public string menuName, className;
    }
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern IntPtr DefWindowProc(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr CreateDesktop(string name, IntPtr device, IntPtr mode, uint flags, uint access, IntPtr security);
    [DllImport("user32", SetLastError=true)] static extern bool SetThreadDesktop(IntPtr desktop);
    [DllImport("user32", SetLastError=true, CharSet=CharSet.Unicode)] static extern ushort RegisterClass(ref WNDCLASS wc);
    [DllImport("user32", SetLastError=true, CharSet=CharSet.Unicode)] static extern IntPtr CreateWindowEx(int exStyle, string cls, string title, uint style, int x, int y, int w, int h, IntPtr owner, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32")] static extern bool ShowWindow(IntPtr hwnd, int cmd);
    [DllImport("user32")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32")] static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("kernel32", CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string module);

    static void Check(bool ok, string message) {
        if (!ok) throw new InvalidOperationException(message);
    }
    static void EnterDesktop(IntPtr desktop) {
        if (!SetThreadDesktop(desktop)) throw new Win32Exception(Marshal.GetLastWin32Error(), "SetThreadDesktop");
    }
    static void Until(Func<bool> condition, string failure) {
        var timeout = Stopwatch.StartNew();
        do {
            Application.DoEvents();
            if (condition()) return;
            Thread.Sleep(35);
        } while (timeout.ElapsedMilliseconds < 5500);
        throw new Exception(failure);
    }
    static IntPtr NewWindow(string cls, string title, int exStyle) {
        var hwnd = CreateWindowEx(exStyle, cls, title, 0x00cf0000, 0, 0, 300, 240,
            IntPtr.Zero, IntPtr.Zero, GetModuleHandle(null), IntPtr.Zero);
        if (hwnd == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateWindowEx");
        return hwnd;
    }
    static Process helper;
    static readonly int self = Process.GetCurrentProcess().Id;
    static int Main(string[] args) {
        if (args[0] == "/helper") {
            using (var done = EventWaitHandle.OpenExisting(args[1])) done.WaitOne();
            return 0;
        }
        try { Run(Path.GetFullPath(args[0])); return 0; }
        catch (Exception error) { Console.Error.WriteLine(error); return 1; }
    }
    static void Run(string runtime) {
        Directory.CreateDirectory(runtime);
        string id = Guid.NewGuid().ToString("N");
        IntPtr desktop = CreateDesktop("SpotifyBarTest" + id, IntPtr.Zero, IntPtr.Zero, 0, 0x01ff, IntPtr.Zero);
        if (desktop == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateDesktop");
        EnterDesktop(desktop);
        var wc = new WNDCLASS { className="Chrome_WidgetWin_1", procedure=Proc, instance=GetModuleHandle(null) };
        Check(RegisterClass(ref wc) != 0, "Cannot register private fixture class");
        IntPtr player = NewWindow(wc.className, "Spotify Premium", 0);
        IntPtr tool = NewWindow(wc.className, "Spotify tool window", 0x80);
        ShowWindow(tool, 4);
        string starts=Path.Combine(runtime, "starts"), stops=Path.Combine(runtime, "stops");
        File.WriteAllText(Path.Combine(runtime,"SpotifyBar.ps1"), @"
$signal = [Threading.EventWaitHandle]::OpenExisting($env:SPOTIFYBAR_STOP_EVENT)
[IO.File]::AppendAllText((Join-Path $PSScriptRoot starts),'x')
$signal.WaitOne() | Out-Null
[IO.File]::AppendAllText((Join-Path $PSScriptRoot stops),'x')
$signal.Dispose()");
        Func<string,long> count = f => File.Exists(f) ? new FileInfo(f).Length : 0;
        string helperEvent = @"Local\SpotifyBar.Helper." + id;
        using (var finishHelper=new EventWaitHandle(false,EventResetMode.ManualReset,helperEvent))
        using (var stop=new AutoResetEvent(false))
        using (var wake=new AutoResetEvent(false)) {
            var procInfo = new ProcessStartInfo(System.Reflection.Assembly.GetExecutingAssembly().Location, "/helper " + helperEvent);
            procInfo.UseShellExecute=false; procInfo.CreateNoWindow=true;
            helper=Process.Start(procInfo);
            var candidates = new HashSet<int> { self, helper.Id };
            int checks = 0;
            Exception failure=null;
            var monitor = new Thread(delegate() {
                try {
                    EnterDesktop(desktop);
                    Launcher.Follow(runtime, delegate {
                        int result = Launcher.FindPlayerWindowProcess(candidates);
                        if (result != 0 && result != self) throw new Exception("Observer selected a windowless helper");
                        Interlocked.Increment(ref checks);
                        return result;
                    }, @"Local\SpotifyBar.ChildTest." + id,stop,wake);
                } catch(Exception e) { failure=e; }
            });
            monitor.Start();
            try {
                Until(delegate{return count(starts)==1;}, "Widget did not start while existing player was tray-hidden");
                ShowWindow(player, 4);
                ShowWindow(player, 7);
                Check(IsIconic(player),"Fixture did not minimize");
                int before=Volatile.Read(ref checks);
                Until(delegate{return Volatile.Read(ref checks)>=before+2;}, "Observer stalled while minimized");
                Check(count(stops)==0,"Minimizing closed the widget");
                Console.WriteLine("通过：托盘隐藏时冷启动、显示和最小化。");
                ShowWindow(player,0);
                before=Volatile.Read(ref checks);
                Until(delegate{return Volatile.Read(ref checks)>=before+2;}, "Observer stalled on hidden player");
                Check(count(stops)==0 && count(starts)==1, "Hiding the existing player HWND closed or restarted the widget");
                Check(!helper.HasExited,"Unexpected helper exit");
                ShowWindow(player,4);
                before=Volatile.Read(ref checks);
                Until(delegate{return Volatile.Read(ref checks)>=before+2;}, "Observer stalled on restored player");
                Check(count(stops)==0 && count(starts)==1, "Restoring the player restarted the widget");
                Check(DestroyWindow(player),"Cannot close player window");
                player=IntPtr.Zero;
                Until(delegate{return count(stops)==1;}, "Destroyed window with lingering helper left widget alive");
                player=NewWindow(wc.className,"A different song",0);
                ShowWindow(player,4);
                Until(delegate{return count(starts)==2;}, "New player HWND did not restart widget");
            } finally {
                stop.Set();
                Until(delegate{return !monitor.IsAlive;}, "Observer did not stop");
                finishHelper.Set();
                helper.WaitForExit(4000); helper.Dispose();
                if (player!=IntPtr.Zero) DestroyWindow(player);
                DestroyWindow(tool);
            }
            if(failure!=null) throw failure;
            Check(count(stops)==2,"Test widget leaked after monitor quit");
            Console.WriteLine("通过：托盘隐藏与恢复保留同一桌面栏，退出后收起，重开后恢复。");
        }
    }
}
