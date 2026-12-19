using System;
using System.Collections;
using System.Collections.Generic;
using System.Drawing;
using System.Windows.Forms;

namespace MicsLegacy
{
    /// <summary>One core screen. Every control on it calls a real dispatcher
    /// method; there are no placeholder buttons.</summary>
    internal abstract class Screen
    {
        protected readonly MainForm Host;
        public readonly Panel Root;
        protected readonly FlowLayoutPanel Toolbar;
        protected readonly Panel Body;

        protected Screen(MainForm host, string titleKey)
        {
            Host = host;
            Root = new Panel { Dock = DockStyle.Fill, BackColor = Ui.P.Bg, Padding = new Padding(18) };
            Body = new Panel { Dock = DockStyle.Fill, BackColor = Color.Transparent };
            Toolbar = Ui.Row();
            var title = Ui.Label(L.T(titleKey), Ui.Title, Ui.P.Text);
            title.Dock = DockStyle.Top;
            title.Height = 38;
            Root.Controls.Add(Body);
            Root.Controls.Add(Toolbar);
            Root.Controls.Add(title);
        }

        public virtual void OnShow() { }
        public virtual void OnProgress(object p) { }
        public virtual void OnJobFinished(object data) { }

        protected Button AddButton(string key, bool primary, EventHandler onClick)
        {
            var b = Ui.Button(L.T(key), primary);
            b.Margin = new Padding(0, 0, 8, 6);
            b.Click += onClick;
            Toolbar.Controls.Add(b);
            return b;
        }

        protected void Call(string method, object parameters, int timeoutMs,
            Action<object> onOk)
        {
            Host.Call(method, parameters, timeoutMs, onOk);
        }

        protected void Call(string method, Action<object> onOk)
        {
            Host.Call(method, null, 30000, onOk);
        }

        /// <summary>Grid + detail split; selecting a row shows its full JSON.</summary>
        protected static DataGridView GridWithDetail(Control parent, out TextBox detail,
            int detailHeight)
        {
            var split = new SplitContainer
            {
                Dock = DockStyle.Fill,
                Orientation = Orientation.Horizontal,
                SplitterWidth = 6,
                BackColor = Color.Transparent,
            };
            var grid = Ui.Grid();
            detail = Ui.DetailBox();
            split.Panel1.Controls.Add(grid);
            split.Panel2.Controls.Add(detail);
            parent.Controls.Add(split);
            // SplitterDistance needs a realized size; set it once laid out.
            split.HandleCreated += delegate
            {
                try
                {
                    int h = split.Height > 0 ? split.Height : 600;
                    split.SplitterDistance = Math.Max(120, h - detailHeight);
                }
                catch { }
            };
            var box = detail;
            grid.SelectionChanged += delegate
            {
                var row = Selected(grid);
                if (row != null) box.Text = J.Pretty(row);
            };
            return grid;
        }

        protected static Dictionary<string, object> Selected(DataGridView grid)
        {
            if (grid.CurrentRow == null) return null;
            return grid.CurrentRow.Tag as Dictionary<string, object>;
        }

        protected bool RequireRow(DataGridView grid, out Dictionary<string, object> row)
        {
            row = Selected(grid);
            if (row != null) return true;
            Host.SetStatus(L.T("selectRow"), true);
            return false;
        }

        /// <summary>Fill a grid from an engine list. Columns come from the
        /// rows themselves (preferred names first), capped for readability;
        /// the full row is always in the detail pane.</summary>
        protected static void FillGrid(DataGridView grid, object list, string[] preferred)
        {
            grid.SuspendLayout();
            grid.Rows.Clear();
            grid.Columns.Clear();
            var rows = J.Arr(list);
            if (rows == null || rows.Count == 0)
            {
                grid.Columns.Add("empty", L.T("noData"));
                grid.ResumeLayout();
                return;
            }
            var columns = new List<string>();
            if (preferred != null)
                foreach (string c in preferred)
                    if (!columns.Contains(c)) columns.Add(c);
            foreach (object item in rows)
            {
                var d = J.Dict(item);
                if (d == null) continue;
                foreach (string key in d.Keys)
                    if (!columns.Contains(key) && columns.Count < 9) columns.Add(key);
                if (columns.Count >= 9) break;
            }
            if (columns.Count == 0) columns.Add("value");
            foreach (string c in columns) grid.Columns.Add(c, c);
            foreach (object item in rows)
            {
                var d = J.Dict(item);
                var cells = new object[columns.Count];
                for (int i = 0; i < columns.Count; i++)
                    cells[i] = d != null ? J.Text(J.Get(d, columns[i])) : J.Text(item);
                int index = grid.Rows.Add(cells);
                grid.Rows[index].Tag = d ?? J.Obj("value", item);
            }
            grid.ResumeLayout();
        }

        protected static Label FieldLabel(string key)
        {
            var l = Ui.Label(L.T(key), Ui.Small, Ui.P.Muted);
            l.Margin = new Padding(0, 8, 6, 6);
            return l;
        }

        protected static void AddField(FlowLayoutPanel row, string key, Control input)
        {
            row.Controls.Add(FieldLabel(key));
            input.Margin = new Padding(0, 0, 12, 6);
            row.Controls.Add(input);
        }
    }

    // ---------------- Dashboard ----------------

    internal sealed class DashboardScreen : Screen
    {
        private readonly Label _engine, _guard, _ids, _sync;
        private readonly DataGridView _incidents;
        private readonly TextBox _detail;

        public DashboardScreen(MainForm host) : base(host, "dashboard")
        {
            AddButton("refresh", true, delegate { RefreshAll(); });
            AddButton("runAudit", false, delegate { Host.Go("audit", true); });
            AddButton("startGuard", false, delegate
            {
                Call("guard.start", delegate { RefreshAll(); });
            });
            AddButton("stopGuard", false, delegate
            {
                if (Host.Confirm(L.T("stopGuard"))) Call("guard.stop", delegate { RefreshAll(); });
            });
            AddButton("syncNow", false, delegate
            {
                Call("sync.now", null, 180000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshAll();
                });
            });
            AddButton("testNotify", false, delegate
            {
                Call("notify.test", delegate { Host.SetStatus(L.T("done"), false); });
            });
            AddButton("exportReport", false, delegate
            {
                Call("report.export", null, 120000, delegate(object r)
                {
                    Host.SetStatus(J.Str(r, "path"), false);
                });
            });

