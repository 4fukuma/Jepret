using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;

namespace Jepret;

/// Selama merekam, jendela Jepret sendiri (panel, overlay, menu) tetap terlihat di layar tapi tidak ikut terekam.
internal static class CaptureShield
{
    public static bool Active { get; set; }

    /// Panggil sebelum jendela tampil.
    public static void Protect(nint hwnd, bool always = false)
    {
        if (Active || always) Native.SetWindowDisplayAffinity(hwnd, Native.WDA_EXCLUDEFROMCAPTURE);
    }

    /// Menu dan tooltip punya jendela sendiri yang dibuat WPF.
    public static void WatchPopups()
    {
        static void Shield(object sender, RoutedEventArgs e)
        {
            if (PresentationSource.FromVisual((Visual)sender) is HwndSource source) Protect(source.Handle);
        }
        EventManager.RegisterClassHandler(typeof(ContextMenu), ContextMenu.OpenedEvent, new RoutedEventHandler(Shield));
        EventManager.RegisterClassHandler(typeof(ToolTip), ToolTip.OpenedEvent, new RoutedEventHandler(Shield));
    }
}
