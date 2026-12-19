using System;
using System.Drawing;
using System.Windows.Forms;

namespace MicsLegacy
{
    /// <summary>Brand palette: light mint/teal/navy, dark plum/charcoal/lavender/mint, dark and light, no borders —
    /// the same direction as the main app, expressed in plain WinForms.</summary>
    internal sealed class Palette
    {
        public Color Bg, Panel, PanelAlt, Text, Muted, Accent, OnAccent, Good, Warn, Bad, Input;
        public bool Dark;

        public static Palette For(bool dark)
        {
            if (dark)
                return new Palette
                {
                    Dark = true,
                    Bg = Color.FromArgb(23, 16, 31),
                    Panel = Color.FromArgb(36, 24, 50),
                    PanelAlt = Color.FromArgb(46, 32, 64),
                    Text = Color.FromArgb(243, 238, 250),
                    Muted = Color.FromArgb(185, 174, 201),
                    Accent = Color.FromArgb(62, 214, 181),
                    OnAccent = Color.FromArgb(23, 16, 31),
                    Good = Color.FromArgb(62, 207, 142),
                    Warn = Color.FromArgb(251, 146, 60),
                    Bad = Color.FromArgb(251, 95, 123),
                    Input = Color.FromArgb(18, 11, 26),
                };
            return new Palette
            {
                Dark = false,
                Bg = Color.FromArgb(242, 250, 247),
                Panel = Color.FromArgb(255, 255, 255),
                PanelAlt = Color.FromArgb(217, 242, 231),
                Text = Color.FromArgb(10, 37, 64),
                Muted = Color.FromArgb(78, 106, 114),
                Accent = Color.FromArgb(11, 122, 120),
                OnAccent = Color.White,
                Good = Color.FromArgb(5, 107, 79),
                Warn = Color.FromArgb(154, 52, 18),
                Bad = Color.FromArgb(190, 18, 60),
                Input = Color.White,
            };
        }
    }

    internal static class Ui
    {
        public static Palette P = Palette.For(true);
        public static readonly Font Body = new Font("Segoe UI", 10f);
        public static readonly Font Small = new Font("Segoe UI", 9f);
        public static readonly Font Title = new Font("Segoe UI", 16f, FontStyle.Bold);
        public static readonly Font Head = new Font("Segoe UI", 11f, FontStyle.Bold);
        public static readonly Font Mono = new Font("Consolas", 9f);

        public static Label Label(string text, Font font, Color color)
        {
            return new Label
            {
                Text = text,
                Font = font ?? Body,
                ForeColor = color,
                AutoSize = true,
                BackColor = Color.Transparent,
            };
        }

        public static Button Button(string text, bool primary)
        {
            var b = new Button
            {
                Text = text,
                Font = Body,
                AutoSize = true,
                Height = 34,
                Padding = new Padding(12, 4, 12, 4),
                FlatStyle = FlatStyle.Flat,
                Cursor = Cursors.Hand,
                BackColor = primary ? P.Accent : P.PanelAlt,
                ForeColor = primary ? P.OnAccent : P.Text,
                UseVisualStyleBackColor = false,
            };
            b.FlatAppearance.BorderSize = 0;
            b.FlatAppearance.MouseOverBackColor = primary
                ? ControlPaint.Light(P.Accent, 0.15f) : P.Panel;
            return b;
        }

        public static TextBox TextBox(string text, int width)
        {
            return new TextBox
            {
                Text = text ?? "",
                Font = Body,
                Width = width,
                Height = 30,
                BorderStyle = BorderStyle.None,
                BackColor = P.Input,
                ForeColor = P.Text,
            };
        }

        public static CheckBox Check(string text, bool value)
        {
            return new CheckBox
            {
                Text = text,
                Checked = value,
                Font = Body,
                ForeColor = P.Text,
                AutoSize = true,
                BackColor = Color.Transparent,
            };
        }

        public static ComboBox Combo(string[] items, string selected, int width)
        {
            var c = new ComboBox
            {
                Font = Body,
                Width = width,
                Height = 30,
                DropDownStyle = ComboBoxStyle.DropDownList,
                BackColor = P.Input,
                ForeColor = P.Text,
                FlatStyle = FlatStyle.Flat,
            };
            c.Items.AddRange(items);
            int i = Array.IndexOf(items, selected);
            c.SelectedIndex = i >= 0 ? i : 0;
            return c;
        }