            var cards = new TableLayoutPanel
            {
                Dock = DockStyle.Top,
                Height = 118,
                ColumnCount = 4,
                RowCount = 1,
                BackColor = Color.Transparent,
            };
            for (int i = 0; i < 4; i++) cards.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25f));
            _engine = CardValue(cards, 0, "engine");
            _guard = CardValue(cards, 1, "guardState");
            _ids = CardValue(cards, 2, "idsState");
            _sync = CardValue(cards, 3, "syncState");

            var incidentsCard = Ui.Card(L.T("recentIncidents"));
            _incidents = GridWithDetail(incidentsCard, out _detail, 150);
            Body.Controls.Add(incidentsCard);
            Body.Controls.Add(cards);
        }

        private static Label CardValue(TableLayoutPanel cards, int column, string titleKey)
        {
            var card = Ui.Card(L.T(titleKey));
            card.Margin = new Padding(column == 0 ? 0 : 6, 0, column == 3 ? 0 : 6, 10);
            var value = Ui.Label("—", Ui.Body, Ui.P.Text);
            value.Dock = DockStyle.Fill;
            value.AutoSize = false;
            card.Controls.Add(value);
            cards.Controls.Add(card, column, 0);
            return value;
        }

        public override void OnShow() { RefreshAll(); }

        private void RefreshAll()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("status", delegate(object r)
            {
                _engine.Text = J.Str(r, "state") + "\n" + L.T("version") + ": " +
                    J.Str(r, "version") + "\n" + J.Str(r, "platform") + "\n" +
                    L.T("integrity") + ": " + J.Str(r, "integrity");
                Host.SetEngineInfo(J.Str(r, "version"));
            });
            Call("guard.status", delegate(object r) { _guard.Text = Summarize(r); });
            Call("ids.status", delegate(object r) { _ids.Text = Summarize(r); });
            Call("sync.status", delegate(object r) { _sync.Text = Summarize(r); });
            Call("incident.list", J.Obj("limit", 10), 30000, delegate(object r)
            {
                FillGrid(_incidents, r, new[] { "id", "title", "severity", "state", "created_at" });
            });
        }

        internal static string Summarize(object value)
        {
            var d = J.Dict(value);
            if (d == null) return J.Text(value);
            var lines = new List<string>();
            foreach (var kv in d)
            {
                if (lines.Count >= 4) break;
                string text = J.Text(kv.Value);
                if (text.Length > 42) text = text.Substring(0, 42) + "…";
                lines.Add(kv.Key + ": " + text);
            }
            return string.Join("\n", lines.ToArray());
        }
    }

    // ---------------- Audit ----------------

    internal sealed class AuditScreen : Screen
    {
        private readonly Label _score;
        private readonly DataGridView _findings;
        private readonly TextBox _detail;

        public AuditScreen(MainForm host) : base(host, "audit")
        {
            AddButton("runAudit", true, delegate { Run(); });
            AddButton("exportReport", false, delegate
            {
                Call("report.export", null, 120000, delegate(object r)
                {
                    Host.SetStatus(J.Str(r, "path"), false);
                });
            });
            _score = Ui.Label(L.T("score") + ": —", Ui.Head, Ui.P.Accent);
            _score.Margin = new Padding(16, 8, 0, 6);
            Toolbar.Controls.Add(_score);

            var card = Ui.Card(null);
            _findings = GridWithDetail(card, out _detail, 170);
            Body.Controls.Add(card);
        }

        public void Run()
        {
            Call("audit.run", null, 180000, delegate(object r)
            {
                long score = J.Long(r, "score", -1);
                _score.Text = L.T("score") + ": " + (score >= 0 ? score.ToString() : "—");
                _score.ForeColor = score >= 80 ? Ui.P.Good : score >= 50 ? Ui.P.Warn : Ui.P.Bad;
                FillGrid(_findings, J.Get(r, "findings"),
                    new[] { "section", "item", "status", "severity", "description" });
                Host.SetStatus(L.T("done"), false);
            });
        }
    }
}

namespace MicsLegacy
{
    // ---------------- Scanner ----------------

    internal sealed class ScannerScreen : Screen
    {
        private readonly TextBox _path;
        private readonly CheckBox _quarantine;
        private readonly ProgressBar _progress;
        private readonly Label _progressText, _schedule;
        private readonly DataGridView _jobs, _quarantineGrid;
        private readonly TextBox _detail;

        public ScannerScreen(MainForm host) : base(host, "scanner")
        {
            var inputs = Ui.Row();
            _path = Ui.TextBox("C:\\", 380);
            AddField(inputs, "scanPath", _path);
            var browse = Ui.Button(L.T("browse"), false);
            browse.Margin = new Padding(0, 0, 12, 6);
            browse.Click += delegate
            {
                using (var dlg = new FolderBrowserDialog())
                    if (dlg.ShowDialog() == DialogResult.OK) _path.Text = dlg.SelectedPath;
            };
            inputs.Controls.Add(browse);
            _quarantine = Ui.Check(L.T("quarantineOnDetect"),
                J.Bool(host.Settings, "scan_quarantine_default", true));
            _quarantine.Margin = new Padding(0, 6, 12, 6);
            inputs.Controls.Add(_quarantine);
            _schedule = Ui.Label("", Ui.Small, Ui.P.Muted);
            _schedule.Margin = new Padding(0, 8, 0, 6);
            inputs.Controls.Add(_schedule);

            AddButton("startScan", true, delegate { StartScan(); });
            AddButton("stopScan", false, delegate
            {
                Call("scan.stop", delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshJobs();
                });
            });
            AddButton("defenderQuick", false, delegate
            {
                if (!Host.Confirm(L.T("defenderQuick"))) return;
                Call("defender.scan.quick", null, 31 * 60 * 1000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                });
            });
            AddButton("refresh", false, delegate { RefreshAll(); });
            AddButton("jobDetails", false, delegate
            {
                Dictionary<string, object> row;
                if (!RequireRow(_jobs, out row)) return;
                string id = JobId(row);
                Call("job.get", J.Obj("job_id", id), 30000, delegate(object r)
                {
                    _detail.Text = J.Pretty(r);
                });
            });
            AddButton("cancelJob", false, delegate { JobAction("job.cancel"); });
            AddButton("resumeJob", false, delegate { JobAction("job.resume"); });

            _progress = new ProgressBar
            {
                Dock = DockStyle.Top, Height = 18, Minimum = 0, Maximum = 100,
                Style = ProgressBarStyle.Continuous,
            };
            _progressText = Ui.Label(L.T("progress"), Ui.Small, Ui.P.Muted);
            _progressText.Dock = DockStyle.Top;
            _progressText.Height = 22;

