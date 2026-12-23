using System.Runtime.InteropServices.WindowsRuntime;
using System.Windows.Threading;
using Windows.Graphics.Imaging;
using Windows.Media.Capture;
using Windows.Media.Capture.Frames;
using Windows.Media.MediaProperties;

namespace Jepret;

internal enum CameraProblem { NotFound, Denied, Failed }

/// Webcam pertama, dibaca lewat MediaCapture. Semua kejadian dikirim ke thread UI.
internal sealed class Camera
{
    /// Cukup tajam untuk gelembung terbesar di layar 200%, tapi tetap ringan.
    private const int BestHeight = 720;

    private readonly Dispatcher _ui;
    private readonly Action<byte[], int, int> _frame;
    private readonly Action<CameraProblem> _problem;
    private readonly Task _opening;
    private MediaCapture? _capture;
    private MediaFrameReader? _reader;
    private byte[] _pixels = [];
    private volatile bool _waiting, _stopped;

    /// `frame` = piksel BGRA, lebar, tinggi. Isinya hanya berlaku selama dipanggil.
    public Camera(Dispatcher ui, Action<byte[], int, int> frame, Action<CameraProblem> problem)
    {
        (_ui, _frame, _problem) = (ui, frame, problem);
        _opening = Task.Run(OpenAsync);
    }

    /// Lampu kamera mati tidak lama setelah ini.
    public void Stop()
    {
        _stopped = true;
        _ = _opening.ContinueWith(_ => CloseAsync(), TaskScheduler.Default);
    }

    private async Task OpenAsync()
    {
        try
        {
            // Kamera inframerah (Windows Hello) juga terdaftar, jadi cari yang berwarna.
            var groups = await MediaFrameSourceGroup.FindAllAsync();
            var (group, color) = groups.Select(g => (g, g.SourceInfos.FirstOrDefault(IsColor))).FirstOrDefault(x => x.Item2 is not null);
            if (color is null)
            {
                Report(CameraProblem.NotFound);
                return;
            }

            var exclusive = true;
            try
            {
                _capture = await InitializeAsync(group, MediaCaptureSharingMode.ExclusiveControl);
            }
            catch (Exception e) when (e is not UnauthorizedAccessException)
            {
                // Sedang dipakai aplikasi lain (mis. Zoom): ikut membaca dengan format yang sedang jalan.
                _capture = await InitializeAsync(group, MediaCaptureSharingMode.SharedReadOnly);
                exclusive = false;
            }
            _capture.Failed += (_, _) => Report(CameraProblem.Failed);

            var source = _capture.FrameSources[color.Id];
            if (exclusive && BestFormat(source) is { } format) await source.SetFormatAsync(format);
            _reader = await _capture.CreateFrameReaderAsync(source, MediaEncodingSubtypes.Bgra8);
            _reader.AcquisitionMode = MediaFrameReaderAcquisitionMode.Realtime;
            _reader.FrameArrived += OnFrame;
            if (!_stopped && await _reader.StartAsync() != MediaFrameReaderStartStatus.Success) Report(CameraProblem.Failed);
        }
        catch (UnauthorizedAccessException)
        {
            Report(CameraProblem.Denied);
        }
        catch (Exception)
        {
            Report(CameraProblem.Failed);
        }
    }

    private static bool IsColor(MediaFrameSourceInfo info) =>
        info.SourceKind == MediaFrameSourceKind.Color && info.MediaStreamType is MediaStreamType.VideoPreview or MediaStreamType.VideoRecord;

    private static async Task<MediaCapture> InitializeAsync(MediaFrameSourceGroup group, MediaCaptureSharingMode sharing)
    {
        var capture = new MediaCapture();
        try
        {
            await capture.InitializeAsync(new MediaCaptureInitializationSettings
            {
                SourceGroup = group, SharingMode = sharing,
                StreamingCaptureMode = StreamingCaptureMode.Video, MemoryPreference = MediaCaptureMemoryPreference.Cpu,
            });
            return capture;
        }
        catch
        {
            capture.Dispose();
            throw;
        }
    }

    /// Mulus dulu (24 fps ke atas), baru resolusi yang paling dekat.
    private static MediaFrameFormat? BestFormat(MediaFrameSource source) => source.SupportedFormats
        .OrderByDescending(f => Fps(f) >= 24)
        .ThenBy(f => Math.Abs((int)f.VideoFormat.Height - BestHeight))
        .ThenBy(f => Math.Abs(Fps(f) - 30))
        .FirstOrDefault();

    private static double Fps(MediaFrameFormat format) => format.FrameRate.Numerator / (double)Math.Max(1, format.FrameRate.Denominator);

    private void OnFrame(MediaFrameReader reader, MediaFrameArrivedEventArgs args)
    {
        // Thread UI belum selesai dengan frame sebelumnya: lewati yang ini.
        if (_waiting || _stopped) return;
        using var frame = reader.TryAcquireLatestFrame();
        if (frame?.VideoMediaFrame?.SoftwareBitmap is not { } raw) return;
        using var bitmap = raw.BitmapPixelFormat == BitmapPixelFormat.Bgra8 ? raw : SoftwareBitmap.Convert(raw, BitmapPixelFormat.Bgra8);
        int width = bitmap.PixelWidth, height = bitmap.PixelHeight, size = width * height * 4;
        if (_pixels.Length != size) _pixels = new byte[size];
        bitmap.CopyToBuffer(_pixels.AsBuffer());
        _waiting = true;
        _ui.BeginInvoke(DispatcherPriority.Render, () =>
        {
            if (!_stopped) _frame(_pixels, width, height);
            _waiting = false;
        });
    }

    private void Report(CameraProblem problem) => _ui.BeginInvoke(() => { if (!_stopped) _problem(problem); });

    private async Task CloseAsync()
    {
        try
        {
            if (_reader is not null)
            {
                _reader.FrameArrived -= OnFrame;
                await _reader.StopAsync();
                _reader.Dispose();
            }
        }
        catch (Exception)
        {
            // Kamera sudah dicabut.
        }
        _capture?.Dispose();
    }
}
