using System.IO;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using BitmapFrame = System.Windows.Media.Imaging.BitmapFrame;

namespace Jepret;

/// `--selftest <out.png>`: uji screenshot + pilihan rekam tanpa layar dan tanpa perangkat suara. Laporan ke stdout + `<out>.txt`, gambar ke `<out>-*.png`.
internal static class SelfTest
{
    private sealed class Failure(string message) : Exception(message);

    private static readonly StringBuilder Report = new();
    private static string _base = "";

    public static bool Run(string path)
    {
        path = Path.GetFullPath(path);
        _base = Path.Combine(Path.GetDirectoryName(path)!, Path.GetFileNameWithoutExtension(path));
        var ok = true;
        Settings.Remember = false;
        try
        {
            foreach (var scale in new[] { 1.0, 1.5, 2.0 }) Drawing(scale, scale == 2 ? path : null);
            Interaction();
            Sensors();
            ClipboardFormats();
            RecordMode();
            RecordSizes();
            FaceBubble();
            SoundMix();
            Log("SELFTEST OK");
        }
        catch (Exception e)
        {
            Log("SELFTEST GAGAL: " + (e is Failure ? e.Message : e.ToString()));
            ok = false;
        }
        File.WriteAllText(_base + ".txt", Report.ToString());
        return ok;
    }

    private static void Log(string line)
    {
        Report.AppendLine(line);
        Console.WriteLine(line);
    }

    private static void Check(bool ok, string message)
    {
        if (!ok) throw new Failure(message);
    }

    // MARK: - Alat bantu