            var tabs = new TabControl { Dock = DockStyle.Fill, Font = Ui.Body };
            var jobsTab = new TabPage(L.T("jobs")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            _jobs = GridWithDetail(jobsTab, out _detail, 160);
            var qTab = new TabPage(L.T("quarantine")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            var qBar = Ui.Row();
            var qAdd = Ui.Button(L.T("quarantineFile"), false);
            qAdd.Margin = new Padding(0, 0, 8, 6);
            qAdd.Click += delegate
            {
                using (var dlg = new OpenFileDialog())
                {
                    if (dlg.ShowDialog() != DialogResult.OK) return;
                    if (!Host.Confirm(L.T("quarantineFile") + "\n" + dlg.FileName)) return;
                    Call("quarantine.add", J.Obj("path", dlg.FileName), 60000,
                        delegate(object r) { Host.SetStatus(J.Pretty(r), false); RefreshQuarantine(); });
                }
            };
            var qRestore = Ui.Button(L.T("restore"), false);
            qRestore.Margin = new Padding(0, 0, 8, 6);
            qRestore.Click += delegate { QuarantineAction("quarantine.restore", false); };
            var qDelete = Ui.Button(L.T("delete"), false);
            qDelete.Margin = new Padding(0, 0, 8, 6);
            qDelete.Click += delegate { QuarantineAction("quarantine.delete", true); };
            qBar.Controls.Add(qAdd);
            qBar.Controls.Add(qRestore);
            qBar.Controls.Add(qDelete);
            TextBox qDetail;
            _quarantineGrid = GridWithDetail(qTab, out qDetail, 130);
            qTab.Controls.Add(qBar);
            tabs.TabPages.Add(jobsTab);
            tabs.TabPages.Add(qTab);

            Body.Controls.Add(tabs);
            Body.Controls.Add(_progressText);
            Body.Controls.Add(_progress);
            Body.Controls.Add(inputs);
        }

        public void SetPath(string path)
        {
            if (!string.IsNullOrEmpty(path)) _path.Text = path;
        }

        public override void OnShow() { RefreshAll(); }

        public override void OnProgress(object p)
        {
            long pct = J.Long(p, "pct", 0);
            _progress.Value = (int)Math.Max(0, Math.Min(100, pct));
            _progressText.Text = L.T("progress") + ": " + pct + "%  " +
                J.Str(p, "state") + "  " + J.Str(p, "detail") + "  (" +
                J.Long(p, "scanned", 0) + "/" + J.Long(p, "total", 0) + ", " +
                J.Long(p, "findings", 0) + ")";
        }

        public override void OnJobFinished(object data)
        {
            _progress.Value = 100;
            _progressText.Text = L.T("progress") + ": " + J.Str(data, "state") +
                " (" + J.Long(data, "findings", 0) + ")";
            RefreshJobs();
            RefreshQuarantine();
        }

        private void StartScan()
        {
            string path = _path.Text.Trim();
            if (path.Length == 0) path = "C:\\";
            _progress.Value = 0;
            Call("scan.start", J.Obj("path", path, "quarantine", _quarantine.Checked),
                60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshJobs();
                });
        }

        private static string JobId(Dictionary<string, object> row)
        {
            string id = J.Str(row, "job_id");
            if (id.Length == 0) id = J.Str(row, "id");
            return id;
        }

        private void JobAction(string method)
        {
            Dictionary<string, object> row;
            if (!RequireRow(_jobs, out row)) return;
            Call(method, J.Obj("job_id", JobId(row)), 60000, delegate(object r)
            {
                Host.SetStatus(J.Pretty(r), false);
                RefreshJobs();
            });
        }

        private void QuarantineAction(string method, bool confirm)
        {
            Dictionary<string, object> row;
            if (!RequireRow(_quarantineGrid, out row)) return;
            string id = J.Str(row, "blob_id");
            if (id.Length == 0) id = J.Str(row, "id");
            if (confirm && !Host.Confirm(L.T("delete"))) return;
            Call(method, J.Obj("blob_id", id), 60000, delegate(object r)
            {
                Host.SetStatus(J.Pretty(r), false);
                RefreshQuarantine();
            });
        }

