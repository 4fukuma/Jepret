using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Jepret;

/// `--panel-snapshot <out.png>`: panel diam + `<out>-rekam.png` (sedang merekam), skala 2×, berlatar mirip desktop.
internal static class PanelSnapshot
{
    public static bool Run(string path)
    {
        try
        {
            path = Path.GetFullPath(path);
            var recording = Path.Combine(Path.GetDirectoryName(path)!, Path.GetFileNameWithoutExtension(path) + "-rekam.png");
            Save(path, new PanelState());
            Save(recording, new PanelState(DateTime.Now.AddSeconds(-754)));
            return true;
        }
        catch (Exception e)
        {
            // Aplikasi jendela tidak punya konsol; stderr tetap terbaca kalau dialihkan.
            Console.Error.WriteLine(e);
            return false;
        }
    }

    private static void Save(string path, PanelState state)
    {
        const double pad = 28, scale = 2;
        var panel = new PanelView { Margin = new Thickness(pad) };
        panel.Update(state);
        var stage = new Border
        {
            Background = new LinearGradientBrush(Color.FromRgb(0x33, 0x3D, 0x52), Color.FromRgb(0x5C, 0x4D, 0x66), 60),
            Child = panel,
        };
        stage.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        stage.Arrange(new Rect(stage.DesiredSize));
        stage.UpdateLayout();

        var bitmap = new RenderTargetBitmap((int)(stage.ActualWidth * scale), (int)(stage.ActualHeight * scale),
                                            96 * scale, 96 * scale, PixelFormats.Pbgra32);
        bitmap.Render(stage);
        var encoder = new PngBitmapEncoder { Frames = { BitmapFrame.Create(bitmap) } };
        using var file = File.Create(path);
        encoder.Save(file);
    }
}
