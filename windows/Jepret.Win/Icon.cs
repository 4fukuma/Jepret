using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

public enum IconKind { Viewfinder, Tray, Record, Stop, Person, WaveMic, Gear, Power, Film }

/// Ikon vektor gambar sendiri di kanvas 24×24 (SF Symbols versi Mac tidak boleh dipakai di Windows).
internal static class IconArt
{
    private sealed record Art(Geometry? Stroke, double Thickness, Geometry? Fill);

    private const string Corners =
        "M3,8 V6 A3,3 0 0 1 6,3 H8 M16,3 H18 A3,3 0 0 1 21,6 V8 M21,16 V18 A3,3 0 0 1 18,21 H16 M8,21 H6 A3,3 0 0 1 3,18 V16";

    private static readonly Dictionary<IconKind, Art> All = new()
    {
        [IconKind.Viewfinder] = new(Parse(Corners), 2, Parse(
            "F0 M8,8.6 H9.1 L9.9,7.5 A1,1 0 0 1 10.7,7.1 H13.3 A1,1 0 0 1 14.1,7.5 L14.9,8.6 H16 A1.7,1.7 0 0 1 17.7,10.3 V14.9 A1.7,1.7 0 0 1 16,16.6 H8 A1.7,1.7 0 0 1 6.3,14.9 V10.3 A1.7,1.7 0 0 1 8,8.6 Z " +
            "M12,9.7 A2.75,2.75 0 1 0 12,15.2 A2.75,2.75 0 1 0 12,9.7 Z M12,11 A1.45,1.45 0 1 1 12,13.9 A1.45,1.45 0 1 1 12,11 Z")),
        // Versi sederhana untuk 16 px di system tray.
        [IconKind.Tray] = new(Parse(
            "M2,8 V6 A4,4 0 0 1 6,2 H8 M16,2 H18 A4,4 0 0 1 22,6 V8 M22,16 V18 A4,4 0 0 1 18,22 H16 M8,22 H6 A4,4 0 0 1 2,18 V16"), 2.6,
            Parse("M12,7.2 A4.8,4.8 0 1 1 12,16.8 A4.8,4.8 0 1 1 12,7.2 Z")),
        [IconKind.Record] = new(Parse("M12,2.6 A9.4,9.4 0 1 1 12,21.4 A9.4,9.4 0 1 1 12,2.6 Z"), 2.2,
            Parse("M12,7.8 A4.2,4.2 0 1 1 12,16.2 A4.2,4.2 0 1 1 12,7.8 Z")),
        [IconKind.Stop] = new(null, 0, Parse(
            "F0 M12,1.5 A10.5,10.5 0 1 1 12,22.5 A10.5,10.5 0 1 1 12,1.5 Z " +
            "M9.3,8.2 H14.7 A1.1,1.1 0 0 1 15.8,9.3 V14.7 A1.1,1.1 0 0 1 14.7,15.8 H9.3 A1.1,1.1 0 0 1 8.2,14.7 V9.3 A1.1,1.1 0 0 1 9.3,8.2 Z")),
        [IconKind.Person] = new(Parse("M12,2.6 A9.4,9.4 0 1 1 12,21.4 A9.4,9.4 0 1 1 12,2.6 Z"), 2.2, Parse(
            "M12,6.2 A3.4,3.4 0 1 1 12,13 A3.4,3.4 0 1 1 12,6.2 Z M12,14.6 C15,14.6 17.4,15.9 18.4,18 A8.8,8.8 0 0 1 5.6,18 C6.6,15.9 9,14.6 12,14.6 Z")),
        [IconKind.WaveMic] = new(Parse(
            "M2,10 V14 M5.6,7 V17 M9.2,3.5 V20.5 M12.8,6.5 V12.5 M16.4,4.5 V9 M20,8 V9.5 " +
            "M14.2,16.6 A3.9,3.9 0 0 0 22,16.6 M18.1,20.5 V22.6 M16.3,22.6 H19.9"), 1.7,
            Parse("M18.1,11.2 A1.9,1.9 0 0 1 20,13.1 V16.3 A1.9,1.9 0 0 1 16.2,16.3 V13.1 A1.9,1.9 0 0 1 18.1,11.2 Z")),
        [IconKind.Gear] = new(Gear(), 1.8, null),
        [IconKind.Power] = new(Parse("M12,2.5 V11.5 M7.2,5.2 A8.6,8.6 0 1 0 16.8,5.2"), 2, null),
        [IconKind.Film] = new(Parse(
            "M4.5,4 H19.5 A2,2 0 0 1 21.5,6 V18 A2,2 0 0 1 19.5,20 H4.5 A2,2 0 0 1 2.5,18 V6 A2,2 0 0 1 4.5,4 Z " +
            "M7,4 V20 M17,4 V20 M7,12 H17 M2.5,9.3 H7 M2.5,14.7 H7 M17,9.3 H21.5 M17,14.7 H21.5"), 1.7, null),
    };

