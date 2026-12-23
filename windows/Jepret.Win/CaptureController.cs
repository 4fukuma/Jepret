using System.ComponentModel;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

/// Bekukan semua monitor → overlay pilih area → salin/simpan (screenshot) atau serahkan areanya ke perekam.
internal sealed class CaptureController(Action<string, string> notify)
{
    /// Area untuk direkam sudah dipilih; overlay sudah ditutup.
    public event Action<ScreenInfo, Int32Rect>? RecordingRequested;
    /// Area rekam sedang diatur, dalam piksel monitornya. null = belum ada area.
    public event Action<ScreenInfo, Rect?>? RecordAreaChanged;
    /// Overlay ditutup tanpa hasil.
    public event Action? Cancelled;

    private readonly List<(Window Window, OverlayView View)> _overlays = [];

    public void Start(OverlayMode mode)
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
            var overlay = Open(shot, mode);
            _overlays.Add(overlay);
            if (active is null || shot.Screen.Bounds.Contains(mouse)) active = overlay.Window;
        }
        if (active is null) return;
        active.Activate();
        Native.SetForegroundWindow(new WindowInteropHelper(active).Handle);
        ((UIElement)active.Content).Focus();
    }

    private (Window Window, OverlayView View) Open(Shot shot, OverlayMode mode)
    {
        var view = new OverlayView(shot.Image, shot.Screen.Scale, mode);
        view.Cancelled += Cancel;
        view.RecordAreaChanged += area => RecordAreaChanged?.Invoke(shot.Screen, area);
        view.Finished += Finish;
        view.RecordingRequested += area => { Close(); RecordingRequested?.Invoke(shot.Screen, area); };
        // Hanya satu area aktif, walau monitornya banyak.
        view.SelectionStarted += () => _overlays.ForEach(o => { if (o.View != view) o.View.ClearSelection(); });

        var window = new Window
        {
            Title = mode == OverlayMode.Record ? "Jepret: pilih area rekam" : "Jepret: pilih area",
            Content = view,
            WindowStyle = WindowStyle.None,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.Manual,
            Background = Brushes.Black,
            ShowInTaskbar = false,
            ShowActivated = false,
            Topmost = true,
        };
        window.Closed += (_, _) => Cancel();

        var hwnd = new WindowInteropHelper(window).EnsureHandle();
        CaptureShield.Protect(hwnd);
        // Sembunyikan sampai gambar pertama siap, supaya layar tidak berkedip hitam.
        int on = 1, off = 0;
        _ = Native.DwmSetWindowAttribute(hwnd, Native.DWMWA_TRANSITIONS_FORCEDISABLED, ref on, sizeof(int));
        _ = Native.DwmSetWindowAttribute(hwnd, Native.DWMWA_CLOAK, ref on, sizeof(int));
        window.ContentRendered += (_, _) => _ = Native.DwmSetWindowAttribute(hwnd, Native.DWMWA_CLOAK, ref off, sizeof(int));
        Native.MoveWindow(hwnd, shot.Screen.Bounds);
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

    public void Cancel()
    {
        if (_overlays.Count == 0) return;
        Close();
        Cancelled?.Invoke();
    }

    private void Close()
    {
        var closing = _overlays.ToArray();
        _overlays.Clear();
        foreach (var (window, _) in closing) window.Close();
    }
}
