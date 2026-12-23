using System.Windows;
using Windows.Graphics.Capture;
using Windows.Graphics.DirectX;
using Windows.Graphics.DirectX.Direct3D11;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Direct3D;
using Windows.Win32.Graphics.Direct3D11;
using Windows.Win32.Graphics.Dxgi;
using Windows.Win32.Graphics.Dxgi.Common;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.Media.MediaFoundation;
using Windows.Win32.System.Com;
using Windows.Win32.System.WinRT;
using Windows.Win32.System.WinRT.Direct3D11;
using Windows.Win32.System.WinRT.Graphics.Capture;
using WinRT;

namespace Jepret;

/// Frame layar dari Windows.Graphics.Capture, dipotong ke area rekam dan diubah ke NV12 di GPU.
/// Hanya dipakai dari satu thread MTA.
internal sealed unsafe class ScreenSource : IDisposable
{
    private static readonly Guid CaptureItemId = new("79C3F95B-31F7-4EC2-A464-632EF5D30760");

    private readonly Int32Rect _area;
    private readonly int _width, _height;
    private readonly AutoResetEvent _arrived = new(false);
    private ID3D11Device* _device;
    private ID3D11VideoDevice* _videoDevice;
    private ID3D11VideoContext1* _context;
    private ID3D11VideoProcessorEnumerator* _enumerator;
    private ID3D11VideoProcessor* _processor;
    private IMFDXGIDeviceManager* _manager;
    private Direct3D11CaptureFramePool? _pool;
    private GraphicsCaptureSession? _session;
    private GraphicsCaptureItem? _item;
    private Windows.Graphics.SizeInt32 _size;
    private volatile bool _lost;

