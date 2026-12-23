using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;

namespace Jepret;

/// Gelembung kamera bulat (muka) seperti Loom. Jendela kecil di atas layar yang ikut terekam karena memang tampil di layar.
/// Seret = pindah, klik = ganti ukuran, klik kanan = opsi. Tidak pernah mengambil fokus, jadi Enter/Esc tetap ke overlay.
internal sealed class FaceCam(Action openPermission)
{
    private const double Margin = 24;

    private Window? _window;
    private BubbleView? _view;
    private Camera? _camera;
    private nint _hwnd;
    /// Setelah diseret manual, gelembung tidak lagi mengikuti area pilihan.
    private bool _moved;
    private bool _dragging;
    private Native.POINT _grab;
    private Native.RECT _origin;

    public nint Handle => _hwnd;
    public bool HasPicture => _view is { HasFrame: true };

    /// Kotak lingkarannya, dalam piksel layar.
    public Native.RECT Frame
    {
        get
        {
            Native.GetWindowRect(_hwnd, out var r);
            var shade = (int)Math.Round(BubbleView.Shade * VisualTreeHelper.GetDpi(_view!).DpiScaleX);
            return new Native.RECT { Left = r.Left + shade, Top = r.Top + shade, Right = r.Right - shade, Bottom = r.Bottom - shade };
        }
    }

    /// Tampil di pojok kiri bawah area rekam, dan mengikutinya sampai digeser manual. `area` = piksel relatif ke monitor.
    public void Follow(ScreenInfo screen, Rect area)
    {
        if (_window is not null && _moved) return;
        var circle = Place(screen, area, Settings.Current.FaceSize);
        if (_window is null) Open(screen, circle);
        else Move(screen, circle);
    }

    public void Hide()
    {
        _camera?.Stop();
        _window?.Close();
        (_camera, _window, _view, _hwnd, _moved, _dragging) = (null, null, null, 0, false, false);
    }

    // MARK: - Tempat

    internal static Native.RECT Place(ScreenInfo screen, Rect area, FaceSize size)
    {
        double side = size.Points() * screen.Scale, margin = Margin * screen.Scale;
        return Keep(screen, screen.Bounds.Left + area.Left + margin, screen.Bounds.Top + area.Bottom - margin - side, side);
    }

    /// Titik tengahnya tetap saat ukurannya berubah.
    internal static Native.RECT Resize(ScreenInfo screen, Native.RECT circle, FaceSize size)
    {
        var side = size.Points() * screen.Scale;
        return Keep(screen, (circle.Left + circle.Right - side) / 2, (circle.Top + circle.Bottom - side) / 2, side);
    }

    /// Jangan sampai keluar layar.
    private static Native.RECT Keep(ScreenInfo screen, double left, double top, double side)
    {
        var (bounds, d) = (screen.Bounds, (int)Math.Round(side));
        int x = Math.Max(bounds.Left, Math.Min((int)Math.Round(left), bounds.Right - d)), y = Math.Max(bounds.Top, Math.Min((int)Math.Round(top), bounds.Bottom - d));
        return new Native.RECT { Left = x, Top = y, Right = x + d, Bottom = y + d };
    }

    private void Move(ScreenInfo screen, Native.RECT circle)
    {
        var shade = (int)Math.Round(BubbleView.Shade * screen.Scale);
        // Overlay juga paling atas, jadi tiap pindah gelembung dinaikkan lagi ke atasnya.
        Native.MoveWindow(_hwnd, new Native.RECT
        {
            Left = circle.Left - shade, Top = circle.Top - shade, Right = circle.Right + shade, Bottom = circle.Bottom + shade,
        }, raise: true);
    }

    private void SetSize(FaceSize size)
    {
        Settings.Update(s => s with { FaceSize = size });
        var circle = Frame;
        var center = new Native.POINT { X = (circle.Left + circle.Right) / 2, Y = (circle.Top + circle.Bottom) / 2 };
        var monitors = ScreenGrabber.Monitors();
        var screen = monitors.Find(m => m.Bounds.Contains(center)) ?? monitors[0];
        Move(screen, Resize(screen, circle, size));
    }

    // MARK: - Jendela

