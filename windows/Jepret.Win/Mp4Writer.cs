using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Direct3D11;
using Windows.Win32.Media.MediaFoundation;
using Windows.Win32.System.Com;

namespace Jepret;

internal sealed record VideoFormat(int Width, int Height, int Fps, int Bitrate, bool Hevc);

/// MP4 lewat Media Foundation: video H.264/HEVC (encoder hardware kalau ada) + satu track AAC.
/// Semua waktu dalam satuan 100 ns sejak awal video.
internal sealed unsafe class Mp4Writer : IDisposable
{
    public const int SampleRate = 48_000;

    private readonly Lock _lock = new();
    private readonly uint _video, _audio;
    private IMFSinkWriter* _writer;

    /// Encoder dan pemutar HEVC sama-sama ada. Tanpa pemutar, rekamannya tidak bisa dibuka di PC ini sendiri.
    public static bool HevcUsable => Hevc.Value;
    private static readonly Lazy<bool> Hevc = new(() =>
    {
        var hevc = new MFT_REGISTER_TYPE_INFO { guidMajorType = PInvoke.MFMediaType_Video, guidSubtype = PInvoke.MFVideoFormat_HEVC };
        return Exists(PInvoke.MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG.MFT_ENUM_FLAG_HARDWARE, null, hevc)
            && Exists(PInvoke.MFT_CATEGORY_VIDEO_DECODER,
                MFT_ENUM_FLAG.MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG.MFT_ENUM_FLAG_ASYNCMFT | MFT_ENUM_FLAG.MFT_ENUM_FLAG_HARDWARE, hevc, null);
    });

    private static bool Exists(Guid category, MFT_ENUM_FLAG flags, MFT_REGISTER_TYPE_INFO? input, MFT_REGISTER_TYPE_INFO? output)
    {
        PInvoke.MFStartup(PInvoke.MF_VERSION, 0).ThrowOnFailure();
        try
        {
            if (PInvoke.MFTEnumEx(category, flags, input, output, out var found, out var count).Failed) return false;
            for (var i = 0; i < count; i++) found[i]->Release();
            PInvoke.CoTaskMemFree(found);
            return count > 0;
        }
        finally
        {
            PInvoke.MFShutdown();
        }
    }

    /// Format yang benar-benar dipakai.
    public VideoFormat Format { get; }

    /// `audioBitrate` 0 = tanpa suara.
    /// Encoder tiap merek beda syarat, jadi dicoba dari yang terbaik.
    public static Mp4Writer Open(string path, VideoFormat format, int audioBitrate, IMFDXGIDeviceManager* device)
    {
        (VideoFormat Format, bool Tuned)[] attempts =
            [(format, true), (format with { Hevc = false }, true), (format with { Hevc = false }, false)];
        for (var i = format.Hevc ? 0 : 1; ; i++)
        {
            try { return new Mp4Writer(path, attempts[i].Format, audioBitrate, device, attempts[i].Tuned); }
            catch (COMException) when (i < attempts.Length - 1) { }
        }
    }

