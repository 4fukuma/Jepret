using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace Jepret;

internal enum OutputAction { Copy, Save }

internal enum OverlayMode { Screenshot, Record }

/// Layar beku satu monitor: pilih area, coret, lalu salin/simpan. Mode rekam: pilih area saja, lalu Rekam.
/// Semua koordinat di sini piksel gambar; WPF baru dibagi skala monitor saat menggambar.
internal sealed class OverlayView : Canvas
{
    private abstract record Drag
    {
        public sealed record Creating(Point Start) : Drag;
        public sealed record Moving(Point Start, Rect Original) : Drag;
        public sealed record Resizing(int Handle, Rect Original) : Drag;
        public sealed record Drawing : Drag;
        public sealed record SensorMoving(int Index, Point Start, Rect Original) : Drag;
        public sealed record SensorResizing(int Index, int Handle, Rect Original) : Drag;
    }

    public event Action<BitmapSource, OutputAction>? Finished;
    public event Action? Cancelled;
    /// Area rekam sudah dipilih, dalam piksel monitor ini.
    public event Action<Int32Rect>? RecordingRequested;
    /// Mode rekam: area pilihan atau pilihan kamera berubah. null = belum ada area.
    public event Action<Rect?>? RecordAreaChanged;
    /// Pilihan area baru dimulai di monitor ini.
    public event Action? SelectionStarted;

    private readonly BitmapSource _image;
    private readonly double _scale;
    private readonly LayerRenderer _renderer;
    private readonly OverlayMode _mode;
    private readonly Toolbar? _toolbar;
    private readonly FrameworkElement _bar;
    private readonly DispatcherTimer _flashTimer = new() { Interval = TimeSpan.FromSeconds(2.5) };
    private readonly List<Annotation[]> _history = [];

    private Drag? _drag;
    private Annotation? _current;
    private Annotation[]? _beforeDrag;
    private string? _flash;
    private TextBox? _textBox;

    private Tool _tool = Tool.Select;
    private Color _color = Toolbar.Palette[0];
    private double _lineWidth = 3;
    private SensorStyle _sensorStyle = Settings.Current.SensorStyle;