    private void Open(ScreenInfo screen, Native.RECT circle)
    {
        var view = _view = new BubbleView
        {
            Cursor = Cursors.Hand,
            ToolTip = "Seret untuk pindah · klik untuk ganti ukuran · klik kanan untuk opsi",
        };
        view.MouseLeftButtonDown += (_, _) => Grab();
        view.MouseMove += (_, _) => Drag();
        view.MouseLeftButtonUp += (_, _) =>
        {
            var click = view.IsMouseCaptured && !_dragging;
            view.ReleaseMouseCapture();
            if (click) SetSize(Settings.Current.FaceSize.Next());
        };
        view.LostMouseCapture += (_, _) => { _moved |= _dragging; _dragging = false; };
        view.MouseRightButtonUp += (_, _) => ShowMenu();

        _window = new Window
        {
            Title = "Jepret: kamera",
            Content = view,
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
        _hwnd = new WindowInteropHelper(_window).EnsureHandle();
        Native.SetWindowLongPtr(_hwnd, Native.GWL_EXSTYLE,
            Native.GetWindowLongPtr(_hwnd, Native.GWL_EXSTYLE) | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE);
        // WS_EX_NOACTIVATE saja tidak cukup: selama overlay aktif, klik di gelembung tetap merebut fokusnya.
        HwndSource.FromHwnd(_hwnd)!.AddHook((nint _, int message, nint _, nint _, ref bool handled) =>
        {
            if (message != Native.WM_MOUSEACTIVATE) return 0;
            handled = true;
            return Native.MA_NOACTIVATE;
        });
        Move(screen, circle);
        _window.Show();
        Move(screen, circle);

        view.ShowMessage("Menyalakan kamera…", IconKind.Person);
        _camera = new Camera(view.Dispatcher, view.ShowFrame, problem =>
        {
            var (text, icon) = Message(problem);
            view.ShowMessage(text, icon);
        });
    }

    internal static (string Text, IconKind Icon) Message(CameraProblem problem) => (problem switch
    {
        CameraProblem.NotFound => "Kamera tidak ditemukan",
        CameraProblem.Denied => "Izin kamera ditolak\nklik kanan → Pengaturan",
        _ => "Kamera gagal menyala atau dipakai aplikasi lain",
    }, IconKind.VideoOff);

    private void Grab()
    {
        Native.GetCursorPos(out _grab);
        Native.GetWindowRect(_hwnd, out _origin);
        _dragging = false;
        _view!.CaptureMouse();
    }

    private void Drag()
    {
        if (_view is not { IsMouseCaptured: true }) return;
        Native.GetCursorPos(out var now);
        int dx = now.X - _grab.X, dy = now.Y - _grab.Y;
        if (!_dragging && dx * dx + dy * dy < 9) return;
        _dragging = true;
        Native.SetWindowPos(_hwnd, 0, _origin.Left + dx, _origin.Top + dy, 0, 0, Native.SWP_NOSIZE | Native.SWP_NOZORDER | Native.SWP_NOACTIVATE);
    }

    private void ShowMenu()
    {
        var menu = new ContextMenu { PlacementTarget = _view, Placement = PlacementMode.MousePoint };
        foreach (var size in Enum.GetValues<FaceSize>())
        {
            var item = new MenuItem { Header = $"Ukuran {size}", IsChecked = size == Settings.Current.FaceSize };
            item.Click += (_, _) => SetSize(size);
            menu.Items.Add(item);
        }
        menu.Items.Add(new Separator());
        var permission = new MenuItem { Header = "Pengaturan izin Kamera…" };
        permission.Click += (_, _) => openPermission();
        menu.Items.Add(permission);

        var overlay = Application.Current?.Windows.OfType<Window>().FirstOrDefault(w => w.IsActive);
        menu.Closed += (_, _) => (overlay?.Content as UIElement)?.Focus();
        menu.IsOpen = true;
        // Saat merekam, yang aktif aplikasi lain: tanpa fokus, menu tidak tertutup saat klik di luar.
        if (overlay is null && PresentationSource.FromVisual(menu) is HwndSource source) Native.SetForegroundWindow(source.Handle);
    }
}
