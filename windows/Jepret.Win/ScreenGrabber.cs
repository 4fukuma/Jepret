using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

/// `Bounds` dalam piksel layar virtual.
internal sealed record ScreenInfo(nint Monitor, Native.RECT Bounds, double Scale);

/// Satu monitor yang dibekukan.
internal sealed record Shot(ScreenInfo Screen, BitmapSource Image);

internal static class ScreenGrabber
{
    public static List<ScreenInfo> Monitors()
    {
        var monitors = new List<nint>();
        Native.EnumDisplayMonitors(0, 0, (monitor, _, _, _) => { monitors.Add(monitor); return true; }, 0);
        return monitors.ConvertAll(monitor =>
        {
            var info = new Native.MONITORINFO { cbSize = Marshal.SizeOf<Native.MONITORINFO>() };
            if (!Native.GetMonitorInfo(monitor, ref info)) throw new Win32Exception();
            var scale = Native.GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 ? dpi / 96.0 : 1;
            return new ScreenInfo(monitor, info.rcMonitor, scale);
        });
    }

    /// Bekukan semua monitor sekaligus, sebelum overlay muncul.
    public static List<Shot> CaptureAll()
    {
        var monitors = Monitors();
        var screen = Native.GetDC(0);
        if (screen == 0) throw new Win32Exception("Layar tidak bisa dibaca.");
        try
        {
            return monitors.ConvertAll(monitor => new Shot(monitor, Capture(screen, monitor.Bounds)));
        }
        finally
        {
            _ = Native.ReleaseDC(0, screen);
        }
    }

    private static BitmapSource Capture(nint screen, Native.RECT area)
    {
        int width = area.Width, height = area.Height;
        var header = new Native.BITMAPINFOHEADER
        {
            // Tinggi negatif = baris pertama di atas.
            biSize = Marshal.SizeOf<Native.BITMAPINFOHEADER>(), biWidth = width, biHeight = -height, biPlanes = 1, biBitCount = 32,
        };
        var memory = Native.CreateCompatibleDC(screen);
        var bitmap = Native.CreateDIBSection(screen, ref header, 0, out var bits, 0, 0);
        try
        {
            if (memory == 0 || bitmap == 0) throw new Win32Exception();
            var old = Native.SelectObject(memory, bitmap);
            var copied = Native.BitBlt(memory, 0, 0, width, height, screen, area.Left, area.Top, Native.SRCCOPY | Native.CAPTUREBLT);
            var error = Marshal.GetLastWin32Error();
            Native.SelectObject(memory, old);
            if (!copied) throw new Win32Exception(error);
            var image = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgr32, null, bits, width * 4 * height, width * 4);
            image.Freeze();
            return image;
        }
        finally
        {
            if (bitmap != 0) Native.DeleteObject(bitmap);
            if (memory != 0) Native.DeleteDC(memory);
        }
    }
}