    /// `area` = piksel relatif ke monitor. `width`/`height` = ukuran video.
    public ScreenSource(nint monitor, Int32Rect area, int width, int height)
    {
        (_area, _width, _height) = (area, width, height);
        try
        {
            CreateDevice();
            _item = ItemFor(monitor);
            _size = _item.Size;
            CreateProcessor();

            IDXGIDevice* dxgi;
            _device->QueryInterface(out dxgi).ThrowOnFailure();
            Windows.Win32.System.WinRT.IInspectable* raw = null;
            var created = PInvoke.CreateDirect3D11DeviceFromDXGIDevice(dxgi, &raw);
            dxgi->Release();
            created.ThrowOnFailure();
            var device = MarshalInterface<IDirect3DDevice>.FromAbi((nint)raw);
            raw->Release();

            _pool = Direct3D11CaptureFramePool.CreateFreeThreaded(device, DirectXPixelFormat.B8G8R8A8UIntNormalized, 3, _size);
            _pool.FrameArrived += (_, _) => _arrived.Set();
            _item.Closed += (_, _) => { _lost = true; _arrived.Set(); };
            _session = _pool.CreateCaptureSession(_item);
            _session.IsCursorCaptureEnabled = true;
            // Bingkai kuning bawaan Windows; di Windows 10 tidak bisa dimatikan (tetap tidak ikut terekam).
            if (OperatingSystem.IsWindowsVersionAtLeast(10, 0, 20348)) _session.IsBorderRequired = false;
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    public WaitHandle Arrived => _arrived;
    public IMFDXGIDeviceManager* Manager => _manager;
    /// Monitor dicabut atau resolusinya berubah.
    public bool Lost => _lost;

    public void Start() => _session!.StartCapture();

    private void CreateDevice()
    {
        fixed (ID3D11Device** device = &_device)
            PInvoke.D3D11CreateDevice(null, D3D_DRIVER_TYPE.D3D_DRIVER_TYPE_HARDWARE, default,
                D3D11_CREATE_DEVICE_FLAG.D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_FLAG.D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
                null, 0, PInvoke.D3D11_SDK_VERSION, device, null, null).ThrowOnFailure();
        // GPU dipakai bersama oleh encoder di thread lain.
        ID3D11Multithread* threads;
        _device->QueryInterface(out threads).ThrowOnFailure();
        threads->SetMultithreadProtected(true);
        threads->Release();

        _device->QueryInterface(out _videoDevice).ThrowOnFailure();
        ID3D11DeviceContext* context;
        _device->GetImmediateContext(&context);
        var found = context->QueryInterface(out _context);
        context->Release();
        found.ThrowOnFailure();

        fixed (IMFDXGIDeviceManager** manager = &_manager)
        {
            PInvoke.MFCreateDXGIDeviceManager(out var token, manager).ThrowOnFailure();
            _manager->ResetDevice((IUnknown*)_device, token);
        }
    }

    private static GraphicsCaptureItem ItemFor(nint monitor)
    {
        using var factory = ActivationFactory.Get("Windows.Graphics.Capture.GraphicsCaptureItem", IGraphicsCaptureItemInterop.IID_Guid);
        void* item = null;
        var id = CaptureItemId;
        ((IGraphicsCaptureItemInterop*)factory.ThisPtr)->CreateForMonitor(new HMONITOR(monitor), &id, &item);
        try { return GraphicsCaptureItem.FromAbi((nint)item); }
        finally { ((IUnknown*)item)->Release(); }
    }

    private void CreateProcessor()
    {
        var rate = new DXGI_RATIONAL { Numerator = 60, Denominator = 1 };
        var content = new D3D11_VIDEO_PROCESSOR_CONTENT_DESC
        {
            InputFrameFormat = D3D11_VIDEO_FRAME_FORMAT.D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
            InputFrameRate = rate, InputWidth = (uint)_size.Width, InputHeight = (uint)_size.Height,
            OutputFrameRate = rate, OutputWidth = (uint)_width, OutputHeight = (uint)_height,
            Usage = D3D11_VIDEO_USAGE.D3D11_VIDEO_USAGE_OPTIMAL_QUALITY,
        };
        fixed (ID3D11VideoProcessorEnumerator** enumerator = &_enumerator) _videoDevice->CreateVideoProcessorEnumerator(content, enumerator);
        fixed (ID3D11VideoProcessor** processor = &_processor) _videoDevice->CreateVideoProcessor(_enumerator, 0, processor);

        _context->VideoProcessorSetStreamFrameFormat(_processor, 0, D3D11_VIDEO_FRAME_FORMAT.D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE);
        // Tanpa "perbaikan gambar" otomatis dari driver: piksel layar apa adanya.
        _context->VideoProcessorSetStreamAutoProcessingMode(_processor, 0, false);
        _context->VideoProcessorSetStreamSourceRect(_processor, 0, true, new RECT(_area.X, _area.Y, _area.X + _area.Width, _area.Y + _area.Height));
        _context->VideoProcessorSetStreamDestRect(_processor, 0, true, new RECT(0, 0, _width, _height));
        _context->VideoProcessorSetStreamColorSpace1(_processor, 0, DXGI_COLOR_SPACE_TYPE.DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709);
        _context->VideoProcessorSetOutputColorSpace1(_processor, DXGI_COLOR_SPACE_TYPE.DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709);
    }

    public ID3D11Texture2D* NewFrame()
    {
        var description = new D3D11_TEXTURE2D_DESC
        {
            Width = (uint)_width, Height = (uint)_height, MipLevels = 1, ArraySize = 1,
            Format = DXGI_FORMAT.DXGI_FORMAT_NV12, SampleDesc = new DXGI_SAMPLE_DESC { Count = 1 },
            Usage = D3D11_USAGE.D3D11_USAGE_DEFAULT, BindFlags = D3D11_BIND_FLAG.D3D11_BIND_RENDER_TARGET,
        };
        ID3D11Texture2D* texture = null;
        _device->CreateTexture2D(description, null, &texture);
        return texture;
    }

    /// Gambar frame layar terbaru ke `target`. null = belum ada frame baru; selain itu waktu frame (100 ns).
    public long? Latest(ID3D11Texture2D* target)
    {
        Direct3D11CaptureFrame? newest = null;
        while (_pool!.TryGetNextFrame() is { } frame)
        {
            newest?.Dispose();
            newest = frame;
        }
        if (newest is null) return null;
        using (newest)
        {
            if (newest.ContentSize != _size)
            {
                _lost = true;
                return null;
            }
            Convert(newest.Surface, target);
            return newest.SystemRelativeTime.Ticks;
        }
    }

    private void Convert(IDirect3DSurface surface, ID3D11Texture2D* target)
    {
        IDirect3DDxgiInterfaceAccess* access = null;
        ID3D11Texture2D* source = null;
        ID3D11VideoProcessorInputView* input = null;
        ID3D11VideoProcessorOutputView* output = null;
        try
        {
            ((IUnknown*)((IWinRTObject)surface).NativeObject.ThisPtr)->QueryInterface(out access).ThrowOnFailure();
            access->GetInterface(out source);
            _videoDevice->CreateVideoProcessorInputView((ID3D11Resource*)source, _enumerator,
                new D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC { ViewDimension = D3D11_VPIV_DIMENSION.D3D11_VPIV_DIMENSION_TEXTURE2D }, &input);
            _videoDevice->CreateVideoProcessorOutputView((ID3D11Resource*)target, _enumerator,
                new D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC { ViewDimension = D3D11_VPOV_DIMENSION.D3D11_VPOV_DIMENSION_TEXTURE2D }, &output);
            var stream = new D3D11_VIDEO_PROCESSOR_STREAM { Enable = true, pInputSurface = input };
            _context->VideoProcessorBlt(_processor, output, 0, 1, &stream);
        }
        finally
        {
            Com.Release(ref output);
            Com.Release(ref input);
            Com.Release(ref source);
            Com.Release(ref access);
        }
    }

    public void Dispose()
    {
        _session?.Dispose();
        _pool?.Dispose();
        (_session, _pool, _item) = (null, null, null);
        Com.Release(ref _processor);
        Com.Release(ref _enumerator);
        Com.Release(ref _context);
        Com.Release(ref _videoDevice);
        Com.Release(ref _manager);
        Com.Release(ref _device);
    }
}
