using System;
using System.Collections.Generic;
using System.Drawing;
using System.Threading;
using System.Windows.Forms;

namespace MicsLegacy
{
    /// <summary>
    /// The legacy shell: sidebar over the nine core screens, engine status in
    /// the header, Arabic/English + dark/light toggles persisted through
    /// settings.set, a tray icon, and the custom notification card fed by the
    /// engine's alert notifications.
    /// </summary>
    internal sealed class MainForm : Form
    {
        public readonly RpcClient Rpc = new RpcClient();
        public Dictionary<string, object> Settings = new Dictionary<string, object>();
        public bool SettingsLoaded;

        private readonly Dictionary<string, Screen> _screens =
            new Dictionary<string, Screen>();
        private readonly Dictionary<string, Button> _nav =
            new Dictionary<string, Button>();
        private Panel _content;
        private Label _statusDot, _statusText, _engineInfo;
        private NotifyIcon _tray;
        private string _current = "dashboard";
        private string _pendingScanPath;
        private bool _quitting;
        private int _busy;
        private int _reconnectDelay = 1;
        private System.Windows.Forms.Timer _reconnectTimer;

        private static readonly string[] ScreenKeys =
        {
            "dashboard", "audit", "scanner", "network", "guard",
            "hardening", "intel", "incidents", "settings",
        };

        public MainForm(string scanPath)
        {
            _pendingScanPath = scanPath;
            Text = L.T("app") + " — " + L.T("legacy");
            Icon = Ui.ShieldIcon(32);
            Size = new Size(1180, 760);
            MinimumSize = new Size(920, 600);
            StartPosition = FormStartPosition.CenterScreen;
            Font = Ui.Body;

            BuildShell();
            BuildTray();
            WireRpc();

            Shown += delegate
            {
                SetStatus(L.T("connecting"), false);
                Rpc.ConnectAsync(true);
            };
            FormClosing += OnClosing;
        }

        // ---------- shell ----------

        private void BuildShell()
        {
            Controls.Clear();
            _screens.Clear();
            _nav.Clear();
            BackColor = Ui.P.Bg;
            RightToLeft = L.Rtl ? RightToLeft.Yes : RightToLeft.No;
            RightToLeftLayout = L.Rtl;
            Text = L.T("app") + " — " + L.T("legacy");

            // Header
            var header = new Panel { Dock = DockStyle.Top, Height = 54, BackColor = Ui.P.Panel };
            var brand = Ui.Label("MICS", new Font("Segoe UI", 15f, FontStyle.Bold), Ui.P.Accent);
            brand.Location = new Point(16, 12);
            header.Controls.Add(brand);
            var legacyTag = Ui.Label(L.T("legacy"), Ui.Small, Ui.P.Muted);
            legacyTag.Location = new Point(76, 18);
            header.Controls.Add(legacyTag);
            _statusDot = new Label
            {
                Text = "●", Font = new Font("Segoe UI", 14f), ForeColor = Ui.P.Warn,
                AutoSize = true, Location = new Point(190, 12), BackColor = Color.Transparent,
            };
            header.Controls.Add(_statusDot);
            _statusText = Ui.Label(L.T("connecting"), Ui.Body, Ui.P.Text);
            _statusText.Location = new Point(216, 16);
            header.Controls.Add(_statusText);
            _engineInfo = Ui.Label("", Ui.Small, Ui.P.Muted);
            _engineInfo.Location = new Point(430, 18);
            header.Controls.Add(_engineInfo);

            var headerButtons = new FlowLayoutPanel
            {
                Dock = DockStyle.Right, AutoSize = true, WrapContents = false,
                FlowDirection = FlowDirection.LeftToRight,
                BackColor = Color.Transparent, Padding = new Padding(0, 9, 12, 0),
            };
            var langButton = Ui.Button(L.Rtl ? "English" : "العربية", false);
            langButton.Margin = new Padding(0, 0, 8, 0);
            langButton.Click += delegate { ToggleLanguage(); };
            var themeButton = Ui.Button(Ui.P.Dark ? L.T("light") : L.T("dark"), false);
            themeButton.Margin = new Padding(0, 0, 8, 0);
            themeButton.Click += delegate { ToggleTheme(); };
            var reconnectButton = Ui.Button(L.T("reconnect"), false);
            reconnectButton.Click += delegate { RestartEngine(); };
            headerButtons.Controls.Add(langButton);
            headerButtons.Controls.Add(themeButton);
            headerButtons.Controls.Add(reconnectButton);
            header.Controls.Add(headerButtons);

            // Sidebar
            var sidebar = new Panel
            {
                Dock = DockStyle.Left, Width = 216, BackColor = Ui.P.Panel,
                Padding = new Padding(10, 14, 10, 10),
            };
            var navFlow = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown,
                WrapContents = false, BackColor = Color.Transparent,
            };
            foreach (string key in ScreenKeys)
            {
                string captured = key;
                var button = new Button
                {
                    Text = L.T(key),
                    Font = Ui.Body,
                    Width = 192,
                    Height = 42,
                    TextAlign = L.Rtl ? ContentAlignment.MiddleRight : ContentAlignment.MiddleLeft,
                    FlatStyle = FlatStyle.Flat,
                    Cursor = Cursors.Hand,
                    BackColor = Color.Transparent,
                    ForeColor = Ui.P.Text,
                    UseVisualStyleBackColor = false,
                    Margin = new Padding(0, 0, 0, 4),
                    Padding = new Padding(12, 0, 12, 0),
                };
                button.FlatAppearance.BorderSize = 0;
                button.Click += delegate { Go(captured, false); };
                _nav[key] = button;
                navFlow.Controls.Add(button);
            }
            sidebar.Controls.Add(navFlow);

