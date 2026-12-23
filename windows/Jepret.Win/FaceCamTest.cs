using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Windows.Media.Editing;
using Windows.Storage;

namespace Jepret;

/// `--facecam-test <folder>`: tampilkan gelembung di atas latar abu-abu, rekam 2,5 dtk seperti rekaman asli
/// (bingkai merah dan bar rekam sengaja ditaruh di dalam area), lalu rekam lagi dengan perlindungan DIBALIK sebagai pembanding.
/// Di rekaman asli harus ada cincin putih gelembung tanpa bingkai/bar; di pembanding sebaliknya.
/// Hasil: tes-kamera.txt + frame-dengan.png + frame-tanpa.png.
internal static class FaceCamTest
{
    private static readonly Color Gray = Color.FromRgb(0x80, 0x80, 0x80);

    public static bool Run(string folder)
    {
        folder = Directory.CreateDirectory(folder).FullName;
        Settings.Remember = false;
        Settings.Update(s => s with { FaceSize = FaceSize.Sedang });
        var lines = new List<string>();
        var ok = false;
        // Latar menutupi isi layar, jadi yang terekam hanya abu-abu + jendela uji.
        var back = Plain("Jepret: latar uji", new System.Windows.Shapes.Rectangle { Fill = PanelColor.Brush(Gray) });
        back.ContentRendered += async (_, _) =>
        {
            try { ok = await Test(folder, lines); }
            catch (Exception e) { lines.Add($"GAGAL {e}"); }
            back.Close();
        };
        var screen = ScreenGrabber.Monitors()[0];
        Native.MoveWindow(new WindowInteropHelper(back).EnsureHandle(), At(screen, 60, 60, 760, 490));
        back.ShowDialog();
        lines.Insert(0, ok ? "OK gelembung kamera ikut terekam, bingkai dan bar tidak" : "GAGAL lihat rincian");
        File.WriteAllLines(Path.Combine(folder, "tes-kamera.txt"), lines);
        return ok;
    }

    private static async Task<bool> Test(string folder, List<string> lines)
    {
        var screen = ScreenGrabber.Monitors()[0];
        var area = Local(screen, At(screen, 80, 80, 720, 450));
        CaptureShield.Active = true;
        var face = new FaceCam(() => { });
        face.Follow(screen, new Rect(area.X, area.Y, area.Width, area.Height));

        var red = At(screen, 420, 110, 340, 120);
        var frame = new RecordingFrame(screen, Local(screen, red));
        var overlay = new OverlayView(new WriteableBitmap((int)(360 * screen.Scale), (int)(150 * screen.Scale), 96, 96, PixelFormats.Bgr32, null), screen.Scale, OverlayMode.Record);
        var bar = Plain("Jepret: bar uji", overlay);
        var barPlace = At(screen, 410, 280, 360, 150);
        var barHandle = new WindowInteropHelper(bar).EnsureHandle();
        CaptureShield.Protect(barHandle);
        Native.MoveWindow(barHandle, barPlace);
        bar.Show();
        overlay.PointerDown(new Point(10 * screen.Scale, 10 * screen.Scale));
        overlay.PointerMove(new Point(350 * screen.Scale, 90 * screen.Scale));
        overlay.PointerUp();

        try
        {
            // Kamera butuh waktu menyala.
            for (var i = 0; i < 80 && !face.HasPicture; i++) await Task.Delay(100);
            await Task.Delay(1000);
            lines.Add($"Kamera jalan: {(face.HasPicture ? "ya" : "tidak")}");
            var bubble = Local(screen, face.Frame);
            lines.Add($"Gelembung {bubble.Width}x{bubble.Height} di ({bubble.X - area.X},{area.Y + area.Height - bubble.Y - bubble.Height}) dari kiri bawah area");

            var ok = true;
            foreach (var real in new[] { true, false })
            {
                if (!real)
                {
                    Native.SetWindowDisplayAffinity(face.Handle, Native.WDA_EXCLUDEFROMCAPTURE);
                    Native.SetWindowDisplayAffinity(frame.Handle, Native.WDA_NONE);
                    Native.SetWindowDisplayAffinity(barHandle, Native.WDA_NONE);
                    await Task.Delay(200);
                }
                var name = real ? "dengan" : "tanpa";
                var image = await RecordFrame(Path.Combine(folder, $"rekam-{name}.mp4"), screen, area);
                File.WriteAllBytes(Path.Combine(folder, $"frame-{name}.png"), Output.Png(image));

                var pixels = new Pixels(image, area);
                var (ring, contrast) = pixels.Bubble(bubble);
                var redShare = pixels.Red(Local(screen, red), (int)(8 * screen.Scale));
                var barShare = pixels.Other(Local(screen, barPlace));
                lines.Add(string.Create(CultureInfo.InvariantCulture,
                    $"{(real ? "Rekaman asli" : "Pembanding")}: cincin putih {ring:0%}, variasi isi {contrast:0.0}, bingkai merah {redShare:0.0%}, bar {barShare:0.0%}"));
                var valid = real ? ring >= 0.8 && redShare == 0 && barShare < 0.02 : ring < 0.2 && redShare > 0.05 && barShare > 0.5;
                if (!valid) lines.Add(real ? "  ✗ harusnya hanya gelembung yang terekam" : "  ✗ pembanding tidak sesuai, jadi cek ini tidak valid");
                ok &= valid;
            }
            return ok;
        }
        finally
        {
            face.Hide();
            frame.Close();
            bar.Close();
        }
    }

