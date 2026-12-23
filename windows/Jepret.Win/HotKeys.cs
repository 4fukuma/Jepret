using System.Windows.Interop;
using Microsoft.Win32;

namespace Jepret;

/// Pintasan global (jalan walau Jepret tidak di depan).
internal sealed class HotKeys : IDisposable
{
    public const uint PrintScreen = 0x2C, Nine = 0x39;

    // WindowStyle 0: bawaannya WS_VISIBLE, dan jendela yang "terlihat" kebagian fokus saat overlay ditutup.
    private readonly HwndSource _source = new(new HwndSourceParameters("JepretHotKey") { ParentWindow = -3 /* message-only */, WindowStyle = 0 });
    private readonly Dictionary<int, Action> _actions = [];

    public HotKeys() => _source.AddHook(OnMessage);

    /// false kalau kombinasi itu sudah dipakai aplikasi lain.
    public bool Add(uint modifiers, uint key, Action action)
    {
        var id = _actions.Count + 1;
        if (!Native.RegisterHotKey(_source.Handle, id, modifiers | Native.MOD_NOREPEAT, key)) return false;
        _actions[id] = action;
        return true;
    }

    /// Windows 11 memberi PrtSc ke Snipping Tool kecuali dimatikan di Pengaturan > Aksesibilitas > Keyboard.
    /// Pendaftaran di atas tetap "berhasil", tapi tombolnya tidak pernah sampai ke Jepret, jadi setelannya dibaca langsung.
    public static bool SnippingToolOwnsPrintScreen()
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Control Panel\Keyboard");
        return key?.GetValue("PrintScreenKeyForSnippingEnabled") is int value
            ? value != 0
            : OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000);
    }

    private nint OnMessage(nint hwnd, int message, nint wParam, nint lParam, ref bool handled)
    {
        if (message == Native.WM_HOTKEY && _actions.TryGetValue((int)wParam, out var action))
        {
            handled = true;
            action();
        }
        return 0;
    }

    public void Dispose()
    {
        foreach (var id in _actions.Keys) Native.UnregisterHotKey(_source.Handle, id);
        _source.Dispose();
    }
}
