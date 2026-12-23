namespace Jepret;

internal enum RecordQuality { Hemat, Standar }

internal enum RecordAudio { None, System, SystemMic, Mic }

/// Ukuran gelembung kamera.
internal enum FaceSize { Kecil, Sedang, Besar }

internal static class RecordOptions
{
    public static string Hint(this RecordQuality quality) => quality switch
    {
        RecordQuality.Hemat => Mp4Writer.HevcUsable
            ? "Hemat: HEVC, file paling kecil (untuk WhatsApp)"
            : "Hemat: H.264 bitrate rendah, file paling kecil (PC ini tidak mendukung HEVC)",
        _ => "Standar: H.264, paling kompatibel",
    };

    /// Bitrate rata-rata, sama dengan versi Mac. Isi layar mudah dikompres, jadi bit per piksel kecil sudah cukup tajam.
    /// Batas atas/bawah ikut naik sebanding fps supaya ketajaman per frame sama.
    public static int Bitrate(this RecordQuality quality, int width, int height, int fps)
    {
        double pixels = (double)width * height * fps, k = fps / 30.0;
        return quality == RecordQuality.Hemat
            ? (int)Math.Clamp(pixels * 0.025, 500_000 * k, 1_500_000 * k)
            : (int)Math.Clamp(pixels * 0.06, 1_500_000 * k, 4_000_000 * k);
    }

    public static bool UsesSystem(this RecordAudio audio) => audio is RecordAudio.System or RecordAudio.SystemMic;
    public static bool UsesMic(this RecordAudio audio) => audio is RecordAudio.Mic or RecordAudio.SystemMic;

    public static string Hint(this RecordAudio audio) => audio switch
    {
        RecordAudio.None => "Tanpa suara",
        RecordAudio.System => "Suara PC (yang keluar dari speaker)",
        RecordAudio.SystemMic => "Suara PC + Mikrofon (digabung jadi satu suara)",
        _ => "Mikrofon saja",
    };

    public static IconKind Icon(this RecordAudio audio) => audio switch
    {
        RecordAudio.None => IconKind.SpeakerOff,
        RecordAudio.System => IconKind.Speaker,
        RecordAudio.SystemMic => IconKind.SpeakerMic,
        _ => IconKind.Mic,
    };

    /// Garis tengah gelembung, sebelum skala layar.
    public static double Points(this FaceSize size) => size switch { FaceSize.Kecil => 140, FaceSize.Sedang => 200, _ => 280 };

    public static T Next<T>(this T value) where T : struct, Enum
    {
        var all = Enum.GetValues<T>();
        return all[(Array.IndexOf(all, value) + 1) % all.Length];
    }
}
