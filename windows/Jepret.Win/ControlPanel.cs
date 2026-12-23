using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace Jepret;

/// Panel kartu yang muncul di dekat ikon tray. Esc atau klik di luar = tutup.
internal sealed class ControlPanel(Func<PanelState> state, Func<ContextMenu> settingsMenu, Action<PanelAction> onAction)
{
    private const double Shadow = 20;
    private const int Gap = 8;

    private Window? _window;
    private DateTime _lastChange;

    public void Toggle(Native.RECT? icon)
    {
        // Klik ikon saat panel terbuka: panel sudah tertutup duluan karena kehilangan fokus, jadi jangan dibuka lagi.
        // Sekaligus menelan sinyal ganda dari tombol Enter di tray.
        if (DateTime.UtcNow - _lastChange < TimeSpan.FromMilliseconds(300)) return;
        if (_window is null) Show(icon); else Close();
    }

    public void Show(Native.RECT? icon)
    {
        Close();
        var view = new PanelView
        {
            Margin = new Thickness(Shadow),
            Effect = new DropShadowEffect { BlurRadius = Shadow, ShadowDepth = 3, Direction = 270, Opacity = 0.45 },
        };
        view.Update(state());
        view.Chosen += action => { Close(); onAction(action); };
        view.SettingsClicked += anchor =>
        {
            var menu = settingsMenu();
            menu.PlacementTarget = anchor;
            menu.Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom;
            menu.VerticalOffset = 4;
            menu.Closed += (_, _) => Close();
            menu.IsOpen = true;
        };

        var window = new Window
        {
            Title = "Jepret",
            Content = view,
            Width = view.Width + Shadow * 2,
            Height = view.Height + Shadow * 2,
            WindowStyle = WindowStyle.None,
            ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.Manual,
            AllowsTransparency = true,
            Background = Brushes.Transparent,
            ShowInTaskbar = false,
            Topmost = true,
            Opacity = 0,
        };
        window.Deactivated += (_, _) => Close();
        window.PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) { e.Handled = true; Close(); } };

        // Timer rekaman di kartu berjalan selama panel terbuka.
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        timer.Tick += (_, _) => view.Update(state());
        window.Closed += (_, _) => timer.Stop();

        _window = window;
        _lastChange = DateTime.UtcNow;
        Place(window, view, icon);
        window.Show();
        window.Activate();
        Native.SetForegroundWindow(new WindowInteropHelper(window).Handle);
        window.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(1, TimeSpan.FromMilliseconds(120)));
        timer.Start();
    }

    public void Close()
    {
        // Dikosongkan dulu: Window.Close() memicu Deactivated yang memanggil balik ke sini.
        if (_window is not { } window) return;
        _window = null;
        _lastChange = DateTime.UtcNow;
        window.Close();
    }

    /// Taruh panel di atas ikon (atau di bawahnya kalau taskbar di atas), dijepit ke area kerja monitornya.
    private static void Place(Window window, PanelView view, Native.RECT? icon)
    {
        Native.POINT anchor;
        if (icon is { } r) anchor = new Native.POINT { X = (r.Left + r.Right) / 2, Y = (r.Top + r.Bottom) / 2 };
        else Native.GetCursorPos(out anchor);

        var monitor = Native.MonitorFromPoint(anchor, Native.MONITOR_DEFAULTTONEAREST);
        var info = new Native.MONITORINFO { cbSize = Marshal.SizeOf<Native.MONITORINFO>() };
        Native.GetMonitorInfo(monitor, ref info);
        var scale = Native.GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 ? dpi / 96.0 : 1;
        var work = info.rcWork;

        int width = (int)Math.Ceiling(view.Width * scale), height = (int)Math.Ceiling(view.Height * scale);
        int margin = (int)Math.Round(Shadow * scale), gap = (int)(Gap * scale);
        int x, y;
        if (icon is not { } box)
        {
            // Posisi ikon tidak diketahui → pojok kanan bawah monitor tempat kursor berada.
            x = work.Right - width - gap;
            y = work.Bottom - height - gap;
        }
        else if (anchor.Y < (info.rcMonitor.Top + info.rcMonitor.Bottom) / 2)
        {
            x = anchor.X - width / 2;
            y = Math.Max(work.Top, box.Bottom) + gap;
        }
        else
        {
            // Taskbar auto-hide: area kerja = layar penuh, jadi patokannya sisi atas ikon.
            x = anchor.X - width / 2;
            y = Math.Min(work.Bottom, box.Top) - height - gap;
        }
        x = Math.Clamp(x, work.Left + gap, Math.Max(work.Left + gap, work.Right - width - gap));
        y = Math.Clamp(y, work.Top + gap, Math.Max(work.Top + gap, work.Bottom - height - gap));

        // Pindah dulu ke monitor tujuan supaya WPF memakai DPI yang benar, baru atur ukuran + posisi.
        var hwnd = new WindowInteropHelper(window).EnsureHandle();
        const uint flags = Native.SWP_NOZORDER | Native.SWP_NOACTIVATE;
        Native.SetWindowPos(hwnd, 0, x - margin, y - margin, 0, 0, flags | Native.SWP_NOSIZE);
        Native.SetWindowPos(hwnd, 0, x - margin, y - margin, width + margin * 2, height + margin * 2, flags);
    }
}
