using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;

namespace Jepret;

/// Mengubah coretan jadi lapisan gambar di atas tangkapan layar. Preview dan hasil salin/simpan memakai
/// lapisan yang sama, jadi hasilnya identik.
internal sealed class LayerRenderer(BitmapSource image, double scale)
{
    private static readonly Typeface TextFace =
        new(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

    private readonly List<(Annotation Source, Drawing Layer)> _cache = [];

    private Rect Bounds => new(0, 0, image.PixelWidth, image.PixelHeight);

    /// Satu lapisan per coretan, urut dari bawah. Lapisan bergantung pada coretan di bawahnya (stabilo),
    /// jadi yang dipakai ulang hanya awalan daftar yang belum berubah.
    public IReadOnlyList<Drawing> Layers(IReadOnlyList<Annotation> annotations)
    {
        var same = 0;
        while (same < annotations.Count && same < _cache.Count && ReferenceEquals(_cache[same].Source, annotations[same])) same++;
        _cache.RemoveRange(same, _cache.Count - same);
        for (var i = same; i < annotations.Count; i++) _cache.Add((annotations[i], Make(annotations[i])));
        return _cache.ConvertAll(c => c.Layer);
    }

    /// Piksel asli area `area` ditambah semua coretan.
    public BitmapSource Render(Int32Rect area, IReadOnlyList<Annotation> annotations)
    {
        var flat = new FormatConvertedBitmap(Flatten(area, Layers(annotations)), PixelFormats.Bgr24, null, 0);
        var stride = (area.Width * 3 + 3) & ~3;
        var pixels = new byte[stride * area.Height];
        flat.CopyPixels(pixels, stride, 0);
        // DPI disimpan di PNG supaya ukuran tampilnya benar di layar berskala.
        var result = BitmapSource.Create(area.Width, area.Height, 96 * scale, 96 * scale, PixelFormats.Bgr24, null, pixels, stride);
        result.Freeze();
        return result;
    }

    private RenderTargetBitmap Flatten(Int32Rect area, IEnumerable<Drawing> layers)
    {
        var visual = new DrawingVisual();
        RenderOptions.SetBitmapScalingMode(visual, BitmapScalingMode.NearestNeighbor);
        using (var dc = visual.RenderOpen())
        {
            dc.PushTransform(new TranslateTransform(-area.X, -area.Y));
            dc.DrawImage(image, Bounds);
            foreach (var layer in layers) dc.DrawDrawing(layer);
        }
        return Rasterize(visual, area.Width, area.Height);
    }

    private static RenderTargetBitmap Rasterize(Visual visual, int width, int height)
    {
        var bitmap = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        bitmap.Freeze();
        return bitmap;
    }

    private Drawing Make(Annotation a)
    {
        Drawing layer = a.Tool switch
        {
            Tool.Sensor => Sensor(a),
            Tool.Marker => Marker(a),
            Tool.Text => Text(a),
            _ => Vector(a),
        };
        layer.Freeze();
        return layer;
    }

    // MARK: - Vektor

    private Pen Pen(Brush brush, double width, PenLineCap cap = PenLineCap.Round, PenLineJoin join = PenLineJoin.Round) =>
        new(brush, width * scale) { StartLineCap = cap, EndLineCap = cap, LineJoin = join };

    private DrawingGroup Vector(Annotation a)
    {
        var group = new DrawingGroup();
        using var dc = group.Open();
        var brush = new SolidColorBrush(a.Color);
        Point first = a.Points[0], last = a.Points[^1];
        switch (a.Tool)
        {
            case Tool.Pen:
                dc.DrawGeometry(null, Pen(brush, a.Width), Path(a.Points));
                break;

            case Tool.Line:
                dc.DrawLine(Pen(brush, a.Width), first, last);
                break;

            case Tool.Rect:
                dc.DrawRectangle(null, Pen(brush, a.Width, join: PenLineJoin.Miter), a.Rect);
                break;

            case Tool.Arrow when (last - first).Length > scale:
                var angle = Math.Atan2(last.Y - first.Y, last.X - first.X);
                var head = Math.Max(12, a.Width * 4.5) * scale;
                const double spread = Math.PI / 7;
                Point Back(double turn, double length) =>
                    new(last.X - Math.Cos(angle + turn) * length, last.Y - Math.Sin(angle + turn) * length);
                // Batang berhenti sebelum ujung supaya kepala panah tetap runcing.
                dc.DrawLine(Pen(brush, a.Width), first, Back(0, head * 0.7));
                var tip = new StreamGeometry();
                using (var c = tip.Open())
                {
                    c.BeginFigure(last, true, true);
                    c.LineTo(Back(-spread, head), false, false);
                    c.LineTo(Back(spread, head), false, false);
                }
                dc.DrawGeometry(brush, null, tip);
                break;
        }
        return group;
    }

    private static StreamGeometry Path(Point[] points)
    {
        var path = new StreamGeometry();
        using var c = path.Open();
        c.BeginFigure(points[0], false, false);
        // Satu klik tanpa gerak tetap jadi titik.
        if (points.Length == 1) c.LineTo(points[0] + new Vector(0.1, 0), true, true);
        else c.PolyLineTo(points[1..], true, true);
        return path;
    }

    // MARK: - Stabilo

    /// Stabilo mengalikan warna (multiply) supaya teks di bawahnya tetap gelap. WPF tidak punya mode itu, jadi dihitung
    /// sendiri dari hasil lapisan di bawahnya, bukan dari gambar asli: stabilo di atas sensor tidak boleh membuka isinya.
    private DrawingGroup Marker(Annotation a)
    {
        var path = Path(a.Points);
        var pen = Pen(Brushes.White, a.Width * 5, PenLineCap.Flat);
        var group = new DrawingGroup();
        if (PixelArea(path.GetRenderBounds(pen)) is not { } area) return group;

        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            dc.PushTransform(new TranslateTransform(-area.X, -area.Y));
            dc.DrawGeometry(null, pen, path);
        }
        var stride = area.Width * 4;
        byte[] mask = new byte[stride * area.Height], pixels = new byte[stride * area.Height];
        Rasterize(visual, area.Width, area.Height).CopyPixels(mask, stride, 0);
        Flatten(area, _cache.ConvertAll(c => c.Layer)).CopyPixels(pixels, stride, 0);

        const double strength = 0.45;
        double b = strength * (1 - a.Color.B / 255.0), g = strength * (1 - a.Color.G / 255.0), r = strength * (1 - a.Color.R / 255.0);
        for (var p = 0; p < pixels.Length; p += 4)
        {
            var cover = mask[p + 3] / 255.0;
            pixels[p] = (byte)(pixels[p] * (1 - cover * b) + 0.5);
            pixels[p + 1] = (byte)(pixels[p + 1] * (1 - cover * g) + 0.5);
            pixels[p + 2] = (byte)(pixels[p + 2] * (1 - cover * r) + 0.5);
        }
        var patch = BitmapSource.Create(area.Width, area.Height, 96, 96, PixelFormats.Bgr32, null, pixels, stride);
        group.Children.Add(new ImageDrawing(patch, new Rect(area.X, area.Y, area.Width, area.Height)));
        return group;
    }

