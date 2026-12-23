using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Jepret;

/// Bar di bawah area rekam: suara, kamera, kualitas, fps, Rekam. Pilihannya diingat.
public partial class RecordBar : UserControl
{
    /// Ungu kartu "Layar + muka", dicampur putih supaya jelas di atas bar gelap.
    private static readonly Brush CameraOn = PanelColor.Brush(Color.FromRgb(0xD5, 0x93, 0xF7));
    private static readonly Brush CameraOnBack = PanelColor.Brush(PanelColor.Purple, 0.28);

    private readonly OverlayView _overlay;

    internal RecordBar(OverlayView overlay)
    {
        _overlay = overlay;
        InitializeComponent();
        AudioButton.Click += (_, _) => Change(s => s with { RecordAudio = s.RecordAudio.Next() }, s => s.RecordAudio.Hint());
        CameraButton.Click += (_, _) => _overlay.ToggleCamera();
        QualityButton.Click += (_, _) => Change(s => s with { RecordQuality = s.RecordQuality.Next() }, s => s.RecordQuality.Hint());
        FpsButton.Click += (_, _) => Change(s => s with { RecordFps = s.RecordFps == 60 ? 30 : 60 }, s => $"{s.RecordFps} frame per detik");
        RecordButton.Click += (_, _) => _overlay.StartRecording();
        CloseButton.Click += (_, _) => _overlay.Cancel();
        // Pilihannya bisa baru diganti lewat bar di monitor lain.
        IsVisibleChanged += (_, _) => Refresh();
        Refresh();
    }

    // Klik di sela tombol jangan sampai memulai pilihan baru di belakangnya.
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) => e.Handled = true;

    internal void Change(Func<Settings, Settings> change, Func<Settings, string> hint)
    {
        Settings.Update(change);
        Refresh();
        _overlay.Flash(hint(Settings.Current));
    }

    private void Refresh()
    {
        var settings = Settings.Current;
        AudioButton.Kind = settings.RecordAudio.Icon();
        AudioButton.ToolTip = $"Suara: {settings.RecordAudio.Hint()}. Klik untuk ganti";
        var camera = settings.RecordCamera;
        CameraButton.Kind = camera ? IconKind.Video : IconKind.VideoOff;
        CameraButton.ToolTip = camera
            ? "Kamera nyala: gelembung muka ikut terekam (seret untuk pindah, klik untuk ganti ukuran). Klik atau C untuk matikan"
            : "Kamera mati. Klik atau C untuk tampilkan gelembung muka seperti Loom";
        if (camera) (CameraButton.Foreground, CameraButton.Background) = (CameraOn, CameraOnBack);
        else { CameraButton.ClearValue(ForegroundProperty); CameraButton.ClearValue(BackgroundProperty); }
        QualityButton.Content = settings.RecordQuality.ToString();
        QualityButton.ToolTip = $"{settings.RecordQuality.Hint()}. Klik untuk ganti";
        FpsButton.Content = $"{settings.RecordFps} fps";
        AutomationProperties.SetName(QualityButton, $"Kualitas {settings.RecordQuality}");
        AutomationProperties.SetName(FpsButton, $"{settings.RecordFps} fps");
    }
}
