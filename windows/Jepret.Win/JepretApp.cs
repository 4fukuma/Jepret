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

    public JepretApp(SingleInstance single)
    {
        _single = single;
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("/Jepret;component/MenuTheme.xaml", UriKind.Relative) });
    }

    /// Hasil rekaman: Videos\Jepret.
    public static string RecordingsFolder =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyVideos), "Jepret");

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var tray = _tray = new TrayIcon("Jepret: klik untuk panel, klik kanan untuk pengaturan");
        var panel = _panel = new ControlPanel(() => new PanelState(), SettingsMenu, Run);
        tray.Clicked += () => panel.Toggle(tray.Bounds);
        tray.MenuRequested += ShowTrayMenu;
        _single.OnSecondLaunch(() => Dispatcher.BeginInvoke(() => panel.Show(tray.Bounds)));
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _tray?.Dispose();
        base.OnExit(e);
    }

    private void Run(PanelAction action)
    {
        switch (action)
        {
            // Diisi di tahap 2–4; sementara jujur bilang belum ada.
            case PanelAction.Shot: _tray?.Notify("Screenshot belum tersedia", "Menyusul di tahap 2."); break;
            case PanelAction.Record: _tray?.Notify("Rekam layar belum tersedia", "Menyusul di tahap 3."); break;
            case PanelAction.RecordFace: _tray?.Notify("Layar + muka belum tersedia", "Menyusul di tahap 4."); break;
            case PanelAction.OpenRecordings: Open(Directory.CreateDirectory(RecordingsFolder).FullName); break;
            case PanelAction.Quit: Shutdown(); break;
        }
    }

    private static void Open(string target) => Process.Start(new ProcessStartInfo(target) { UseShellExecute = true })?.Dispose();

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
