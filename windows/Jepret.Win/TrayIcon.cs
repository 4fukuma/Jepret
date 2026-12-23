using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace Jepret;

/// Ikon di system tray. Dibuat langsung di atas Shell_NotifyIcon supaya posisi ikon bisa dibaca untuk menaruh panel.
internal sealed class TrayIcon : IDisposable
{
    private const uint Id = 1;
    private const int Callback = Native.WM_APP + 1;

    public event Action? Clicked;
    public event Action? MenuRequested;

    private readonly HwndSource _source;
    private readonly int _taskbarCreated = Native.RegisterWindowMessage("TaskbarCreated");
    private nint _icon;
    private readonly string _idleTip;
    private string _tip;
    private bool _recording;

    public TrayIcon(string tip)
    {
        _tip = _idleTip = tip;
        // Jendela tingkat atas tersembunyi (bukan message-only), supaya siaran TaskbarCreated tetap sampai.
        _source = new HwndSource(new HwndSourceParameters("JepretTray") { Width = 0, Height = 0, WindowStyle = 0 });
        _source.AddHook(OnMessage);
        _icon = MakeIcon();
        Add();
    }

    public nint Handle => _source.Handle;
    public Dispatcher Dispatcher => _source.Dispatcher;

    /// Kotak ikon dalam piksel layar; null kalau Windows tidak tahu posisinya.
    public Native.RECT? Bounds
    {
        get
        {
            var id = new Native.NOTIFYICONIDENTIFIER
            {
                cbSize = Marshal.SizeOf<Native.NOTIFYICONIDENTIFIER>(), hWnd = Handle, uID = Id,
            };
            return Native.Shell_NotifyIconGetRect(ref id, out var rect) == 0 && rect.Width > 0 ? rect : null;
        }
    }

    public void Notify(string title, string text)
    {
        var data = Data(Native.NIF_INFO);
        data.szInfoTitle = title;
        data.szInfo = text;
        Native.Shell_NotifyIcon(Native.NIM_MODIFY, ref data);
    }

    /// null = tidak merekam. Selama merekam ikonnya merah dan tooltip-nya berisi `tip`.
    public void ShowRecording(string? tip)
    {
        _tip = tip ?? _idleTip;
        if (_recording != tip is not null)
        {
            _recording = !_recording;
            RefreshIcon();
        }
        var data = Data(Native.NIF_TIP | Native.NIF_SHOWTIP);
        Native.Shell_NotifyIcon(Native.NIM_MODIFY, ref data);
    }

    private void Add()
    {
        var data = Data(Native.NIF_MESSAGE | Native.NIF_ICON | Native.NIF_TIP | Native.NIF_SHOWTIP);
        Native.Shell_NotifyIcon(Native.NIM_ADD, ref data);
        data.uVersion = Native.NOTIFYICON_VERSION_4;
        Native.Shell_NotifyIcon(Native.NIM_SETVERSION, ref data);
    }

    private Native.NOTIFYICONDATA Data(uint flags) => new()
    {
        cbSize = Marshal.SizeOf<Native.NOTIFYICONDATA>(),
        hWnd = Handle,
        uID = Id,
        uFlags = flags,
        uCallbackMessage = Callback,
        hIcon = _icon,
        szTip = _tip,
        szInfo = "",
        szInfoTitle = "",
    };

    /// Putih di taskbar gelap, hitam di taskbar terang, merah selama merekam.
    private nint MakeIcon()
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        var light = key?.GetValue("SystemUsesLightTheme") is 1;
        var size = Native.GetSystemMetricsForDpi(Native.SM_CXSMICON, Native.GetDpiForSystem());
        var png = _recording ? IconArt.Png(IconKind.Stop, PanelColor.Brush(PanelColor.Red), size)
            : IconArt.Png(IconKind.Tray, light ? Brushes.Black : Brushes.White, size);
        return Native.CreateIconFromResourceEx(png, png.Length, true, 0x00030000, size, size, 0);
    }

    private void RefreshIcon()
    {
        var old = _icon;
        _icon = MakeIcon();
        var data = Data(Native.NIF_ICON);
        Native.Shell_NotifyIcon(Native.NIM_MODIFY, ref data);
        Native.DestroyIcon(old);
    }

    private nint OnMessage(nint hwnd, int message, nint wParam, nint lParam, ref bool handled)
    {
        if (message == Callback)
        {
            switch ((int)(lParam & 0xFFFF))
            {
                case Native.NIN_SELECT or Native.NIN_KEYSELECT: Clicked?.Invoke(); break;
                case Native.WM_CONTEXTMENU: MenuRequested?.Invoke(); break;
            }
            handled = true;
        }
        else if (message == _taskbarCreated)
        {
            // Explorer dimulai ulang → ikon hilang, pasang lagi.
            Add();
        }
        else if (message == Native.WM_SETTINGCHANGE && lParam != 0 && Marshal.PtrToStringUni(lParam) == "ImmersiveColorSet")
        {
            RefreshIcon();
        }
        return 0;
    }

    public void Dispose()
    {
        var data = Data(0);
        Native.Shell_NotifyIcon(Native.NIM_DELETE, ref data);
        Native.DestroyIcon(_icon);
        _source.Dispose();
    }
}