            // Status bar
            var statusBar = new Panel { Dock = DockStyle.Bottom, Height = 30, BackColor = Ui.P.Panel };
            var statusLabel = Ui.Label("", Ui.Small, Ui.P.Muted);
            statusLabel.Name = "statusLabel";
            statusLabel.Dock = DockStyle.Fill;
            statusLabel.AutoSize = false;
            statusLabel.Padding = new Padding(14, 6, 14, 0);
            statusBar.Controls.Add(statusLabel);

            _content = new Panel { Dock = DockStyle.Fill, BackColor = Ui.P.Bg };

            Controls.Add(_content);
            Controls.Add(sidebar);
            Controls.Add(statusBar);
            Controls.Add(header);

            _screens["dashboard"] = new DashboardScreen(this);
            _screens["audit"] = new AuditScreen(this);
            _screens["scanner"] = new ScannerScreen(this);
            _screens["network"] = new NetworkScreen(this);
            _screens["guard"] = new GuardScreen(this);
            _screens["hardening"] = new HardeningScreen(this);
            _screens["intel"] = new IntelScreen(this);
            _screens["incidents"] = new IncidentsScreen(this);
            _screens["settings"] = new SettingsScreen(this);
            foreach (var screen in _screens.Values)
            {
                screen.Root.Visible = false;
                _content.Controls.Add(screen.Root);
            }
            PaintNav();
            ShowScreen(_current);
        }

        /// <summary>Repaint the whole shell (language/theme/fresh settings)
        /// keeping the current screen.</summary>
        public void RebuildShell(bool refreshCurrent)
        {
            if (InvokeRequired) { BeginInvoke(new Action(delegate { RebuildShell(refreshCurrent); })); return; }
            BuildShell();
            UpdateConnectionUi();
            if (refreshCurrent) _screens[_current].OnShow();
            BuildTrayMenu();
        }

        private void PaintNav()
        {
            foreach (var pair in _nav)
            {
                bool active = pair.Key == _current;
                pair.Value.BackColor = active ? Ui.P.Accent : Color.Transparent;
                pair.Value.ForeColor = active ? Ui.P.OnAccent : Ui.P.Text;
            }
        }

        private void ShowScreen(string key)
        {
            foreach (var pair in _screens) pair.Value.Root.Visible = pair.Key == key;
            PaintNav();
        }

        public void Go(string key, bool runAudit)
        {
            if (InvokeRequired) { BeginInvoke(new Action(delegate { Go(key, runAudit); })); return; }
            _current = key;
            ShowScreen(key);
            if (key == "audit" && runAudit) ((AuditScreen)_screens["audit"]).Run();
            else _screens[key].OnShow();
        }

        // ---------- tray ----------

        private void BuildTray()
        {
            _tray = new NotifyIcon
            {
                Icon = Ui.ShieldIcon(32),
                Text = "MICS — " + L.T("legacy"),
                Visible = true,
            };
            _tray.DoubleClick += delegate { ShowWindow(); };
            BuildTrayMenu();
        }

