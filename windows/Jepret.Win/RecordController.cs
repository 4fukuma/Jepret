using System.IO;
using System.Windows;
using System.Windows.Threading;

namespace Jepret;

/// Alur rekam layar: pilih area → rekam → simpan MP4, salin file-nya, buka di Explorer.
internal sealed class RecordController
{
    private readonly CaptureController _capture;
    private readonly TrayIcon _tray;
    private readonly Action<string> _open;
    private readonly DispatcherTimer _clock = new() { Interval = TimeSpan.FromSeconds(1) };
    private Recorder? _recorder;
    private RecordingFrame? _frame;
    private bool _starting;
    /// Rekaman terakhir yang sedang ditutup file-nya.
    private Task<string>? _saving;

    public RecordController(CaptureController capture, TrayIcon tray, Action<string> open)
    {
        (_capture, _tray, _open) = (capture, tray, open);
        _capture.RecordingRequested += Begin;
        _clock.Tick += (_, _) => ShowClock();
        // Pengecekan encoder makan waktu; siapkan sebelum bar rekam dibuka.
        _ = Task.Run(() => Mp4Writer.HevcUsable);
    }

    public DateTime? Since => _recorder?.StartedAt;

    /// Hotkey/kartu panel: mulai pilih area, atau berhenti kalau sedang merekam.
    public void Toggle()
    {
        if (_recorder is not null) Stop();
        else if (!_starting) _capture.Start(OverlayMode.Record);
    }

    private async void Begin(ScreenInfo screen, Int32Rect area)
    {
        if (_starting || _recorder is not null) return;
        _starting = true;
        CaptureShield.Active = true;
        try
        {
            // Overlay harus benar-benar hilang dari layar dulu supaya tidak masuk ke frame pertama.
            await Task.Delay(120);
            var settings = Settings.Current;
            var recorder = await Recorder.StartAsync(new RecordRequest(screen.Monitor, area, screen.Scale,
                settings.RecordQuality, settings.RecordFps, settings.RecordAudio, Recorder.NewPath()));
            _frame = new RecordingFrame(screen, area);
            _recorder = recorder;
            ShowClock();
            _clock.Start();
            // Dipasang terakhir: kalau sudah telanjur berakhir, kejadiannya tetap diterima.
            recorder.WhenEndedEarly(() => _tray.Dispatcher.BeginInvoke(() => { if (_recorder == recorder) Stop(); }));
        }
        catch (MicrophoneDeniedException)
        {
            _tray.Notify("Mikrofon diblokir Windows", "Nyalakan \"Izinkan aplikasi desktop mengakses mikrofon\", lalu rekam lagi.");
            _open("ms-settings:privacy-microphone");
        }
        catch (Exception e)
        {
            _tray.Notify("Rekaman gagal dimulai", e.Message);
        }
        finally
        {
            _starting = false;
            if (_recorder is null) CaptureShield.Active = false;
        }
    }

    private void ShowClock()
    {
        if (Since is { } since) _tray.ShowRecording($"Merekam {CardModel.Elapsed(since)}. Klik untuk berhenti");
    }

    private async void Stop()
    {
        if (_recorder is not { } recorder) return;
        HideUi();
        try
        {
            _saving = recorder.StopAsync();
            var path = await _saving;
            if (recorder.Warning is { } warning) _tray.Notify("Rekaman berhenti sendiri", $"{warning} Yang sudah terekam tetap tersimpan.");
            if (!Output.CopyFile(path)) _tray.Notify("Rekaman tersimpan, tapi gagal disalin", "Clipboard sedang dipakai aplikasi lain.");
            Output.Reveal(path);
        }
        catch (Exception e)
        {
            _tray.Notify("Rekaman gagal disimpan", e.Message);
        }
    }

    private void HideUi()
    {
        _recorder = null;
        _clock.Stop();
        _frame?.Close();
        _frame = null;
        _tray.ShowRecording(null);
        CaptureShield.Active = false;
    }

    /// Jepret ditutup / PC dimatikan saat merekam: file harus ditutup dulu supaya bisa diputar.
    public void FinishNow()
    {
        if (_recorder is { } recorder)
        {
            HideUi();
            _saving = recorder.StopAsync();
        }
        try { _saving?.Wait(TimeSpan.FromSeconds(10)); }
        catch (AggregateException) { }
    }
}
