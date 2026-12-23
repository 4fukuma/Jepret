using System.ComponentModel;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

/// Alur screenshot: bekukan semua monitor → overlay → salin/simpan.
internal sealed class CaptureController(Action<string, string> notify)
{
    private readonly List<(Window Window, OverlayView View)> _overlays = [];

    public void Start()
    {
        if (_overlays.Count > 0) return;
        List<Shot> shots;
        try
        {
            shots = ScreenGrabber.CaptureAll();
        }
        catch (Win32Exception e)
        {
            notify("Gagal mengambil screenshot", e.Message);
            return;
        }

        Native.GetCursorPos(out var mouse);
        Window? active = null;
        foreach (var shot in shots)
        {
            var overlay = Open(shot);
            _overlays.Add(overlay);
            if (active is null || shot.Bounds.Contains(mouse)) active = overlay.Window;
        }
        if (active is null) return;
        active.Activate();
        Native.SetForegroundWindow(new WindowInteropHelper(active).Handle);
        ((UIElement)active.Content).Focus();
    }

    private (Window Window, OverlayView View) Open(Shot shot)
    {
        var view = new OverlayView(shot.Image, shot.Scale);
        view.Cancelled += Close;
        view.Finished += Finish;
        // Hanya satu area aktif, walau monitornya banyak.
        view.SelectionStarted += () => _overlays.ForEach(o => { if (o.View != view) o.View.ClearSelection(); });

        var window = new Window
        {
            Title = "Jepret: pilih area",
            Content = view,
            WindowStyle = WindowStyle.None,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.Manual,
            Background = Brushes.Black,
            ShowInTaskbar = false,
            ShowActivated = false,
            Topmost = true,
        };
        window.Closed += (_, _) => Close();

        var hwnd = new WindowInteropHelper(window).EnsureHandle();
        // Sembunyikan sampai gambar pertama siap, supaya layar tidak berkedip hitam.
        int on = 1, off = 0;
        _ = Native.DwmSetWindowAttribute(hwnd, Native.DWMWA_TRANSITIONS_FORCEDISABLED, ref on, sizeof(int));
        _ = Native.DwmSetWindowAttribute(hwnd, Native.DWMWA_CLOAK, ref on, sizeof(int));
        window.ContentRendered += (_, _) => _ = Native.DwmSetWindowAttribute(hwnd, Native.DWMWA_CLOAK, ref off, sizeof(int));
        Native.MoveWindow(hwnd, shot.Bounds);
        window.Show();
        return (window, view);
    }

    private void Finish(BitmapSource image, OutputAction action)
    {
        if (action == OutputAction.Save)
        {
            // Dialog dibatalkan → kembali ke overlay, coretan tidak hilang.
            if (_overlays.Find(o => o.Window.IsActive) is { Window: { } owner } && Output.Save(image, owner)) Close();
            return;
        }
        Close();
        if (!Output.Copy(image)) notify("Gagal menyalin", "Clipboard sedang dipakai aplikasi lain. Coba ambil screenshot lagi.");
    }

    private void Close()
    {
        var closing = _overlays.ToArray();
        _overlays.Clear();
        foreach (var (window, _) in closing) window.Close();
    }
}
