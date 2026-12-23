using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using Windows.Win32;

namespace Jepret;

/// Hasil screenshot → clipboard atau file PNG. Hasil rekaman → clipboard sebagai file + Explorer.
internal static class Output
{
    public static byte[] Png(BitmapSource image)
    {
        var encoder = new PngBitmapEncoder { Frames = { BitmapFrame.Create(image) } };
        using var stream = new MemoryStream();
        encoder.Save(stream);
        return stream.ToArray();
    }

    /// Bitmap biasa (WhatsApp, Office, Paint) + PNG (browser, aplikasi desain).
    public static DataObject ClipboardData(BitmapSource image)
    {
        var data = new DataObject();
        data.SetImage(image);
        data.SetData("PNG", new MemoryStream(Png(image)), false);
        return data;
    }

    /// false kalau clipboard sedang dikunci aplikasi lain.
    public static bool Copy(BitmapSource image) => Copy(ClipboardData(image));

    /// Salin file-nya (bukan isinya), jadi bisa langsung di-paste ke WhatsApp atau folder lain.
    public static bool CopyFile(string path)
    {
        var data = new DataObject();
        data.SetFileDropList([path]);
        return Copy(data);
    }

    private static bool Copy(DataObject data)
    {
        try
        {
            Clipboard.SetDataObject(data, copy: true);
            return true;
        }
        catch (ExternalException)
        {
            return false;
        }
    }

    /// Buka foldernya di Explorer dengan file ini terpilih. Di thread sendiri karena Explorer bisa lama menjawab.
    public static void Reveal(string path)
    {
        var thread = new Thread(() => Select(path)) { IsBackground = true, Name = "Jepret Explorer" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
    }

    private static unsafe void Select(string path)
    {
        if (PInvoke.SHParseDisplayName(path, null, out var item, 0).Failed) return;
        PInvoke.SHOpenFolderAndSelectItems(item, 0, null, 0);
        PInvoke.CoTaskMemFree(item);
    }

    /// false kalau dibatalkan.
    public static bool Save(BitmapSource image, Window owner)
    {
        var dialog = new SaveFileDialog
        {
            Title = "Simpan screenshot",
            Filter = "Gambar PNG (*.png)|*.png",
            FileName = $"Jepret {DateTime.Now:yyyy-MM-dd 'jam' HH.mm.ss}.png",
            InitialDirectory = Settings.Current.LastSaveFolder is { } last && Directory.Exists(last)
                ? last : Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
        };
        while (dialog.ShowDialog(owner) == true)
        {
            try
            {
                File.WriteAllBytes(dialog.FileName, Png(image));
                Settings.Update(s => s with { LastSaveFolder = Path.GetDirectoryName(dialog.FileName) });
                return true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                MessageBox.Show(owner, e.Message, "Gagal menyimpan", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }
        return false;
    }
}