        public static NumericUpDown Number(int value, int min, int max, int width)
        {
            return new NumericUpDown
            {
                Font = Body,
                Width = width,
                Height = 30,
                Minimum = min,
                Maximum = max,
                Value = Math.Max(min, Math.Min(max, value)),
                BackColor = P.Input,
                ForeColor = P.Text,
                BorderStyle = BorderStyle.None,
            };
        }

        public static DataGridView Grid()
        {
            var g = new DataGridView
            {
                Dock = DockStyle.Fill,
                ReadOnly = true,
                AllowUserToAddRows = false,
                AllowUserToDeleteRows = false,
                AllowUserToResizeRows = false,
                MultiSelect = false,
                SelectionMode = DataGridViewSelectionMode.FullRowSelect,
                AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill,
                RowHeadersVisible = false,
                BorderStyle = BorderStyle.None,
                BackgroundColor = P.Panel,
                GridColor = P.Panel,
                Font = Small,
                EnableHeadersVisualStyles = false,
            };
            g.ColumnHeadersDefaultCellStyle.BackColor = P.PanelAlt;
            g.ColumnHeadersDefaultCellStyle.ForeColor = P.Text;
            g.ColumnHeadersDefaultCellStyle.Font = new Font("Segoe UI", 9f, FontStyle.Bold);
            g.ColumnHeadersBorderStyle = DataGridViewHeaderBorderStyle.None;
            g.DefaultCellStyle.BackColor = P.Panel;
            g.DefaultCellStyle.ForeColor = P.Text;
            g.DefaultCellStyle.SelectionBackColor = P.Accent;
            g.DefaultCellStyle.SelectionForeColor = P.OnAccent;
            g.AlternatingRowsDefaultCellStyle.BackColor = P.Bg;
            g.AlternatingRowsDefaultCellStyle.ForeColor = P.Text;
            return g;
        }

        public static TextBox DetailBox()
        {
            return new TextBox
            {
                Dock = DockStyle.Fill,
                Multiline = true,
                ReadOnly = true,
                ScrollBars = ScrollBars.Both,
                WordWrap = false,
                Font = Mono,
                BorderStyle = BorderStyle.None,
                BackColor = P.Input,
                ForeColor = P.Text,
            };
        }

        /// <summary>A titled card panel that fills its cell.</summary>
        public static Panel Card(string title)
        {
            var card = new Panel { Dock = DockStyle.Fill, BackColor = P.Panel, Padding = new Padding(12) };
            if (!string.IsNullOrEmpty(title))
            {
                var head = Label(title, Head, P.Text);
                head.Dock = DockStyle.Top;
                head.Height = 26;
                card.Controls.Add(head);
            }
            return card;
        }

        public static FlowLayoutPanel Row()
        {
            return new FlowLayoutPanel
            {
                Dock = DockStyle.Top,
                AutoSize = true,
                WrapContents = true,
                FlowDirection = FlowDirection.LeftToRight,
                BackColor = Color.Transparent,
                Padding = new Padding(0, 2, 0, 6),
            };
        }

        /// <summary>Shield mark drawn in code — no image asset to ship.</summary>
        public static Icon ShieldIcon(int size)
        {
            using (var bmp = new Bitmap(size, size))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                float s = size;
                var pts = new[]
                {
                    new PointF(s * 0.5f, s * 0.04f),
                    new PointF(s * 0.88f, s * 0.18f),
                    new PointF(s * 0.88f, s * 0.52f),
                    new PointF(s * 0.5f, s * 0.96f),
                    new PointF(s * 0.12f, s * 0.52f),
                    new PointF(s * 0.12f, s * 0.18f),
                };
                using (var brush = new SolidBrush(P.Accent)) g.FillPolygon(brush, pts);
                using (var pen = new Pen(Color.White, Math.Max(2f, s * 0.09f)))
                {
                    pen.StartCap = System.Drawing.Drawing2D.LineCap.Round;
                    pen.EndCap = System.Drawing.Drawing2D.LineCap.Round;
                    g.DrawLines(pen, new[]
                    {
                        new PointF(s * 0.32f, s * 0.52f),
                        new PointF(s * 0.46f, s * 0.66f),
                        new PointF(s * 0.70f, s * 0.34f),
                    });
                }
                return Icon.FromHandle(bmp.GetHicon());
            }
        }
    }
}