        private void BuildTrayMenu()
        {
            if (_tray == null) return;
            var menu = new ContextMenuStrip { Font = Ui.Body };
            menu.Items.Add(L.T("show"), null, delegate { ShowWindow(); });
            menu.Items.Add(L.T("startGuard"), null, delegate
            {
                Call("guard.start", null, 30000, delegate { SetStatus(L.T("done"), false); });
            });
            menu.Items.Add(L.T("stopGuard"), null, delegate
            {
                ShowWindow();
                if (Confirm(L.T("stopGuard")))
                    Call("guard.stop", null, 30000, delegate { SetStatus(L.T("done"), false); });
            });
            menu.Items.Add(L.T("testNotify"), null, delegate
            {
                Call("notify.test", null, 30000, delegate { });
            });
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(L.T("exit"), null, delegate { Quit(); });
            _tray.ContextMenuStrip = menu;
        }

        public void ShowWindow()
        {
            if (InvokeRequired) { BeginInvoke(new Action(ShowWindow)); return; }
            Show();
            WindowState = FormWindowState.Normal;
            Activate();
            BringToFront();
        }

        private void OnClosing(object sender, FormClosingEventArgs e)
        {
            if (_quitting) return;
            if (e.CloseReason == CloseReason.UserClosing &&
                J.Bool(Settings, "close_to_tray", false))
            {
                e.Cancel = true;
                Hide();
                return;
            }
            Quit();
        }

        private void Quit()
        {
            if (_quitting) return;
            _quitting = true;
            if (_reconnectTimer != null) _reconnectTimer.Stop();
            if (_tray != null) { _tray.Visible = false; _tray.Dispose(); }
            // Stopping an engine we started must not block the UI thread on a
            // pipe that may already be gone.
            var rpc = Rpc;
            ThreadPool.QueueUserWorkItem(delegate
            {
                rpc.StopOwnEngine();
                rpc.Dispose();
            });
            Application.Exit();
        }

        // ---------- RPC wiring ----------

        private void WireRpc()
        {
            Rpc.Connected += delegate
            {
                BeginInvoke(new Action(delegate
                {
                    _reconnectDelay = 1;
                    UpdateConnectionUi();
                    LoadSettingsThenShow();
                }));
            };
            Rpc.Disconnected += delegate(string reason)
            {
                BeginInvoke(new Action(delegate
                {
                    UpdateConnectionUi();
                    SetStatus(L.T("disconnected") + ": " + reason, true);
                    ScheduleReconnect();
                }));
            };
            Rpc.Notification += delegate(string method, object parameters)
            {
                BeginInvoke(new Action(delegate { OnNotification(method, parameters); }));
            };
        }

        private void OnNotification(string method, object parameters)
        {
            if (method == "alert")
            {
                NotifyCard.Show(parameters, ShowWindow);
                return;
            }
            if (method == "progress")
            {
                ((ScannerScreen)_screens["scanner"]).OnProgress(parameters);
                SetStatus(L.T("progress") + ": " + J.Long(parameters, "pct", 0) + "% " +
                    J.Str(parameters, "detail"), false);
                return;
            }
            if (method == "event")
            {
                string type = J.Str(parameters, "type");
                object data = J.Get(parameters, "data");
                if (type == "settings.changed")
                {
                    var fresh = J.Dict(data);
                    if (fresh != null)
                    {
                        Settings = fresh;
                        SettingsLoaded = true;
                        ApplyAppearanceFromSettings();
                    }
                }
                else if (type == "job_finished")
                {
                    foreach (var screen in _screens.Values) screen.OnJobFinished(data);
                    SetStatus(L.T("jobs") + ": " + J.Str(data, "state"), false);
                }
                else if (type == "activate")
                {
                    ShowWindow();
                    string path = J.Str(data, "path");
                    if (path.Length > 0)
                    {
                        ((ScannerScreen)_screens["scanner"]).SetPath(path);
                        Go("scanner", false);
                    }
                }
            }
        }

        private void LoadSettingsThenShow()
        {
            Call("settings.get", null, 10000, delegate(object r)
            {
                var fresh = J.Dict(r);
                if (fresh != null)
                {
                    Settings = fresh;
                    SettingsLoaded = true;
                    ApplyAppearanceFromSettings();
                }
                if (!string.IsNullOrEmpty(_pendingScanPath))
                {
                    ((ScannerScreen)_screens["scanner"]).SetPath(_pendingScanPath);
                    _pendingScanPath = null;
                    Go("scanner", false);
                }
                else _screens[_current].OnShow();
            });
        }

        private void ScheduleReconnect()
        {
            if (_quitting) return;
            if (_reconnectTimer == null)
            {
                _reconnectTimer = new System.Windows.Forms.Timer();
                _reconnectTimer.Tick += delegate
                {
                    _reconnectTimer.Stop();
                    if (!_quitting && !Rpc.IsConnected) Rpc.ConnectAsync(true);
                };
            }
            _reconnectTimer.Interval = _reconnectDelay * 1000;
            _reconnectDelay = Math.Min(10, _reconnectDelay * 2);
            _reconnectTimer.Start();
        }