    private static Window Plain(string title, object content) => new()
    {
        Title = title, Content = content, WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize,
        WindowStartupLocation = WindowStartupLocation.Manual, ShowInTaskbar = false, ShowActivated = false, Topmost = true,
    };

    /// Kotak di pojok kiri atas monitor, dalam ukuran sebelum skala → piksel layar.
    private static Native.RECT At(ScreenInfo screen, double x, double y, double width, double height)
    {
        int left = screen.Bounds.Left + (int)(x * screen.Scale), top = screen.Bounds.Top + (int)(y * screen.Scale);
        return new Native.RECT { Left = left, Top = top, Right = left + (int)(width * screen.Scale), Bottom = top + (int)(height * screen.Scale) };
    }

    private static Int32Rect Local(ScreenInfo screen, Native.RECT r) => new(r.Left - screen.Bounds.Left, r.Top - screen.Bounds.Top, r.Width, r.Height);

    /// Rekam 2,5 dtk, ambil frame di detik 1,5, lalu hapus videonya (isinya muka).
    private static async Task<BitmapSource> RecordFrame(string path, ScreenInfo screen, Int32Rect area)
    {
        File.Delete(path);
        var recorder = await Recorder.StartAsync(new RecordRequest(screen.Monitor, area, screen.Scale, RecordQuality.Standar, 30, RecordAudio.None, path));
        await Task.Delay(2500);
        await recorder.StopAsync();
        try
        {
            var composition = new MediaComposition { Clips = { await MediaClip.CreateFromFileAsync(await StorageFile.GetFileFromPathAsync(path)) } };
            using var picture = await composition.GetThumbnailAsync(TimeSpan.FromSeconds(1.5), recorder.Format.Width, recorder.Format.Height, VideoFramePrecision.NearestFrame);
            return BitmapFrame.Create(picture.AsStreamForRead(), BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        }
        finally
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
            File.Delete(path);
        }
    }

    private sealed class Pixels
    {
        private readonly byte[] _data;
        private readonly int _width, _height;
        private readonly Int32Rect _area;
        private readonly double _scale;

        public Pixels(BitmapSource image, Int32Rect area)
        {
            (_width, _height, _area, _scale) = (image.PixelWidth, image.PixelHeight, area, image.PixelWidth / (double)area.Width);
            _data = new byte[_width * _height * 4];
            new FormatConvertedBitmap(image, PixelFormats.Bgra32, null, 0).CopyPixels(_data, _width * 4, 0);
        }

        /// Titik dalam piksel monitor.
        private (int R, int G, int B)? At(double x, double y)
        {
            int px = (int)((x - _area.X) * _scale), py = (int)((y - _area.Y) * _scale);
            if (px < 0 || py < 0 || px >= _width || py >= _height) return null;
            var i = (py * _width + px) * 4;
            return (_data[i + 2], _data[i + 1], _data[i]);
        }

        /// Bagian cincin yang putih, dan simpangan baku kecerahan isi lingkaran.
        public (double Ring, double Contrast) Bubble(Int32Rect circle)
        {
            double cx = circle.X + circle.Width / 2.0, cy = circle.Y + circle.Height / 2.0, r = circle.Width / 2.0 - 1.5 * circle.Width / FaceSize.Sedang.Points();
            var white = Enumerable.Range(0, 72).Select(k => k * Math.PI / 36)
                .Count(a => At(cx + r * Math.Cos(a), cy + r * Math.Sin(a)) is ( > 200, > 200, > 200));
            var values = new List<double>();
            for (var y = -r * 0.6; y <= r * 0.6; y += 4)
            for (var x = -r * 0.6; x <= r * 0.6; x += 4)
                if (x * x + y * y <= r * r * 0.36 && At(cx + x, cy + y) is { } p) values.Add((p.R + p.G + p.B) / 3.0);
            var mean = values.Average();
            return (white / 72.0, Math.Sqrt(values.Average(v => (v - mean) * (v - mean))));
        }

        /// Bagian pita di luar `r` yang merah (bingkai putus-putus ada di sana).
        public double Red(Int32Rect r, int band) => Share(new Int32Rect(r.X - band, r.Y - band, r.Width + 2 * band, r.Height + 2 * band),
            p => p.R > p.G + 60 && p.R > p.B + 60, inside: r);

        /// Bagian `r` yang bukan warna latar.
        public double Other(Int32Rect r) => Share(r, p => Math.Abs(p.R - Gray.R) + Math.Abs(p.G - Gray.G) + Math.Abs(p.B - Gray.B) > 60);

        private double Share(Int32Rect r, Func<(int R, int G, int B), bool> match, Int32Rect? inside = null)
        {
            int hits = 0, total = 0;
            for (var y = r.Y; y < r.Y + r.Height; y++)
            for (var x = r.X; x < r.X + r.Width; x++)
            {
                if (inside is { } hole && x >= hole.X && x < hole.X + hole.Width && y >= hole.Y && y < hole.Y + hole.Height) continue;
                if (At(x, y) is not { } p) continue;
                total++;
                if (match(p)) hits++;
            }
            return hits / (double)Math.Max(1, total);
        }
    }
}
