using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

// Exercise the production observer and an owned, real PowerShell fixture.
// A synthetic Spotify PID lets the test change sessions without touching Spotify.
internal static class CheckFollow
{
    static void Until(Func<bool> ready, string label)
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < TimeSpan.FromSeconds(10)) { if (ready()) return; Thread.Sleep(50); }
        throw new Exception("Timed out: " + label);
    }
    static int Main(string[] args)
    {
        string runtime = Path.GetFullPath(args[0]);
        Directory.CreateDirectory(runtime);
        string starts = Path.Combine(runtime, "starts");
        string stops = Path.Combine(runtime, "stops");
        string dismiss = Path.Combine(runtime, "dismiss");
        string crash = Path.Combine(runtime, "crash");
        int playerId = 0;
        File.WriteAllText(Path.Combine(runtime, "SpotifyBar.ps1"), @"
$e = [Threading.EventWaitHandle]::OpenExisting($env:SPOTIFYBAR_STOP_EVENT)
[IO.File]::AppendAllText((Join-Path $PSScriptRoot starts),""1"")
$code = 0
while (-not $e.WaitOne(50)) {
    if ([IO.File]::Exists((Join-Path $PSScriptRoot dismiss))) { $code = 42; break }
    if ([IO.File]::Exists((Join-Path $PSScriptRoot crash))) { $code = 1; break }
}
[IO.File]::AppendAllText((Join-Path $PSScriptRoot stops),""1"")
$e.Dispose()
exit $code");
        using (var stop = new AutoResetEvent(false))
        using (var wake = new AutoResetEvent(false))
        {
            string sig = @"Local\SpotifyBar.Follow.Test." + Guid.NewGuid().ToString("N");
            Exception workerFailure = null;
            var worker = new Thread(delegate() {
                try { Launcher.Follow(runtime, delegate { return Volatile.Read(ref playerId); }, sig, stop, wake); }
                catch (Exception e) { workerFailure = e; }
            });
            worker.Start();
            Func<string,int> count = p => File.Exists(p) ? (int)new FileInfo(p).Length : 0;
            try
            {
                Thread.Sleep(1250); if (count(starts) != 0) throw new Exception("Started without Spotify");
                Volatile.Write(ref playerId, 101);
                Until(delegate { return count(starts)==1; }, "first start");
                File.WriteAllText(dismiss, "");
                Until(delegate { return count(stops)==1; }, "manual dismissal");
                File.Delete(dismiss);
                Thread.Sleep(1550); if (count(starts)!=1) throw new Exception("Resurrected dismissed window");
                wake.Set();
                Until(delegate { return count(starts)==2; }, "explicit reopen");
                File.WriteAllText(crash, "");
                Until(delegate { return count(stops)==2; }, "unexpected exit");
                File.Delete(crash);
                Until(delegate { return count(starts)==3; }, "recovery after unexpected exit on same Spotify PID");
                File.WriteAllText(dismiss, "");
                Until(delegate { return count(stops)==3; }, "second dismissal");
                File.Delete(dismiss);
                Thread.Sleep(1550); if (count(starts)!=3) throw new Exception("Resurrected dismissed window after recovery");
                // Spotify can completely restart between two samples without an intervening 0.
                Volatile.Write(ref playerId, 102);
                Until(delegate { return count(starts)==4; }, "new PID after dismissal without an observed idle sample");
                Volatile.Write(ref playerId, 0);
                Until(delegate { return count(stops)==4; }, "Spotify exit");
                Volatile.Write(ref playerId, 103);
                Until(delegate { return count(starts)==5; }, "Spotify restart");
            }
            finally { stop.Set(); if (!worker.Join(5000)) throw new Exception("Monitor shutdown failed"); }
            if (workerFailure != null) throw workerFailure;
            if (count(stops)!=5) throw new Exception("Orphan child");
        }
        Console.WriteLine("通过：监听器等待、启动、主动隐藏、重新打开、崩溃恢复、快速重启和退出清理。");
        return 0;
    }
}
