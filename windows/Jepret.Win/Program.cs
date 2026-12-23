namespace Jepret;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        // `Jepret.exe --panel-snapshot <out.png>`: render panel kartu tanpa butuh system tray.
        if (args.Length >= 2 && args[0] == "--panel-snapshot")
            return PanelSnapshot.Run(args[1]) ? 0 : 1;

        // `Jepret.exe --selftest <out.png>`: uji coretan, sensor (dengan OCR), dan interaksi overlay tanpa layar.
        if (args.Length >= 2 && args[0] == "--selftest")
            return SelfTest.Run(args[1]) ? 0 : 1;

        // `Jepret.exe --record-test <out.mp4> <hemat|standar> <detik> [30|60] [none|system|mic|systemMic]`: rekam jendela uji, ukur MB/menit.
        if (args.Length >= 4 && args[0] == "--record-test")
            return RecordTest.Run(args[1..]) ? 0 : 1;

        // `Jepret.exe --facecam-test <folder>`: gelembung kamera ikut terekam, jendela Jepret lain tidak? → <folder>/tes-kamera.txt
        if (args.Length >= 2 && args[0] == "--facecam-test")
            return FaceCamTest.Run(args[1]) ? 0 : 1;

        // Jepret sudah jalan → minta yang lama membuka panelnya (berguna kalau ikon tersembunyi di balik ^).
        using var single = SingleInstance.TryAcquire();
        if (single is null) return 0;

        return new JepretApp(single).Run();
    }
}