    public OverlayView(BitmapSource image, double scale, OverlayMode mode = OverlayMode.Screenshot)
    {
        _mode = mode;
        _image = image;
        _scale = scale;
        _renderer = new LayerRenderer(image, scale);
        Focusable = true;
        FocusVisualStyle = null;
        ClipToBounds = true;
        Cursor = Cursors.Cross;
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.NearestNeighbor);
        _bar = mode == OverlayMode.Record ? new RecordBar(this) : _toolbar = new Toolbar(this);
        _bar.Visibility = Visibility.Collapsed;
        Children.Add(_bar);
        _flashTimer.Tick += (_, _) => { _flashTimer.Stop(); _flash = null; InvalidateVisual(); };
    }

    // MARK: - Keadaan

    public Rect? Selection { get; private set; }
    public Annotation[] Annotations { get; private set; } = [];
    /// Sensor yang sedang dipilih (bisa digeser, diubah ukuran, dihapus).
    public int? SelectedSensor { get; private set; }

    private Rect ImageBounds => new(0, 0, _image.PixelWidth, _image.PixelHeight);

    public Tool Tool
    {
        get => _tool;
        set { _tool = value; Refresh(); }
    }

    public double LineWidth
    {
        get => _lineWidth;
        set { _lineWidth = Math.Clamp(value, 1, 30); Refresh(); }
    }

    public Color Color
    {
        get => _color;
        set
        {
            _color = value;
            if (SelectedSensor is { } i && Annotations[i].SensorStyle == SensorStyle.Solid)
                Replace(i, Annotations[i] with { Color = value }, remember: true);
            Refresh();
        }
    }

    public SensorStyle SensorStyle
    {
        get => _sensorStyle;
        set
        {
            _sensorStyle = value;
            if (SelectedSensor is { } i && Annotations[i].SensorStyle != value)
                Replace(i, Annotations[i] with { SensorStyle = value }, remember: true);
            Refresh();
        }
    }

    private void Refresh()
    {
        _toolbar?.Refresh();
        InvalidateVisual();
    }

    private void Remember()
    {
        _history.Add(Annotations);
        if (_history.Count > 100) _history.RemoveAt(0);
    }

    private void Replace(int index, Annotation annotation, bool remember = false)
    {
        if (remember) Remember();
        var copy = (Annotation[])Annotations.Clone();
        copy[index] = annotation;
        Annotations = copy;
    }

    private void Add(Annotation annotation)
    {
        Remember();
        Annotations = [.. Annotations, annotation];
    }

    /// Buang pilihan (mis. karena area dipilih di monitor lain).
    public void ClearSelection()
    {
        RemoveTextBox();
        Selection = null;
        Annotations = [];
        _history.Clear();
        _drag = null;
        _current = null;
        SelectedSensor = null;
        LayoutToolbar();
        InvalidateVisual();
    }

    // MARK: - Gambar

    protected override void OnRender(DrawingContext dc)
    {
        dc.PushTransform(new ScaleTransform(1 / _scale, 1 / _scale));
        dc.DrawImage(_image, ImageBounds);

        var dim = new GeometryGroup { FillRule = FillRule.EvenOdd, Children = { new RectangleGeometry(ImageBounds) } };
        if (Selection is { } hole) dim.Children.Add(new RectangleGeometry(hole));
        dc.DrawGeometry(new SolidColorBrush(Color.FromArgb(115, 0, 0, 0)), null, dim);

        if (Selection is not { } sel)
        {
            DrawHint(dc, _mode == OverlayMode.Record ? "Seret untuk memilih area yang direkam  ·  Esc untuk batal" : "Seret untuk memilih area  ·  Esc untuk batal", new Point(ImageBounds.Width / 2, ImageBounds.Height / 2));
            return;
        }

        dc.PushClip(new RectangleGeometry(sel));
        foreach (var layer in _renderer.Layers(_current is null ? Annotations : [.. Annotations, _current])) dc.DrawDrawing(layer);
        dc.Pop();
        if (SelectedSensor is { } i) DrawSensorMarks(dc, Annotations[i].Rect);

        var frame = sel;
        frame.Inflate(0.5 * _scale, 0.5 * _scale);
        dc.DrawRectangle(null, new Pen(_mode == OverlayMode.Record ? PanelColor.Brush(PanelColor.Red) : Brushes.White, _scale) { DashStyle = new DashStyle([4, 3], 0), DashCap = PenLineCap.Flat }, frame);
        var edge = new Pen(new SolidColorBrush(Color.FromArgb(153, 0, 0, 0)), _scale);
        foreach (var handle in Handles(sel, 7)) dc.DrawRectangle(Brushes.White, edge, handle);

        var badgeY = sel.Top - 24 * _scale;
        DrawBadge(dc, $"{sel.Width:0} × {sel.Height:0}", new Point(sel.Left, badgeY < 4 * _scale ? sel.Top + 6 * _scale : badgeY));
        if (_flash is not null) DrawHint(dc, _flash, new Point(sel.Left + sel.Width / 2, Math.Max(sel.Top + 24 * _scale, 40 * _scale)));
    }

    /// Bingkai + pegangan sensor terpilih. Hanya di layar, tidak ikut ke hasil.
    private void DrawSensorMarks(DrawingContext dc, Rect rect)
    {
        var blue = new SolidColorBrush(Toolbar.Palette[3]);
        var frame = rect;
        frame.Inflate(1.5 * _scale, 1.5 * _scale);
        dc.DrawRoundedRectangle(null, new Pen(blue, 1.5 * _scale), frame, 4 * _scale, 4 * _scale);
        foreach (var h in Handles(rect, 6))
            dc.DrawEllipse(Brushes.White, new Pen(blue, _scale), new Point(h.X + h.Width / 2, h.Y + h.Height / 2), h.Width / 2, h.Height / 2);
    }

    private FormattedText Label(string text, double size) =>
        new(text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight,
            new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Medium, FontStretches.Normal), size * _scale, Brushes.White, 1);

    private void DrawHint(DrawingContext dc, string text, Point center)
    {
        var label = Label(text, 15);
        var box = new Rect(center.X - label.Width / 2 - 14 * _scale, center.Y - label.Height / 2 - 8 * _scale, label.Width + 28 * _scale, label.Height + 16 * _scale);
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(166, 0, 0, 0)), null, box, 8 * _scale, 8 * _scale);
        dc.DrawText(label, new Point(box.X + 14 * _scale, box.Y + 8 * _scale));
    }

    private void DrawBadge(DrawingContext dc, string text, Point origin)
    {
        var label = Label(text, 11);
        dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromArgb(179, 0, 0, 0)), null,
            new Rect(origin.X, origin.Y, label.Width + 12 * _scale, label.Height + 4 * _scale), 4 * _scale, 4 * _scale);
        dc.DrawText(label, new Point(origin.X + 6 * _scale, origin.Y + 2 * _scale));
    }

    /// Delapan pegangan, searah jarum jam dari kiri atas.
    private Rect[] Handles(Rect r, double size)
    {
        double s = size * _scale, midX = r.Left + r.Width / 2, midY = r.Top + r.Height / 2;
        Point[] points =
        [
            r.TopLeft, new(midX, r.Top), r.TopRight, new(r.Right, midY),
            r.BottomRight, new(midX, r.Bottom), r.BottomLeft, new(r.Left, midY),
        ];
        return Array.ConvertAll(points, p => new Rect(p.X - s / 2, p.Y - s / 2, s, s));
    }

    private int HandleAt(Rect r, double size, double slack, Point p) =>
        Array.FindIndex(Handles(r, size), h => { h.Inflate(slack * _scale, slack * _scale); return h.Contains(p); });

    // MARK: - Mouse

    private Point Pixel(MouseEventArgs e)
    {
        var p = e.GetPosition(this);
        return new Point(p.X * _scale, p.Y * _scale);
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        Focus();
        PointerDown(Pixel(e));
        if (_drag is not null) CaptureMouse();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (_drag is not null) PointerMove(Pixel(e));
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) => ReleaseMouseCapture();

    // Juga terpanggil kalau capture direbut (mis. Alt+Tab di tengah seretan).
    protected override void OnLostMouseCapture(MouseEventArgs e)
    {
        if (ReferenceEquals(e.OriginalSource, this)) PointerUp();
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e) => LineWidth += Math.Sign(e.Delta);

    public void PointerDown(Point p)
    {
        CommitText();
        if (Selection is { } sel)
        {
            // Pegangan sensor terpilih didahulukan dari pegangan area.
            if (SelectedSensor is { } chosen && HandleAt(Annotations[chosen].Rect, 6, 4, p) is >= 0 and var grip)
            {
                _beforeDrag = Annotations;
                _drag = new Drag.SensorResizing(chosen, grip, Annotations[chosen].Rect);
                return;
            }
            if (sel.Contains(p) && Tool is Tool.Select or Tool.Sensor
                && Array.FindLastIndex(Annotations, a => a.Tool == Tool.Sensor && a.Rect.Contains(p)) is >= 0 and var hit && sel.Contains(p))
            {
                SelectedSensor = hit;
                _beforeDrag = Annotations;
                _drag = new Drag.SensorMoving(hit, p, Annotations[hit].Rect);
                InvalidateVisual();
                return;
            }
            SelectedSensor = null;
            InvalidateVisual();

            if (HandleAt(sel, 7, 5, p) is >= 0 and var handle)
            {
                _drag = new Drag.Resizing(handle, sel);
                return;
            }
            if (sel.Contains(p))
            {
                switch (Tool)
                {
                    case Tool.Select: _drag = new Drag.Moving(p, sel); break;
                    case Tool.Text: BeginText(p); break;
                    default:
                        _current = new Annotation(Tool, [p], Color, LineWidth) { SensorStyle = SensorStyle };
                        _drag = new Drag.Drawing();
                        break;
                }
                return;
            }
        }

        // Klik di luar area: mulai pilih area baru.
        ClearSelection();
        SelectionStarted?.Invoke();
        _drag = new Drag.Creating(p);
    }

    public void PointerMove(Point p)
    {
        p = new Point(Math.Clamp(p.X, 0, ImageBounds.Width), Math.Clamp(p.Y, 0, ImageBounds.Height));
        switch (_drag)
        {
            case Drag.Creating d:
                Selection = Snap(new Rect(d.Start, p));
                break;

            case Drag.Moving d:
                Selection = Snap(new Rect(
                    Math.Clamp(d.Original.X + p.X - d.Start.X, 0, ImageBounds.Width - d.Original.Width),
                    Math.Clamp(d.Original.Y + p.Y - d.Start.Y, 0, ImageBounds.Height - d.Original.Height),
                    d.Original.Width, d.Original.Height));
                break;

            case Drag.Resizing d:
                Selection = Snap(Resize(d.Original, d.Handle, p));
                break;

            case Drag.Drawing when _current is { } a:
                _current = a with { Points = a.Tool is Tool.Pen or Tool.Marker ? [.. a.Points, p] : [a.Points[0], p] };
                break;

            case Drag.SensorMoving d when Selection is { } sel:
                // Minimal 4 px tetap di dalam area supaya masih bisa dipegang.
                SetSensorRect(d.Index, new Rect(
                    Math.Clamp(Math.Round(d.Original.X + p.X - d.Start.X), sel.Left - d.Original.Width + 4, sel.Right - 4),
                    Math.Clamp(Math.Round(d.Original.Y + p.Y - d.Start.Y), sel.Top - d.Original.Height + 4, sel.Bottom - 4),
                    d.Original.Width, d.Original.Height));
                break;

            case Drag.SensorResizing d:
                var resized = Snap(Resize(d.Original, d.Handle, p));
                if (resized is { Width: >= 4, Height: >= 4 }) SetSensorRect(d.Index, resized);
                break;
        }
        LayoutToolbar();
        InvalidateVisual();
    }

    public void PointerUp()
    {
        var drag = _drag;
        _drag = null;
        switch (drag)
        {
            case Drag.Creating when Selection is not { Width: >= 4, Height: >= 4 }:
                Selection = null;
                break;

            case Drag.Drawing when _current is { } a:
                _current = null;
                if (a.Tool != Tool.Sensor)
                {
                    Add(a);
                }
                else if (Snap(a.Rect) is { Width: >= 4, Height: >= 4 } r)
                {
                    Add(a with { Points = [r.TopLeft, r.BottomRight] });
                    SelectedSensor = Annotations.Length - 1;
                }
                break;

            case Drag.SensorMoving or Drag.SensorResizing:
                if (_beforeDrag is { } before && !ReferenceEquals(before, Annotations)) _history.Add(before);
                _beforeDrag = null;
                break;
        }
        LayoutToolbar();
        InvalidateVisual();
    }

    private void SetSensorRect(int index, Rect r)
    {
        if (Annotations[index].Rect != r) Replace(index, Annotations[index] with { Points = [r.TopLeft, r.BottomRight] });
    }

    private static Rect Snap(Rect r) => new(Math.Round(r.X), Math.Round(r.Y), Math.Round(r.Width), Math.Round(r.Height));

    private static Rect Resize(Rect r, int handle, Point p)
    {
        double left = r.Left, right = r.Right, top = r.Top, bottom = r.Bottom;
        if (handle is 0 or 6 or 7) left = p.X;
        if (handle is 2 or 3 or 4) right = p.X;
        if (handle is 0 or 1 or 2) top = p.Y;
        if (handle is 4 or 5 or 6) bottom = p.Y;
        return new Rect(new Point(left, top), new Point(right, bottom));
    }

    // MARK: - Teks

    private void BeginText(Point p)
    {
        var brush = new SolidColorBrush(Color);
        var box = _textBox = new TextBox
        {
            FontFamily = new FontFamily("Segoe UI"),
            FontWeight = FontWeights.SemiBold,
            FontSize = Annotation.FontSize(LineWidth),
            Foreground = brush,
            CaretBrush = brush,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0),
            MinWidth = 60,
            Tag = Color,
        };
        box.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter) { e.Handled = true; CommitText(); }
            else if (e.Key == Key.Escape) { e.Handled = true; RemoveTextBox(); }
        };
        Children.Add(box);
        box.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        SetLeft(box, p.X / _scale);
        SetTop(box, Math.Round(p.Y / _scale - box.DesiredSize.Height / 2));
        UpdateLayout();
        box.Focus();
    }

    /// Kotak teks yang sedang diketik (untuk uji).
    internal TextBox? ActiveTextBox => _textBox;

    private void CommitText()
    {
        if (_textBox is not { } box) return;
        var text = box.Text.Trim();
        if (text.Length > 0)
        {
            // Posisi huruf pertama persis seperti yang terlihat saat mengetik.
            box.UpdateLayout();
            var start = box.GetRectFromCharacterIndex(box.Text.IndexOf(text, StringComparison.Ordinal));
            var origin = box.TranslatePoint(start.TopLeft, this);
            Add(new Annotation(Tool.Text, [new Point(origin.X * _scale, origin.Y * _scale)], (Color)box.Tag, (box.FontSize - 14) / 2) { Text = text });
        }
        RemoveTextBox();
    }

    private void RemoveTextBox()
    {
        if (_textBox is not { } box) return;
        _textBox = null;
        Children.Remove(box);
        Focus();
        InvalidateVisual();
    }

    // MARK: - Keyboard

    protected override void OnKeyDown(KeyEventArgs e)
    {
        // Selama mengetik teks, tombol milik kotak teks.
        if (_textBox is null) e.Handled = HandleKey(e.Key, Keyboard.Modifiers);
    }

    public bool HandleKey(Key key, ModifierKeys modifiers)
    {
        if (_mode == OverlayMode.Record)
        {
            if (modifiers != ModifierKeys.None) return false;
            if (key == Key.Escape) Cancel();
            else if (key == Key.Enter) StartRecording();
            else if (key == Key.C) ToggleCamera();
            else return false;
            return true;
        }
        if (modifiers == ModifierKeys.Control)
        {
            switch (key)
            {
                case Key.C: Finish(OutputAction.Copy); return true;
                case Key.S: Finish(OutputAction.Save); return true;
                case Key.Z: Undo(); return true;
                default: return false;
            }
        }
        if (modifiers is not (ModifierKeys.None or ModifierKeys.Shift)) return false;
        switch (key)
        {
            case Key.Escape: Cancel(); break;
            case Key.Enter: Finish(OutputAction.Copy); break;
            case Key.Delete or Key.Back: DeleteSelectedSensor(); break;
            case Key.V: Tool = Tool.Select; break;
            case Key.P: Tool = Tool.Pen; break;
            case Key.L: Tool = Tool.Line; break;
            case Key.A: Tool = Tool.Arrow; break;
            case Key.R: Tool = Tool.Rect; break;
            case Key.M: Tool = Tool.Marker; break;
            case Key.T: Tool = Tool.Text; break;
            // S pertama: alat Sensor. S lagi: ganti gaya (Blur → Mozaik → Kotak).
            case Key.S when Tool == Tool.Sensor: PickSensorStyle(SensorStyle.Next()); break;
            case Key.S:
                Tool = Tool.Sensor;
                Flash($"Sensor: {SensorStyle.Label()}  ·  S lagi untuk ganti gaya");
                break;
            default: return false;
        }
        return true;
    }

    // MARK: - Aksi

    public void PickSensorStyle(SensorStyle style)
    {
        Tool = Tool.Sensor;
        SensorStyle = style;
        Settings.Update(s => s with { SensorStyle = style });
        Flash($"Sensor: {style.Label()}");
    }

    public void Undo()
    {
        if (_history.Count == 0) return;
        Annotations = _history[^1];
        _history.RemoveAt(_history.Count - 1);
        SelectedSensor = null;
        InvalidateVisual();
    }

    private void DeleteSelectedSensor()
    {
        if (SelectedSensor is not { } i) return;
        Remember();
        Annotations = [.. Annotations[..i], .. Annotations[(i + 1)..]];
        SelectedSensor = null;
        InvalidateVisual();
    }

    public void Cancel() => Cancelled?.Invoke();

    public void Finish(OutputAction action)
    {
        CommitText();
        if (RenderSelection() is { } image) Finished?.Invoke(image, action);
    }

    public void ToggleCamera()
    {
        (_bar as RecordBar)?.Change(s => s with { RecordCamera = !s.RecordCamera },
            s => s.RecordCamera ? "Kamera nyala: gelembung muka ikut terekam" : "Kamera mati");
        LayoutToolbar();
    }

    public void StartRecording()
    {
        if (Selection is not { } r) return;
        var smallest = Recorder.SmallestArea(_scale);
        if (r.Width < smallest || r.Height < smallest) Flash($"Area terlalu kecil untuk direkam (minimal {smallest} × {smallest})");
        else RecordingRequested?.Invoke(new Int32Rect((int)r.X, (int)r.Y, (int)r.Width, (int)r.Height));
    }

    /// Piksel asli area pilihan + coretan, pada resolusi penuh.
    public BitmapSource? RenderSelection() =>
        Selection is { Width: >= 1, Height: >= 1 } r
            ? _renderer.Render(new Int32Rect((int)r.X, (int)r.Y, (int)r.Width, (int)r.Height), Annotations)
            : null;

    internal void Flash(string text)
    {
        _flash = text;
        _flashTimer.Stop();
        _flashTimer.Start();
        InvalidateVisual();
    }

    // MARK: - Toolbar

    /// Di bawah area, rata kanan. Tidak muat → di atas area. Tidak muat juga → di dalam area.
    private void LayoutToolbar()
    {
        if (_mode == OverlayMode.Record) RecordAreaChanged?.Invoke(Selection);
        if (Selection is not { } sel || _drag is Drag.Creating)
        {
            _bar.Visibility = Visibility.Collapsed;
            return;
        }
        _bar.Visibility = Visibility.Visible;
        _bar.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var size = _bar.DesiredSize;
        double width = ImageBounds.Width / _scale, height = ImageBounds.Height / _scale;
        var y = sel.Bottom / _scale + 8;
        if (y + size.Height > height - 6) y = sel.Top / _scale - size.Height - 8;
        if (y < 6) y = sel.Bottom / _scale - size.Height - 8;
        SetLeft(_bar, Math.Round(Math.Max(6, Math.Min(sel.Right / _scale - size.Width, width - size.Width - 6))));
        SetTop(_bar, Math.Round(y));
    }
}