        private void RefreshAll()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("scan.schedule", delegate(object r)
            {
                _schedule.Text = L.T("schedule") + ": " + DashboardScreen.Summarize(r).Replace("\n", "  ");
            });
            RefreshJobs();
            RefreshQuarantine();
        }

        private void RefreshJobs()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("job.list", J.Obj("limit", 30), 30000, delegate(object r)
            {
                FillGrid(_jobs, r, new[] { "job_id", "kind", "state", "path", "findings", "started_at" });
            });
        }

        private void RefreshQuarantine()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("quarantine.list", delegate(object r)
            {
                FillGrid(_quarantineGrid, r,
                    new[] { "blob_id", "original_path", "reason", "quarantined_at", "size" });
            });
        }
    }

    // ---------------- Network & Firewall ----------------

    internal sealed class NetworkScreen : Screen
    {
        private readonly DataGridView _connections, _interfaces, _rules;
        private readonly Label _denyState, _wfpState, _idsState;
        private readonly TextBox _ruleName, _direction, _action, _protocol, _remoteIp,
            _remotePort, _program, _country, _wfpApp, _wfpPort, _domain, _geoIp;
        private readonly TextBox _detail;

        public NetworkScreen(MainForm host) : base(host, "network")
        {
            AddButton("refresh", true, delegate { RefreshAll(); });

            var tabs = new TabControl { Dock = DockStyle.Fill, Font = Ui.Body };

            var connTab = new TabPage(L.T("connections")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            TextBox connDetail;
            _connections = GridWithDetail(connTab, out connDetail, 140);
            tabs.TabPages.Add(connTab);

            var ifTab = new TabPage(L.T("interfaces")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            TextBox ifDetail;
            _interfaces = GridWithDetail(ifTab, out ifDetail, 140);
            tabs.TabPages.Add(ifTab);

            // Firewall rules + default deny + country block
            var fwTab = new TabPage(L.T("fwRules")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            var fwInputs = Ui.Row();
            _ruleName = Ui.TextBox("", 170);
            _direction = Ui.TextBox("out", 70);
            _action = Ui.TextBox("block", 80);
            _protocol = Ui.TextBox("any", 80);
            _remoteIp = Ui.TextBox("", 150);
            _remotePort = Ui.TextBox("", 90);
            _program = Ui.TextBox("", 220);
            AddField(fwInputs, "ruleName", _ruleName);
            AddField(fwInputs, "direction", _direction);
            AddField(fwInputs, "action", _action);
            AddField(fwInputs, "protocol", _protocol);
            AddField(fwInputs, "remoteIp", _remoteIp);
            AddField(fwInputs, "remotePort", _remotePort);
            AddField(fwInputs, "program", _program);
            var fwBar = Ui.Row();
            fwBar.Controls.Add(MiniButton("addRule", delegate
            {
                var p = J.Obj("name", _ruleName.Text.Trim(),
                    "direction", _direction.Text.Trim(),
                    "action", _action.Text.Trim(),
                    "protocol", NullIfEmpty(_protocol.Text),
                    "remote_ip", NullIfEmpty(_remoteIp.Text),
                    "remote_port", NullIfEmpty(_remotePort.Text),
                    "program", NullIfEmpty(_program.Text));
                Call("fw.rules.add", p, 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshRules();
                });
            }));
            fwBar.Controls.Add(MiniButton("removeRule", delegate
            {
                Dictionary<string, object> row;
                if (!RequireRow(_rules, out row)) return;
                string name = J.Str(row, "name");
                if (!Host.Confirm(L.T("removeRule") + ": " + name)) return;
                Call("fw.rules.remove", J.Obj("name", name), 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshRules();
                });
            }));
            _denyState = Ui.Label(L.T("defaultDeny") + ": —", Ui.Body, Ui.P.Text);
            _denyState.Margin = new Padding(16, 6, 8, 6);
            fwBar.Controls.Add(_denyState);
            fwBar.Controls.Add(MiniButton("enable", delegate { DefaultDeny(true); }));
            fwBar.Controls.Add(MiniButton("disable", delegate { DefaultDeny(false); }));
            _country = Ui.TextBox("", 70);
            AddField(fwBar, "blockCountry", _country);
            fwBar.Controls.Add(MiniButton("block", delegate
            {
                string cc = _country.Text.Trim();
                if (cc.Length == 0) return;
                if (!Host.Confirm(L.T("blockCountry") + ": " + cc)) return;
                Call("fw.country.block", J.Obj("country", cc), 180000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshRules();
                });
            }));
            _rules = GridWithDetail(fwTab, out _detail, 130);
            fwTab.Controls.Add(fwBar);
            fwTab.Controls.Add(fwInputs);
            tabs.TabPages.Add(fwTab);

            // WFP + IDS + GeoIP
            var wfpTab = new TabPage(L.T("wfp") + " / IDS") { BackColor = Ui.P.Panel, Padding = new Padding(12) };
            var wfpInputs = Ui.Row();
            _wfpApp = Ui.TextBox("", 300);
            _wfpPort = Ui.TextBox("", 90);
            AddField(wfpInputs, "appPath", _wfpApp);
            AddField(wfpInputs, "port", _wfpPort);
            var wfpBar = Ui.Row();
            wfpBar.Controls.Add(MiniButton("block", delegate { Wfp("fw.wfp.block"); }));
            wfpBar.Controls.Add(MiniButton("unblock", delegate { Wfp("fw.wfp.unblock"); }));
            wfpBar.Controls.Add(MiniButton("wfpReset", delegate
            {
                if (!Host.Confirm(L.T("wfpReset"))) return;
                Call("fw.wfp.reset", null, 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshWfp();
                });
            }));
            wfpBar.Controls.Add(MiniButton("wfpWatch", delegate
            {
                Call("fw.wfp.watch", null, 60000, delegate(object r)
                {
                    _wfpState.Text = J.Pretty(r);
                });
            }));
            _wfpState = Ui.Label("—", Ui.Small, Ui.P.Text);
            _wfpState.Dock = DockStyle.Top;
            _wfpState.AutoSize = false;
            _wfpState.Height = 90;

            var idsInputs = Ui.Row();
            _domain = Ui.TextBox("", 260);
            AddField(idsInputs, "domain", _domain);
            idsInputs.Controls.Add(MiniButton("addDomain", delegate
            {
                string d = _domain.Text.Trim();
                if (d.Length == 0) return;
                Call("ids.block.add", J.Obj("domains", new ArrayList { d }), 60000,
                    delegate(object r) { Host.SetStatus(J.Pretty(r), false); RefreshIds(); });
            }));
            idsInputs.Controls.Add(MiniButton("removeDomain", delegate
            {
                string d = _domain.Text.Trim();
                if (d.Length == 0) return;
                Call("ids.block.remove", J.Obj("domain", d), 60000,
                    delegate(object r) { Host.SetStatus(J.Pretty(r), false); RefreshIds(); });
            }));
            idsInputs.Controls.Add(MiniButton("importBlocklist", delegate
            {
                using (var dlg = new OpenFileDialog())
                {
                    if (dlg.ShowDialog() != DialogResult.OK) return;
                    Call("ids.blocklist.import", J.Obj("path", dlg.FileName), 120000,
                        delegate(object r) { Host.SetStatus(J.Pretty(r), false); RefreshIds(); });
                }
            }));
            _idsState = Ui.Label("—", Ui.Small, Ui.P.Text);
            _idsState.Dock = DockStyle.Top;
            _idsState.AutoSize = false;
            _idsState.Height = 70;

            var geoInputs = Ui.Row();
            _geoIp = Ui.TextBox("", 200);
            AddField(geoInputs, "geoip", _geoIp);
            geoInputs.Controls.Add(MiniButton("lookup", delegate
            {
                string ip = _geoIp.Text.Trim();
                if (ip.Length == 0) return;
                Call("geoip.lookup", J.Obj("ip", ip), 30000, delegate(object r)
                {
                    Host.SetStatus(ip + " → " + J.Str(r, "country"), false);
                });
            }));

            wfpTab.Controls.Add(geoInputs);
            wfpTab.Controls.Add(_idsState);
            wfpTab.Controls.Add(idsInputs);
            wfpTab.Controls.Add(_wfpState);
            wfpTab.Controls.Add(wfpBar);
            wfpTab.Controls.Add(wfpInputs);
            tabs.TabPages.Add(wfpTab);

            Body.Controls.Add(tabs);
        }

        private Button MiniButton(string key, EventHandler onClick)
        {
            var b = Ui.Button(L.T(key), false);
            b.Margin = new Padding(0, 0, 8, 6);
            b.Click += onClick;
            return b;
        }

        private static string NullIfEmpty(string text)
        {
            text = (text ?? "").Trim();
            return text.Length == 0 ? null : text;
        }

        public override void OnShow() { RefreshAll(); }

        private void DefaultDeny(bool enable)
        {
            if (enable && !Host.Confirm(L.T("defaultDeny"))) return;
            Call(enable ? "fw.default_deny.enable" : "fw.default_deny.disable", null, 60000,
                delegate(object r) { Host.SetStatus(J.Pretty(r), false); RefreshDeny(); });
        }

        private void Wfp(string method)
        {
            long port;
            object portValue = long.TryParse(_wfpPort.Text.Trim(), out port) ? (object)port : null;
            var p = J.Obj("app", NullIfEmpty(_wfpApp.Text), "port", portValue);
            Call(method, p, 60000, delegate(object r)
            {
                Host.SetStatus(J.Pretty(r), false);
                RefreshWfp();
            });
        }

        private void RefreshAll()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("net.connections", null, 60000, delegate(object r)
            {
                FillGrid(_connections, r,
                    new[] { "process", "pid", "protocol", "local", "remote", "state" });
            });
            Call("net.interfaces", delegate(object r)
            {
                FillGrid(_interfaces, r,
                    new[] { "name", "received_bytes", "sent_bytes", "mac", "ips" });
            });
            RefreshRules();
            RefreshDeny();
            RefreshWfp();
            RefreshIds();
        }

        private void RefreshRules()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("fw.rules.list", null, 60000, delegate(object r)
            {
                FillGrid(_rules, r,
                    new[] { "name", "direction", "action", "protocol", "remote_ip", "enabled" });
            });
        }

        private void RefreshDeny()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("fw.default_deny.status", delegate(object r)
            {
                bool on = J.Bool(r, "default_deny_outbound", false);
                _denyState.Text = L.T("defaultDeny") + ": " + (on ? L.T("enable") : L.T("disable"));
                _denyState.ForeColor = on ? Ui.P.Warn : Ui.P.Text;
            });
        }

        private void RefreshWfp()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("fw.wfp.status", delegate(object r) { _wfpState.Text = J.Pretty(r); });
        }

        private void RefreshIds()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("ids.status", delegate(object r) { _idsState.Text = J.Pretty(r); });
        }
    }
}

