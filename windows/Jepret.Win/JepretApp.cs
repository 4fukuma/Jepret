using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Interop;

namespace Jepret;

/// Aplikasi tray: klik kiri ikon = panel kartu, klik kanan = menu Pengaturan + Keluar.
internal sealed class JepretApp : Application
{
    private readonly SingleInstance _single;
    private TrayIcon? _tray;
    private ControlPanel? _panel;
    private CaptureController? _capture;
    private RecordController? _record;
    private readonly HotKeys _hotKeys = new();
    private bool _printScreen;
    private string _recordKey = "";

    public JepretApp(SingleInstance single)
    {
        _single = single;
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("/Jepret;component/MenuTheme.xaml", UriKind.Relative) });
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var tray = _tray = new TrayIcon("Jepret: klik untuk panel, klik kanan untuk pengaturan");
        var panel = _panel = new ControlPanel(State, SettingsMenu, Run);
        var capture = _capture = new CaptureController(tray.Notify);
        var record = _record = new RecordController(capture, tray, Open);
        CaptureShield.WatchPopups();
        // Ikon merah = sedang merekam: klik untuk berhenti.
        tray.Clicked += () => { if (record.Since is null) panel.Toggle(tray.Bounds); else record.Toggle(); };
        tray.MenuRequested += ShowTrayMenu;
        _hotKeys.Add(Native.MOD_CONTROL | Native.MOD_ALT, HotKeys.Nine, () => capture.Start(OverlayMode.Screenshot));
        var main = _hotKeys.Add(Native.MOD_CONTROL | Native.MOD_SHIFT, HotKeys.PrintScreen, record.Toggle);
        _hotKeys.Add(Native.MOD_CONTROL | Native.MOD_ALT | Native.MOD_SHIFT, HotKeys.Nine, record.Toggle);
        _recordKey = main ? "Ctrl+Shift+PrtSc" : "Ctrl+Alt+Shift+9";
        if (!PrintScreenWorks() && !Settings.Current.PrintScreenHintShown)
        {
            tray.Notify($"Screenshot: {BackupKey}", HotKeys.SnippingToolOwnsPrintScreen()
                ? "PrtSc masih membuka Snipping Tool. Mau dipakai Jepret? Klik kanan ikon Jepret > Atur tombol PrtSc di Windows, lalu matikan."
                : "PrtSc sedang dipakai aplikasi lain.");
            Settings.Update(s => s with { PrintScreenHintShown = true });
        }
        _single.OnSecondLaunch(() => Dispatcher.BeginInvoke(() => panel.Show(tray.Bounds)));
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _record?.FinishNow();
        _hotKeys.Dispose();
        _tray?.Dispose();
        base.OnExit(e);
    }

    private async void Run(PanelAction action)
    {
        switch (action)
        {
            case PanelAction.Shot: await Task.Delay(200); _capture?.Start(OverlayMode.Screenshot); break; // beri waktu panel hilang dari layar
            case PanelAction.Record or PanelAction.RecordFace:
                if (_record?.Since is null) Settings.Update(s => s with { RecordCamera = action == PanelAction.RecordFace });
                await Task.Delay(200);
                _record?.Toggle();
                break;
            case PanelAction.OpenRecordings: Open(Directory.CreateDirectory(Recorder.Folder).FullName); break;
            case PanelAction.Quit: Shutdown(); break;
        }
    }

    private static void Open(string target) => Process.Start(new ProcessStartInfo(target) { UseShellExecute = true })?.Dispose();

    // MARK: - Pintasan

    private const string BackupKey = "Ctrl+Alt+9";

    /// Dicek lagi tiap panel dibuka, jadi labelnya selalu tombol yang benar-benar jalan.
    private bool PrintScreenWorks()
    {
        _printScreen = _printScreen || (_capture is { } capture && _hotKeys.Add(0, HotKeys.PrintScreen, () => capture.Start(OverlayMode.Screenshot)));
        return _printScreen && !HotKeys.SnippingToolOwnsPrintScreen();
    }

    private PanelState State() => new(_record?.Since, PrintScreenWorks() ? "PrtSc" : BackupKey, _recordKey);

    // MARK: - Pengaturan

    private ContextMenu SettingsMenu()
    {
        var menu = new ContextMenu();
        menu.Items.Add(new MenuItem { Header = "Pengaturan", IsEnabled = false });
        var login = new MenuItem { Header = "Buka saat login", IsChecked = AutoStart.Enabled };
        login.Click += (_, _) => AutoStart.Enabled = !AutoStart.Enabled;
        menu.Items.Add(login);
        var printScreen = new MenuItem { Header = "Atur tombol PrtSc di Windows…" };
        printScreen.Click += (_, _) => Open("ms-settings:easeofaccess-keyboard");
        menu.Items.Add(printScreen);
        menu.Items.Add(new Separator());
        var quit = new MenuItem { Header = "Keluar Jepret" };
        quit.Click += (_, _) => Shutdown();
        menu.Items.Add(quit);
        return menu;
    }

    private void ShowTrayMenu()
    {
        _panel?.Close();
        var menu = SettingsMenu();
        menu.Placement = PlacementMode.MousePoint;
        menu.IsOpen = true;
        // Tanpa fokus, menu tidak tertutup saat klik di luar.
        if (PresentationSource.FromVisual(menu) is HwndSource source) Native.SetForegroundWindow(source.Handle);
    }
}
