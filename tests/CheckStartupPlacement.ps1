$Source = Join-Path $PSScriptRoot '../src'
$ErrorActionPreference = 'Stop'
$scriptText = [IO.File]::ReadAllText((Resolve-Path (Join-Path $Source 'Placement.ps1')))
$csharp = [regex]::Match($scriptText,"(?s)-TypeDefinition @'\r?\n(.*?)\r?\n'@").Groups[1].Value
if (!$csharp) { throw 'Missing native placement class' }
$wrapper = $scriptText.Substring($scriptText.IndexOf('function Update-SpotifyBarPlacement'))
$handleExpr = '[System.Windows.Interop.WindowInteropHelper]::new($Window).Handle'
if (!$wrapper.Contains($handleExpr)) { throw 'Update the fixture to provide the test window handle.' }
$wrapper = $wrapper.Replace($handleExpr,'[IntPtr]1')
$view = [xml][IO.File]::ReadAllText((Resolve-Path (Join-Path $Source 'Bar.xaml')))
$initialOpacity = $view.DocumentElement.GetAttribute('Opacity')
if (!$initialOpacity) { $initialOpacity = '1' }

# Keep the production cache, worker, startup gate, placement math, wrapper and XAML
# default opacity. Replace only Win32 / Explorer input and output surfaces.
$fakeNative = @'
namespace SpotifyBar {
    public static partial class TaskbarPlacement {
        public static int X = -16000, Y = -16000, Width = 301;
        public static uint Dpi = 96;
        public static bool MeasureNoSpace, WidgetVisible = true;
        public static bool CoverTaskbar, Framed;
        public static int Started;
        static WinEventCallback foregroundCallback;
        public static int ActiveHooks;
        static IntPtr SetWinEventHook(uint min,uint max,IntPtr module,WinEventCallback callback,uint process,uint thread,uint flags) {
            if (min == ForegroundChanged) foregroundCallback = callback;
            ActiveHooks++;
            return (IntPtr)min;
        }
        static bool UnhookWinEvent(IntPtr hook) {
            if (hook == (IntPtr)ForegroundChanged) foregroundCallback = null;
            ActiveHooks--;
            return true;
        }
        public static void EmitForegroundChanged() {
            foregroundCallback((IntPtr)ForegroundChanged,ForegroundChanged,(IntPtr)3,0,0,0,0);
            var frame = new DispatcherFrame();
            Dispatcher.CurrentDispatcher.BeginInvoke(DispatcherPriority.Background, new Action(delegate { frame.Continue = false; }));
            Dispatcher.PushFrame(frame);
        }
        public static readonly System.Threading.ManualResetEvent Release = new System.Threading.ManualResetEvent(false);
        static RECT Box(int l, int t, int r, int b) {return new RECT{L=l,T=t,R=r,B=b};}
        static IntPtr FindWindow(string c,string t) {return (IntPtr)2;}
        static IntPtr FindWindowEx(IntPtr p,IntPtr a,string c,string t) {return IntPtr.Zero;}
        static bool GetWindowRect(IntPtr h,out RECT r) {
            r = h==(IntPtr)2 ? Box(0,952,1600,1000) :
                h==(IntPtr)3 ? Box(0,0,1600,1000) : Box(X,Y,X+Width,Y+40);
            return true;
        }
        static IntPtr MonitorFromWindow(IntPtr h,uint f) {return (IntPtr)4;}
        static bool GetMonitorInfo(IntPtr h,ref MONITORINFO i) {i.bounds=Box(0,0,1600,1000);i.work=Box(0,0,1600,952);return true;}
        static IntPtr GetForegroundWindow(){return (IntPtr)3;}
        static IntPtr WindowFromPoint(POINT p){return CoverTaskbar ? (IntPtr)3 : (IntPtr)2;}
        static IntPtr GetAncestor(IntPtr h,uint f){return h;}
        static int GetClassName(IntPtr h,StringBuilder cls,int max){cls.Append("TestWindow");return cls.Length;}
        static int GetWindowLong(IntPtr h,int i){return i == -16 && Framed ? 0x00C00000 : 0x08000088;}
        static int SetWindowLong(IntPtr h,int i,int v){return 0;}
        static bool IsWindowVisible(IntPtr h){return h!=(IntPtr)1 || WidgetVisible;}
        static IntPtr GetWindow(IntPtr h,uint c){return IntPtr.Zero;}
        static bool ShowWindow(IntPtr h,int s){WidgetVisible=s!=0;return true;}
        static bool SetWindowPos(IntPtr h,IntPtr a,int x,int y,int w,int b,uint f){
            if ((f&1)==0) { if (b!=40) throw new Exception("Height changed"); Width=w; }
            X=x;Y=y;if((f&64)!=0)WidgetVisible=true;return true;
        }
        static IntPtr SetThreadDpiAwarenessContext(IntPtr c){return IntPtr.Zero;}
        static uint GetDpiForWindow(IntPtr h){return Dpi;}
        static List<RECT> ReadControls(IntPtr taskbar) {
            System.Threading.Interlocked.Increment(ref Started);
            if (!Release.WaitOne(10000)) throw new System.TimeoutException();
            return new List<RECT>{Box(0,952,MeasureNoSpace?1200:290,1000), Box(1220,952,1600,1000)};
        }
    }
}
'@
$csharp = $csharp.Replace('public static class TaskbarPlacement','public static partial class TaskbarPlacement')
$nativeNames = 'FindWindow|FindWindowEx|GetWindowRect|MonitorFromWindow|GetMonitorInfo|GetForegroundWindow|WindowFromPoint|GetAncestor|GetClassName|GetWindowLong|SetWindowLong|IsWindowVisible|GetWindow|ShowWindow|SetWindowPos|SetThreadDpiAwarenessContext|GetDpiForWindow|SetWinEventHook|UnhookWinEvent'
$csharp = [regex]::Replace($csharp, "(?m)^\s*\[DllImport\([^\r\n]+?static extern \w+ ($nativeNames)\([^\r\n]+?;\r?$", '')
$csharp = [regex]::Replace($csharp,'(?ms)^        static List<RECT> ReadControls\(IntPtr taskbar\).*?^        }\r?$','')
$csharp += [Environment]::NewLine + $fakeNative
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,WindowsBase
$refs = @([Windows.Automation.AutomationElement].Assembly.Location,[Windows.Automation.ControlType].Assembly.Location,[Windows.Rect].Assembly.Location,'System.dll')

