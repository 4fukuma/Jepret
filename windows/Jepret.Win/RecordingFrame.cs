using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Jepret;

/// Bingkai merah putus-putus di sekitar area yang sedang direkam. Tembus klik dan tidak ikut terekam.
internal sealed class RecordingFrame
{
    private const double Gap = 3, Thickness = 2;
    private readonly Window _window;

    public nint Handle => new WindowInteropHelper(_window).Handle;

    /// `area` = piksel relatif ke monitor.
    public RecordingFrame(ScreenInfo screen, Int32Rect area)
    {
        _window = new Window
        {
            Title = "Jepret: area rekam",
            Content = new Rectangle
            {
                Stroke = PanelColor.Brush(PanelColor.Red), StrokeThickness = Thickness,
                StrokeDashArray = [6 / Thickness, 4 / Thickness], IsHitTestVisible = false,
            },
            WindowStyle = WindowStyle.None,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.Manual,
            AllowsTransparency = true,
            Background = Brushes.Transparent,
            ShowInTaskbar = false,
            ShowActivated = false,
            Focusable = false,
            Topmost = true,
        };
        var hwnd = new WindowInteropHelper(_window).EnsureHandle();
        Native.SetWindowLongPtr(hwnd, Native.GWL_EXSTYLE, Native.GetWindowLongPtr(hwnd, Native.GWL_EXSTYLE)
            | Native.WS_EX_TRANSPARENT | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE);
        CaptureShield.Protect(hwnd, always: true);

        // Di luar area; kalau areanya mepet tepi layar, bingkainya ikut mepet supaya tetap terlihat.
        var margin = (int)Math.Ceiling((Gap + Thickness) * screen.Scale);
        var bounds = screen.Bounds;
        Native.MoveWindow(hwnd, new Native.RECT
        {
            Left = Math.Max(bounds.Left, bounds.Left + area.X - margin),
            Top = Math.Max(bounds.Top, bounds.Top + area.Y - margin),
            Right = Math.Min(bounds.Right, bounds.Left + area.X + area.Width + margin),
            Bottom = Math.Min(bounds.Bottom, bounds.Top + area.Y + area.Height + margin),
        });
        _window.Show();
    }

    public void Close() => _window.Close();
}
