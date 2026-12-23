using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

/// Gambar gelembung: isi kamera dicerminkan di dalam lingkaran, cincin putih, dan bayangan tipis.
internal sealed class BubbleView : FrameworkElement
{
    /// Ruang bayangan di sekeliling lingkaran.
    public const double Shade = 10;
    private const double Ring = 3;

    private static readonly Brush Back = PanelColor.Brush(Color.FromRgb(0x29, 0x29, 0x29));
    private static readonly Brush Ink = PanelColor.Brush(Color.FromRgb(0xE0, 0xE0, 0xE0));
    private static readonly Pen RingPen = new(PanelColor.Brush(Colors.White, 0.92), Ring);

    private WriteableBitmap? _frame;
    private IconKind _icon = IconKind.Person;
    private string _message = "";

    public BubbleView()
    {
        // Kamera jauh lebih besar dari gelembung; tanpa ini hasil pengecilannya bergerigi.
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);
    }

    public bool HasFrame => _frame is not null;

    /// Kotak tengah dari satu frame kamera.
    public void ShowFrame(byte[] pixels, int width, int height)
    {
        var side = Math.Min(width, height);
        if (_frame?.PixelWidth != side)
        {
            _frame = new WriteableBitmap(side, side, 96, 96, PixelFormats.Bgr32, null);
            InvalidateVisual();
        }
        _frame.WritePixels(new Int32Rect((width - side) / 2, (height - side) / 2, side, side), pixels, width * 4, 0, 0);
    }

    public void ShowMessage(string message, IconKind icon)
    {
        (_frame, _message, _icon) = (null, message, icon);
        InvalidateVisual();
    }

    private Point Center => new(ActualWidth / 2, ActualHeight / 2);
    private double Radius => Math.Max(0, Math.Min(ActualWidth, ActualHeight) / 2 - Shade);

    protected override void OnRender(DrawingContext dc)
    {
        var (center, radius) = (Center, Radius);
        if (radius <= Ring) return;

        // Tanpa bayangan, cincin putihnya hilang di atas halaman putih. Digambar biasa: efek blur WPF terlalu berat untuk video.
        const double drop = 2;
        var outer = radius + Shade - drop;
        dc.DrawEllipse(new RadialGradientBrush([
            new GradientStop(Color.FromArgb(90, 0, 0, 0), (radius - drop) / outer), new GradientStop(Colors.Transparent, 1),
        ]), null, new Point(center.X, center.Y + drop), outer, outer);

        dc.DrawEllipse(Back, null, center, radius - 0.5, radius - 0.5);
        if (_frame is not null)
        {
            dc.PushClip(new EllipseGeometry(center, radius - 0.5, radius - 0.5));
            dc.PushTransform(new ScaleTransform(-1, 1, center.X, center.Y));
            dc.DrawImage(_frame, new Rect(center.X - radius, center.Y - radius, radius * 2, radius * 2));
            dc.Pop();
            dc.Pop();
        }
        else
        {
            var side = Math.Min(40, radius * 0.44);
            IconArt.Draw(dc, _icon, Ink, new Rect(center.X - side / 2, center.Y - side / 2 - (_message.Length > 0 ? 16 : 0), side, side));
            if (_message.Length > 0)
            {
                var text = new FormattedText(_message, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, new Typeface("Segoe UI"), 11,
                    Ink, VisualTreeHelper.GetDpi(this).PixelsPerDip) { MaxTextWidth = radius * 2 - 24, TextAlignment = TextAlignment.Center };
                dc.DrawText(text, new Point(center.X - radius + 12, center.Y + 8));
            }
        }
        dc.DrawEllipse(null, RingPen, center, radius - Ring / 2, radius - Ring / 2);
    }

    /// Hanya lingkarannya yang bisa dipegang, bukan bayangannya.
    protected override HitTestResult? HitTestCore(PointHitTestParameters hit) =>
        (hit.HitPoint - Center).Length <= Radius ? new PointHitTestResult(this, hit.HitPoint) : null;
}