function Test-FirstPlacement([string]$case,[string]$anchor,[bool]$crowded,[int]$wantX,[int]$wantY) {
    $ns = 'ColdPlacement' + $case
    $built = @(Add-Type -TypeDefinition $csharp.Replace('namespace SpotifyBar {',"namespace $ns {") -ReferencedAssemblies $refs -PassThru)
    $cls = $built | Where-Object FullName -eq "$ns.TaskbarPlacement"
    $cls::MeasureNoSpace = $crowded
    . ([scriptblock]::Create($wrapper.Replace('SpotifyBar.TaskbarPlacement',"$ns.TaskbarPlacement")))
    $w=[pscustomobject]@{Opacity=[double]$initialOpacity}
    function Frame {
        $null = Update-SpotifyBarPlacement -Window $w -Anchor $anchor
        if ($w.Opacity -gt 0 -and $cls::WidgetVisible -and $cls::X -ge 0 -and $cls::Y -ge 0) {return "$($cls::X),$($cls::Y)"}
        return 'hidden'
    }
    try {
        $first = Frame
        if ($anchor -eq 'Above') {
            if ($first -ne "$wantX,$wantY" -or $cls::Started -ne 0) {throw "Manual Above first frame was $first"}
            "通过：$case 第一次定位为 $first"
            return
        }
        if ($first -ne 'hidden') {throw "$case exposed intermediate first frame at $first"}
        Start-Sleep -Milliseconds 300
        $delayed = Frame
        if ($delayed -ne 'hidden') {throw "$case exposed intermediate frame during UIA delay: $delayed"}
        if ($case -eq 'Timeout') {
            $elapsed = [Diagnostics.Stopwatch]::StartNew()
            do {
                $next=Frame
                if ($next -ne 'hidden') { break }
                Start-Sleep -Milliseconds 30
            } while ($elapsed.Elapsed.TotalSeconds -lt 4)
            if ($next -ne "$wantX,$wantY" -or $elapsed.Elapsed.TotalMilliseconds -lt 2000) {throw "Unexpected unavailable-Explorer fallback: $next"}
            "通过：$case 在定位超时后显示在 $next"
            return
        }
        $cls::Release.Set() | Out-Null
        $elapsed=[Diagnostics.Stopwatch]::StartNew()
        do {
            $next=Frame
            if ($next -eq "$wantX,$wantY") {break}
            if ($next -ne 'hidden') {throw "$case wrong first visible frame: $next"}
            Start-Sleep -Milliseconds 20
        } while ($elapsed.Elapsed.TotalSeconds -lt 4)
        if ($next -ne "$wantX,$wantY") {throw "$case timed out with $next"}
        if ($case -eq 'Right') {
            $cls::PreferredWidth = 480
            if ((Frame) -ne '735,956' -or $cls::Width -ne 480) {throw 'Right edge moved on resize'}
            $cls::PreferredWidth = 640
            $cls::Dpi = 144
            if ((Frame) -ne '298,956' -or $cls::Width -ne 914 -or $cls::AppliedWidth -ne 609) {throw 'DPI fit failed'}
            $cls::Dpi = 96
            if ((Frame) -ne '575,956' -or $cls::Width -ne 640) {throw 'Preferred size not restored'}
            $cls::PreferredWidth = 220
            if ((Frame) -ne '995,956' -or $cls::Width -ne 220) {throw 'Minimum width failed'}
            '通过：固定右边缘、150% 缩放、空位限制、恢复宽度和最小尺寸。'
        }
        "通过：$case 的启动位置 $first → $delayed → $next"
    } finally {
        [void]$cls::Release.Set()
    }
}
Test-FirstPlacement Right Right $false 914 956
Test-FirstPlacement Auto Auto $false 295 956
Test-FirstPlacement Crowded Right $true 1294 907
Test-FirstPlacement Above Above $false 5 907
Test-FirstPlacement Timeout Right $false 1294 907

