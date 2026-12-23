using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

public enum IconKind
{
    Viewfinder, Tray, Record, Stop, Person, WaveMic, Gear, Power, Film,
    Cursor, Pencil, Line, Arrow, Box, Marker, Text, EyeSlash, Drop, Grid, Solid, Undo, Copy, Save, Close,
    Speaker, SpeakerOff, Mic, SpeakerMic, Video, VideoOff,
}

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

        // Toolbar screenshot.
        [IconKind.Cursor] = new(null, 0, Parse("M6,2.5 V19 L10.2,15 L12.9,21 L15.6,19.8 L12.9,13.9 L18.6,13.5 Z")),
        [IconKind.Pencil] = new(Parse("M4,20 L5.2,15.2 L16,4.4 A2,2 0 0 1 18.8,4.4 L19.6,5.2 A2,2 0 0 1 19.6,8 L8.8,18.8 Z M13.8,6.6 L17.4,10.2"), 1.8, null),
        [IconKind.Line] = new(Parse("M5,19 L19,5"), 2.2, null),
        [IconKind.Arrow] = new(Parse("M5,19 L19,5 M9,5 H19 V15"), 2.2, null),
        [IconKind.Box] = new(Parse("M5,5 H19 A1.5,1.5 0 0 1 20.5,6.5 V17.5 A1.5,1.5 0 0 1 19,19 H5 A1.5,1.5 0 0 1 3.5,17.5 V6.5 A1.5,1.5 0 0 1 5,5 Z"), 2, null),
        [IconKind.Marker] = new(Parse("M9,13.4 L15.4,4 L20.4,7.4 L14,16.8 Z M9,13.4 L7.4,17 L10.4,19 L14,16.8 M3.5,21.5 H13"), 1.8, null),
        [IconKind.Text] = new(Parse("M5,7.5 V4.5 H19 V7.5 M12,4.5 V19.5 M9,19.5 H15"), 2, null),
        [IconKind.EyeSlash] = new(Parse("M2.5,12 C5,7.6 8.3,5.6 12,5.6 C15.7,5.6 19,7.6 21.5,12 C19,16.4 15.7,18.4 12,18.4 C8.3,18.4 5,16.4 2.5,12 Z M4.5,20.5 L19.5,3.5"), 1.8,
            Parse("M12,9.2 A2.8,2.8 0 1 1 12,14.8 A2.8,2.8 0 1 1 12,9.2 Z")),
        [IconKind.Drop] = new(null, 0, Parse("M12,2 C15.6,6.6 19,10.4 19,14.8 A7,7 0 0 1 5,14.8 C5,10.4 8.4,6.6 12,2 Z")),
        [IconKind.Grid] = new(null, 0, Parse(
            "M3,3 H8 V8 H3 Z M9.5,3 H14.5 V8 H9.5 Z M16,3 H21 V8 H16 Z M3,9.5 H8 V14.5 H3 Z M9.5,9.5 H14.5 V14.5 H9.5 Z M16,9.5 H21 V14.5 H16 Z " +
            "M3,16 H8 V21 H3 Z M9.5,16 H14.5 V21 H9.5 Z M16,16 H21 V21 H16 Z")),
        [IconKind.Solid] = new(null, 0, Parse("M5,6 H19 A2,2 0 0 1 21,8 V16 A2,2 0 0 1 19,18 H5 A2,2 0 0 1 3,16 V8 A2,2 0 0 1 5,6 Z")),
        [IconKind.Undo] = new(Parse("M8,4 L3.8,8.2 L8,12.4 M3.8,8.2 H14.5 A5.6,5.6 0 0 1 14.5,19.4 H8"), 2, null),
        [IconKind.Copy] = new(Parse(
            "M10,8.5 H19 A1.5,1.5 0 0 1 20.5,10 V19 A1.5,1.5 0 0 1 19,20.5 H10 A1.5,1.5 0 0 1 8.5,19 V10 A1.5,1.5 0 0 1 10,8.5 Z " +
            "M15.5,8.5 V5 A1.5,1.5 0 0 0 14,3.5 H5 A1.5,1.5 0 0 0 3.5,5 V14 A1.5,1.5 0 0 0 5,15.5 H8.5"), 1.8, null),
        [IconKind.Save] = new(Parse("M12,3.5 V14.8 M7.3,10.3 L12,15 L16.7,10.3 M4,15.5 V18.5 A2,2 0 0 0 6,20.5 H18 A2,2 0 0 0 20,18.5 V15.5"), 2, null),
        [IconKind.Close] = new(Parse("M6,6 L18,18 M18,6 L6,18"), 2.2, null),

        // Bar rekam.
        [IconKind.Speaker] = new(Parse("M15.2,8.8 A4.5,4.5 0 0 1 15.2,15.2 M18,6 A8.4,8.4 0 0 1 18,18"), 1.9, Parse("M2.5,9 H6.8 L12,4.5 V19.5 L6.8,15 H2.5 Z")),
        [IconKind.SpeakerOff] = new(Parse("M15.5,9.2 L21.1,14.8 M21.1,9.2 L15.5,14.8"), 1.9, Parse("M2.5,9 H6.8 L12,4.5 V19.5 L6.8,15 H2.5 Z")),
        [IconKind.Mic] = new(Parse("M5.5,11.5 A6.5,6.5 0 0 0 18.5,11.5 M12,18 V21.3 M8.6,21.3 H15.4"), 1.9,
            Parse("M12,2.5 A3.4,3.4 0 0 1 15.4,5.9 V11.3 A3.4,3.4 0 0 1 8.6,11.3 V5.9 A3.4,3.4 0 0 1 12,2.5 Z")),
        [IconKind.Video] = new(null, 0, Parse(
            "M4.5,6 H13 A2.5,2.5 0 0 1 15.5,8.5 V15.5 A2.5,2.5 0 0 1 13,18 H4.5 A2.5,2.5 0 0 1 2,15.5 V8.5 A2.5,2.5 0 0 1 4.5,6 Z M17,10.4 L22,7 V17 L17,13.6 Z")),
        [IconKind.VideoOff] = new(Parse(
            "M4.5,6.5 H13 A2,2 0 0 1 15,8.5 V15.5 A2,2 0 0 1 13,17.5 H4.5 A2,2 0 0 1 2.5,15.5 V8.5 A2,2 0 0 1 4.5,6.5 Z M17.6,10.7 L21.5,8 V16 L17.6,13.3 M4,21 L18.5,3"), 1.8, null),
        [IconKind.SpeakerMic] = new(Parse("M12.6,11.4 A5,5 0 0 0 22.6,11.4 M17.6,16.6 V20 M14.6,20 H20.6"), 2,
            Parse("M0.6,9 H3.6 L9.6,4.2 V19.8 L3.6,15 H0.6 Z M17.6,3 A2.7,2.7 0 0 1 20.3,5.7 V11 A2.7,2.7 0 0 1 14.9,11 V5.7 A2.7,2.7 0 0 1 17.6,3 Z")),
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
