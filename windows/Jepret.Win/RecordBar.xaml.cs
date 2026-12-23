using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace Jepret;

/// Bar di bawah area rekam: suara, kualitas, fps, Rekam. Pilihannya diingat.
public partial class RecordBar : UserControl
{
    private readonly OverlayView _overlay;

    internal RecordBar(OverlayView overlay)
    {
        _overlay = overlay;
        InitializeComponent();
        AudioButton.Click += (_, _) => Change(s => s with { RecordAudio = s.RecordAudio.Next() }, s => s.RecordAudio.Hint());
        QualityButton.Click += (_, _) => Change(s => s with { RecordQuality = s.RecordQuality.Next() }, s => s.RecordQuality.Hint());
        FpsButton.Click += (_, _) => Change(s => s with { RecordFps = s.RecordFps == 60 ? 30 : 60 }, s => $"{s.RecordFps} frame per detik");
        RecordButton.Click += (_, _) => _overlay.StartRecording();
        CloseButton.Click += (_, _) => _overlay.Cancel();
        Refresh();
    }

    // Klik di sela tombol jangan sampai memulai pilihan baru di belakangnya.
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) => e.Handled = true;

    private void Change(Func<Settings, Settings> change, Func<Settings, string> hint)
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
        QualityButton.Content = settings.RecordQuality.ToString();
        QualityButton.ToolTip = $"{settings.RecordQuality.Hint()}. Klik untuk ganti";
        FpsButton.Content = $"{settings.RecordFps} fps";
        AutomationProperties.SetName(QualityButton, $"Kualitas {settings.RecordQuality}");
        AutomationProperties.SetName(FpsButton, $"{settings.RecordFps} fps");
    }
}
