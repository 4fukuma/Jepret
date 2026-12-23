using System.Windows.Media;

namespace Jepret;

public enum PanelAction { Shot, Record, RecordFace, OpenRecordings, Quit }

/// Keadaan yang memengaruhi isi panel.
public sealed record PanelState(DateTime? ScreenSince = null, string ShotKey = "PrtSc", string RecordKey = "Ctrl+Shift+PrtSc");

/// Warna panel, sama dengan PanelColor di versi Mac.
internal static class PanelColor
{
    public static readonly Color Blue = Color.FromRgb(0x0A, 0x85, 0xFF);
    public static readonly Color Red = Color.FromRgb(0xFF, 0x45, 0x3B);
    public static readonly Color Purple = Color.FromRgb(0xBF, 0x59, 0xF2);
    public static readonly Color Orange = Color.FromRgb(0xFF, 0x9E, 0x0A);
    public static readonly Color Secondary = Color.FromRgb(0xAD, 0xAD, 0xAD);

    public static Brush Brush(Color color, double alpha = 1)
    {
        var brush = new SolidColorBrush(Color.FromArgb((byte)Math.Round(alpha * 255), color.R, color.G, color.B));
        brush.Freeze();
        return brush;
    }
}

/// Isi satu kartu.
public sealed record CardModel(IconKind Icon, Color Color, string Title, string Detail, string? Chip,
                               PanelAction? Action, bool Live = false)
{
    public bool Enabled => Action is not null;
    public Brush IconBrush => PanelColor.Brush(Color);
    public Brush CircleBrush => PanelColor.Brush(Color, 0.2);
    public Brush LiveFill => PanelColor.Brush(Color, 0.14);
    public Brush LiveStroke => PanelColor.Brush(Color, 0.6);
    public Brush DetailBrush => PanelColor.Brush(Live ? Color : PanelColor.Secondary);
    public string AccessibleName => $"{Title}. {Detail}";

    /// Empat kartu, urut kiri-kanan lalu atas-bawah.
    public static CardModel[] For(PanelState state) =>
    [
        new(IconKind.Viewfinder, PanelColor.Blue, "Screenshot", "Pilih area, coret, lalu salin", state.ShotKey, PanelAction.Shot),
        state.ScreenSince is { } since
            ? new(IconKind.Stop, PanelColor.Red, "Berhenti rekam", $"Merekam {Elapsed(since)}", state.RecordKey, PanelAction.Record, Live: true)
            : new(IconKind.Record, PanelColor.Red, "Rekam layar", "MP4 ringan, tetap HD", state.RecordKey, PanelAction.Record),
        state.ScreenSince is not null
            ? new(IconKind.Person, PanelColor.Purple, "Layar + muka", "Sedang merekam layar", null, null)
            : new(IconKind.Person, PanelColor.Purple, "Layar + muka", "Kamera bulat ikut terekam", "Baru", PanelAction.RecordFace),
        // Di luar v1: tampil nonaktif.
        new(IconKind.WaveMic, PanelColor.Orange, "Rekam meeting", "Transkrip + rangkuman AI", "Segera", null),
    ];

    internal static string Elapsed(DateTime since)
    {
        var s = Math.Max(0, (int)(DateTime.Now - since).TotalSeconds);
        return s >= 3600 ? $"{s / 3600}:{s / 60 % 60:00}:{s % 60:00}" : $"{s / 60}:{s % 60:00}";
    }
}