    private static Geometry Parse(string data)
    {
        var g = Geometry.Parse(data);
        g.Freeze();
        return g;
    }

    /// Roda gigi: 8 gigi + lubang tengah.
    private static Geometry Gear()
    {
        const int teeth = 8;
        const double outer = 10, inner = 7.4;
        static Point At(double radius, double degrees)
        {
            var a = degrees * Math.PI / 180;
            return new Point(12 + radius * Math.Sin(a), 12 - radius * Math.Cos(a));
        }
        var g = new StreamGeometry();
        using (var c = g.Open())
        {
            c.BeginFigure(At(inner, -14), false, true);
            for (var i = 0; i < teeth; i++)
            {
                var mid = i * 360.0 / teeth;
                c.LineTo(At(outer, mid - 8), true, true);
                c.LineTo(At(outer, mid + 8), true, true);
                c.LineTo(At(inner, mid + 14), true, true);
                c.LineTo(At(inner, mid + 360.0 / teeth - 14), true, true);
            }
        }
        var all = new GeometryGroup { Children = { g, new EllipseGeometry(new Point(12, 12), 3.2, 3.2) } };
        all.Freeze();
        return all;
    }

    public static void Draw(DrawingContext dc, IconKind kind, Brush brush, Rect rect)
    {
        var art = All[kind];
        var scale = Math.Min(rect.Width, rect.Height) / 24;
        dc.PushTransform(new MatrixTransform(scale, 0, 0, scale,
            rect.X + (rect.Width - 24 * scale) / 2, rect.Y + (rect.Height - 24 * scale) / 2));
        if (art.Fill is not null) dc.DrawGeometry(brush, null, art.Fill);
        if (art.Stroke is not null)
        {
            var pen = new Pen(brush, art.Thickness)
            {
                StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round,
            };
            dc.DrawGeometry(null, pen, art.Stroke);
        }
        dc.Pop();
    }

    public static byte[] Png(IconKind kind, Brush brush, int pixels)
    {
        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen()) Draw(dc, kind, brush, new Rect(0, 0, pixels, pixels));
        var bitmap = new RenderTargetBitmap(pixels, pixels, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        var encoder = new PngBitmapEncoder { Frames = { BitmapFrame.Create(bitmap) } };
        using var stream = new MemoryStream();
        encoder.Save(stream);
        return stream.ToArray();
    }
}

/// Elemen XAML untuk menampilkan satu ikon.
public sealed class IconView : FrameworkElement
{
    public static readonly DependencyProperty KindProperty = DependencyProperty.Register(
        nameof(Kind), typeof(IconKind), typeof(IconView),
        new FrameworkPropertyMetadata(IconKind.Viewfinder, FrameworkPropertyMetadataOptions.AffectsRender));

    public static readonly DependencyProperty BrushProperty = DependencyProperty.Register(
        nameof(Brush), typeof(Brush), typeof(IconView),
        new FrameworkPropertyMetadata(Brushes.White, FrameworkPropertyMetadataOptions.AffectsRender));

    public IconKind Kind { get => (IconKind)GetValue(KindProperty); set => SetValue(KindProperty, value); }
    public Brush Brush { get => (Brush)GetValue(BrushProperty); set => SetValue(BrushProperty, value); }

    protected override void OnRender(DrawingContext dc) => IconArt.Draw(dc, Kind, Brush, new Rect(RenderSize));
}
