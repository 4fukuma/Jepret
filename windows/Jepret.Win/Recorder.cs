using System.IO;
using System.Windows;
using Windows.Win32;
using Windows.Win32.Graphics.Direct3D11;
using Windows.Win32.System.Power;

namespace Jepret;

/// `Area` = piksel relatif ke monitor.
internal sealed record RecordRequest(nint Monitor, Int32Rect Area, double Scale, RecordQuality Quality, int Fps, RecordAudio Audio, string Path);

/// Satu rekaman layar yang sedang berjalan. Semua kerja berat di thread sendiri.
internal sealed class Recorder
{
    private const int SmallestSide = 64;
    /// Encoder HEVC hardware menolak gambar kecil (Intel: di bawah 128), dan errornya baru muncul saat frame pertama.
    private const int SmallestHevcSide = 256;
    /// Batas panjang sisi encoder H.264 hardware.
    private const int LongestSide = 4096;
    /// Setelah layar diam, frame terakhir diulang sebentar supaya encoder sempat menajamkannya,
    private const long SharpenFor = 5_000_000;
    /// lalu sekali per detik supaya tidak ada lubang panjang di video.
    private const long KeepAlive = 10_000_000;

    private readonly RecordRequest _request;
    private readonly TaskCompletionSource _started = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly TaskCompletionSource<string> _finished = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly ManualResetEvent _stop = new(false);

    /// Kenapa rekaman berakhir sendiri. Yang sudah terekam tetap tersimpan.
    public string? Warning { get; private set; }

    public DateTime StartedAt { get; private set; }
    public VideoFormat Format { get; private set; }

    private Recorder(RecordRequest request)
    {
        Format = FormatFor(request);
        // Area ganjil dipotong 1 piksel, bukan diregang: kalau diregang, teks jadi kabur.
        var divide = Divide(request);
        _request = Format.Width * divide >= request.Area.Width - 2 * divide
            ? request with { Area = new Int32Rect(request.Area.X, request.Area.Y, Format.Width * divide, Format.Height * divide) }
            : request;
    }

    /// Selesai begitu frame pertama tertulis.
    public static async Task<Recorder> StartAsync(RecordRequest request)
    {
        var recorder = new Recorder(request);
        var thread = new Thread(recorder.Run) { IsBackground = true, Name = "Jepret rekam", Priority = ThreadPriority.AboveNormal };
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
        await recorder._started.Task.ConfigureAwait(false);
        return recorder;
    }

    /// Berhenti dan tutup file. Hasilnya path MP4 yang siap diputar.
    public Task<string> StopAsync()
    {
        _stop.Set();
        return _finished.Task;
    }

    /// Rekaman berakhir tanpa diminta (monitor dicabut, resolusi berubah, error). Dipanggil dari thread lain.
    public void WhenEndedEarly(Action action) =>
        _finished.Task.ContinueWith(_ => { if (!_stop.WaitOne(0)) action(); }, TaskScheduler.Default);

    /// Ukuran video = piksel asli area. Monitor 200% ke atas diperkecil ke ukuran tampilan, sama seperti Retina di versi Mac.
    internal static VideoFormat FormatFor(RecordRequest request)
    {
        var divide = Divide(request);
        double width = request.Area.Width / (double)divide, height = request.Area.Height / (double)divide;
        var fit = Math.Min(1, LongestSide / Math.Max(width, height));
        // Encoder butuh ukuran genap.
        int w = (int)(width * fit) & ~1, h = (int)(height * fit) & ~1;
        return new VideoFormat(w, h, request.Fps, request.Quality.Bitrate(w, h, request.Fps),
            request.Quality == RecordQuality.Hemat && Math.Min(w, h) >= SmallestHevcSide && Mp4Writer.HevcUsable);
    }

    /// Sisi terpendek area yang bisa direkam, dalam piksel layar.
    public static int SmallestArea(double scale) => SmallestSide * Math.Max(1, (int)scale);

    private static int Divide(RecordRequest request) => Math.Max(1, (int)request.Scale);

    private void Run()
    {
        try
        {
            PInvoke.MFStartup(PInvoke.MF_VERSION, 0).ThrowOnFailure();
            // Layar jangan mati sendiri selama merekam.
            PInvoke.SetThreadExecutionState(EXECUTION_STATE.ES_CONTINUOUS | EXECUTION_STATE.ES_DISPLAY_REQUIRED | EXECUTION_STATE.ES_SYSTEM_REQUIRED);
            // Jam tunggu bawaan 15,6 ms terlalu kasar untuk jarak antar frame.
            _ = PInvoke.timeBeginPeriod(1);
            try
            {
                Record();
            }
            finally
            {
                _ = PInvoke.timeEndPeriod(1);
                PInvoke.SetThreadExecutionState(EXECUTION_STATE.ES_CONTINUOUS);
                PInvoke.MFShutdown();
            }
            _finished.TrySetResult(_request.Path);
        }
        catch (Exception e)
        {
            if (_started.Task.IsCompleted)
            {
                _finished.TrySetException(e);
                return;
            }
            DeleteEmpty(_request.Path);
            _started.TrySetException(e);
        }
    }

