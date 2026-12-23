namespace Jepret;

/// Satu Jepret per sesi login. Peluncuran kedua memberi sinyal ke yang pertama, lalu keluar.
internal sealed class SingleInstance : IDisposable
{
    private const string MutexName = @"Local\Jepret.Win";
    private const string SignalName = @"Local\Jepret.Win.TampilkanPanel";

    private readonly Mutex _mutex;
    private readonly EventWaitHandle _signal;
    private RegisteredWaitHandle? _wait;

    private SingleInstance(Mutex mutex, EventWaitHandle signal) => (_mutex, _signal) = (mutex, signal);

    public static SingleInstance? TryAcquire()
    {
        var mutex = new Mutex(false, MutexName, out var first);
        var signal = new EventWaitHandle(false, EventResetMode.AutoReset, SignalName);
        if (first) return new SingleInstance(mutex, signal);

        // Izinkan proses lama mengambil fokus, supaya klik di luar panel tetap menutupnya.
        Native.AllowSetForegroundWindow(Native.ASFW_ANY);
        signal.Set();
        signal.Dispose();
        mutex.Dispose();
        return null;
    }

    /// `action` dipanggil di thread pool.
    public void OnSecondLaunch(Action action) =>
        _wait = ThreadPool.RegisterWaitForSingleObject(_signal, (_, _) => action(), null, Timeout.Infinite, false);

    public void Dispose()
    {
        _wait?.Unregister(null);
        _signal.Dispose();
        _mutex.Dispose();
    }
}
