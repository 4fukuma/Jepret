using System.Windows;
using System.Windows.Media;

namespace Jepret;

public enum Tool { Select, Pen, Line, Arrow, Rect, Marker, Text, Sensor }

/// Satu coretan. Koordinat dalam piksel gambar layar (asal kiri atas); `Width` dalam satuan tampilan (dikali skala monitor).
/// Tidak pernah diubah di tempat, supaya riwayat Urungkan dan cache lapisan cukup membandingkan referensi.
public sealed record Annotation(Tool Tool, Point[] Points, Color Color, double Width)
{
    public SensorStyle SensorStyle { get; init; }
    public string Text { get; init; } = "";

    /// Kotak dari titik awal & akhir (dipakai Kotak dan Sensor).
    public Rect Rect => new(Points[0], Points[^1]);

    public static double FontSize(double width) => 14 + width * 2;
}