namespace MicsLegacy
{
    // ---------------- Guard ----------------

    internal sealed class GuardScreen : Screen
    {
        private readonly Label _state, _canaryState, _noiseState;
        private readonly DataGridView _rules, _canary;
        private readonly TextBox _detail, _ruleId, _ruleName, _severity, _parent,
            _child, _cmd, _guardAction, _canaryPaths, _category;

        public GuardScreen(MainForm host) : base(host, "guard")
        {
            AddButton("refresh", true, delegate { RefreshAll(); });
            AddButton("startGuard", false, delegate
            {
                Call("guard.start", delegate { RefreshAll(); });
            });
            AddButton("stopGuard", false, delegate
            {
                if (Host.Confirm(L.T("stopGuard"))) Call("guard.stop", delegate { RefreshAll(); });
            });
            _state = Ui.Label("—", Ui.Body, Ui.P.Text);
            _state.Margin = new Padding(16, 8, 0, 6);
            Toolbar.Controls.Add(_state);

            var tabs = new TabControl { Dock = DockStyle.Fill, Font = Ui.Body };

            var rulesTab = new TabPage(L.T("guardRules")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            var inputs = Ui.Row();
            _ruleId = Ui.TextBox("", 140);
            _ruleName = Ui.TextBox("", 180);
            _severity = Ui.TextBox("high", 110);
            _parent = Ui.TextBox("", 160);
            _child = Ui.TextBox("", 160);
            _cmd = Ui.TextBox("", 180);
            _guardAction = Ui.TextBox("alert", 100);
            AddField(inputs, "ruleId", _ruleId);
            AddField(inputs, "ruleName", _ruleName);
            AddField(inputs, "severity", _severity);
            AddField(inputs, "parentImage", _parent);
            AddField(inputs, "childImage", _child);
            AddField(inputs, "cmdContains", _cmd);
            AddField(inputs, "guardAction", _guardAction);
            var addBar = Ui.Row();
            var add = Ui.Button(L.T("addGuardRule"), false);
            add.Margin = new Padding(0, 0, 8, 6);
            add.Click += delegate
            {
                var p = J.Obj("id", _ruleId.Text.Trim(), "name", _ruleName.Text.Trim(),
                    "severity", _severity.Text.Trim(),
                    "parent_image", Empty(_parent.Text),
                    "child_image", Empty(_child.Text),
                    "child_cmd_contains", Empty(_cmd.Text),
                    "action", _guardAction.Text.Trim());
                Call("guard.rules.add", p, 30000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshRules();
                });
            };
            addBar.Controls.Add(add);
            _rules = GridWithDetail(rulesTab, out _detail, 130);
            rulesTab.Controls.Add(addBar);
            rulesTab.Controls.Add(inputs);
            tabs.TabPages.Add(rulesTab);

            var canaryTab = new TabPage(L.T("canary")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            var canaryBar = Ui.Row();
            var deploy = Ui.Button(L.T("canaryDeploy"), false);
            deploy.Margin = new Padding(0, 0, 8, 6);
            deploy.Click += delegate
            {
                Call("canary.deploy", null, 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshCanary();
                });
            };
            canaryBar.Controls.Add(deploy);
            var savePaths = Ui.Button(L.T("canarySave"), false);
            savePaths.Margin = new Padding(0, 0, 8, 6);
            savePaths.Click += delegate
            {
                var paths = new ArrayList();
                foreach (string line in _canaryPaths.Lines)
                    if (line.Trim().Length > 0) paths.Add(line.Trim());
                Call("canary.configure", J.Obj("paths", paths), 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshCanary();
                });
            };
            canaryBar.Controls.Add(savePaths);
            _canaryPaths = new TextBox
            {
                Dock = DockStyle.Top, Height = 74, Multiline = true,
                Font = Ui.Mono, BorderStyle = BorderStyle.None,
                BackColor = Ui.P.Input, ForeColor = Ui.P.Text,
                ScrollBars = ScrollBars.Vertical,
            };
            var canaryLabel = Ui.Label(L.T("canaryPaths"), Ui.Small, Ui.P.Muted);
            canaryLabel.Dock = DockStyle.Top;
            canaryLabel.Height = 22;
            _canaryState = Ui.Label("—", Ui.Small, Ui.P.Text);
            _canaryState.Dock = DockStyle.Top;
            _canaryState.Height = 24;
            TextBox canaryDetail;
            _canary = GridWithDetail(canaryTab, out canaryDetail, 110);
            canaryTab.Controls.Add(_canaryPaths);
            canaryTab.Controls.Add(canaryLabel);
            canaryTab.Controls.Add(_canaryState);
            canaryTab.Controls.Add(canaryBar);
            tabs.TabPages.Add(canaryTab);

            var noiseTab = new TabPage(L.T("noise")) { BackColor = Ui.P.Panel, Padding = new Padding(12) };
            var noiseInputs = Ui.Row();
            _category = Ui.TextBox("", 240);
            AddField(noiseInputs, "category", _category);
            noiseInputs.Controls.Add(NoiseButton("mute", "noise.mute"));
            noiseInputs.Controls.Add(NoiseButton("unmute", "noise.unmute"));
            noiseInputs.Controls.Add(NoiseButton("dismiss", "guard.event.dismiss"));
            _noiseState = Ui.Label("—", Ui.Small, Ui.P.Text);
            _noiseState.Dock = DockStyle.Fill;
            _noiseState.AutoSize = false;
            noiseTab.Controls.Add(_noiseState);
            noiseTab.Controls.Add(noiseInputs);
            tabs.TabPages.Add(noiseTab);

            Body.Controls.Add(tabs);
        }

        private static string Empty(string text)
        {
            text = (text ?? "").Trim();
            return text.Length == 0 ? null : text;
        }

