using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace Jepret;

/// Tombol ikon di toolbar. `Active` = alat/warna yang sedang dipakai.
public sealed class ToolButton : Button
{
    public static readonly DependencyProperty KindProperty =
        DependencyProperty.Register(nameof(Kind), typeof(IconKind), typeof(ToolButton));
    public static readonly DependencyProperty IconSizeProperty =
        DependencyProperty.Register(nameof(IconSize), typeof(double), typeof(ToolButton), new PropertyMetadata(16.0));
    public static readonly DependencyProperty ActiveProperty =
        DependencyProperty.Register(nameof(Active), typeof(bool), typeof(ToolButton));

    public IconKind Kind { get => (IconKind)GetValue(KindProperty); set => SetValue(KindProperty, value); }
    public double IconSize { get => (double)GetValue(IconSizeProperty); set => SetValue(IconSizeProperty, value); }
    public bool Active { get => (bool)GetValue(ActiveProperty); set => SetValue(ActiveProperty, value); }
}

/// Bar alat di bawah area pilihan, mirip Lightshot.
public partial class Toolbar : UserControl
{
    internal static readonly Color[] Palette =
    [
        Color.FromRgb(0xFF, 0x3B, 0x30), Color.FromRgb(0xFF, 0xCC, 0x00), Color.FromRgb(0x34, 0xC7, 0x59),
        Color.FromRgb(0x00, 0x7A, 0xFF), Colors.Black, Colors.White,
    ];
    private static readonly string[] ColorNames = ["Merah", "Kuning", "Hijau", "Biru", "Hitam", "Putih"];

    private readonly OverlayView _overlay;

    internal Toolbar(OverlayView overlay)
    {
        _overlay = overlay;
        InitializeComponent();
        foreach (ToolButton button in Tools.Children) button.Click += (_, _) => _overlay.Tool = (Tool)button.Tag;
        for (var i = 0; i < Palette.Length; i++)
        {
            var color = Palette[i];
            var swatch = new ToolButton
            {
                Style = (Style)Resources["Swatch"], Foreground = new SolidColorBrush(color), Tag = color, ToolTip = ColorNames[i],
            };
            swatch.Click += (_, _) => _overlay.Color = color;
            Swatches.Children.Add(swatch);
        }
        StyleButton.Click += (_, _) => OpenStyleMenu();
        UndoButton.Click += (_, _) => _overlay.Undo();
        CopyButton.Click += (_, _) => _overlay.Finish(OutputAction.Copy);
        SaveButton.Click += (_, _) => _overlay.Finish(OutputAction.Save);
        CloseButton.Click += (_, _) => _overlay.Cancel();
        Refresh();
    }

    // Klik di sela tombol jangan sampai memulai pilihan baru di belakangnya.
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) => e.Handled = true;

    internal void Refresh()
    {
        foreach (ToolButton button in Tools.Children) button.Active = (Tool)button.Tag == _overlay.Tool;
        foreach (ToolButton swatch in Swatches.Children) swatch.Active = (Color)swatch.Tag == _overlay.Color;
        WidthLabel.Text = $"{_overlay.LineWidth:0}px";
        StyleButton.Kind = _overlay.SensorStyle.Icon();
        StyleButton.Active = _overlay.Tool == Tool.Sensor;
        StyleButton.ToolTip = $"Gaya sensor: {_overlay.SensorStyle.Label()}. Klik untuk pilih (Blur, Mozaik halus, Kotak solid)";
    }

    private void OpenStyleMenu()
    {
        var menu = new ContextMenu { PlacementTarget = StyleButton, Placement = PlacementMode.Bottom, VerticalOffset = 6 };
        foreach (var style in Enum.GetValues<SensorStyle>())
        {
            var item = new MenuItem { Header = style.Label(), IsChecked = style == _overlay.SensorStyle };
            item.Click += (_, _) => _overlay.PickSensorStyle(style);
            menu.Items.Add(item);
        }
        menu.Closed += (_, _) => _overlay.Focus();
        menu.IsOpen = true;
    }
}