    private Mp4Writer(string path, VideoFormat format, int audioBitrate, IMFDXGIDeviceManager* device, bool tuned)
    {
        Format = format;
        IMFAttributes* attributes = null;
        IMFMediaType* videoOut = null, videoIn = null, audioOut = null, audioIn = null;
        IMFAttributes* tuning = null;
        try
        {
            PInvoke.MFCreateAttributes(&attributes, 4).ThrowOnFailure();
            attributes->SetUINT32(PInvoke.MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, 1);
            attributes->SetUINT32(PInvoke.MF_SINK_WRITER_DISABLE_THROTTLING, 1);
            attributes->SetUnknown(PInvoke.MF_SINK_WRITER_D3D_MANAGER, (IUnknown*)device);
            attributes->SetGUID(PInvoke.MF_TRANSCODE_CONTAINERTYPE, PInvoke.MFTranscodeContainerType_MPEG4);
            fixed (IMFSinkWriter** writer = &_writer)
                PInvoke.MFCreateSinkWriterFromURL(path, null, attributes, writer).ThrowOnFailure();

            videoOut = VideoType(format, format.Hevc ? PInvoke.MFVideoFormat_HEVC : PInvoke.MFVideoFormat_H264);
            videoOut->SetUINT32(PInvoke.MF_MT_AVG_BITRATE, (uint)format.Bitrate);
            videoOut->SetUINT32(PInvoke.MF_MT_MPEG2_PROFILE, format.Hevc
                ? (uint)eAVEncH265VProfile.eAVEncH265VProfile_Main_420_8 : (uint)eAVEncH264VProfile.eAVEncH264VProfile_High);
            _writer->AddStream(videoOut, out _video);

            // Rata-rata mengikuti target, puncak boleh 2× supaya layar yang mendadak berubah tetap tajam.
            PInvoke.MFCreateAttributes(&tuning, 4).ThrowOnFailure();
            tuning->SetUINT32(typeof(CODECAPI_AVEncCommonRateControlMode).GUID, (uint)eAVEncCommonRateControlMode.eAVEncCommonRateControlMode_PeakConstrainedVBR);
            tuning->SetUINT32(typeof(CODECAPI_AVEncCommonMeanBitRate).GUID, (uint)format.Bitrate);
            tuning->SetUINT32(typeof(CODECAPI_AVEncCommonMaxBitRate).GUID, (uint)format.Bitrate * 2);
            tuning->SetUINT32(typeof(CODECAPI_AVEncMPVGOPSize).GUID, (uint)format.Fps * 4);
            videoIn = VideoType(format, PInvoke.MFVideoFormat_NV12);
            _writer->SetInputMediaType(_video, videoIn, tuned ? tuning : null);

            if (audioBitrate > 0)
            {
                audioOut = AudioType(PInvoke.MFAudioFormat_AAC);
                audioOut->SetUINT32(PInvoke.MF_MT_AUDIO_AVG_BYTES_PER_SECOND, (uint)audioBitrate / 8);
                _writer->AddStream(audioOut, out _audio);
                audioIn = AudioType(PInvoke.MFAudioFormat_PCM);
                audioIn->SetUINT32(PInvoke.MF_MT_AUDIO_BLOCK_ALIGNMENT, 4);
                audioIn->SetUINT32(PInvoke.MF_MT_AUDIO_AVG_BYTES_PER_SECOND, SampleRate * 4);
                _writer->SetInputMediaType(_audio, audioIn, null);
            }
            _writer->BeginWriting();
        }
        catch
        {
            Dispose();
            throw;
        }
        finally
        {
            Com.Release(ref attributes);
            Com.Release(ref tuning);
            Com.Release(ref videoOut);
            Com.Release(ref videoIn);
            Com.Release(ref audioOut);
            Com.Release(ref audioIn);
        }
    }

    private static IMFMediaType* VideoType(VideoFormat format, Guid subtype)
    {
        IMFMediaType* type = null;
        PInvoke.MFCreateMediaType(&type).ThrowOnFailure();
        type->SetGUID(PInvoke.MF_MT_MAJOR_TYPE, PInvoke.MFMediaType_Video);
        type->SetGUID(PInvoke.MF_MT_SUBTYPE, subtype);
        type->SetUINT64(PInvoke.MF_MT_FRAME_SIZE, (ulong)format.Width << 32 | (uint)format.Height);
        type->SetUINT64(PInvoke.MF_MT_FRAME_RATE, (ulong)format.Fps << 32 | 1);
        type->SetUINT64(PInvoke.MF_MT_PIXEL_ASPECT_RATIO, 1UL << 32 | 1);
        type->SetUINT32(PInvoke.MF_MT_INTERLACE_MODE, (uint)MFVideoInterlaceMode.MFVideoInterlace_Progressive);
        // Ditulis di file supaya pemutar tidak menebak: BT.709, rentang 16–235.
        type->SetUINT32(PInvoke.MF_MT_YUV_MATRIX, (uint)MFVideoTransferMatrix.MFVideoTransferMatrix_BT709);
        type->SetUINT32(PInvoke.MF_MT_VIDEO_PRIMARIES, (uint)MFVideoPrimaries.MFVideoPrimaries_BT709);
        type->SetUINT32(PInvoke.MF_MT_TRANSFER_FUNCTION, (uint)MFVideoTransferFunction.MFVideoTransFunc_709);
        type->SetUINT32(PInvoke.MF_MT_VIDEO_NOMINAL_RANGE, (uint)MFNominalRange.MFNominalRange_16_235);
        return type;
    }