        private Button NoiseButton(string key, string method)
        {
            var b = Ui.Button(L.T(key), false);
            b.Margin = new Padding(0, 0, 8, 6);
            b.Click += delegate
            {
                string cat = _category.Text.Trim();
                if (cat.Length == 0) return;
                Call(method, J.Obj("category", cat), 30000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshNoise();
                });
            };
            return b;
        }

        public override void OnShow() { RefreshAll(); }

        private void RefreshAll()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("guard.status", delegate(object r)
            {
                _state.Text = DashboardScreen.Summarize(r).Replace("\n", "   ");
            });
            RefreshRules();
            RefreshCanary();
            RefreshNoise();
        }

        private void RefreshRules()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("guard.rules.list", delegate(object r)
            {
                FillGrid(_rules, r,
                    new[] { "id", "name", "severity", "parent_image", "child_image", "action" });
            });
        }

        private void RefreshCanary()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("canary.status", delegate(object r)
            {
                _canaryState.Text = DashboardScreen.Summarize(r).Replace("\n", "   ");
            });
            Call("canary.list", delegate(object r)
            {
                FillGrid(_canary, r, new[] { "path", "name", "state" });
            });
        }

        private void RefreshNoise()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("noise.stats", delegate(object r) { _noiseState.Text = J.Pretty(r); });
        }
    }

    // ---------------- Hardening ----------------

    internal sealed class HardeningScreen : Screen
    {
        private readonly DataGridView _actions;
        private readonly TextBox _detail;
        private readonly Label _helperState, _labState;
        private readonly CheckBox _explorer;

        public HardeningScreen(MainForm host) : base(host, "hardening")
        {
            AddButton("refresh", true, delegate { RefreshAll(); });
            AddButton("apply", false, delegate { Act("hardening.apply", true); });
            AddButton("rollback", false, delegate { Act("hardening.rollback", true); });

            var bottom = new Panel { Dock = DockStyle.Bottom, Height = 190, BackColor = Ui.P.Panel, Padding = new Padding(12) };
            var helperRow = Ui.Row();
            _helperState = Ui.Label(L.T("helper") + ": —", Ui.Body, Ui.P.Text);
            _helperState.Margin = new Padding(0, 8, 14, 6);
            helperRow.Controls.Add(_helperState);
            helperRow.Controls.Add(Mini("helperInstall", delegate
            {
                if (!Host.Confirm(L.T("helperInstall"))) return;
                Call("helper.install", null, 180000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshHelper();
                });
            }));
            helperRow.Controls.Add(Mini("helperUninstall", delegate
            {
                if (!Host.Confirm(L.T("helperUninstall"))) return;
                Call("helper.uninstall", null, 180000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshHelper();
                });
            }));
            var serviceRow = Ui.Row();
            var serviceLabel = Ui.Label(L.T("autostart"), Ui.Body, Ui.P.Text);
            serviceLabel.Margin = new Padding(0, 8, 14, 6);
            serviceRow.Controls.Add(serviceLabel);
            serviceRow.Controls.Add(Mini("serviceInstall", delegate
            {
                Call("service.install", null, 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                });
            }));
            serviceRow.Controls.Add(Mini("serviceRemove", delegate
            {
                Call("service.remove", null, 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                });
            }));
            var labRow = Ui.Row();
            _labState = Ui.Label(L.T("lab") + ": —", Ui.Body, Ui.P.Text);
            _labState.Margin = new Padding(0, 8, 14, 6);
            labRow.Controls.Add(_labState);
            labRow.Controls.Add(Mini("labOpen", delegate
            {
                using (var dlg = new OpenFileDialog())
                {
                    if (dlg.ShowDialog() != DialogResult.OK) return;
                    Call("lab.open", J.Obj("path", dlg.FileName), 120000, delegate(object r)
                    {
                        _detail.Text = J.Pretty(r);
                        RefreshLab();
                    });
                }
            }));
            var explorerRow = Ui.Row();
            _explorer = Ui.Check(L.T("explorerMenu"), J.Bool(host.Settings, "explorer_menu", false));
            _explorer.Margin = new Padding(0, 6, 14, 6);
            explorerRow.Controls.Add(_explorer);
            explorerRow.Controls.Add(Mini("apply", delegate
            {
                var p = J.Obj("enabled", _explorer.Checked,
                    "app_path", Application.ExecutablePath,
                    "file_label", L.Rtl ? "افحص هذا الملف بـ MICS" : "Scan this file with MICS",
                    "folder_label", L.Rtl ? "افحص هذا المجلد بـ MICS" : "Scan this folder with MICS");
                Call("explorer.menu.set", p, 60000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                });
            }));

            bottom.Controls.Add(explorerRow);
            bottom.Controls.Add(labRow);
            bottom.Controls.Add(serviceRow);
            bottom.Controls.Add(helperRow);

            var card = Ui.Card(null);
            _actions = GridWithDetail(card, out _detail, 140);
            Body.Controls.Add(card);
            Body.Controls.Add(bottom);
        }

        private Button Mini(string key, EventHandler onClick)
        {
            var b = Ui.Button(L.T(key), false);
            b.Margin = new Padding(0, 0, 8, 6);
            b.Click += onClick;
            return b;
        }

        private void Act(string method, bool confirm)
        {
            Dictionary<string, object> row;
            if (!RequireRow(_actions, out row)) return;
            string id = J.Str(row, "id");
            if (confirm && !Host.Confirm(L.T(method == "hardening.apply" ? "apply" : "rollback") +
                ": " + (L.Rtl ? J.Str(row, "name_ar") : J.Str(row, "name")))) return;
            Call(method, J.Obj("action", id), 180000, delegate(object r)
            {
                Host.SetStatus(J.Pretty(r), false);
                RefreshActions();
            });
        }

        public override void OnShow() { RefreshAll(); }

        private void RefreshAll()
        {
            RefreshActions();
            RefreshHelper();
            RefreshLab();
        }

        private void RefreshActions()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("hardening.list", delegate(object r)
            {
                FillGrid(_actions, r,
                    L.Rtl ? new[] { "name_ar", "applied", "explanation", "id" }
                          : new[] { "name", "applied", "explanation", "id" });
            });
        }

        private void RefreshHelper()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("helper.status", delegate(object r)
            {
                _helperState.Text = L.T("helper") + ": " +
                    DashboardScreen.Summarize(r).Replace("\n", "  ");
            });
        }

        private void RefreshLab()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("lab.status", delegate(object r)
            {
                _labState.Text = L.T("lab") + ": " +
                    DashboardScreen.Summarize(r).Replace("\n", "  ");
            });
        }
    }

    // ---------------- Intel & Updates ----------------

    internal sealed class IntelScreen : Screen
    {
        private readonly Label _syncState, _updateState;
        private readonly NumericUpDown _maxApps;
        private readonly DataGridView _jobs, _crashes;
        private readonly TextBox _detail;

        public IntelScreen(MainForm host) : base(host, "intel")
        {
            AddButton("refresh", true, delegate { RefreshAll(); });
            AddButton("syncNow", false, delegate
            {
                Call("sync.now", null, 180000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshSync();
                });
            });
            AddButton("checkUpdate", false, delegate
            {
                Call("update.check", null, 120000, delegate(object r)
                {
                    _updateState.Text = J.Pretty(r);
                });
            });
            AddButton("downloadUpdate", false, delegate
            {
                Call("update.download", null, 600000, delegate(object r)
                {
                    _updateState.Text = J.Pretty(r);
                });
            });
            AddButton("applyUpdate", false, delegate
            {
                if (!Host.Confirm(L.T("applyUpdate"))) return;
                Call("update.apply", null, 300000, delegate(object r)
                {
                    _updateState.Text = J.Pretty(r);
                });
            });

            var vulnRow = Ui.Row();
            _maxApps = Ui.Number(10, 1, 200, 90);
            AddField(vulnRow, "maxApps", _maxApps);
            var startVuln = Ui.Button(L.T("startVuln"), false);
            startVuln.Margin = new Padding(0, 0, 8, 6);
            startVuln.Click += delegate
            {
                Call("vuln.scan.start", J.Obj("max_apps", (int)_maxApps.Value), 60000,
                    delegate(object r)
                    {
                        Host.SetStatus(J.Pretty(r), false);
                        RefreshJobs();
                    });
            };
            vulnRow.Controls.Add(startVuln);
            _syncState = Ui.Label(L.T("syncState") + ": —", Ui.Small, Ui.P.Text);
            _syncState.Margin = new Padding(16, 8, 0, 6);
            vulnRow.Controls.Add(_syncState);

            _updateState = Ui.Label("", Ui.Small, Ui.P.Muted);
            _updateState.Dock = DockStyle.Top;
            _updateState.AutoSize = false;
            _updateState.Height = 64;

            var tabs = new TabControl { Dock = DockStyle.Fill, Font = Ui.Body };
            var jobsTab = new TabPage(L.T("jobs")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            _jobs = GridWithDetail(jobsTab, out _detail, 150);
            tabs.TabPages.Add(jobsTab);

            var crashTab = new TabPage(L.T("crashes")) { BackColor = Ui.P.Panel, Padding = new Padding(8) };
            var crashBar = Ui.Row();
            var crashDetails = Ui.Button(L.T("crashDetails"), false);
            crashDetails.Margin = new Padding(0, 0, 8, 6);
            crashDetails.Click += delegate
            {
                Dictionary<string, object> row;
                if (!RequireRow(_crashes, out row)) return;
                Call("crash.get", J.Obj("bug_id", BugId(row)), 30000, delegate(object r)
                {
                    _detail.Text = J.Pretty(r);
                });
            };
            crashBar.Controls.Add(crashDetails);
            var crashDelete = Ui.Button(L.T("delete"), false);
            crashDelete.Margin = new Padding(0, 0, 8, 6);
            crashDelete.Click += delegate
            {
                Dictionary<string, object> row;
                if (!RequireRow(_crashes, out row)) return;
                if (!Host.Confirm(L.T("delete"))) return;
                Call("crash.delete", J.Obj("bug_id", BugId(row)), 30000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshCrashes();
                });
            };
            crashBar.Controls.Add(crashDelete);
            TextBox crashDetail;
            _crashes = GridWithDetail(crashTab, out crashDetail, 130);
            crashTab.Controls.Add(crashBar);
            tabs.TabPages.Add(crashTab);

            Body.Controls.Add(tabs);
            Body.Controls.Add(_updateState);
            Body.Controls.Add(vulnRow);
        }

        private static string BugId(Dictionary<string, object> row)
        {
            string id = J.Str(row, "bug_id");
            if (id.Length == 0) id = J.Str(row, "id");
            return id;
        }

        public override void OnShow() { RefreshAll(); }
        public override void OnJobFinished(object data) { RefreshJobs(); }

        private void RefreshAll()
        {
            RefreshSync();
            RefreshJobs();
            RefreshCrashes();
        }

        private void RefreshSync()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("sync.status", delegate(object r)
            {
                _syncState.Text = L.T("syncState") + ": " +
                    DashboardScreen.Summarize(r).Replace("\n", "  ");
            });
        }

        private void RefreshJobs()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("job.list", J.Obj("limit", 30), 30000, delegate(object r)
            {
                FillGrid(_jobs, r, new[] { "job_id", "kind", "state", "findings", "started_at" });
            });
        }

        private void RefreshCrashes()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("crash.list", J.Obj("limit", 50), 30000, delegate(object r)
            {
                FillGrid(_crashes, r, new[] { "bug_id", "id", "created_at", "summary", "state" });
            });
        }
    }

    // ---------------- Incidents ----------------

    internal sealed class IncidentsScreen : Screen
    {
        private readonly DataGridView _incidents;
        private readonly TextBox _detail;

        public IncidentsScreen(MainForm host) : base(host, "incidents")
        {
            AddButton("refresh", true, delegate { RefreshAll(); });
            AddButton("closeIncident", false, delegate
            {
                Dictionary<string, object> row;
                if (!RequireRow(_incidents, out row)) return;
                long id = J.Long(row, "id", J.Long(row, "incident_id", -1));
                if (id < 0) { Host.SetStatus(L.T("selectRow"), true); return; }
                if (!Host.Confirm(L.T("closeIncident") + " #" + id)) return;
                Call("incident.close", J.Obj("incident_id", id), 30000, delegate(object r)
                {
                    Host.SetStatus(J.Pretty(r), false);
                    RefreshAll();
                });
            });
            var card = Ui.Card(null);
            _incidents = GridWithDetail(card, out _detail, 190);
            Body.Controls.Add(card);
        }

        public override void OnShow() { RefreshAll(); }

        private void RefreshAll()
        {
            if (!Host.Rpc.IsConnected) return;
            Call("incident.list", J.Obj("limit", 100), 30000, delegate(object r)
            {
                FillGrid(_incidents, r,
                    new[] { "id", "title", "severity", "state", "category", "created_at" });
            });
        }
    }
}

