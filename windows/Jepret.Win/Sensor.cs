using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

public enum SensorStyle { Blur, Mosaic, Solid }

internal static class SensorStyles
{
    public static string Label(this SensorStyle style) => style switch
    {
        SensorStyle.Blur => "Blur",
        SensorStyle.Mosaic => "Mozaik halus",
        _ => "Kotak solid",
    };

    public static IconKind Icon(this SensorStyle style) => style switch
    {
        SensorStyle.Blur => IconKind.Drop,
        SensorStyle.Mosaic => IconKind.Grid,
        _ => IconKind.Solid,
    };

    public static SensorStyle Next(this SensorStyle style) => (SensorStyle)(((int)style + 1) % 3);
}

/// Efek sensor dari piksel gambar asli. Area dirata-rata dulu per blok, lalu blok itu dihaluskan:
/// yang tersisa hanya rata-rata blok, jadi teks aslinya tidak bisa dikembalikan dengan de-blur.
internal static class SensorEffect
{
    public static BitmapSource Render(BitmapSource image, Int32Rect area, SensorStyle style, double scale)
    {
        double shortSide = Math.Min(area.Width, area.Height);
        double block, softness;
        if (style == SensorStyle.Blur)
        {
            var radius = Math.Clamp(shortSide * 0.35, 10 * scale, 60 * scale);
            (block, softness) = (radius * 0.5, radius);
        }
        else
        {
            // Blok proporsional ukuran area.
            block = Math.Clamp(shortSide / 3, 6 * scale, 40 * scale);
            softness = block * 0.18;
        }

        int width = area.Width, height = area.Height, stride = width * 4;
        var pixels = new byte[stride * height];
        image.CopyPixels(area, pixels, stride, 0);

        // Jumlah blok dibulatkan supaya pas dengan area (tidak ada blok terpotong di tepi).
        int columns = Math.Max(1, (int)Math.Round(width / block)), rows = Math.Max(1, (int)Math.Round(height / block));
        var cells = Average(pixels, width, height, columns, rows);
        var horizontal = Weights(width, columns, softness);
        var vertical = Weights(height, rows, softness);

        Parallel.For(0, height, y =>
        {
            var line = new double[columns * 3];
            var (firstRow, rowWeights) = vertical[y];
            for (var j = 0; j < rowWeights.Length; j++)
                for (var i = 0; i < line.Length; i++)
                    line[i] += cells[(firstRow + j) * columns * 3 + i] * rowWeights[j];

            for (var x = 0; x < width; x++)
            {
                double b = 0, g = 0, r = 0;
                var (first, weights) = horizontal[x];
                for (var i = 0; i < weights.Length; i++)
                {
                    var c = (first + i) * 3;
                    b += line[c] * weights[i];
                    g += line[c + 1] * weights[i];
                    r += line[c + 2] * weights[i];
                }
                var p = y * stride + x * 4;
                pixels[p] = (byte)(b + 0.5);
                pixels[p + 1] = (byte)(g + 0.5);
                pixels[p + 2] = (byte)(r + 0.5);
                pixels[p + 3] = 255;
            }
        });

        var result = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgr32, null, pixels, stride);
        result.Freeze();
        return result;
    }

    private static double[] Average(byte[] pixels, int width, int height, int columns, int rows)
    {
        var sums = new double[columns * rows * 3];
        var counts = new int[columns * rows];
        for (var y = 0; y < height; y++)
        {
            var row = Math.Min(rows - 1, (int)((long)y * rows / height));
            for (var x = 0; x < width; x++)
            {
                var cell = row * columns + Math.Min(columns - 1, (int)((long)x * columns / width));
                var p = (y * width + x) * 4;
                sums[cell * 3] += pixels[p];
                sums[cell * 3 + 1] += pixels[p + 1];
                sums[cell * 3 + 2] += pixels[p + 2];
                counts[cell]++;
            }
        }
        for (var c = 0; c < counts.Length; c++)
            for (var i = 0; i < 3; i++) sums[c * 3 + i] /= Math.Max(1, counts[c]);
        return sums;
    }

    /// Bobot tiap blok untuk tiap piksel: Gaussian yang diintegralkan sepanjang blok. Blok tepi dianggap
    /// memanjang tanpa batas, jadi tepi area tidak menggelap.
    private static (int First, double[] Weights)[] Weights(int length, int count, double sigma)
    {
        var size = (double)length / count;
        var result = new (int, double[])[length];
        for (var p = 0; p < length; p++)
        {
            var center = p + 0.5;
            var first = Math.Clamp((int)Math.Floor((center - 3 * sigma) / size), 0, count - 1);
            var last = Math.Clamp((int)Math.Floor((center + 3 * sigma) / size), 0, count - 1);
            var weights = new double[last - first + 1];
            double total = 0;
            for (var c = first; c <= last; c++)
            {
                var low = c == 0 ? 0 : Cumulative((c * size - center) / sigma);
                var high = c == count - 1 ? 1 : Cumulative(((c + 1) * size - center) / sigma);
                total += weights[c - first] = high - low;
            }
            for (var i = 0; i < weights.Length; i++) weights[i] /= total;
            result[p] = (first, weights);
        }
        return result;
    }

    /// Fungsi distribusi normal (pendekatan logistik, galat < 0,01; cukup untuk penghalusan).
    private static double Cumulative(double z) => 1 / (1 + Math.Exp(-1.702 * z));
}