        /// <summary>Reconnect now; when this app owns the engine, stop it
        /// first so the reconnect really is a restart.</summary>
        public void RestartEngine()
        {
            SetStatus(L.T("connecting"), false);
            if (_reconnectTimer != null) _reconnectTimer.Stop();
            _reconnectDelay = 1;
            if (Rpc.OwnsEngine && Rpc.IsConnected)
            {
                ThreadPool.QueueUserWorkItem(delegate
                {
                    Rpc.StopOwnEngine();
                    Thread.Sleep(400);
                    Rpc.ConnectAsync(true);
                });
            }
            else if (!Rpc.IsConnected) Rpc.ConnectAsync(true);
            else
            {
                Call("ping", null, 5000, delegate { UpdateConnectionUi(); });
            }
        }

        // ---------- shared helpers for screens ----------

        /// <summary>Call the engine; onOk runs on the UI thread, errors land
        /// in the status bar and as a notification card.</summary>
        public void Call(string method, object parameters, int timeoutMs, Action<object> onOk)
        {
            _busy++;
            SetStatus(L.T("working") + " (" + method + ")", false);
            Rpc.Call(method, parameters, timeoutMs, delegate(object result, Exception error)
            {
                BeginInvoke(new Action(delegate
                {
                    _busy = Math.Max(0, _busy - 1);
                    if (error != null)
                    {
                        SetStatus(L.T("error") + ": " + error.Message, true);
                        NotifyCard.Show(J.Obj(
                            "severity", "medium",
                            "title", L.T("error"),
                            "body", error.Message,
                            "detail", method), ShowWindow);
                        return;
                    }
                    if (_busy == 0) SetStatus(L.T("done"), false);
                    if (onOk != null) onOk(result);
                }));
            });
        }

        public void SetStatus(string text, bool isError)
        {
            if (InvokeRequired)
            {
                BeginInvoke(new Action(delegate { SetStatus(text, isError); }));
                return;
            }
            var label = Controls.Find("statusLabel", true);
            if (label.Length > 0)
            {
                label[0].Text = text;
                label[0].ForeColor = isError ? Ui.P.Bad : Ui.P.Muted;
            }
        }

        public void SetEngineInfo(string version)
        {
            if (_engineInfo != null && version.Length > 0)
                _engineInfo.Text = L.T("version") + " " + version + " · " + Rpc.PipeName;
        }

        public bool Confirm(string text)
        {
            return MessageBox.Show(this, text + "\n" + L.T("areYouSure"), L.T("confirm"),
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
        }

        private void UpdateConnectionUi()
        {
            bool connected = Rpc.IsConnected;
            if (_statusDot != null) _statusDot.ForeColor = connected ? Ui.P.Good : Ui.P.Bad;
            if (_statusText != null)
                _statusText.Text = connected ? L.T("connected") : L.T("disconnected");
        }

        // ---------- language / theme ----------

        public void ApplyAppearanceFromSettings()
        {
            string lang = J.Str(Settings, "lang");
            string theme = J.Str(Settings, "theme");
            bool changed = false;
            if ((lang == "ar" || lang == "en") && lang != L.Lang) { L.Lang = lang; changed = true; }
            bool dark = theme != "light";
            if (dark != Ui.P.Dark) { Ui.P = Palette.For(dark); changed = true; }
            if (changed) RebuildShell(false);
        }

        private void ToggleLanguage()
        {
            L.Lang = L.Rtl ? "en" : "ar";
            Settings["lang"] = L.Lang;
            RebuildShell(true);
            PersistAppearance();
        }

        private void ToggleTheme()
        {
            Ui.P = Palette.For(!Ui.P.Dark);
            Settings["theme"] = Ui.P.Dark ? "dark" : "light";
            RebuildShell(true);
            PersistAppearance();
        }

        private void PersistAppearance()
        {
            if (!Rpc.IsConnected) return;
            // settings.set answers with the full document and broadcasts
            // settings.changed; applying it again is a no-op by then.
            Call("settings.set",
                J.Obj("lang", L.Lang, "theme", Ui.P.Dark ? "dark" : "light"),
                10000, delegate(object r)
                {
                    var fresh = J.Dict(r);
                    if (fresh != null) { Settings = fresh; SettingsLoaded = true; }
                });
        }
    }
}