namespace MicsLegacy
{
    // ---------------- Settings ----------------

    internal sealed class SettingsScreen : Screen
    {
        private readonly ComboBox _lang, _theme, _channel;
        private readonly CheckBox _guardAutostart, _closeToTray, _autoResume, _dnd,
            _toast, _sound, _quarantineDefault;
        private readonly NumericUpDown _volume, _syncHours, _scanHours;
        private readonly TextBox _scanTarget, _updateUrl, _iocUrl, _nvdKey, _iocKey,
            _canaryPaths;

        public SettingsScreen(MainForm host) : base(host, "settings")
        {
            AddButton("refresh", false, delegate { Load(true); });
            AddButton("save", true, delegate { Save(); });
            AddButton("testNotify", false, delegate
            {
                Call("notify.test", delegate { Host.SetStatus(L.T("done"), false); });
            });
            AddButton("restartEngine", false, delegate { Host.RestartEngine(); });
            AddButton("tourReplay", false, delegate { Host.ShowGuidedTour(); });
            AddButton("reportBug", false, delegate { Host.ShowReportBug(); });

            var s = host.Settings;
            var scroll = new Panel
            {
                Dock = DockStyle.Fill, AutoScroll = true, BackColor = Ui.P.Panel,
                Padding = new Padding(16),
            };
            var flow = new FlowLayoutPanel
            {
                Dock = DockStyle.Top, AutoSize = true, FlowDirection = FlowDirection.TopDown,
                WrapContents = false, BackColor = Color.Transparent,
            };

            _lang = Ui.Combo(new[] { "ar", "en" }, J.Str(s, "lang"), 160);
            _theme = Ui.Combo(new[] { "dark", "light" }, J.Str(s, "theme"), 160);
            _channel = Ui.Combo(new[] { "stable", "beta" }, J.Str(s, "update_channel"), 160);
            flow.Controls.Add(Line("language", _lang));
            flow.Controls.Add(Line("theme", _theme));
            flow.Controls.Add(Line("updateChannel", _channel));

            _guardAutostart = Ui.Check(L.T("guardAutostart"), J.Bool(s, "guard_autostart", true));
            _closeToTray = Ui.Check(L.T("closeToTray"), J.Bool(s, "close_to_tray", false));
            _autoResume = Ui.Check(L.T("autoResume"), J.Bool(s, "auto_resume_scans", true));
            _dnd = Ui.Check(L.T("dnd"), J.Bool(s, "dnd", false));
            _toast = Ui.Check(L.T("toast"), J.Bool(s, "toast_enabled", true));
            _sound = Ui.Check(L.T("sound"), J.Bool(s, "sound_enabled", true));
            _quarantineDefault = Ui.Check(L.T("quarantineOnDetect"),
                J.Bool(s, "scan_quarantine_default", true));
            foreach (var check in new[] { _guardAutostart, _closeToTray, _autoResume, _dnd,
                         _toast, _sound, _quarantineDefault })
            {
                check.Margin = new Padding(0, 5, 0, 5);
                flow.Controls.Add(check);
            }

            _volume = Ui.Number((int)J.Long(s, "sound_volume", 70), 0, 100, 110);
            _syncHours = Ui.Number((int)J.Long(s, "sync_interval_hours", 6), 1, 720, 110);
            _scanHours = Ui.Number((int)J.Long(s, "scan_interval_hours", 0), 0, 168, 110);
            flow.Controls.Add(Line("soundVolume", _volume));
            flow.Controls.Add(Line("syncInterval", _syncHours));
            flow.Controls.Add(Line("scanInterval", _scanHours));

            _scanTarget = Ui.TextBox(J.Str(s, "scan_target"), 420);
            _updateUrl = Ui.TextBox(J.Str(s, "update_manifest_url"), 420);
            _iocUrl = Ui.TextBox(J.Str(s, "ioc_feed_url"), 420);
            _nvdKey = Ui.TextBox(J.Str(s, "nvd_api_key"), 420);
            _nvdKey.UseSystemPasswordChar = true;
            _iocKey = Ui.TextBox(J.Str(s, "ioc_feed_key"), 420);
            _iocKey.UseSystemPasswordChar = true;
            flow.Controls.Add(Line("scanTarget", _scanTarget));
            flow.Controls.Add(Line("updateUrl", _updateUrl));
            flow.Controls.Add(Line("iocUrl", _iocUrl));
            flow.Controls.Add(Line("nvdKey", _nvdKey));
            flow.Controls.Add(Line("iocKey", _iocKey));

            var canaryLabel = Ui.Label(L.T("canaryPaths"), Ui.Small, Ui.P.Muted);
            canaryLabel.Margin = new Padding(0, 10, 0, 4);
            flow.Controls.Add(canaryLabel);
            _canaryPaths = new TextBox
            {
                Width = 560, Height = 76, Multiline = true, Font = Ui.Mono,
                BorderStyle = BorderStyle.None,
                BackColor = Ui.P.Input, ForeColor = Ui.P.Text,
                ScrollBars = ScrollBars.Vertical,
            };
            var canary = J.Arr(J.Get(s, "canary_paths"));
            if (canary != null)
            {
                var lines = new List<string>();
                foreach (object p in canary) lines.Add(J.Text(p));
                _canaryPaths.Lines = lines.ToArray();
            }
            flow.Controls.Add(_canaryPaths);

            var about = Ui.Label(L.T("about"), Ui.Small, Ui.P.Muted);
            about.Margin = new Padding(0, 18, 0, 8);
            flow.Controls.Add(about);

            scroll.Controls.Add(flow);
            Body.Controls.Add(scroll);
        }

