using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Web.WebView2.Wpf;
using Microsoft.Web.WebView2.Core;

namespace SpotifyBar {
    public sealed class PanelHost {
        readonly WebView2 browser;
        readonly Window panel;
        readonly Uri page;
        readonly Queue<string> messages = new Queue<string>();
        public bool Ready, Pinned, Picking;
        // Keep slider events out of the command queue, even on a fast drag.
        public int PendingWidth;
        public string Error;
        public bool Visible { get { return panel.IsVisible; } }
        public Window Owner { get { return panel; } }
        public string Read() { return messages.Count == 0 ? null : messages.Dequeue(); }

        [DllImport("dwmapi.dll")]
        static extern int DwmSetWindowAttribute(IntPtr handle, int attribute, ref int value, int size);
        public PanelHost(string folder, string data) {
            page = new Uri(Path.GetFullPath(Path.Combine(folder,"Panel.html")));
            browser = new WebView2 {
                CreationProperties = new CoreWebView2CreationProperties {
                    UserDataFolder = Path.Combine(data,"PanelWebView"),
                    BrowserExecutableFolder = null
                },
                AllowExternalDrop = false
            };
            panel = new Window {
                WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize,
                ShowInTaskbar = false, Topmost = true, Title = "Spotify 桌面栏 · 详细面板",
                Background = Brushes.White, Content = browser, Width = 428, Height = 600,
                WindowStartupLocation = WindowStartupLocation.Manual
            };
            panel.SourceInitialized += delegate {
                int round = 2;
                DwmSetWindowAttribute(new WindowInteropHelper(panel).Handle,33,ref round,4);
            };
            panel.Deactivated += delegate { if (!Pinned && !Picking) Hide(); };
            panel.Closing += delegate(object sender, System.ComponentModel.CancelEventArgs e) {
                if (!closing) { e.Cancel = true; Hide(); }
            };
            browser.CoreWebView2InitializationCompleted += Initialized;
            browser.NavigationCompleted += delegate(object sender, CoreWebView2NavigationCompletedEventArgs args) {
                if (!args.IsSuccess) Error = "面板加载失败，" + args.WebErrorStatus;
            };
        }
        bool closing, started;
        void Initialized(object sender, CoreWebView2InitializationCompletedEventArgs args) {
            try {
                if (!args.IsSuccess) { Error = args.InitializationException.Message; return; }
                var core = browser.CoreWebView2;
                core.Settings.AreDefaultContextMenusEnabled = false;
                core.Settings.AreDevToolsEnabled = false;
                core.Settings.AreHostObjectsAllowed = false;
                core.Settings.IsZoomControlEnabled = false;
                core.Settings.AreBrowserAcceleratorKeysEnabled = false;
                core.NewWindowRequested += delegate(object s, CoreWebView2NewWindowRequestedEventArgs e) { e.Handled = true; };
                core.NavigationStarting += delegate(object s, CoreWebView2NavigationStartingEventArgs e) {
                    if (new Uri(e.Uri) != page) e.Cancel = true;
                };
                core.WebMessageReceived += delegate(object s, CoreWebView2WebMessageReceivedEventArgs e) {
                    if (new Uri(e.Source) != page) return;
                    string msg = e.WebMessageAsJson;
                    if (msg.Length > 4096) return;
                    if (msg == "\"ready\"") { Ready = true; return; }
                    if (msg == "\"close\"") { Hide(); return; }
                    if (msg == "\"pin\"") { Pinned = !Pinned; return; }
                    if (msg.StartsWith("\"width:", StringComparison.Ordinal)) {
                        int value;
                        if (Int32.TryParse(msg.Substring(7, msg.Length - 8), out value)) PendingWidth = value;
                        return;
                    }
                    if (messages.Count < 32) messages.Enqueue(msg);
                };
                core.Navigate(page.AbsoluteUri);
            } catch (Exception ex) { Error = ex.GetBaseException().Message; }
        }
        public void Align(Window widget) {
            var root = PresentationSource.FromVisual(widget);
            if (root == null) return;
            var fromPixels = root.CompositionTarget.TransformFromDevice;
            var point = fromPixels.Transform(widget.PointToScreen(new Point(widget.ActualWidth/2,0)));
            var area = SystemParameters.WorkArea;
            panel.Width = Math.Min(428,area.Width - 12);
            panel.Height = Math.Min(610,area.Height - 16);
            panel.Left = Math.Max(area.Left+5,Math.Min(point.X-panel.Width/2,area.Right-panel.Width-5));
            double y = point.Y-panel.Height-9;
            if (y < area.Top && point.Y < area.Top+widget.ActualHeight) y = point.Y+widget.ActualHeight+9;
            panel.Top = Math.Max(area.Top+5,Math.Min(y,area.Bottom-panel.Height-5));
        }
        public void Open(Window widget) {
            Align(widget);
            panel.Show();
            panel.Activate();
            if (!started) {
                started = true;
                browser.EnsureCoreWebView2Async(null);
            }
        }
        public void Send(string json) {
            if (Ready && Visible) browser.CoreWebView2.PostWebMessageAsJson(json);
        }
        public void Hide() {
            if (!panel.IsVisible) return;
            Send("{\"kind\":\"closed\"}");
            panel.Hide();
        }
        public void Dispose() { closing = true; browser.Dispose(); panel.Close(); }
    }
}