    private static IMFMediaType* AudioType(Guid subtype)
    {
        IMFMediaType* type = null;
        PInvoke.MFCreateMediaType(&type).ThrowOnFailure();
        type->SetGUID(PInvoke.MF_MT_MAJOR_TYPE, PInvoke.MFMediaType_Audio);
        type->SetGUID(PInvoke.MF_MT_SUBTYPE, subtype);
        type->SetUINT32(PInvoke.MF_MT_AUDIO_NUM_CHANNELS, 2);
        type->SetUINT32(PInvoke.MF_MT_AUDIO_SAMPLES_PER_SECOND, SampleRate);
        type->SetUINT32(PInvoke.MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
        return type;
    }

    public void WriteVideo(ID3D11Texture2D* frame, long time, long duration)
    {
        IMFMediaBuffer* buffer = null;
        try
        {
            PInvoke.MFCreateDXGISurfaceBuffer(ID3D11Texture2D.IID_Guid, (IUnknown*)frame, 0, false, &buffer).ThrowOnFailure();
            IMF2DBuffer* plane;
            buffer->QueryInterface(out plane).ThrowOnFailure();
            plane->GetContiguousLength(out var length);
            plane->Release();
            buffer->SetCurrentLength(length);
            Write(_video, buffer, time, duration);
        }
        finally
        {
            Com.Release(ref buffer);
        }
    }

    /// PCM 16-bit stereo 48 kHz.
    public void WriteAudio(ReadOnlySpan<short> samples, long time)
    {
        IMFMediaBuffer* buffer = null;
        try
        {
            var bytes = MemoryMarshal.AsBytes(samples);
            PInvoke.MFCreateMemoryBuffer((uint)bytes.Length, &buffer).ThrowOnFailure();
            buffer->Lock(out var data);
            bytes.CopyTo(new Span<byte>(data, bytes.Length));
            buffer->Unlock();
            buffer->SetCurrentLength((uint)bytes.Length);
            Write(_audio, buffer, time, samples.Length / 2 * 10_000_000L / SampleRate);
        }
        finally
        {
            Com.Release(ref buffer);
        }
    }

    private void Write(uint stream, IMFMediaBuffer* buffer, long time, long duration)
    {
        IMFSample* sample = null;
        try
        {
            PInvoke.MFCreateSample(&sample).ThrowOnFailure();
            sample->AddBuffer(buffer);
            sample->SetSampleTime(time);
            sample->SetSampleDuration(duration);
            // Video dan suara ditulis dari thread berbeda.
            lock (_lock) _writer->WriteSample(stream, sample);
        }
        finally
        {
            Com.Release(ref sample);
        }
    }

    /// Tutup file. Tanpa ini MP4 tidak bisa diputar.
    public void Finish()
    {
        lock (_lock) _writer->Finalize();
    }

    public void Dispose() => Com.Release(ref _writer);
}

internal static unsafe class Com
{
    public static void Release<T>(ref T* pointer) where T : unmanaged
    {
        if (pointer is null) return;
        ((IUnknown*)pointer)->Release();
        pointer = null;
    }
}