    private static BitmapSource Paint(int width, int height, Action<DrawingContext> draw)
    {
        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen()) draw(dc);
        return Rasterize(visual, width, height, 96);
    }

    private static BitmapSource Rasterize(Visual visual, int width, int height, double dpi)
    {
        var bitmap = new RenderTargetBitmap(width, height, dpi, dpi, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        bitmap.Freeze();
        return bitmap;
    }

    private static Color At(BitmapSource image, double x, double y)
    {
        var pixel = new byte[4];
        new FormatConvertedBitmap(image, PixelFormats.Bgra32, null, 0).CopyPixels(new Int32Rect((int)x, (int)y, 1, 1), pixel, 4, 0);
        return Color.FromArgb(pixel[3], pixel[2], pixel[1], pixel[0]);
    }

    private static bool Near(Color a, Color b, int tolerance = 4) =>
        Math.Abs(a.R - b.R) <= tolerance && Math.Abs(a.G - b.G) <= tolerance && Math.Abs(a.B - b.B) <= tolerance;

    private static void Save(BitmapSource image, string suffix) => File.WriteAllBytes($"{_base}-{suffix}.png", Output.Png(image));

    private static OverlayView View(BitmapSource image, double scale, OverlayMode mode = OverlayMode.Screenshot)
    {
        var view = new OverlayView(image, scale, mode) { SensorStyle = SensorStyle.Blur };
        view.Measure(new Size(image.PixelWidth / scale, image.PixelHeight / scale));
        view.Arrange(new Rect(0, 0, image.PixelWidth / scale, image.PixelHeight / scale));
        return view;
    }

    private static void DragFrom(OverlayView view, params Point[] points)
    {
        view.PointerDown(points[0]);
        foreach (var p in points[1..]) view.PointerMove(p);
        view.PointerUp();
    }

    /// Tampilan overlay seperti di layar.
    private static BitmapSource Screen(OverlayView view, BitmapSource image, double scale)
    {
        view.UpdateLayout();
        return Rasterize(view, image.PixelWidth, image.PixelHeight, 96 * scale);
    }

    // MARK: - Coretan

    /// Semua alat digambar pada layar sintetis (kiri biru, kanan abu) lewat gerakan mouse yang sama dengan pemakaian asli.
    private static void Drawing(double scale, string? output)
    {
        double S(double v) => v * scale;
        Point P(double x, double y) => new(S(x), S(y));
        Color blue = Color.FromRgb(51, 102, 230), gray = Color.FromRgb(235, 235, 235);
        var image = Paint((int)S(400), (int)S(250), dc =>
        {
            dc.DrawRectangle(new SolidColorBrush(blue), null, new Rect(0, 0, S(200), S(250)));
            dc.DrawRectangle(new SolidColorBrush(gray), null, new Rect(S(200), 0, S(200), S(250)));
        });
        var view = View(image, scale);
        DragFrom(view, P(100, 50), P(350, 200));
        void Draw(Tool tool, int color, params Point[] points)
        {
            (view.Tool, view.Color) = (tool, Toolbar.Palette[color]);
            DragFrom(view, points);
        }
        Draw(Tool.Pen, 0, P(110, 190), P(130, 160), P(150, 180));
        Draw(Tool.Line, 2, P(110, 60), P(190, 60));
        Draw(Tool.Arrow, 0, P(160, 170), P(300, 80));
        Draw(Tool.Rect, 3, P(260, 130), P(340, 190));
        Draw(Tool.Marker, 1, P(210, 110), P(330, 110));
        view.Tool = Tool.Text;
        view.Color = Toolbar.Palette[0];
        view.PointerDown(P(205, 175));
        Check(view.ActiveTextBox is not null, "kotak teks tidak muncul");
        view.ActiveTextBox!.Text = "Jepret";
        view.Tool = Tool.Select;
        view.PointerDown(P(105, 100));
        view.PointerUp();
        Check(view.Annotations.Length == 6, $"harusnya 6 coretan, ada {view.Annotations.Length}");
        var text = view.Annotations[5];
        Check(text.Text == "Jepret" && Math.Abs(text.Points[0].X - S(207)) <= S(2), $"posisi teks bergeser: {text.Points[0]}");

        var result = view.RenderSelection() ?? throw new Failure("render gagal");
        Check(result.PixelWidth == (int)S(250) && result.PixelHeight == (int)S(150), $"ukuran {result.PixelWidth}×{result.PixelHeight}");
        Color Result(double x, double y) => At(result, S(x - 100), S(y - 50));
        Check(Near(Result(102, 198), blue), "potongan kiri bukan biru");
        Check(Near(Result(347, 53), gray), "potongan kanan bukan abu");
        Check(Near(Result(130, 161.5), Toolbar.Palette[0], 40), "pena tidak tergambar");
        Check(Near(Result(150, 60), Toolbar.Palette[2]), "garis tidak tergambar");
        Check(Near(Result(230, 125), Toolbar.Palette[0]), "panah tidak tergambar");
        Check(Near(Result(260, 160), Toolbar.Palette[3]), "kotak tidak tergambar");
        // Kuning (255,204,0) dikalikan 45% ke abu (235).
        Check(Near(Result(320, 110), Color.FromRgb(235, 214, 129)), $"stabilo salah warna: {Result(320, 110)}");

        // Preview di layar = hasil salin/simpan, piksel demi piksel (tepi area dilewati: ada garis dan pegangan).
        // Layar sintetisnya kecil, jadi toolbar jatuh di dalam area; sembunyikan dulu.
        view.Children.OfType<Toolbar>().Single().Visibility = Visibility.Collapsed;
        var screen = Screen(view, image, scale);
        int margin = (int)S(6), width = result.PixelWidth - margin * 2, height = result.PixelHeight - margin * 2;
        byte[] shown = new byte[width * height * 3], saved = new byte[width * height * 3];
        new FormatConvertedBitmap(screen, PixelFormats.Bgr24, null, 0).CopyPixels(new Int32Rect((int)S(100) + margin, (int)S(50) + margin, width, height), shown, width * 3, 0);
        new FormatConvertedBitmap(result, PixelFormats.Bgr24, null, 0).CopyPixels(new Int32Rect(margin, margin, width, height), saved, width * 3, 0);
        var different = shown.Where((b, i) => Math.Abs(b - saved[i]) > 8).Count();
        Check(different < shown.Length / 500, $"preview beda dengan hasil di {different} dari {shown.Length} nilai");

        if (output is not null) File.WriteAllBytes(output, Output.Png(result));
        Log($"CORETAN {scale * 100:0}% OK: {result.PixelWidth}×{result.PixelHeight}, preview = hasil (beda {different})");
    }

    // MARK: - Pilih, geser, urungkan

    private static void Interaction()
    {
        var image = Paint(1000, 700, dc => dc.DrawRectangle(Brushes.WhiteSmoke, null, new Rect(0, 0, 1000, 700)));
        var view = View(image, 1);
        var finished = new List<OutputAction>();
        var cancelled = 0;
        view.Finished += (_, action) => finished.Add(action);
        view.Cancelled += () => cancelled++;

        view.HandleKey(Key.Enter, ModifierKeys.None);
        Check(finished.Count == 0, "Enter tanpa area tetap menyalin");
        DragFrom(view, new(500, 400), new(502, 401));
        Check(view.Selection is null, "area di bawah 4 px harusnya batal");
        DragFrom(view, new(500, 400), new(200, 100));
        Check(view.Selection == new Rect(200, 100, 300, 300), $"seret terbalik: {view.Selection}");
        DragFrom(view, new(300, 200), new(-500, 210));
        Check(view.Selection == new Rect(0, 110, 300, 300), $"geser melewati tepi: {view.Selection}");
        DragFrom(view, new(300, 410), new(400, 450));
        Check(view.Selection == new Rect(0, 110, 400, 340), $"ubah ukuran: {view.Selection}");

        // Sensor: buat → terpilih → geser → ubah ukuran → hapus, masing-masing bisa diurungkan.
        view.HandleKey(Key.S, ModifierKeys.None);
        DragFrom(view, new(50, 150), new(150, 200));
        Check(view.SelectedSensor == 0 && view.Annotations[0].Rect == new Rect(50, 150, 100, 50), "sensor baru tidak terpilih");
        DragFrom(view, new(100, 175), new(120, 185));
        Check(view.Annotations[0].Rect == new Rect(70, 160, 100, 50), $"geser sensor: {view.Annotations[0].Rect}");
        DragFrom(view, new(170, 210), new(200, 240));
        Check(view.Annotations[0].Rect == new Rect(70, 160, 130, 80), $"ukuran sensor: {view.Annotations[0].Rect}");
        DragFrom(view, new(100, 180), new(100, 180));
        view.HandleKey(Key.Delete, ModifierKeys.None);
        Check(view.Annotations.Length == 0, "Delete tidak menghapus sensor");
        view.HandleKey(Key.Z, ModifierKeys.Control);
        Check(view.Annotations is [{ } back] && back.Rect == new Rect(70, 160, 130, 80), "urungkan hapus");
        view.HandleKey(Key.Z, ModifierKeys.Control);
        view.HandleKey(Key.Z, ModifierKeys.Control);
        Check(view.Annotations[0].Rect == new Rect(50, 150, 100, 50), "urungkan geser");
        view.HandleKey(Key.Z, ModifierKeys.Control);
        view.HandleKey(Key.Z, ModifierKeys.Control);
        Check(view.Annotations.Length == 0, "urungkan sampai habis");

        foreach (var (key, tool) in new[] { (Key.V, Tool.Select), (Key.P, Tool.Pen), (Key.L, Tool.Line), (Key.A, Tool.Arrow), (Key.R, Tool.Rect), (Key.M, Tool.Marker), (Key.T, Tool.Text), (Key.S, Tool.Sensor) })
        {
            view.HandleKey(key, ModifierKeys.None);
            Check(view.Tool == tool, $"tombol {key} memilih {view.Tool}");
        }
        view.LineWidth = 99;
        Check(view.LineWidth == 30, "tebal garis tidak dibatasi 30");

        view.HandleKey(Key.C, ModifierKeys.Control);
        view.HandleKey(Key.S, ModifierKeys.Control);
        view.HandleKey(Key.Enter, ModifierKeys.None);
        view.HandleKey(Key.Escape, ModifierKeys.None);
        Check(finished is [OutputAction.Copy, OutputAction.Save, OutputAction.Copy] && cancelled == 1, "pintasan salin/simpan/batal");
        Log("INTERAKSI OK: pilih, geser, ubah ukuran, sensor, urungkan, pintasan");
    }

    // MARK: - Sensor

    private static void Sensors()
    {
        const double scale = 2;
        (string Label, string Value)[] lines =
        [
            ("Nama", "Budi Santoso"), ("Email", "budi.santoso@contoh.co.id"), ("NIK", "3174051203990004"),
            ("Telepon", "0812 3456 7890"), ("Perusahaan", "PT Sinar Maju Sejahtera"),
        ];
        string[] secrets = ["budi", "santoso", "contoh", "317405", "990004", "3456", "7890", "sinar", "sejahtera"];

        var areas = new List<Rect>();
        var image = Paint(1040, 460, dc =>
        {
            dc.DrawRectangle(new SolidColorBrush(Color.FromRgb(250, 250, 250)), null, new Rect(0, 0, 1040, 460));
            for (var i = 0; i < lines.Length; i++)
            {
                var y = 40 + i * 80;
                FormattedText Text(string s, double size, FontWeight weight, byte shade) => new(s, System.Globalization.CultureInfo.InvariantCulture,
                    FlowDirection.LeftToRight, new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, weight, FontStretches.Normal),
                    size, new SolidColorBrush(Color.FromRgb(shade, shade, shade)), 1);
                dc.DrawText(Text(lines[i].Label + ":", 30, FontWeights.Normal, 89), new Point(48, y));
                var value = Text(lines[i].Value, 32, FontWeights.SemiBold, 20);
                dc.DrawText(value, new Point(300, y));
                areas.Add(new Rect(288, y - 6, Math.Ceiling(value.Width) + 24, Math.Ceiling(value.Height) + 12));
            }
        });
        Save(image, "asli");
        var original = Read(image);
        Check(original.Contains("santoso") && original.Contains("3174051203990004") && original.Contains("sejahtera"), $"OCR tidak membaca gambar asli: {original}");

        OverlayView Covered(SensorStyle style)
        {
            var view = View(image, scale);
            DragFrom(view, new(0, 0), new(1040, 460));
            view.Color = Colors.Black;
            view.SensorStyle = style;
            view.Tool = Tool.Sensor;
            // Dari luar kotak sebelumnya, supaya tidak terbaca sebagai menggeser sensor.
            foreach (var r in areas) DragFrom(view, r.TopLeft, r.BottomRight);
            Check(view.Annotations.Length == lines.Length, $"sensor {style}: {view.Annotations.Length} kotak");
            return view;
        }

        void NoLeak(string name, BitmapSource result)
        {
            var text = Read(result);
            var leak = secrets.FirstOrDefault(text.Contains);
            Check(leak is null, $"{name}: teks asli masih terbaca '{leak}' → {text}");
            Check(text.Contains("email") && text.Contains("perusahaan"), $"{name}: label di luar sensor ikut hilang → {text}");
            Log($"{name} OK: OCR hasil = \"{text}\"");
        }

        foreach (var style in Enum.GetValues<SensorStyle>())
        {
            var view = Covered(style);
            var result = view.RenderSelection() ?? throw new Failure("render gagal");
            Save(result, style.ToString().ToLowerInvariant());
            NoLeak($"SENSOR {style.Label().ToUpperInvariant()}", result);
            var nik = areas[2];
            Check(Near(At(result, nik.Left - 3, nik.Top + 20), At(image, nik.Left - 3, nik.Top + 20), 1), $"sensor {style}: bocor ke luar area");
            // Tepi tidak menggelap: latar di pojok sensor tetap terang.
            if (style != SensorStyle.Solid) Check(At(result, nik.Left + 8, nik.Top + 3).R > 150, $"sensor {style}: tepi gelap");
            else Check(Near(At(result, nik.Left + 60, nik.Top + 30), Colors.Black), "kotak solid bukan hitam");
        }

        // Stabilo di atas sensor memakai hasil sensor, bukan piksel asli.
        var marked = Covered(SensorStyle.Blur);
        (marked.Tool, marked.Color, marked.LineWidth) = (Tool.Marker, Toolbar.Palette[1], 6);
        foreach (var r in areas) DragFrom(marked, new Point(r.Left - 240, r.Top + r.Height / 2), new Point(r.Right + 10, r.Top + r.Height / 2));
        var highlighted = marked.RenderSelection() ?? throw new Failure("render gagal");
        Save(highlighted, "stabilo");
        NoLeak("STABILO DI ATAS SENSOR", highlighted);
        Example(image, areas, scale);
    }

    /// Contoh overlay lengkap (data palsu) untuk dilihat mata, sekaligus memastikan toolbar tidak keluar layar.
    private static void Example(BitmapSource form, List<Rect> areas, double scale)
    {
        const double x = 340, y = 150;
        var desk = Paint(1720, 960, dc =>
        {
            dc.DrawRectangle(new LinearGradientBrush(Color.FromRgb(0x33, 0x3D, 0x52), Color.FromRgb(0x5C, 0x4D, 0x66), 60), null, new Rect(0, 0, 1720, 960));
            dc.DrawImage(form, new Rect(x, y, form.PixelWidth, form.PixelHeight));
        });
        var view = View(desk, scale);
        var bar = view.Children.OfType<Toolbar>().Single();
        foreach (var corner in new[] { new Point(10, 10), new Point(1710, 10), new Point(10, 950), new Point(1710, 950) })
        {
            DragFrom(view, corner, new(860, 480));
            CheckToolbar();
        }
        DragFrom(view, new(5, 5), new(1715, 955));
        CheckToolbar();
        view.ClearSelection();

        DragFrom(view, new(x, y), new(x + form.PixelWidth, y + form.PixelHeight));
        CheckToolbar();
        (view.Tool, view.Color, view.LineWidth) = (Tool.Marker, Toolbar.Palette[1], 5);
        DragFrom(view, new(x + 40, y + 62), new(x + 260, y + 62));
        (view.Tool, view.Color, view.LineWidth) = (Tool.Rect, Toolbar.Palette[3], 3);
        DragFrom(view, new(x + 30, y + 264), new(x + 580, y + 340));
        (view.Tool, view.Color) = (Tool.Arrow, Toolbar.Palette[0]);
        DragFrom(view, new(x + 840, y + 220), new(x + 600, y + 296));
        view.Tool = Tool.Text;
        view.PointerDown(new(x + 800, y + 190));
        view.ActiveTextBox!.Text = "Cek ini";
        view.Tool = Tool.Sensor;
        foreach (var i in new[] { 1, 4, 2 })
            DragFrom(view, new(x + areas[i].Left, y + areas[i].Top), new(x + areas[i].Right, y + areas[i].Bottom));
        Save(Screen(view, desk, scale), "overlay");
        Log("TOOLBAR OK: selalu di dalam layar");

        void CheckToolbar()
        {
            view.UpdateLayout();
            var place = bar.TransformToAncestor(view).TransformBounds(new Rect(bar.RenderSize));
            Check(bar.Visibility == Visibility.Visible, "toolbar tidak muncul");
            Check(place.Width > 300 && new Rect(view.RenderSize).Contains(place), $"toolbar keluar layar: {place} untuk area {view.Selection}");
        }
    }

    private static string Read(BitmapSource image)
    {
        var engine = OcrEngine.TryCreateFromUserProfileLanguages()
            ?? OcrEngine.AvailableRecognizerLanguages.Select(OcrEngine.TryCreateFromLanguage).FirstOrDefault()
            ?? throw new Failure("OCR Windows tidak tersedia. Pasang paket bahasa dengan fitur pengenalan teks.");
        var pixels = new byte[image.PixelWidth * 4 * image.PixelHeight];
        new FormatConvertedBitmap(image, PixelFormats.Bgra32, null, 0).CopyPixels(pixels, image.PixelWidth * 4, 0);
        using var bitmap = SoftwareBitmap.CreateCopyFromBuffer(pixels.AsBuffer(), BitmapPixelFormat.Bgra8, image.PixelWidth, image.PixelHeight, BitmapAlphaMode.Ignore);
        // Tanpa SynchronizationContext, jadi menunggu di sini tidak mengunci.
        var result = engine.RecognizeAsync(bitmap).AsTask().GetAwaiter().GetResult();
        return string.Join(" | ", result.Lines.Select(l => l.Text)).ToLowerInvariant();
    }

    // MARK: - Clipboard

    /// Isi clipboard diperiksa tanpa menyentuh clipboard pemakai.
    private static void ClipboardFormats()
    {
        var image = Paint(120, 80, dc => dc.DrawRectangle(Brushes.OrangeRed, null, new Rect(0, 0, 120, 80)));
        var data = Output.ClipboardData(image);
        Check(data.GetDataPresent(DataFormats.Bitmap), "clipboard tanpa bitmap");
        var png = BitmapFrame.Create((Stream)data.GetData("PNG", false)!, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        Check(png.PixelWidth == 120 && png.PixelHeight == 80 && Near(At(png, 60, 40), Colors.OrangeRed), "PNG di clipboard rusak");
        Log("CLIPBOARD OK: bitmap + PNG");
    }

    // MARK: - Rekam (rekaman aslinya diuji lewat --record-test)

    private static void RecordMode()
    {
        const double scale = 1.5;
        var desk = Paint(1720, 960, dc =>
        {
            dc.DrawRectangle(new LinearGradientBrush(Color.FromRgb(0x33, 0x3D, 0x52), Color.FromRgb(0x5C, 0x4D, 0x66), 60), null, new Rect(0, 0, 1720, 960));
            dc.DrawRectangle(Brushes.WhiteSmoke, null, new Rect(340, 150, 1000, 560));
        });
        var view = View(desk, scale, OverlayMode.Record);
        var requested = new List<Int32Rect>();
        view.RecordingRequested += requested.Add;

        Check(!view.Children.OfType<Toolbar>().Any(), "alat coret muncul di mode rekam");
        view.HandleKey(Key.Enter, ModifierKeys.None);
        DragFrom(view, new(400, 200), new(440, 600));
        view.HandleKey(Key.Enter, ModifierKeys.None);
        Check(requested.Count == 0, "Enter tanpa area / area terlalu kecil tetap merekam");
        view.ClearSelection();

        DragFrom(view, new(340, 150), new(1340, 710));
        Check(!view.HandleKey(Key.P, ModifierKeys.None) && view.Tool == Tool.Select, "pintasan alat coret aktif di mode rekam");
        DragFrom(view, new(500, 300), new(510, 320));
        view.HandleKey(Key.Enter, ModifierKeys.None);
        Settings.Update(s => s with { RecordCamera = false });
        var areas = new List<Rect?>();
        view.RecordAreaChanged += areas.Add;
        Check(view.HandleKey(Key.C, ModifierKeys.None) && Settings.Current.RecordCamera && areas is [{ X: 350, Y: 170 }], "C tidak menyalakan kamera");
        view.HandleKey(Key.C, ModifierKeys.None);
        Check(!Settings.Current.RecordCamera, "C kedua tidak mematikan kamera");
        Check(requested is [{ X: 350, Y: 170, Width: 1000, Height: 560 }], $"area rekam: {string.Join(' ', requested)}");

        view.UpdateLayout();
        var bar = view.Children.OfType<RecordBar>().Single();
        Check(bar.Visibility == Visibility.Visible
            && new Rect(view.RenderSize).Contains(bar.TransformToAncestor(view).TransformBounds(new Rect(bar.RenderSize))), "bar rekam tidak terlihat utuh");

        Settings.Update(s => s with { RecordCamera = true });
        var example = View(desk, scale, OverlayMode.Record);
        DragFrom(example, new(340, 150), new(1340, 710));
        // Muka contoh: siluet, bukan foto orang.
        var face = Paint(480, 480, dc =>
        {
            dc.DrawRectangle(new LinearGradientBrush(Color.FromRgb(0x6F, 0x8F, 0xB8), Color.FromRgb(0xC9, 0xD6, 0xE4), 90), null, new Rect(0, 0, 480, 480));
            dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(0x2E, 0x3F, 0x5C)), null, new Point(240, 480), 170, 170);
            dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(0xE7, 0xBE, 0x9C)), null, new Point(240, 215), 88, 104);
        });
        var pixels = new byte[480 * 480 * 4];
        face.CopyPixels(pixels, 480 * 4, 0);
        var bubble = new BubbleView();
        var place = FaceCam.Place(new ScreenInfo(0, new Native.RECT { Right = 1720, Bottom = 960 }, scale), new Rect(340, 150, 1000, 560), FaceSize.Sedang);
        var box = new Rect(place.Left - BubbleView.Shade * scale, place.Top - BubbleView.Shade * scale, place.Width + 2 * BubbleView.Shade * scale, place.Height + 2 * BubbleView.Shade * scale);
        bubble.Measure(new Size(box.Width / scale, box.Height / scale));
        bubble.Arrange(new Rect(bubble.DesiredSize) { Width = box.Width / scale, Height = box.Height / scale });
        bubble.ShowFrame(pixels, 480, 480);
        bubble.UpdateLayout();
        var picture = Rasterize(bubble, (int)box.Width, (int)box.Height, 96 * scale);
        var background = Screen(example, desk, scale);
        Save(Paint(1720, 960, dc =>
        {
            dc.DrawImage(background, new Rect(0, 0, 1720, 960));
            dc.DrawImage(picture, box);
        }), "rekam");
        Log("MODE REKAM OK");
    }

    /// Gelembung muka dengan gambar buatan. Kamera aslinya diuji lewat --facecam-test.
    private static void FaceBubble()
    {
        // 320×180: pinggir hijau harus terpotong, merah di kiri dan biru di kanan harus bertukar.
        var pixels = new byte[320 * 180 * 4];
        for (var i = 0; i < 320 * 180; i++) pixels[i * 4 + (i % 320) switch { < 68 or >= 252 => 1, < 160 => 2, _ => 0 }] = 255;
        foreach (var scale in new[] { 1.0, 1.5, 2.0 })
        {
            var bubble = new BubbleView();
            const double size = 200 + 2 * BubbleView.Shade, middle = size / 2;
            bubble.Measure(new Size(size, size));
            bubble.Arrange(new Rect(0, 0, size, size));
            bubble.ShowFrame(pixels, 320, 180);
            bubble.UpdateLayout();
            var image = Rasterize(bubble, (int)(size * scale), (int)(size * scale), 96 * scale);
            Color Pixel(double x, double y) => At(image, x * scale, y * scale);
            Check(Near(Pixel(middle - 50, middle), Colors.Blue) && Near(Pixel(middle + 50, middle), Colors.Red), $"gelembung {scale * 100:0}% tidak dicerminkan");
            Check(Near(Pixel(middle - 94, middle), Colors.Blue, 8) && Near(Pixel(middle + 94, middle), Colors.Red, 8), $"gelembung {scale * 100:0}% bukan potongan tengah");
            for (var a = 0.0; a < 6.28; a += 0.1)
                Check(Pixel(middle + 98.5 * Math.Cos(a), middle + 98.5 * Math.Sin(a)) is { R: > 200, G: > 200, B: > 200, A: > 250 }, $"cincin gelembung {scale * 100:0}% putus di sudut {a:0.0}");
            Check(Pixel(3, 3).A == 0, "sudut gelembung tidak tembus pandang");
            Check(VisualTreeHelper.HitTest(bubble, new Point(middle, middle + 99)) is not null && VisualTreeHelper.HitTest(bubble, new Point(middle, middle + 101)) is null, "bayangan gelembung ikut bisa diklik");
        }

        // Pesan kamera bermasalah harus muat di ukuran terkecil: tidak ada teks yang menyentuh cincin.
        foreach (var problem in Enum.GetValues<CameraProblem>())
        {
            var (text, icon) = FaceCam.Message(problem);
            var bubble = new BubbleView();
            const double size = 140 + 2 * BubbleView.Shade;
            bubble.Measure(new Size(size, size));
            bubble.Arrange(new Rect(0, 0, size, size));
            bubble.ShowMessage(text, icon);
            bubble.UpdateLayout();
            var image = Rasterize(bubble, (int)size * 2, (int)size * 2, 192);
            Save(image, $"kamera-{problem}".ToLowerInvariant());
            for (var a = 0.0; a < 6.28; a += 0.02)
                Check(Near(At(image, size + 2 * 63 * Math.Cos(a), size + 2 * 63 * Math.Sin(a)), At(image, size, size - 2 * 62)), $"pesan \"{text}\" menyentuh cincin");
        }

        var screen = new ScreenInfo(0, new Native.RECT { Left = -1920, Top = 100, Right = 0, Bottom = 1180 }, 1.5);
        var placed = FaceCam.Place(screen, new Rect(100, 200, 1200, 700), FaceSize.Sedang);
        Check(placed is { Left: -1784, Top: 664, Width: 300, Height: 300 }, $"posisi gelembung: {placed.Left},{placed.Top} {placed.Width}×{placed.Height}");
        var grown = FaceCam.Resize(screen, placed, FaceSize.Besar);
        Check(grown is { Left: -1844, Top: 604, Width: 420, Height: 420 }, $"ganti ukuran tidak dari titik tengah: {grown.Left},{grown.Top}");
        var corner = FaceCam.Place(screen, new Rect(1900, 0, 20, 20), FaceSize.Besar);
        Check(corner is { Right: 0, Top: 100 }, $"gelembung keluar layar: {corner.Left},{corner.Top}");
        Log("GELEMBUNG OK: cermin, potongan tengah, cincin, posisi");
    }

    private static void RecordSizes()
    {
        foreach (var (width, height, scale, w, h) in new[]
        {
            (1920, 1080, 1.0, 1920, 1080), (3840, 2160, 2.0, 1920, 1080), (2880, 1800, 1.75, 2880, 1800),
            (601, 401, 1.0, 600, 400), (5120, 1440, 1.0, 4096, 1152),
        })
        {
            var format = Recorder.FormatFor(new RecordRequest(0, new Int32Rect(0, 0, width, height), scale, RecordQuality.Standar, 30, RecordAudio.None, ""));
            Check((format.Width, format.Height) == (w, h), $"{width}×{height} skala {scale}: jadi {format.Width}×{format.Height}, harusnya {w}×{h}");
        }
        // Angka RecordQuality.bitrate di versi Mac untuk 1080p.
        Check(RecordQuality.Hemat.Bitrate(1920, 1080, 30) == 1_500_000 && RecordQuality.Standar.Bitrate(1920, 1080, 30) == 3_732_480
            && RecordQuality.Hemat.Bitrate(1920, 1080, 60) == 3_000_000 && RecordQuality.Hemat.Bitrate(400, 300, 30) == 500_000, "bitrate beda dengan versi Mac");
        Log("UKURAN & BITRATE OK");
    }

    private static void SoundMix()
    {
        static float[] Tone(int frames, float value) { var samples = new float[frames * 2]; Array.Fill(samples, value); return samples; }
        static bool Is(float[] samples, float value) => samples.All(s => Math.Abs(s - value) < 1e-5);
        static float[] Mix(int frames, long from, params AudioSource[] sources)
        {
            var sum = new float[frames * 2];
            foreach (var source in sources) source.AddTo(sum, from);
            return sum;
        }

        AudioSource system = new(microphone: false, 0.75f), mic = new(microphone: true, 1);
        system.Put(Tone(960, 0.4f), 960, 0);
        mic.Put(Tone(960, 0.2f), 960, 0);
        Check(Is(Mix(960, 0, system, mic), 0.5f), "campuran suara PC 75% + mic salah");
        system.Put(Tone(480, 0.4f), 480, 990);
        Check(Is(Mix(480, 960, system), 0.3f), "getaran kecil jam perangkat memutus suara");
        system.Put(Tone(480, 0.4f), 480, 48_000);
        Check(Is(Mix(960, 1440, system), 0) && Is(Mix(480, 48_000, system), 0.3f), "jeda suara tidak jadi hening");
        system.Put(Tone(480, 0.4f), 480, 47_000);
        Check(Is(Mix(480, 47_000 + 4 * 48_000, system), 0), "potongan telat muncul lagi belakangan");
        AudioSource early = new(microphone: false, 1);
        early.Put(Tone(960, 0.4f), 960, -480);
        Check(Is(Mix(480, 0, early), 0.4f) && Is(Mix(480, 480, early), 0), "suara sebelum video mulai ikut terekam");
        Log("CAMPUR SUARA OK");
    }
}