        private static FlowLayoutPanel Line(string key, Control input)
        {
            var row = Ui.Row();
            row.AutoSize = true;
            AddField(row, key, input);
            return row;
        }

        public override void OnShow() { Load(false); }

        private void Load(bool force)
        {
            if (!Host.Rpc.IsConnected) return;
            if (Host.SettingsLoaded && !force) return;
            Host.SettingsLoaded = true;
            Call("settings.get", delegate(object r)
            {
                Host.Settings = J.Dict(r) ?? Host.Settings;
                Host.SetStatus(L.T("done"), false);
                // Values were painted from Host.Settings at build time; a fresh
                // document rebuilds the shell so every field shows the truth.
                Host.RebuildShell(false);
            });
        }

        private void Save()
        {
            var paths = new ArrayList();
            foreach (string line in _canaryPaths.Lines)
                if (line.Trim().Length > 0) paths.Add(line.Trim());
            var patch = J.Obj(
                "lang", _lang.Text,
                "theme", _theme.Text,
                "update_channel", _channel.Text,
                "guard_autostart", _guardAutostart.Checked,
                "close_to_tray", _closeToTray.Checked,
                "auto_resume_scans", _autoResume.Checked,
                "dnd", _dnd.Checked,
                "toast_enabled", _toast.Checked,
                "sound_enabled", _sound.Checked,
                "scan_quarantine_default", _quarantineDefault.Checked,
                "sound_volume", (int)_volume.Value,
                "sync_interval_hours", (int)_syncHours.Value,
                "scan_interval_hours", (int)_scanHours.Value,
                "scan_target", _scanTarget.Text.Trim(),
                "update_manifest_url", _updateUrl.Text.Trim(),
                "ioc_feed_url", _iocUrl.Text.Trim(),
                "nvd_api_key", _nvdKey.Text,
                "ioc_feed_key", _iocKey.Text,
                "canary_paths", paths);
            Call("settings.set", patch, 30000, delegate(object r)
            {
                Host.Settings = J.Dict(r) ?? Host.Settings;
                Host.SetStatus(L.T("done"), false);
                Host.ApplyAppearanceFromSettings();
            });
        }
    }
}
