using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Jepret;

/// Pilihan yang diingat, di %APPDATA%\Jepret\settings.json.
internal sealed record Settings
{
    public SensorStyle SensorStyle { get; init; }
    public string? LastSaveFolder { get; init; }
    /// Petunjuk mematikan PrtSc milik Snipping Tool cukup muncul sekali.
    public bool PrintScreenHintShown { get; init; }
    public RecordQuality RecordQuality { get; init; } = RecordQuality.Hemat;
    public RecordAudio RecordAudio { get; init; } = RecordAudio.System;
    public int RecordFps { get; init; } = 30;

    private static readonly string FilePath =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Jepret", "settings.json");
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true, Converters = { new JsonStringEnumConverter() } };

    public static Settings Current { get; private set; } = Load();

    public static void Update(Func<Settings, Settings> change)
    {
        var next = change(Current);
        if (next == Current) return;
        Current = next;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(next, Json));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Pilihan tetap berlaku selama Jepret jalan; hanya tidak diingat.
        }
    }

    private static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), Json) ?? new Settings(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return new Settings(); }
    }
}
