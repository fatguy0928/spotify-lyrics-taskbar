# Position the WPF window against Explorer's primary taskbar. The Win32 calls
# use screen pixels. Windows UI Automation also returns physical pixel bounds.
if (-not ('SpotifyBar.TaskbarPlacement' -as [type])) {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
    $placementReferences = @(
        [System.Windows.Automation.AutomationElement].Assembly.Location
        [System.Windows.Automation.ControlType].Assembly.Location
        [System.Windows.Rect].Assembly.Location
        'System.dll'
    ) | Select-Object -Unique
    Add-Type -ErrorAction Stop -ReferencedAssemblies $placementReferences -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Threading;

namespace SpotifyBar {
    public static class TaskbarPlacement {
        [StructLayout(LayoutKind.Sequential)]
        struct RECT {
            public int L, T, R, B;
            public int Width { get { return R - L; } }
            public int Height { get { return B - T; } }
        }
        [StructLayout(LayoutKind.Sequential)]
        struct MONITORINFO { public int size; public RECT bounds, work; public int flags; }
        [StructLayout(LayoutKind.Sequential)]
        struct POINT { public int x, y; }
        [DllImport("user32")] static extern IntPtr WindowFromPoint(POINT point);
        [DllImport("user32")] static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
        [DllImport("user32", CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string name);
        [DllImport("user32", CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string name);
        [DllImport("user32")] static extern bool GetWindowRect(IntPtr w, out RECT rect);
        [DllImport("user32")] static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
        [DllImport("user32")] static extern bool GetMonitorInfo(IntPtr mon, ref MONITORINFO info);
        [DllImport("user32")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32")] static extern bool SetForegroundWindow(IntPtr w);
        [DllImport("user32")] static extern bool PostMessage(IntPtr w, uint message, IntPtr wp, IntPtr lp);
        [DllImport("user32", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr w, StringBuilder cls, int max);
        [DllImport("user32")] static extern int GetWindowLong(IntPtr w, int index);
        [DllImport("user32")] static extern int SetWindowLong(IntPtr w, int index, int value);
        [DllImport("user32")] static extern bool IsWindowVisible(IntPtr w);
        [DllImport("user32")] static extern IntPtr GetWindow(IntPtr w, uint command);
        [DllImport("user32")] static extern bool ShowWindow(IntPtr w, int command);
        [DllImport("user32")] static extern bool SetWindowPos(IntPtr w, IntPtr after, int x, int y, int width, int height, uint flags);
        [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("user32")] static extern uint GetDpiForWindow(IntPtr w);
        delegate void WinEventCallback(IntPtr hook, uint evt, IntPtr hwnd, int obj, int child, uint thread, uint time);
        [DllImport("user32")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr module, WinEventCallback callback, uint process, uint thread, uint flags);
        [DllImport("user32")] static extern bool UnhookWinEvent(IntPtr hook);
        const uint ForegroundChanged = 0x0003;
        const uint WindowsReordered = 0x8004;
        const uint WindowMoved = 0x800B;
        const uint SkipOwnProcess = 0x0002; // Out-of-context delivery on the installing thread.
        static readonly uint[] visibilityEvents = { ForegroundChanged, WindowsReordered, WindowMoved };
        static readonly WinEventCallback visibilityCallback = OnVisibilityEvent;
        static readonly List<IntPtr> visibilityHooks = new List<IntPtr>();
        static DispatcherOperation pendingVisibility;
        static IntPtr watchedWindow;

        static readonly object lockObject = new object();
        static IntPtr sampledBar;
        static RECT sampledBounds;
        static bool sampling;
        static DateTime nextSample, sampleTime;
        static List<RECT> sampledControls;
        static readonly Stopwatch layoutWait = new Stopwatch();
        static readonly Stopwatch clearSince = new Stopwatch();
        const int RestoreDelayMs = 200;
        static bool suppressed;
        public static bool Suppressed { get { return suppressed; } }
        static IntPtr menuOwner;

        public static void StartVisibilityWatch(IntPtr window) {
            if (window == IntPtr.Zero || watchedWindow != IntPtr.Zero) return;
            watchedWindow = window;
            foreach (uint evt in visibilityEvents) {
                IntPtr hook = SetWinEventHook(evt, evt, IntPtr.Zero, visibilityCallback, 0, 0, SkipOwnProcess);
                if (hook != IntPtr.Zero) visibilityHooks.Add(hook);
            }
        }

        public static void StopVisibilityWatch() {
            watchedWindow = IntPtr.Zero;
            foreach (IntPtr hook in visibilityHooks) UnhookWinEvent(hook);
            visibilityHooks.Clear();
            if (pendingVisibility != null) pendingVisibility.Abort();
            pendingVisibility = null;
        }

        static void OnVisibilityEvent(IntPtr hook, uint evt, IntPtr hwnd, int obj, int child, uint thread, uint time) {
            if (watchedWindow == IntPtr.Zero || obj != 0 || child != 0 || pendingVisibility != null) return;
            if (evt == WindowMoved && hwnd != GetForegroundWindow() && hwnd != FindWindow("Shell_TrayWnd", null)) return;
            // Leave the native callback before changing the widget's visibility.
            pendingVisibility = Dispatcher.CurrentDispatcher.BeginInvoke(DispatcherPriority.Send, new Action(delegate {
                pendingVisibility = null;
                // An event can hide the widget. The regular visibility tick handles restoration.
                Update(watchedWindow, null, true);
            }));
        }

        public static bool BeginMenu(IntPtr window) {
            // The taskbar strip normally declines focus. A popup opened by a
            // background window cannot reliably receive outside-click dismissal.
            menuOwner = window;
            SetWindowLong(window, -20, GetWindowLong(window, -20) & ~0x08000000);
            SetForegroundWindow(window);
            if (GetForegroundWindow() == window) return true;
            EndMenu(window);
            return false;
        }
        public static void EndMenu(IntPtr window) {
            menuOwner = IntPtr.Zero;
            SetWindowLong(window, -20, GetWindowLong(window, -20) | 0x08000000);
            PostMessage(window, 0, IntPtr.Zero, IntPtr.Zero);
        }

        // Request only interactive elements in Explorer's subtree, in one
        // cross-process batch. Slow providers must never block playback clicks.
        static List<RECT> ReadControls(IntPtr taskbar) {
            AutomationElement root = AutomationElement.FromHandle(taskbar);
            ControlType[] types = { ControlType.Button, ControlType.CheckBox, ControlType.RadioButton,
                ControlType.SplitButton, ControlType.ListItem, ControlType.TabItem, ControlType.MenuItem,
                ControlType.Edit, ControlType.Hyperlink, ControlType.ComboBox, ControlType.Slider };
            Condition[] filters = Array.ConvertAll(types, t => (Condition)new PropertyCondition(AutomationElement.ControlTypeProperty, t));
            List<RECT> boxes = new List<RECT>();
            CacheRequest request = new CacheRequest();
            request.Add(AutomationElement.BoundingRectangleProperty);
            request.Add(AutomationElement.IsOffscreenProperty);
            using (request.Activate()) {
                foreach (AutomationElement item in root.FindAll(TreeScope.Descendants, new OrCondition(filters))) {
                    var r = item.Cached.BoundingRectangle;
                    if (!r.IsEmpty && r.Width > 1 && r.Height > 1 && !item.Cached.IsOffscreen) {
                        boxes.Add(new RECT { L=(int)Math.Floor(r.Left), T=(int)Math.Floor(r.Top),
                            R=(int)Math.Ceiling(r.Right), B=(int)Math.Ceiling(r.Bottom) });
                    }
                }
            }
            return boxes;
        }

        static List<RECT> Controls(IntPtr bar, RECT bounds) {
            lock (lockObject) {
                DateTime now = DateTime.UtcNow;
                bool matches = bar == sampledBar && bounds.L == sampledBounds.L && bounds.R == sampledBounds.R &&
                               bounds.T == sampledBounds.T && bounds.B == sampledBounds.B;
                if (!sampling && (!matches || now >= nextSample)) {
                    sampling = true;
                    ThreadPool.QueueUserWorkItem(delegate {
                        List<RECT> result = null;
                        try { result = ReadControls(bar); }
                        catch (Exception) { /* Explorer can restart or rebuild its taskbar at any time. */ }
                        lock (lockObject) {
                            sampledControls = result; sampledBar = bar; sampledBounds = bounds;
                            sampleTime = DateTime.UtcNow; nextSample = sampleTime.AddSeconds(2);
                            sampling = false;
                        }
                    });
                }
                if (!matches || sampledControls == null || (now - sampleTime).TotalSeconds > 6) return null;
                return new List<RECT>(sampledControls);
            }
        }

        static bool CoveredByFullscreen(IntPtr fg, IntPtr bar, RECT screen, RECT taskbar) {
            RECT r;
            if (fg == IntPtr.Zero || fg == bar || !GetWindowRect(fg, out r)) return false;
            if (r.L > screen.L || r.T > screen.T || r.R < screen.R || r.B < screen.B) return false;
            // Maximized framed windows can extend past the work area.
            if ((GetWindowLong(fg, -16) & 0x00C00000) == 0x00C00000) return false;
            var cls = new StringBuilder(256);
            GetClassName(fg, cls, cls.Capacity);
            if (cls.ToString() == "Progman" || cls.ToString() == "WorkerW") return false;

            // A borderless maximized window can span the monitor *behind* Explorer.
            // Probe the exposed strip, skipping points occupied by unrelated overlays.
            int l = Math.Max(taskbar.L, screen.L), t = Math.Max(taskbar.T, screen.T);
            int w = Math.Min(taskbar.R, screen.R) - l, h = Math.Min(taskbar.B, screen.B) - t;
            bool foregroundHit = false;
            for (int i = 1; w > 0 && h > 0 && i < 10; i += 2) {
                var pt = new POINT { x = l + (w >= h ? w * i / 10 : w / 2),
                                     y = t + (w >= h ? h / 2 : h * i / 10) };
                IntPtr hit = GetAncestor(WindowFromPoint(pt), 2); // GA_ROOT
                if (hit == bar) return false;
                if (hit == fg) foregroundHit = true;
            }
            // If every point is covered (including by this widget), compare the two
            // actual windows. Our own topmost status must never veto fullscreen hiding.
            return foregroundHit || !BarIsOver(fg, bar);
        }

        public const int MinWidth = 220, MaxWidth = 640, DefaultWidth = 301;
        public static int PreferredWidth = DefaultWidth;
        public static int AppliedWidth { get; private set; }

        // Keep the selected edge stable as the slider moves. A smaller gap
        // can temporarily constrain the widget without changing the preference.
        static int? FreeX(RECT bar, List<RECT> items, ref int width, int minimum, int gap, bool right) {
            if (items == null) return null;
            items.RemoveAll(r => r.B <= bar.T || r.T >= bar.B || r.R <= bar.L || r.L >= bar.R);
            if (items.Count < 2) return null;
            items.Sort((a,b) => a.L.CompareTo(b.L));
            int cursor = bar.L + gap;
            int? answer = null;
            int available = 0;
            items.Add(new RECT { L=bar.R, R=bar.R });
            foreach (RECT r in items) {
                int end = Math.Min(bar.R, r.L) - gap;
                if (end - cursor >= minimum) {
                    available = Math.Min(width, end - cursor);
                    answer = right ? end - available : cursor;
                    if (!right) break;
                }
                cursor = Math.Max(cursor, r.R + gap);
            }
            if (answer.HasValue) width = available;
            return answer;
        }

        static bool BarIsOver(IntPtr window, IntPtr bar) {
            IntPtr h = GetWindow(window, 3); // GW_HWNDPREV
            for (int n = 0; h != IntPtr.Zero && n < 256; ++n, h = GetWindow(h, 3))
                if (h == bar) return true;
            return false;
        }

        public static bool Update(IntPtr window, string anchor, bool visibilityOnly) {
            if (window == IntPtr.Zero) return false;
            IntPtr oldContext = IntPtr.Zero;
            try {
                oldContext = SetThreadDpiAwarenessContext(new IntPtr(-4));
                return Position(window, anchor, visibilityOnly);
            } finally {
                if (oldContext != IntPtr.Zero) SetThreadDpiAwarenessContext(oldContext);
            }
        }

        static bool Position(IntPtr window, string anchor, bool visibilityOnly) {
            if (menuOwner == window) return false;
            IntPtr bar = FindWindow("Shell_TrayWnd", null);
            RECT taskbar;
            if (bar == IntPtr.Zero || !GetWindowRect(bar, out taskbar)) return false;
            MONITORINFO info = new MONITORINFO();
            info.size = Marshal.SizeOf(typeof(MONITORINFO));
            if (!GetMonitorInfo(MonitorFromWindow(bar, 2), ref info)) return false;
            RECT screen = info.bounds;
            bool horizontal = taskbar.Width >= taskbar.Height;
            int shown = horizontal ? Math.Min(taskbar.B, screen.B) - Math.Max(taskbar.T, screen.T)
                                   : Math.Min(taskbar.R, screen.R) - Math.Max(taskbar.L, screen.L);
            if (!IsWindowVisible(bar) || shown < Math.Max(4, (horizontal ? taskbar.Height : taskbar.Width) / 2)
                    || CoveredByFullscreen(GetForegroundWindow(), bar, screen, taskbar)) {
                if (IsWindowVisible(window)) { ShowWindow(window, 0); suppressed = true; }
                clearSince.Reset();
                layoutWait.Reset();
                return false;
            }
            if (anchor == null) return false;
            if (suppressed) {
                // Fullscreen transitions can briefly expose Explorer before settling.
                if (!clearSince.IsRunning) clearSince.Start();
                if (clearSince.ElapsedMilliseconds < RestoreDelayMs) return false;
            }
            // The fast visibility tick skips Explorer UI Automation and positioning
            // unless the widget needs to be restored.
            if (visibilityOnly && !suppressed) return false;
            RECT widget;
            if (!GetWindowRect(window, out widget) || widget.Width <= 0 || widget.Height <= 0) return false;
            int style = GetWindowLong(window, -20);
            int wanted = (style | 0x08000080) & ~0x00040000; // WS_EX_NOACTIVATE | TOOLWINDOW
            if (wanted != style) SetWindowLong(window, -20, wanted);
            int gap = Math.Max(3, (int)Math.Round(5 * GetDpiForWindow(bar) / 96.0));
            double scale = GetDpiForWindow(window) / 96.0;
            if (scale <= 0) return false;
            int width = Math.Min(screen.Width - 2 * gap, (int)Math.Round(PreferredWidth * scale));
            bool right = String.Equals(anchor, "Right", StringComparison.OrdinalIgnoreCase);
            bool above = String.Equals(anchor, "Above", StringComparison.OrdinalIgnoreCase);
            int? free = null;
            if (horizontal && !above && widget.Height <= taskbar.Height) {
                List<RECT> boxes = Controls(bar, taskbar);
                if (boxes != null && boxes.Count >= 2) {
                    // The tray also owns click targets without automation peers.
                    RECT tray;
                    IntPtr notify = FindWindowEx(bar, IntPtr.Zero, "TrayNotifyWnd", null);
                    if (notify != IntPtr.Zero && GetWindowRect(notify, out tray)) {
                        // If Explorer returned only tray children, the app-button cluster is unknown.
                        if (!boxes.Exists(r => r.R <= tray.L || r.L >= tray.R)) boxes.Clear();
                        else boxes.Add(tray);
                    }
                    free = FreeX(taskbar, boxes, ref width, (int)Math.Round(MinWidth * scale), gap, right);
                }
                if (boxes == null || boxes.Count < 2) {
                    // A cold or temporarily incomplete Explorer sample says nothing
                    // about available space. Keep the current position while it loads.
                    if (!layoutWait.IsRunning) layoutWait.Start();
                    if (layoutWait.ElapsedMilliseconds < 3000) return false;
                } else {
                    layoutWait.Reset();
                }
            } else layoutWait.Reset();
            int x, y;
            if (free.HasValue) {
                x = free.Value;
                y = taskbar.T + (taskbar.Height - widget.Height) / 2;
            } else {
                RECT work = info.work;
                x = right ? work.R - gap - width : work.L + gap;
                y = work.B - gap - widget.Height;
                if (horizontal && taskbar.T > screen.T + screen.Height / 2)
                    y = taskbar.T - gap - widget.Height;
                else if (horizontal) y = taskbar.B + gap;
                else if (taskbar.L <= screen.L + screen.Width / 2) x = taskbar.R + gap;
                else x = taskbar.L - gap - width;
                x = Math.Max(screen.L, Math.Min(x, screen.R - width));
                y = Math.Max(screen.T, Math.Min(y, screen.B - widget.Height));
            }
            bool raise = (GetWindowLong(window, -20) & 8) == 0 || BarIsOver(window, bar);
            if (widget.L != x || widget.T != y || widget.Width != width || suppressed || raise) {
                uint flags = 0x0010u; // Move and resize together, without activating.
                if (widget.Width == width) flags |= 0x0001u;
                if (!raise) flags |= 0x0004u;
                if (suppressed) flags |= 0x0040u;
                if (!SetWindowPos(window, new IntPtr(-1), x, y, width, widget.Height, flags)) return false;
            }
            AppliedWidth = (int)Math.Round(width / scale);
            suppressed = false;
            return true;
        }
    }
}
'@
}

function Update-SpotifyBarPlacement {
    param(
        [Parameter(Mandatory)] $Window,
        [ValidateSet('Auto','Left','Right','Above')][string] $Anchor = 'Auto',
        [switch] $VisibilityOnly
    )
    $handle = [System.Windows.Interop.WindowInteropHelper]::new($Window).Handle
    if ([SpotifyBar.TaskbarPlacement]::Update($handle, $Anchor, $VisibilityOnly.IsPresent) -and $Window.Opacity -eq 0) {
        $Window.Opacity = 1
    }
}

function Set-SpotifyBarVisibilityWatch($Window, [switch]$Stop) {
    if ($Stop) {
        [SpotifyBar.TaskbarPlacement]::StopVisibilityWatch()
    } else {
        $handle = [System.Windows.Interop.WindowInteropHelper]::new($Window).Handle
        [SpotifyBar.TaskbarPlacement]::StartVisibilityWatch($handle)
    }
}