$fast = Add-Type -TypeDefinition $csharp.Replace('namespace SpotifyBar {','namespace FastVisibility {') -ReferencedAssemblies $refs -PassThru |
    Where-Object FullName -eq 'FastVisibility.TaskbarPlacement'
$hwnd = [IntPtr]1
if ($fast::Update($hwnd,'Right',$true) -or $fast::X -ne -16000 -or $fast::Started -ne 0) {
    throw 'A visibility check must leave cold-start placement and Explorer sampling to the layout refresh.'
}
$null = $fast::Update($hwnd,'Above',$false)
$fast::CoverTaskbar = $true
$fast::Framed = $true
$null = $fast::Update($hwnd,'Above',$true)
if (!$fast::WidgetVisible) { throw 'A maximized framed window hid the widget.' }
$fast::Framed = $false
$fast::StartVisibilityWatch($hwnd)
try {
    $fast::EmitForegroundChanged()
    if ($fast::WidgetVisible) { throw 'The Windows event did not hide the widget before the timer tick.' }
    foreach ($step in 1..5) {
        $fast::CoverTaskbar = $false
        $fast::EmitForegroundChanged()
        $null = $fast::Update($hwnd,'Above',$true)
        $null = $fast::Update($hwnd,'Above',$false)
        if ($fast::WidgetVisible) { throw "The widget flashed during fullscreen transition $step." }
        $fast::CoverTaskbar = $true
        $fast::EmitForegroundChanged()
    }
} finally {
    $fast::StopVisibilityWatch()
}
if ($fast::ActiveHooks -ne 0) { throw 'Visibility hooks were not released.' }
$fast::CoverTaskbar = $false
$null = $fast::Update($hwnd,'Above',$true)
if ($fast::WidgetVisible) { throw 'The fallback timer restored the widget before the display settled.' }
Start-Sleep -Milliseconds 250
$null = $fast::Update($hwnd,'Above',$true)
if (!$fast::WidgetVisible) { throw 'The fallback timer did not restore the widget after a stable exit.' }
$fast::CoverTaskbar = $true
$null = $fast::Update($hwnd,'Above',$true)
if ($fast::WidgetVisible) { throw 'The fallback timer failed to hide the widget without a Windows event.' }
Write-Output 'PASS: Windows event, five rapid fullscreen transitions, stable restore, fallback timer and maximized window.'
