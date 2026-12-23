using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Media.Audio;
using Windows.Win32.System.Com;

namespace Jepret;

/// Suara PC (loopback) dan/atau mikrofon → dicampur langsung jadi satu track stereo.
/// Tiap potongan suara ditaruh menurut jam yang sama dengan video, jadi keduanya tetap sinkron.
internal sealed class AudioRecorder : IDisposable
{
    /// Suara PC diturunkan sedikit kalau ada mic, supaya suara bicara tidak tenggelam (sama dengan versi Mac).
    private const float SystemWithMic = 0.75f;
    /// Jeda sebelum dicampur, supaya potongan yang telat dari perangkat masih kebagian tempat.
    private const long Latency = 2_500_000;
    private const int Block = Mp4Writer.SampleRate / 50;

    private readonly AudioSource[] _sources;
    private readonly Thread _thread;
    private readonly ManualResetEventSlim _opened = new();
    private Mp4Writer? _writer;
    private Exception? _error;
    private long _origin, _end = long.MaxValue, _mixed;
    private volatile bool _started, _abort;

    /// Mulai membuka perangkat di thread sendiri; hasilnya ditunggu di WaitUntilOpen.
    public AudioRecorder(RecordAudio mode)
    {
        var sources = new List<AudioSource>();
        if (mode.UsesSystem()) sources.Add(new AudioSource(microphone: false, mode.UsesMic() ? SystemWithMic : 1));
        if (mode.UsesMic()) sources.Add(new AudioSource(microphone: true, 1));
        _sources = [.. sources];
        _thread = new Thread(Run) { IsBackground = true, Name = "Jepret suara", Priority = ThreadPriority.AboveNormal };
        _thread.SetApartmentState(ApartmentState.MTA);
        _thread.Start();
    }

    /// Mic yang ditolak/tidak ada dilaporkan sebagai error di sini.
    public void WaitUntilOpen()
    {
        _opened.Wait();
        if (_error is { } error) throw error;
    }

    /// `origin` = jam (100 ns) detik 0 di video.
    public void Start(Mp4Writer writer, long origin)
    {
        (_writer, _origin) = (writer, origin);
        _started = true;
    }

    /// Tulis sisa suara sampai jam `end`, lalu berhenti.
    public void Stop(long end)
    {
        Interlocked.Exchange(ref _end, end);
        _thread.Join();
        if (_error is { } error) throw new RecordingException($"Suara berhenti terekam: {error.Message}", error);
    }

    private void Run()
    {
        try
        {
            foreach (var source in _sources) source.Open(required: true);
            _opened.Set();
            while (!_abort && !(_started && Mixed >= Interlocked.Read(ref _end)))
            {
                foreach (var source in _sources) source.Drain(_started ? _origin : null);
                if (_started) Mix(Math.Min(Interlocked.Read(ref _end), Clock.Now - Latency));
                Thread.Sleep(10);
            }
        }
        catch (Exception e)
        {
            _error = e;
        }
        finally
        {
            foreach (var source in _sources) source.Close();
            _opened.Set();
        }
    }

    private long Mixed => _origin + _mixed * 10_000_000 / Mp4Writer.SampleRate;

    private void Mix(long until)
    {
        Span<float> sum = stackalloc float[Block * 2];
        Span<short> pcm = stackalloc short[Block * 2];
        while (Mixed < until)
        {
            sum.Clear();
            foreach (var source in _sources) source.AddTo(sum, _mixed);
            for (var i = 0; i < sum.Length; i++) pcm[i] = (short)Math.Clamp(sum[i] * 32767, -32768, 32767);
            _writer!.WriteAudio(pcm, _mixed * 10_000_000 / Mp4Writer.SampleRate);
            _mixed += Block;
        }
    }

    public void Dispose()
    {
        _abort = true;
        _thread.Join();
        _opened.Dispose();
    }
}

/// Satu perangkat suara. Ikut pindah kalau perangkat bawaan Windows berganti (mis. headset dipasang saat merekam).
internal sealed unsafe class AudioSource(bool microphone, float gain)
{
    private const uint Loopback = 0x00020000, AutoConvert = 0x80000000, GoodResampler = 0x08000000;
    private const uint Silent = 0x2, TimestampError = 0x4;
    private const int NotFound = unchecked((int)0x80070490), AccessDenied = unchecked((int)0x80070005);
    private const int Capacity = Mp4Writer.SampleRate * 4;
    /// Selisih jam yang masih dianggap getaran biasa; lebih dari ini berarti memang ada jeda.
    private const int Slack = Mp4Writer.SampleRate / 25;

    private readonly float[] _ring = new float[Capacity * 2];
    private IAudioClient* _client;
    private IAudioCaptureClient* _capture;
    private string? _device;
    private long _next = -1, _read, _checkedAt;

