using System.Windows;
using System.Windows.Controls;

namespace Jepret;

/// Isi panel: 4 kartu, Pengaturan, Keluar, Folder rekaman.
public partial class PanelView : UserControl
{
    public event Action<PanelAction>? Chosen;
    public event Action<FrameworkElement>? SettingsClicked;

    private readonly Button[] _cards;

    public PanelView()
    {
        InitializeComponent();
        _cards = [Card0, Card1, Card2, Card3];
        foreach (var card in _cards)
            card.Click += (_, _) => { if (card.DataContext is CardModel { Action: { } action }) Chosen?.Invoke(action); };
        SettingsButton.Click += (_, _) => SettingsClicked?.Invoke(SettingsButton);
        QuitButton.Click += (_, _) => Chosen?.Invoke(PanelAction.Quit);
        RecordingsButton.Click += (_, _) => Chosen?.Invoke(PanelAction.OpenRecordings);
        Update(new PanelState());
    }

    public void Update(PanelState state)
    {
        var models = CardModel.For(state);
        for (var i = 0; i < _cards.Length; i++) _cards[i].DataContext = models[i];
    }
}
