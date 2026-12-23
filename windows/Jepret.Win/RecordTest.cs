using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Windows.Win32;
using Windows.Win32.Media.MediaFoundation;

namespace Jepret;

/// `--record-test <out.mp4> <hemat|standar> <detik> [30|60] [none|system|mic|systemMic]`:
/// rekam jendela uji yang bergerak (maks. 1920×1080), lalu tulis ukuran, durasi, resolusi, dan MB/menit ke `<out.mp4>.txt`.
internal static class RecordTest
{
    public static bool Run(string[] args)
    {
        var path = Path.GetFullPath(args[0]);
        var report = path + ".txt";
        try
        {
            if (!Enum.TryParse<RecordQuality>(args[1], true, out var quality)
                || !double.TryParse(args[2], CultureInfo.InvariantCulture, out var seconds) || seconds <= 0)
                throw new ArgumentException("Cara pakai: --record-test <out.mp4> <hemat|standar> <detik> [30|60] [none|system|mic|systemMic]");
            var fps = args.Length > 3 && args[3] == "60" ? 60 : 30;
            var audio = args.Length > 4 && Enum.TryParse<RecordAudio>(args[4], true, out var chosen) ? chosen : RecordAudio.None;
            File.Delete(path);
            File.WriteAllText(report, Record(path, quality, fps, audio, seconds) + Environment.NewLine);
            return true;
        }
        catch (Exception e)
        {
            File.WriteAllText(report, $"GAGAL {e}{Environment.NewLine}");
            return false;
        }
    }

    private static string Record(string path, RecordQuality quality, int fps, RecordAudio audio, double seconds)
    {
        Native.GetCursorPos(out var mouse);
        var shot = ScreenGrabber.Monitors().Find(m => m.Bounds.Contains(mouse)) ?? ScreenGrabber.Monitors()[0];
        int width = Math.Min(1920, shot.Bounds.Width), height = Math.Min(1080, shot.Bounds.Height);
        var window = new Window
        {
            Title = "Jepret: jendela uji", Content = new MovingContent(fps),
            WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.Manual,
            ShowInTaskbar = false, ShowActivated = false, Topmost = true,
        };
        Native.MoveWindow(new WindowInteropHelper(window).EnsureHandle(), new Native.RECT
        {
            Left = shot.Bounds.Left, Top = shot.Bounds.Top, Right = shot.Bounds.Left + width, Bottom = shot.Bounds.Top + height,
        });

        var request = new RecordRequest(shot.Monitor, new Int32Rect(0, 0, width, height), shot.Scale, quality, fps, audio, path);
        VideoFormat? format = null;
        Exception? error = null;
        window.ContentRendered += async (_, _) =>
        {
            try
            {
                await Task.Delay(500);
                var recorder = await Recorder.StartAsync(request);
                format = recorder.Format;
                await Task.Delay(TimeSpan.FromSeconds(seconds));
                await recorder.StopAsync();
            }
            catch (Exception e)
            {
                error = e;
            }
            window.Close();
        };
        window.ShowDialog();
        if (error is not null) throw new RecordingException(error.Message, error);

        var file = Read(path);
        var size = new FileInfo(path).Length / 1048576.0;
        return string.Create(CultureInfo.InvariantCulture,
            $"OK {quality} {fps}fps(nyata {file.Frames / file.Seconds:0.0}) {file.Width}x{file.Height} {(format!.Hevc ? "HEVC" : "H.264")} " +
            $"durasi={file.Seconds:0.00}s ukuran={size:0.00}MB => {size / file.Seconds * 60:0.0} MB/menit suara={audio} trackAudio={file.AudioTracks}");
    }

    private sealed record Info(double Seconds, int Width, int Height, int Frames, int AudioTracks);

    /// Baca balik file jadinya, bukan mengandalkan angka dari perekam.
    private static unsafe Info Read(string path)
    {
        PInvoke.MFStartup(PInvoke.MF_VERSION, 0).ThrowOnFailure();
        IMFSourceReader* reader = null;
        try
        {
            PInvoke.MFCreateSourceReaderFromURL(path, null, &reader).ThrowOnFailure();
            reader->GetPresentationAttribute(unchecked((uint)MF_SOURCE_READER_CONSTANTS.MF_SOURCE_READER_MEDIASOURCE), PInvoke.MF_PD_DURATION, out var duration);
            int width = 0, height = 0, frames = 0, audioTracks = 0;
            for (uint stream = 0; ; stream++)
            {
                IMFMediaType* type = null;
                try { reader->GetNativeMediaType(stream, 0, &type); }
                catch (System.Runtime.InteropServices.COMException) { break; } // Track habis.
                type->GetGUID(PInvoke.MF_MT_MAJOR_TYPE, out var major);
                reader->SetStreamSelection(stream, major == PInvoke.MFMediaType_Video);
                if (major == PInvoke.MFMediaType_Audio) audioTracks++;
                if (major == PInvoke.MFMediaType_Video)
                {
                    type->GetUINT64(PInvoke.MF_MT_FRAME_SIZE, out var packed);
                    (width, height) = ((int)(packed >> 32), (int)(packed & 0xFFFFFFFF));
                }
                type->Release();
            }
            while (true)
            {
                IMFSample* sample = null;
                reader->ReadSample(unchecked((uint)MF_SOURCE_READER_CONSTANTS.MF_SOURCE_READER_ANY_STREAM), 0, out _, out var flags, out _, &sample);
                if (sample is not null) { frames++; sample->Release(); }
                if ((flags & (uint)MF_SOURCE_READER_FLAG.MF_SOURCE_READERF_ENDOFSTREAM) != 0) break;
            }
            return new Info(duration.Anonymous.Anonymous.Anonymous.uhVal / 1e7, width, height, frames, audioTracks);
        }
        finally
        {
            Com.Release(ref reader);
            PInvoke.MFShutdown();
        }
    }

    /// Meniru layar kerja: teks bergulir terus + satu benda bergerak. Sama dengan jendela uji versi Mac.
    private sealed class MovingContent : FrameworkElement
    {
        private const double LineHeight = 22;
        private readonly Stopwatch _clock = Stopwatch.StartNew();
        private readonly int _fps;

        public MovingContent(int fps)
        {
            _fps = fps;
            CompositionTarget.Rendering += (_, _) => InvalidateVisual();
        }

        protected override void OnRender(DrawingContext dc)
        {
            var tick = (long)(_clock.Elapsed.TotalSeconds * _fps);
            dc.DrawRectangle(Brushes.White, null, new Rect(RenderSize));
            var first = tick * 2 / (int)LineHeight;
            var y = -(tick * 2 % LineHeight);
            for (var line = first; y < ActualHeight; line++, y += LineHeight)
                dc.DrawText(new FormattedText(
                    $"Baris {line}: Pesanan masuk dari pelanggan, ongkir dihitung, CS membalas chat dengan cepat.",
                    CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface("Segoe UI"), 15, Brushes.Black, 1), new Point(20, y));
            var x = tick * 6 % Math.Max(1, ActualWidth - 120);
            dc.DrawRoundedRectangle(new SolidColorBrush(PanelColor.Blue), null, new Rect(x, ActualHeight / 2 - 40, 120, 80), 12, 12);
        }
    }
}