    /// Kotak piksel utuh yang menutup `rect`, dipotong ke gambar; null kalau di luar.
    private Int32Rect? PixelArea(Rect rect)
    {
        rect.Intersect(Bounds);
        if (rect.IsEmpty) return null;
        int x = (int)Math.Floor(rect.Left), y = (int)Math.Floor(rect.Top);
        int width = (int)Math.Ceiling(rect.Right) - x, height = (int)Math.Ceiling(rect.Bottom) - y;
        return width < 1 || height < 1 ? null : new Int32Rect(x, y, width, height);
    }

    // MARK: - Teks

    private DrawingGroup Text(Annotation a)
    {
        var text = new FormattedText(a.Text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, TextFace,
                                     Annotation.FontSize(a.Width) * scale, new SolidColorBrush(a.Color), 1);
        var margin = (int)Math.Ceiling(4 * scale);
        var visual = new DrawingVisual
        {
            Effect = new DropShadowEffect { BlurRadius = 3 * scale, ShadowDepth = scale, Direction = 270, Opacity = 0.35, RenderingBias = RenderingBias.Quality },
        };
        using (var dc = visual.RenderOpen()) dc.DrawText(text, new Point(margin, margin));
        int width = (int)Math.Ceiling(text.WidthIncludingTrailingWhitespace) + margin * 2, height = (int)Math.Ceiling(text.Height) + margin * 2;
        var origin = a.Points[0];
        var group = new DrawingGroup();
        group.Children.Add(new ImageDrawing(Rasterize(visual, width, height),
            new Rect(Math.Round(origin.X) - margin, Math.Round(origin.Y) - margin, width, height)));
        return group;
    }

    // MARK: - Sensor

    private DrawingGroup Sensor(Annotation a)
    {
        var group = new DrawingGroup();
        var rect = a.Rect;
        if (PixelArea(rect) is not { } area) return group;
        var solid = a.SensorStyle == SensorStyle.Solid;
        var radius = Math.Min((solid ? 4 : 3) * scale, Math.Min(rect.Width, rect.Height) / 2);
        using var dc = group.Open();
        if (solid)
        {
            dc.DrawRoundedRectangle(new SolidColorBrush(a.Color), null, rect, radius, radius);
        }
        else
        {
            dc.PushClip(new RectangleGeometry(rect, radius, radius));
            dc.DrawImage(SensorEffect.Render(image, area, a.SensorStyle, scale), new Rect(area.X, area.Y, area.Width, area.Height));
        }
        return group;
    }
}