    public void Open(bool required)
    {
        IMMDeviceEnumerator* devices = null;
        IMMDevice* device = null;
        try
        {
            PInvoke.CoCreateInstance(typeof(MMDeviceEnumerator).GUID, null, CLSCTX.CLSCTX_ALL, out devices).ThrowOnFailure();
            devices->GetDefaultAudioEndpoint(microphone ? EDataFlow.eCapture : EDataFlow.eRender, ERole.eConsole, &device);
            _device = Id(device);
            device->Activate(IAudioClient.IID_Guid, CLSCTX.CLSCTX_ALL, null, out var client);
            _client = (IAudioClient*)client;
            // Windows yang mengubah format & sample rate perangkat ke float stereo 48 kHz.
            var format = new WAVEFORMATEX
            {
                wFormatTag = 3, nChannels = 2, nSamplesPerSec = Mp4Writer.SampleRate, wBitsPerSample = 32,
                nBlockAlign = 8, nAvgBytesPerSec = Mp4Writer.SampleRate * 8,
            };
            _client->Initialize(AUDCLNT_SHAREMODE.AUDCLNT_SHAREMODE_SHARED,
                AutoConvert | GoodResampler | (microphone ? 0 : Loopback), 10_000_000, 0, format, null);
            _client->GetService(out _capture);
            _client->Start();
        }
        catch (COMException e)
        {
            Close();
            if (!required) return;
            if (microphone && e.HResult == AccessDenied)
                throw new MicrophoneDeniedException();
            if (microphone && e.HResult == NotFound)
                throw new RecordingException("Tidak ada mikrofon yang terpasang. Pilih suara lain di bar rekam.", e);
            // Tidak ada speaker: rekaman tetap jalan, suaranya hening.
            if (!microphone && e.HResult == NotFound) return;
            throw new RecordingException($"{(microphone ? "Mikrofon" : "Suara PC")} tidak bisa dibuka: {e.Message}", e);
        }
        finally
        {
            Com.Release(ref device);
            Com.Release(ref devices);
        }
    }

    public void Close()
    {
        Com.Release(ref _capture);
        Com.Release(ref _client);
    }

    /// Ambil semua potongan yang siap. `origin` null = belum merekam, suaranya dibuang.
    public void Drain(long? origin)
    {
        try
        {
            FollowDefaultDevice();
            if (_capture is null) return;
            while (true)
            {
                _capture->GetNextPacketSize(out var waiting);
                if (waiting == 0) return;
                _capture->GetBuffer(out var data, out var frames, out var flags, out _, out var clock);
                if (origin is { } start)
                {
                    var samples = (flags & Silent) != 0 ? default : new ReadOnlySpan<float>(data, (int)frames * 2);
                    Put(samples, (int)frames, (flags & TimestampError) != 0 ? null : ((long)clock - start) * Mp4Writer.SampleRate / 10_000_000);
                }
                _capture->ReleaseBuffer(frames);
            }
        }
        catch (COMException)
        {
            // Perangkat dicabut di tengah rekaman: hening sampai perangkat bawaan baru terbuka.
            Close();
            _device = null;
        }
    }

    private void FollowDefaultDevice()
    {
        if (Clock.Now - _checkedAt < 10_000_000) return;
        _checkedAt = Clock.Now;
        IMMDeviceEnumerator* devices = null;
        IMMDevice* device = null;
        try
        {
            PInvoke.CoCreateInstance(typeof(MMDeviceEnumerator).GUID, null, CLSCTX.CLSCTX_ALL, out devices).ThrowOnFailure();
            devices->GetDefaultAudioEndpoint(microphone ? EDataFlow.eCapture : EDataFlow.eRender, ERole.eConsole, &device);
            if (_capture is not null && Id(device) == _device) return;
        }
        catch (COMException)
        {
            return; // Sedang tidak ada perangkat.
        }
        finally
        {
            Com.Release(ref device);
            Com.Release(ref devices);
        }
        Close();
        Open(required: false);
    }

    private static string Id(IMMDevice* device)
    {
        device->GetId(out var id);
        var text = id.ToString();
        PInvoke.CoTaskMemFree(id.Value);
        return text;
    }

    /// `position` = sampel ke berapa sejak awal video menurut jam perangkat.
    internal void Put(ReadOnlySpan<float> samples, int frames, long? position)
    {
        if (position is { } at && (_next < 0 || Math.Abs(at - _next) > Slack)) _next = at;
        if (_next < 0 && position is null) return;
        for (var i = 0; i < frames; i++, _next++)
        {
            // Sebelum video mulai, atau telat sampai bagiannya sudah dicampur.
            if (_next < _read) continue;
            var slot = (int)(_next % Capacity) * 2;
            _ring[slot] = samples.IsEmpty ? 0 : samples[i * 2];
            _ring[slot + 1] = samples.IsEmpty ? 0 : samples[i * 2 + 1];
        }
    }

    internal void AddTo(Span<float> sum, long from)
    {
        for (var i = 0; i < sum.Length; i += 2)
        {
            var slot = (int)((from + i / 2) % Capacity) * 2;
            sum[i] += _ring[slot] * gain;
            sum[i + 1] += _ring[slot + 1] * gain;
            // Dikosongkan supaya jeda berikutnya terbaca hening, bukan suara lama.
            _ring[slot] = _ring[slot + 1] = 0;
        }
        _read = from + sum.Length / 2;
    }
}

/// Jam yang sama dengan stempel waktu frame layar dan suara (QPC, satuan 100 ns).
internal static class Clock
{
    public static long Now => (long)(System.Diagnostics.Stopwatch.GetTimestamp() * (10_000_000.0 / System.Diagnostics.Stopwatch.Frequency));
}

internal class RecordingException(string message, Exception? inner = null) : Exception(message, inner);

internal sealed class MicrophoneDeniedException() : RecordingException("Windows memblokir mikrofon untuk aplikasi desktop.");