    /// Gagal sebelum ada isinya: jangan tinggalkan file kosong. Media Foundation masih memegang file-nya sesaat.
    private static void DeleteEmpty(string path)
    {
        for (var i = 0; i < 20 && File.Exists(path); i++)
        {
            try { File.Delete(path); }
            catch (IOException) { Thread.Sleep(50); }
        }
    }

    private unsafe void Record()
    {
        // Suara dan GPU sama-sama lama dibuka, jadi berbarengan. Ditunggu sebelum file dibuat, siapa tahu mic ditolak.
        using var audio = _request.Audio == RecordAudio.None ? null : new AudioRecorder(_request.Audio);
        using var screen = new ScreenSource(_request.Monitor, _request.Area, Format.Width, Format.Height);
        audio?.WaitUntilOpen();
        var written = false;
        ID3D11Texture2D* shown = null, next = null;
        try
        {
            using var writer = Mp4Writer.Open(_request.Path, Format, _request.Audio switch
            {
                RecordAudio.None => 0, RecordAudio.Mic => 96_000, RecordAudio.System => 128_000, _ => 160_000,
            }, screen.Manager);
            Format = writer.Format;

            long interval = 10_000_000 / Format.Fps, slack = interval / 4, opened = Clock.Now;
            long origin = 0, last = 0, due = 0, changed = 0, fresh = 0;
            var pending = false;
            next = screen.NewFrame();
            screen.Start();
            WaitHandle[] signals = [_stop, screen.Arrived];

            void Write(long at)
            {
                writer.WriteVideo(shown, at - origin, interval);
                last = at;
            }

            try
            {
                while (!_stop.WaitOne(0) && !screen.Lost)
                {
                    var wake = pending ? due + slack : last - changed < SharpenFor ? last + interval : last + KeepAlive;
                    WaitHandle.WaitAny(signals, written ? (int)Math.Clamp((wake - Clock.Now) / 10_000 + 1, 1, 1000) : 100);
                    if (screen.Latest(next) is { } time)
                    {
                        fresh = Math.Max(time, opened);
                        pending = true;
                    }
                    var now = Clock.Now;

                    if (!written)
                    {
                        if (!pending)
                        {
                            if (now - opened > 50_000_000) throw new RecordingException("Windows tidak mengirim gambar layar.");
                            continue;
                        }
                        origin = last = due = fresh;
                    }
                    // Frame yang datang terlalu cepat ditahan sampai gilirannya: mungkin segera diganti yang lebih baru.
                    if (pending && (fresh >= due - slack || now >= due + slack))
                    {
                        var spare = shown;
                        shown = next;
                        next = spare;
                        // Frame lama mungkin masih dibaca encoder, jadi jangan ditimpa.
                        Com.Release(ref next);
                        next = screen.NewFrame();
                        // Yang tertahan masih terlihat di layar saat gilirannya, jadi waktunya memang waktu giliran itu.
                        var at = fresh >= due - slack ? Math.Max(fresh, last + (written ? interval / 2 : 0)) : due;
                        Write(at);
                        (pending, changed) = (false, at);
                        due = Math.Max(due + interval, at + interval / 2);
                        if (!written)
                        {
                            written = true;
                            audio?.Start(writer, origin);
                            StartedAt = DateTime.Now;
                            _started.TrySetResult();
                        }
                    }
                    else if (!pending && now - last >= (last - changed < SharpenFor ? interval : KeepAlive))
                    {
                        Write(now);
                        due = now + interval;
                    }
                }
                if (screen.Lost) Warning = "Monitor dicabut atau resolusinya berubah.";
            }
            catch (Exception e) when (written)
            {
                // Mis. driver GPU restart: selamatkan yang sudah tertulis.
                Warning = e.Message;
            }

            // Frame terakhir ditahan sampai detik berhenti, walau layar diam di akhir.
            var end = Clock.Now;
            if (Warning is null && end - last > interval) Write(end - interval);
            try { audio?.Stop(end); }
            catch (RecordingException e) { Warning ??= e.Message; }
            writer.Finish();
        }
        finally
        {
            Com.Release(ref shown);
            Com.Release(ref next);
        }
    }

    public static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyVideos), "Jepret");

    public static string NewPath()
    {
        Directory.CreateDirectory(Folder);
        return Path.Combine(Folder, $"Rekaman Jepret {DateTime.Now:yyyy-MM-dd 'jam' HH.mm.ss}.mp4");
    }
}
