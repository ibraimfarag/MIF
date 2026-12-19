using System;
using System.Collections.Generic;
using System.Drawing;
using System.Windows.Forms;

namespace MicsLegacy
{
    /// <summary>
    /// The custom desktop notification card: a borderless top-most window in
    /// the bottom corner that follows the UI language (left in Arabic RTL,
    /// right in English), fed by the engine's `alert` notifications
    /// {kind, severity, title, body, detail?}. Clicking opens the app.
    /// </summary>
    internal sealed class NotifyCard : Form
    {
        private static readonly List<NotifyCard> Open = new List<NotifyCard>();
        private readonly Timer _life;
        private readonly Action _onClick;

        private NotifyCard(string severity, string title, string body, string detail,
            Action onClick)
        {
            _onClick = onClick;
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            Size = new Size(380, string.IsNullOrEmpty(detail) ? 118 : 146);
            BackColor = Ui.P.Panel;
            RightToLeft = L.Rtl ? RightToLeft.Yes : RightToLeft.No;
            RightToLeftLayout = L.Rtl;
            Cursor = Cursors.Hand;

            Color stripe = severity == "critical" || severity == "high" ? Ui.P.Bad
                : severity == "medium" ? Ui.P.Warn : Ui.P.Accent;
            var bar = new Panel { Dock = DockStyle.Left, Width = 6, BackColor = stripe };
            Controls.Add(bar);

            var close = new Button
            {
                Text = "✕",
                Font = Ui.Small,
                Size = new Size(28, 24),
                FlatStyle = FlatStyle.Flat,
                BackColor = Color.Transparent,
                ForeColor = Ui.P.Muted,
                Cursor = Cursors.Hand,
            };
            close.FlatAppearance.BorderSize = 0;
            close.Location = new Point(Width - 32, 4);
            close.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            close.Click += delegate { Close(); };
            Controls.Add(close);

            var titleLabel = Ui.Label(title, Ui.Head, Ui.P.Text);
            titleLabel.AutoSize = false;
            titleLabel.Location = new Point(18, 12);
            titleLabel.Size = new Size(Width - 64, 24);
            Controls.Add(titleLabel);

            var bodyLabel = Ui.Label(body, Ui.Body, Ui.P.Text);
            bodyLabel.AutoSize = false;
            bodyLabel.Location = new Point(18, 40);
            bodyLabel.Size = new Size(Width - 36, 44);
            Controls.Add(bodyLabel);

            if (!string.IsNullOrEmpty(detail))
            {
                var detailLabel = Ui.Label(detail, Ui.Small, Ui.P.Muted);
                detailLabel.AutoSize = false;
                detailLabel.Font = Ui.Mono;
                detailLabel.Location = new Point(18, 88);
                detailLabel.Size = new Size(Width - 36, 44);
                Controls.Add(detailLabel);
            }

            foreach (Control c in Controls)
            {
                if (c == close) continue;
                c.Click += delegate { OpenApp(); };
            }
            Click += delegate { OpenApp(); };

            _life = new Timer { Interval = 9000 };
            _life.Tick += delegate { Close(); };
            _life.Start();

            FormClosed += delegate
            {
                _life.Dispose();
                Open.Remove(this);
                Restack();
            };
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        private void OpenApp()
        {
            var cb = _onClick;
            Close();
            if (cb != null) cb();
        }

        public static void Show(object card, Action onClick)
        {
            string severity = J.Str(card, "severity");
            string title = J.Str(card, "title");
            string body = J.Str(card, "body");
            string detail = J.Str(card, "detail");
            if (title.Length == 0 && body.Length == 0) return;
            var form = new NotifyCard(severity, title, body, detail, onClick);
            Open.Add(form);
            form.Place();
            form.Show();
        }

        private void Place()
        {
            var area = System.Windows.Forms.Screen.PrimaryScreen.WorkingArea;
            int index = Open.IndexOf(this);
            int y = area.Bottom - 16 - Height - index * (Height + 10);
            int x = L.Rtl ? area.Left + 16 : area.Right - 16 - Width;
            Location = new Point(x, Math.Max(area.Top + 8, y));
        }

        private static void Restack()
        {
            foreach (var card in Open) card.Place();
        }
    }
}
