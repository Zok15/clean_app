# SPDX-License-Identifier: GPL-3.0-only
param([switch]$PreviewWorker)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml,System.Drawing,Microsoft.VisualBasic

$coreSource = @'
using System;
using System.IO;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Globalization;
using System.Security.Cryptography;
using System.Collections;
using System.Windows.Media.Imaging;

public sealed class CleanPreviewResult {
  public string PreviewPath;
  public string Error;
  public double Sharpness;
  public ulong PerceptualHash;
  public ulong DifferenceHash;
  public byte[] SceneDescriptor;
  public int Width;
  public int Height;
  public DateTime? CaptureTime;
  public string ProcessingMarker;
}

public sealed class CleanPreviewMetrics {
  public ulong DifferenceHash;
  public byte[] SceneDescriptor;
}

public static class CleanPhotoPower {
  private const uint ES_SYSTEM_REQUIRED = 0x00000001;
  private const uint ES_CONTINUOUS = 0x80000000;
  [DllImport("kernel32.dll", SetLastError=true)]
  private static extern uint SetThreadExecutionState(uint flags);
  public static bool SetSystemRequired(bool enabled) {
    uint flags = ES_CONTINUOUS | (enabled ? ES_SYSTEM_REQUIRED : 0);
    return SetThreadExecutionState(flags) != 0;
  }
}

public static class CleanPhotoCacheSizer {
  public static long GetSize(string root) {
    if (String.IsNullOrWhiteSpace(root) || !Directory.Exists(root)) return 0;
    long total = 0;
    try {
      foreach (string path in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories)) {
        try { total += new FileInfo(path).Length; } catch { }
      }
    } catch { }
    return total;
  }
}

public static class CleanPhotoCore {
  private static readonly byte[] rawBuffer = new byte[16 * 1024 * 1024];
  public static string ReadEmbeddedProcessingMarker(string path) {
    try {
      BitmapDecoder decoder = BitmapDecoder.Create(new Uri(Path.GetFullPath(path)), BitmapCreateOptions.DelayCreation, BitmapCacheOption.OnDemand);
      foreach (BitmapFrame frame in decoder.Frames) {
        BitmapMetadata metadata = frame.Metadata as BitmapMetadata;
        if (metadata == null) continue;
        foreach (string query in new string[] { "/xmp", "/ifd/xmp", "/app1/ifd/xmp", "/ifd/{ushort=700}" }) {
          try {
            BitmapMetadata xmp = metadata.GetQuery(query) as BitmapMetadata;
            if (xmp == null) continue;
            bool adobe = false, darktable = false, history = false;
            InspectXmp(xmp, 0, ref adobe, ref darktable, ref history);
            if (adobe) return "Встроенные правки Adobe Camera Raw";
            if (darktable) return "Встроенная история Darktable";
            if (history) return "Встроенная история обработки XMP";
          } catch { }
        }
      }
    } catch { }
    return "";
  }

  private static void InspectXmp(BitmapMetadata metadata, int depth, ref bool adobe, ref bool darktable, ref bool history) {
    if (metadata == null || depth > 5) return;
    try {
      foreach (string query in metadata) {
        string key = (query ?? "").ToLowerInvariant();
        if (key.Contains("camera-raw-settings") || key.StartsWith("crs:") || key.Contains("/crs:")) adobe = true;
        if (key.Contains("darktable")) darktable = true;
        if (key.Contains("history") && (key.Contains("xmpmm") || key.Contains("photoshop"))) history = true;
        try { InspectXmp(metadata.GetQuery(query) as BitmapMetadata, depth + 1, ref adobe, ref darktable, ref history); } catch { }
      }
    } catch { }
  }

  public static CleanPreviewResult Analyze(string path, string previewPath, bool raw) {
    try {
      string processingMarker = ReadEmbeddedProcessingMarker(path);
      using (Image image = raw ? FindRawPreview(path) : Image.FromFile(path)) {
        if (image == null) return new CleanPreviewResult { Error = "Встроенное превью не найдено" };
        ApplyOrientation(image);
        int width = image.Width;
        int height = image.Height;
        DateTime? capture = ReadCaptureTime(image);
        using (Bitmap small = Resize(image, 512)) {
          double sharpness = SharpnessScore(small);
          ulong hash = PerceptualHash(small);
          Directory.CreateDirectory(Path.GetDirectoryName(previewPath));
          ulong differenceHash; byte[] sceneDescriptor;
          using (Bitmap preview = Resize(image, 1000)) {
            preview.Save(previewPath, ImageFormat.Jpeg);
            differenceHash = DifferenceHash(preview);
            sceneDescriptor = SceneDescriptor(preview);
          }
          return new CleanPreviewResult { PreviewPath = previewPath, Sharpness = sharpness, PerceptualHash = hash, DifferenceHash = differenceHash, SceneDescriptor = sceneDescriptor, Width = width, Height = height, CaptureTime = capture, ProcessingMarker = processingMarker };
        }
      }
    } catch (Exception ex) {
      return new CleanPreviewResult { Error = ex.Message };
    }
  }

  public static string HashFile(string path) {
    using (SHA256 sha = SHA256.Create())
    using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
      return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
  }

  public static string HashText(string value) {
    using (SHA256 sha = SHA256.Create())
      return BitConverter.ToString(sha.ComputeHash(System.Text.Encoding.UTF8.GetBytes(value))).Replace("-", "");
  }

  private static ulong DifferenceHash(Bitmap image) {
      ulong hash = 0; int bit = 0;
      for (int y = 0; y < 8; y++) {
        int sy = Math.Min(image.Height - 1, (int)((y + 0.5) * image.Height / 8.0));
        for (int x = 0; x < 8; x++) {
          int x0 = Math.Min(image.Width - 1, (int)((x + 0.5) * image.Width / 9.0));
          int x1 = Math.Min(image.Width - 1, (int)((x + 1.5) * image.Width / 9.0));
          Color c0 = image.GetPixel(x0, sy), c1 = image.GetPixel(x1, sy);
          int g0 = c0.R * 29 + c0.G * 150 + c0.B * 77;
          int g1 = c1.R * 29 + c1.G * 150 + c1.B * 77;
          if (g0 > g1) hash |= 1UL << bit;
          bit++;
        }
      }
      return hash;
  }

  private static byte[] SceneDescriptor(Bitmap source) {
    using (Bitmap small = new Bitmap(32, 22)) {
      using (Graphics graphics = Graphics.FromImage(small)) graphics.DrawImage(source, 0, 0, 32, 22);
      double[] gray = new double[32 * 22]; double sum = 0;
      for (int y = 0; y < 22; y++) for (int x = 0; x < 32; x++) {
        Color c = small.GetPixel(x, y); double value = (c.R * 29 + c.G * 150 + c.B * 77) / 256.0;
        gray[y * 32 + x] = value; sum += value;
      }
      double mean = sum / gray.Length, variance = 0;
      for (int i = 0; i < gray.Length; i++) { double d = gray[i] - mean; variance += d * d; }
      double deviation = Math.Sqrt(variance / gray.Length); byte[] descriptor = new byte[gray.Length];
      for (int i = 0; i < gray.Length; i++) {
        double value = deviation > 0 ? 128 + ((gray[i] - mean) * 45 / deviation) : 128;
        descriptor[i] = (byte)Math.Max(0, Math.Min(255, (int)Math.Round(value)));
      }
      return descriptor;
    }
  }

  public static CleanPreviewMetrics AnalyzePreviewMetrics(string path) {
    using (Bitmap image = new Bitmap(path)) return AnalyzePreviewMetrics(image);
  }

  private static CleanPreviewMetrics AnalyzePreviewMetrics(Bitmap image) {
    return new CleanPreviewMetrics { DifferenceHash=DifferenceHash(image), SceneDescriptor=SceneDescriptor(image) };
  }

  public static double SceneDistance(byte[] a, byte[] b) {
    if (a == null || b == null || a.Length != 32 * 22 || b.Length != 32 * 22) return Double.MaxValue;
    int total = 0, count = 0;
    for (int y = 0; y < 22; y++) for (int x = 0; x < 32; x++) {
      if ((x < 8 || x >= 24) && (y < 6 || y >= 16)) {
        total += Math.Abs(a[y * 32 + x] - b[y * 32 + x]); count++;
      }
    }
    return count == 0 ? Double.MaxValue : (double)total / count;
  }

  public static string QuickFingerprint(string path) {
    const int sampleSize = 64 * 1024;
    byte[] sample = new byte[sampleSize * 2]; int firstCount, lastCount = 0; long length;
    using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read)) {
      length = stream.Length;
      int firstTarget = (int)Math.Min(sampleSize, length); firstCount = 0;
      while (firstCount < firstTarget) { int n = stream.Read(sample, firstCount, firstTarget - firstCount); if (n <= 0) break; firstCount += n; }
      if (length > sampleSize) {
        int lastTarget = (int)Math.Min(sampleSize, length - firstCount);
        stream.Seek(-lastTarget, SeekOrigin.End); lastCount = 0;
        while (lastCount < lastTarget) { int n = stream.Read(sample, firstCount + lastCount, lastTarget - lastCount); if (n <= 0) break; lastCount += n; }
      }
    }
    using (SHA256 sha = SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(sample, 0, firstCount + lastCount)).Replace("-", "");
  }

  public static int Hamming(ulong a, ulong b) {
    ulong v = a ^ b; int n = 0;
    while (v != 0) { v &= v - 1; n++; }
    return n;
  }

  private static Image FindRawPreview(string path) {
    byte[] data = rawBuffer; int count;
    using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
      count = 0; int firstRead = 4 * 1024 * 1024;
      while (count < firstRead) { int n = fs.Read(data, count, firstRead - count); if (n <= 0) break; count += n; }
      int bestStart = -1, bestLength = 0; long bestArea = 0; int pos = 0;
    ScanAgain:
      pos = 0;
    while (pos < count - 4) {
      int start = Array.IndexOf(data, (byte)255, pos, count - pos);
      if (start < 0 || start + 2 >= count) break;
      if (data[start + 1] != 216 || data[start + 2] != 255) { pos = start + 1; continue; }
      int endMarker = Array.IndexOf(data, (byte)255, start + 3, count - start - 3);
      while (endMarker >= 0 && endMarker + 1 < count && data[endMarker + 1] != 217)
        endMarker = Array.IndexOf(data, (byte)255, endMarker + 1, count - endMarker - 1);
      if (endMarker < 0 || endMarker + 1 >= count) { pos = start + 1; continue; }
      int length = endMarker + 2 - start;
      try {
        using (MemoryStream ms = new MemoryStream(data, start, length, false))
        using (Image candidate = Image.FromStream(ms, true, true)) {
          long area = (long)candidate.Width * candidate.Height;
          if (candidate.Width >= 320 && candidate.Height >= 200 && area > bestArea) {
            bestArea = area; bestStart = start; bestLength = length;
          }
        }
      } catch { }
      pos = endMarker + 2;
    }
      if (bestArea < 4000000 && count < data.Length) {
        while (count < data.Length) { int n = fs.Read(data, count, data.Length - count); if (n <= 0) break; count += n; }
        if (count > 4 * 1024 * 1024) goto ScanAgain;
      }
      if (bestStart < 0) return null;
      using (MemoryStream result = new MemoryStream(data, bestStart, bestLength, false))
      using (Image source = Image.FromStream(result, true, true)) return new Bitmap(source);
    }
  }

  private static void ApplyOrientation(Image image) {
    try {
      const int orientationId = 0x0112;
      if (Array.IndexOf(image.PropertyIdList, orientationId) < 0) return;
      int orientation = BitConverter.ToUInt16(image.GetPropertyItem(orientationId).Value, 0);
      switch (orientation) {
        case 2: image.RotateFlip(RotateFlipType.RotateNoneFlipX); break;
        case 3: image.RotateFlip(RotateFlipType.Rotate180FlipNone); break;
        case 4: image.RotateFlip(RotateFlipType.Rotate180FlipX); break;
        case 5: image.RotateFlip(RotateFlipType.Rotate90FlipX); break;
        case 6: image.RotateFlip(RotateFlipType.Rotate90FlipNone); break;
        case 7: image.RotateFlip(RotateFlipType.Rotate270FlipX); break;
        case 8: image.RotateFlip(RotateFlipType.Rotate270FlipNone); break;
      }
    } catch { }
  }

  private static DateTime? ReadCaptureTime(Image image) {
    try {
      foreach (int id in new int[] { 0x9003, 0x9004, 0x0132 }) {
        if (Array.IndexOf(image.PropertyIdList, id) < 0) continue;
        string text = System.Text.Encoding.ASCII.GetString(image.GetPropertyItem(id).Value).Trim('\0', ' ');
        DateTime value;
        if (!DateTime.TryParseExact(text, "yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out value)) continue;
        int subsecondId = id == 0x9003 ? 0x9291 : (id == 0x9004 ? 0x9292 : 0x9290);
        if (Array.IndexOf(image.PropertyIdList, subsecondId) >= 0) {
          string subsecond = System.Text.Encoding.ASCII.GetString(image.GetPropertyItem(subsecondId).Value).Trim('\0', ' ', '.');
          int digits = 0;
          while (digits < subsecond.Length && digits < 7 && subsecond[digits] >= '0' && subsecond[digits] <= '9') digits++;
          if (digits > 0) {
            string fraction = subsecond.Substring(0, digits).PadRight(7, '0');
            value = value.AddTicks(Int64.Parse(fraction, CultureInfo.InvariantCulture));
          }
        }
        return value;
      }
    } catch { }
    return null;
  }

  private static Bitmap Resize(Image image, int maxWidth) {
    double scale = Math.Min(1.0, maxWidth / (double)image.Width);
    int width = Math.Max(1, (int)Math.Round(image.Width * scale));
    int height = Math.Max(1, (int)Math.Round(image.Height * scale));
    Bitmap output = new Bitmap(width, height, PixelFormat.Format24bppRgb);
    using (Graphics g = Graphics.FromImage(output)) {
      g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
      g.DrawImage(image, 0, 0, width, height);
    }
    return output;
  }

  private static byte[] Gray(Bitmap bitmap, out int width, out int height) {
    width = bitmap.Width; height = bitmap.Height;
    Rectangle rect = new Rectangle(0, 0, width, height);
    BitmapData data = bitmap.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
    byte[] pixels = new byte[Math.Abs(data.Stride) * height];
    Marshal.Copy(data.Scan0, pixels, 0, pixels.Length);
    bitmap.UnlockBits(data);
    byte[] gray = new byte[width * height];
    for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) {
      int k = y * data.Stride + x * 3;
      gray[y * width + x] = (byte)((pixels[k] * 29 + pixels[k + 1] * 150 + pixels[k + 2] * 77) >> 8);
    }
    return gray;
  }

  private static double SharpnessScore(Bitmap bitmap) {
    int w, h; byte[] g = Gray(bitmap, out w, out h);
    double sum = 0, sum2 = 0; long count = 0;
    for (int y = 1; y < h - 1; y++) for (int x = 1; x < w - 1; x++) {
      int k = y * w + x;
      int lap = g[k - 1] + g[k + 1] + g[k - w] + g[k + w] - 4 * g[k];
      sum += lap; sum2 += lap * lap; count++;
    }
    if (count == 0) return 0;
    double mean = sum / count;
    return Math.Max(0, sum2 / count - mean * mean);
  }

  private static ulong PerceptualHash(Bitmap bitmap) {
    int w, h; byte[] g = Gray(bitmap, out w, out h);
    double[,] small = new double[32, 32];
    for (int y = 0; y < 32; y++) for (int x = 0; x < 32; x++) {
      int sx = Math.Min(w - 1, x * w / 32), sy = Math.Min(h - 1, y * h / 32);
      small[y, x] = g[sy * w + sx];
    }
    double[,] coeff = new double[8, 8];
    double[] cos = new double[8 * 32];
    for (int u = 0; u < 8; u++) for (int x = 0; x < 32; x++) cos[u * 32 + x] = Math.Cos((2 * x + 1) * u * Math.PI / 64.0);
    for (int v = 0; v < 8; v++) for (int u = 0; u < 8; u++) {
      double total = 0;
      for (int y = 0; y < 32; y++) for (int x = 0; x < 32; x++) total += small[y, x] * cos[u * 32 + x] * cos[v * 32 + y];
      coeff[v, u] = total;
    }
    double[] sorted = new double[63]; int p = 0;
    for (int v = 0; v < 8; v++) for (int u = 0; u < 8; u++) if (v != 0 || u != 0) sorted[p++] = coeff[v, u];
    Array.Sort(sorted); double median = sorted[31]; ulong hash = 0; int bit = 0;
    for (int v = 0; v < 8; v++) for (int u = 0; u < 8; u++) if (v != 0 || u != 0) {
      if (coeff[v, u] > median) hash |= 1UL << bit;
      bit++;
    }
    return hash;
  }
}

public sealed class CleanPhotoRow {
  public object Path { get; set; }
  public object Name { get; set; }
  public object Directory { get; set; }
  public object Extension { get; set; }
  public object Kind { get; set; }
  public object Length { get; set; }
  public object LastWriteTime { get; set; }
  public object PreviewPath { get; set; }
  public object Sharpness { get; set; }
  public object SharpnessText { get; set; }
  public object Width { get; set; }
  public object Height { get; set; }
  public object PerceptualHash { get; set; }
  public object DifferenceHash { get; set; }
  public object SceneDescriptor { get; set; }
  public object CaptureTime { get; set; }
  public object HasXmp { get; set; }
  public object IsProcessingProtected { get; set; }
  public object ProtectionMarkers { get; set; }
  public object EmbeddedProcessingMarker { get; set; }
  public object QuickHash { get; set; }
  public object CacheKey { get; set; }
  public object CacheMetadataPath { get; set; }
  public object CacheHit { get; set; }
  public object Status { get; set; }
  public object Reason { get; set; }
  public object DeleteCandidate { get; set; }
  public object GroupLabel { get; set; }
  public object FileHash { get; set; }
}

public sealed class CleanPhotoUnionFind {
  private readonly int[] parent;
  private readonly int[] sizes;
  public CleanPhotoUnionFind(int count) { parent = new int[count]; sizes = new int[count]; for (int i = 0; i < count; i++) { parent[i] = i; sizes[i] = 1; } }
  public int Find(int value) { int root = value; while (parent[root] != root) root = parent[root]; while (parent[value] != value) { int next = parent[value]; parent[value] = root; value = next; } return root; }
  public int Size(int value) { return sizes[Find(value)]; }
  public void Union(int a, int b) { int ra = Find(a), rb = Find(b); if (ra == rb) return; if (sizes[ra] < sizes[rb]) { int swap = ra; ra = rb; rb = swap; } parent[rb] = ra; sizes[ra] += sizes[rb]; }
}

'@

$wpfReferences = @('System.dll','System.Drawing.dll','System.Core.dll',[System.Xaml.XamlReader].Assembly.Location,[System.Windows.Media.ImageSource].Assembly.Location,[System.Windows.Freezable].Assembly.Location)
Add-Type -TypeDefinition $coreSource -ReferencedAssemblies $wpfReferences

if ($PreviewWorker) {
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [Console]::InputEncoding=$utf8; [Console]::OutputEncoding=$utf8
  while ($true) {
    $line = [Console]::In.ReadLine()
    if ($null -eq $line) { break }
    try {
      $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($line))
      $request = $json | ConvertFrom-Json -ErrorAction Stop
      $result = [CleanPhotoCore]::Analyze([string]$request.Path,[string]$request.PreviewPath,[bool]$request.Raw)
      $capture = if ($result.CaptureTime) { ([datetime]$result.CaptureTime).ToString('o',[Globalization.CultureInfo]::InvariantCulture) } else { '' }
      $sceneDescriptor = if ($result.SceneDescriptor) { [Convert]::ToBase64String([byte[]]$result.SceneDescriptor) } else { '' }
      $payload = [pscustomobject]@{
        PreviewPath=[string]$result.PreviewPath; Error=[string]$result.Error; Sharpness=[double]$result.Sharpness
        PerceptualHash=([UInt64]$result.PerceptualHash).ToString('X16'); DifferenceHash=([UInt64]$result.DifferenceHash).ToString('X16')
        SceneDescriptor=$sceneDescriptor; Width=[int]$result.Width; Height=[int]$result.Height
        CaptureTime=$capture; ProcessingMarker=[string]$result.ProcessingMarker
      }
    } catch {
      $payload = [pscustomobject]@{PreviewPath='';Error=$_.Exception.Message;Sharpness=0;PerceptualHash='0000000000000000';DifferenceHash='0000000000000000';SceneDescriptor='';Width=0;Height=0;CaptureTime='';ProcessingMarker=''}
    }
    [Console]::Out.WriteLine(($payload | ConvertTo-Json -Compress -Depth 3))
    [Console]::Out.Flush()
  }
  exit 0
}

$script:SleepBlockActive = $false
function Set-SleepBlock([bool]$enabled) {
  if ($script:SleepBlockActive -eq $enabled) { return }
  try {
    if (![CleanPhotoPower]::SetSystemRequired($enabled)) {
      $sleepBlockError = New-Object System.ComponentModel.Win32Exception -ArgumentList ([Runtime.InteropServices.Marshal]::GetLastWin32Error())
      Write-AppError 'sleep-block' $sleepBlockError | Out-Null
      return
    }
    $script:SleepBlockActive = $enabled
  } catch { Write-AppError 'sleep-block' $_ | Out-Null }
}

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Clean Photos" Height="760" Width="1220" MinHeight="620" MinWidth="980" WindowStartupLocation="CenterScreen" Background="#F4F6F8" FontFamily="Segoe UI">
  <Grid Margin="16">
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <StackPanel Grid.Row="0" Margin="0,0,0,12">
      <TextBlock Text="Очистка фотографий" FontSize="24" FontWeight="SemiBold" Foreground="#17212B"/>
      <TextBlock Text="Сначала анализ и отчёт. Файлы удаляются только после отдельного подтверждения." Foreground="#536273" Margin="0,4,0,0"/>
    </StackPanel>
    <GroupBox Grid.Row="1" Header="Папка и параметры" Padding="10" Margin="0,0,0,10">
      <Grid>
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="340"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <TextBox x:Name="FolderBox" Grid.Row="0" Grid.Column="0" Height="30" VerticalContentAlignment="Center" Margin="0,0,8,0" ToolTip="Введите путь и нажмите Enter, чтобы загрузить сохранённые превью"/>
        <StackPanel Grid.Row="0" Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,8,0">
          <TextBlock Text="Папки с данными:" VerticalAlignment="Center" Margin="0,0,7,0"/>
          <ComboBox x:Name="RecentFoldersCombo" Width="242" Height="30" VerticalContentAlignment="Center" DisplayMemberPath="Display" ToolTip="Недавние папки с превью или удалёнными файлами, доступными для восстановления"/>
        </StackPanel>
        <Button x:Name="BrowseButton" Grid.Row="0" Grid.Column="2" Content="Выбрать папку…" Padding="12,4"/>
        <StackPanel Grid.Row="1" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,8,0,0" VerticalAlignment="Center">
          <CheckBox x:Name="RecurseCheck" Content="Подпапки" IsChecked="True" Margin="0,0,16,0" ToolTip="Включить вложенные папки"/>
          <CheckBox x:Name="RawCheck" Content="RAW" IsChecked="True" Margin="0,0,12,0"/>
          <CheckBox x:Name="JpegCheck" Content="JPEG" Margin="0,0,12,0"/>
          <CheckBox x:Name="OtherCheck" Content="Другие изображения" Margin="0,0,16,0"/>
          <Button x:Name="AnalysisSettingsButton" Content="Параметры анализа…" Padding="10,4" ToolTip="Дубли, серии, смаз, строгость и дополнительные проверки"/>
        </StackPanel>
      </Grid>
    </GroupBox>
    <DockPanel Grid.Row="2" Margin="0,0,0,8">
      <StackPanel Orientation="Horizontal" DockPanel.Dock="Left">
        <Button x:Name="AnalyzeButton" Content="Начать анализ" Padding="14,7" Background="#146C94" Foreground="White" FontWeight="SemiBold" Margin="0,0,8,0"/>
        <Button x:Name="StopButton" Content="Остановить" Padding="14,7" IsEnabled="False" Margin="0,0,8,0"/>
      </StackPanel>
      <ProgressBar x:Name="Progress" Height="22" Width="210" IsIndeterminate="False" DockPanel.Dock="Right" Margin="8,0,0,0"/>
      <TextBlock x:Name="StatusText" Text="Выберите папку и параметры." VerticalAlignment="Center" Margin="12,0,0,0" Foreground="#536273"/>
    </DockPanel>
    <Grid Grid.Row="3">
      <Grid.ColumnDefinitions><ColumnDefinition Width="2.1*"/><ColumnDefinition Width="10"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions>
      <Grid Grid.Column="0">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,5">
          <TextBlock Text="Показать:" VerticalAlignment="Center" Margin="2,0,7,0"/>
          <ComboBox x:Name="ReportFilter" Width="175" SelectedIndex="0" SelectedValuePath="Tag" ToolTip="Фильтр по решению об удалении">
            <ComboBoxItem Content="Все фотографии" Tag="All"/>
            <ComboBoxItem Content="Отмеченные на удаление" Tag="Delete"/>
            <ComboBoxItem Content="Оставляемые" Tag="Keep"/>
          </ComboBox>
        </StackPanel>
      <DataGrid x:Name="ReportGrid" Grid.Row="1" AutoGenerateColumns="False" IsReadOnly="False" CanUserAddRows="False" SelectionMode="Single" SelectionUnit="FullRow" HeadersVisibility="Column" GridLinesVisibility="Horizontal" Background="White" RowHeight="66" EnableRowVirtualization="True" VirtualizingPanel.VirtualizationMode="Recycling" ScrollViewer.CanContentScroll="True" ScrollViewer.HorizontalScrollBarVisibility="Auto">
        <DataGrid.Columns>
          <DataGridTemplateColumn Header="Превью" Width="94" IsReadOnly="True">
            <DataGridTemplateColumn.CellTemplate><DataTemplate><Image Source="{Binding PreviewPath}" Width="82" Height="56" Stretch="Uniform"/></DataTemplate></DataGridTemplateColumn.CellTemplate>
          </DataGridTemplateColumn>
          <DataGridCheckBoxColumn Header="Удалить" Binding="{Binding DeleteCandidate, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Width="60"/>
          <DataGridTextColumn Header="Статус" Binding="{Binding Status}" Width="115" IsReadOnly="True"/>
          <DataGridTextColumn Header="Файл" Binding="{Binding Name}" Width="170" IsReadOnly="True"/>
          <DataGridTextColumn Header="Оценка резкости" Binding="{Binding SharpnessText}" Width="105" IsReadOnly="True"/>
          <DataGridTextColumn Header="Подробности" Binding="{Binding Reason}" Width="440" IsReadOnly="True"/>
        </DataGrid.Columns>
      </DataGrid>
      </Grid>
      <Border Grid.Column="2" Background="White" BorderBrush="#D8DEE5" BorderThickness="1" Padding="8">
        <Grid>
          <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <Border Background="#E9EDF1" ClipToBounds="True"><Image x:Name="PreviewImage" Stretch="Uniform"/></Border>
          <TextBox x:Name="DetailText" Grid.Row="1" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" BorderThickness="0" Padding="4" MinHeight="95"/>
        </Grid>
      </Border>
    </Grid>
    <DockPanel Grid.Row="4" Margin="0,10,0,0" LastChildFill="False">
      <StackPanel Orientation="Horizontal" DockPanel.Dock="Left">
        <Button x:Name="ClearMarksButton" Content="Снять все отметки" Padding="12,6" IsEnabled="False" Margin="0,0,8,0"/>
        <Button x:Name="ClearCacheButton" Content="Очистить кэш…" Padding="12,6"/>
        <Button x:Name="RestoreButton" Content="Восстановить…" Padding="9,6" Margin="8,0,0,0" IsEnabled="False" ToolTip="Восстановить удалённые файлы выбранной папки из Корзины Windows"/>
      </StackPanel>
      <TextBlock x:Name="CountText" Text="Отчёт ещё не сформирован." VerticalAlignment="Center" Margin="14,0,0,0" Foreground="#536273"/>
      <Button x:Name="DeleteButton" DockPanel.Dock="Right" Content="Удалить отмеченные…" Padding="16,7" Background="#A33A3A" Foreground="White" FontWeight="SemiBold" IsEnabled="False"/>
    </DockPanel>
  </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)
$names = 'FolderBox RecentFoldersCombo RestoreButton BrowseButton RecurseCheck RawCheck JpegCheck OtherCheck AnalysisSettingsButton ReportFilter AnalyzeButton StopButton Progress StatusText ReportGrid PreviewImage DetailText ClearMarksButton ClearCacheButton CountText DeleteButton'.Split(' ')
foreach ($name in $names) { Set-Variable -Scope Script -Name $name -Value $script:Window.FindName($name) }
$script:CacheRoot = Join-Path $env:LOCALAPPDATA 'CleanPhotos\PreviewCache'
$script:CacheIndexPath = Join-Path $env:LOCALAPPDATA 'CleanPhotos\CacheIndex.json'
$script:RecentFolders = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
$script:RecentFoldersCombo.ItemsSource = $script:RecentFolders
$script:RecoveryFolder = ''
$script:CurrentRecycleRecords = @()
$script:AnalysisPreferences = [pscustomobject]@{Exact=$true;Series=$true;Blur=$true;FaceEyes=$false;BirdEyes=$false;Strictness='Обычно'}
$script:ReportView = $null
$script:ProcessingMarkerIndex = @{}
$script:State = $null
$script:AnalysisTimeoutSeconds = 20
$script:AnalysisWorkerRecycleAfter = 1000
$script:MarkerScanRequired = 'Метаданные обработки не проверены; требуется анализ'
$script:Timer = New-Object Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(20)
$script:VisionTimer = New-Object Windows.Threading.DispatcherTimer
$script:VisionTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:CacheScanTimer = New-Object Windows.Threading.DispatcherTimer
$script:CacheScanTimer.Interval = [TimeSpan]::FromMilliseconds(15)
$script:DeleteTimer = New-Object Windows.Threading.DispatcherTimer
$script:DeleteTimer.Interval = [TimeSpan]::FromMilliseconds(25)
$script:DeletionState = $null

function Set-Status([string]$text) { $script:StatusText.Text = $text }

function Set-VerdictProgress([double]$value,[string]$status) {
  $script:Progress.IsIndeterminate=$false
  $script:Progress.Minimum=0; $script:Progress.Maximum=100
  $script:Progress.Value=[Math]::Max(0,[Math]::Min(100,$value))
  Set-Status $status
  $now=[datetime]::UtcNow
  if (!$script:LastVerdictProgressPaint -or ($now-$script:LastVerdictProgressPaint).TotalMilliseconds -ge 200) {
    $script:LastVerdictProgressPaint=$now
    try {
      $frame=New-Object Windows.Threading.DispatcherFrame
      [void]$script:Window.Dispatcher.BeginInvoke([Action]{ $frame.Continue=$false },[Windows.Threading.DispatcherPriority]::Background)
      [Windows.Threading.Dispatcher]::PushFrame($frame)
    } catch {}
  }
}

function New-ReportRow([hashtable]$values) {
  $row = New-Object CleanPhotoRow
  foreach ($key in $values.Keys) { $row.$key = $values[$key] }
  return $row
}

function Stop-PreviewWorker {
  $worker = if ($script:State) { $script:State.WorkerProcess } else { $null }
  if (!$worker) { return }
  try { if (!$worker.HasExited) { $worker.Kill(); [void]$worker.WaitForExit(1000) } } catch {}
  try { $worker.Dispose() } catch {}
  if ($script:State) { $script:State.WorkerProcess=$null; $script:State.WorkerProcessed=0 }
}

function Start-PreviewWorker {
  if ($script:State.WorkerProcess) {
    if (!$script:State.WorkerProcess.HasExited) { return }
    try { $script:State.WorkerProcess.Dispose() } catch {}
    $script:State.WorkerProcess=$null
  }
  $workerPath=Join-Path $PSHOME 'powershell.exe'
  $psi=New-Object Diagnostics.ProcessStartInfo
  $psi.FileName=$workerPath
  $psi.Arguments='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -PreviewWorker'
  $psi.UseShellExecute=$false; $psi.CreateNoWindow=$true
  $psi.RedirectStandardInput=$true; $psi.RedirectStandardOutput=$true
  $psi.StandardOutputEncoding=New-Object System.Text.UTF8Encoding($false)
  $worker=New-Object Diagnostics.Process
  $worker.StartInfo=$psi
  if (!$worker.Start()) { throw 'Не удалось запустить изолированный анализатор превью' }
  $script:State.WorkerProcess=$worker
  $script:State.WorkerProcessed=0
}

function Find-VisualChildOfType($node,[type]$targetType) {
  if (!$node -or !($node -is [System.Windows.DependencyObject])) { return $null }
  if ($targetType.IsInstanceOfType($node)) { return $node }
  for ($i=0; $i -lt [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($node); $i++) {
    $found=Find-VisualChildOfType ([System.Windows.Media.VisualTreeHelper]::GetChild($node,$i)) $targetType
    if ($found) { return $found }
  }
  return $null
}

function Write-AppError([string]$stage, $errorRecord) {
  if ($errorRecord -is [System.Exception]) { $message = $errorRecord.Message; $stack = $errorRecord.StackTrace }
  else { $message = $errorRecord.Exception.Message; $stack = $errorRecord.ScriptStackTrace }
  try {
    $logRoot = Join-Path $env:LOCALAPPDATA 'CleanPhotos\Logs'
    New-Item -ItemType Directory -Force -Path $logRoot | Out-Null
    Add-Content -LiteralPath (Join-Path $logRoot 'CleanPhotos.log') -Value ("{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}`r`n{3}" -f (Get-Date),$stage,$message,$stack) -Encoding UTF8
  } catch {}
  return $message
}

function Update-ReportSummary {
  if (!$script:State -or !$script:State.Rows) { return }
  $rows = @($script:State.Rows)
  $marked = @($rows | Where-Object DeleteCandidate).Count
  $protected = @($rows | Where-Object IsProcessingProtected).Count
  $script:CountText.Text = "Файлов: $($rows.Count) · отмечено: $marked · защищено: $protected"
  $optionsMatch=$false
  try { $optionsMatch=(Test-SameScanOptions $script:State.Options (Get-CurrentScanOptions)) } catch {}
  $script:DeleteButton.IsEnabled = ($marked -gt 0 -and $script:State.Complete -and $optionsMatch)
  if ($script:State.Complete -and !$optionsMatch) { Set-Status 'Параметры изменились. Запустите анализ заново.' }
}

function Get-CurrentScanOptions {
  $kinds = @(); if ($script:RawCheck.IsChecked) { $kinds += 'RAW' }; if ($script:JpegCheck.IsChecked) { $kinds += 'JPEG' }; if ($script:OtherCheck.IsChecked) { $kinds += 'OTHER' }
  return [pscustomobject]@{
    Root=[IO.Path]::GetFullPath($script:FolderBox.Text.Trim())
    Recursive=[bool]$script:RecurseCheck.IsChecked
    Kinds=($kinds -join ',')
    Exact=[bool]$script:AnalysisPreferences.Exact
    Series=[bool]$script:AnalysisPreferences.Series
    Blur=[bool]$script:AnalysisPreferences.Blur
    FaceEyes=[bool]$script:AnalysisPreferences.FaceEyes
    BirdEyes=[bool]$script:AnalysisPreferences.BirdEyes
    Strictness=[string]$script:AnalysisPreferences.Strictness
  }
}

function Set-ScanOptions($options) {
  if (!$options) { return }
  $script:RecurseCheck.IsChecked = [bool]$options.Recursive
  $script:RawCheck.IsChecked = ([string]$options.Kinds -split ',') -contains 'RAW'
  $script:JpegCheck.IsChecked = ([string]$options.Kinds -split ',') -contains 'JPEG'
  $script:OtherCheck.IsChecked = ([string]$options.Kinds -split ',') -contains 'OTHER'
  $script:AnalysisPreferences.Exact = [bool]$options.Exact
  $script:AnalysisPreferences.Series = [bool]$options.Series
  $script:AnalysisPreferences.Blur = [bool]$options.Blur
  $script:AnalysisPreferences.FaceEyes = [bool]$options.FaceEyes
  $script:AnalysisPreferences.BirdEyes = [bool]$options.BirdEyes
  $script:AnalysisPreferences.Strictness = [string]$options.Strictness
}

function Show-AnalysisOptionsDialog {
  $dialogXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Параметры анализа" SizeToContent="WidthAndHeight" Width="450" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <StackPanel Margin="18" Width="410">
    <GroupBox Header="Что искать" Padding="10" Margin="0,0,0,10">
      <StackPanel>
        <CheckBox x:Name="ExactOption" Content="Точные дубли файлов" Margin="0,3"/>
        <CheckBox x:Name="SeriesOption" Content="Похожие кадры серий" Margin="0,3"/>
        <CheckBox x:Name="BlurOption" Content="Подозрительно нерезкие кадры" Margin="0,3"/>
      </StackPanel>
    </GroupBox>
    <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
      <TextBlock Text="Строгость:" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <ComboBox x:Name="StrictOption" Width="170" SelectedValuePath="Tag">
        <ComboBoxItem Content="Осторожно" Tag="Осторожно"/>
        <ComboBoxItem Content="Обычно" Tag="Обычно"/>
        <ComboBoxItem Content="Строго" Tag="Строго"/>
      </ComboBox>
    </StackPanel>
    <TextBlock Text="Строгий режим отмечает больше похожих кадров. Осторожный — меньше." Foreground="#536273" TextWrapping="Wrap" Margin="0,0,0,10"/>
    <Expander Header="Проверка глаз моделями (необязательно)" Margin="0,0,0,12">
      <StackPanel Margin="8,5,0,0">
        <TextBlock Text="Дополнительная локальная проверка; может потребовать загрузки модели." Foreground="#536273" TextWrapping="Wrap" Margin="0,0,0,5"/>
        <CheckBox x:Name="FaceEyesOption" Content="Портреты людей" Margin="0,3"/>
        <CheckBox x:Name="BirdEyesOption" Content="Птицы" Margin="0,3"/>
      </StackPanel>
    </Expander>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
      <Button x:Name="CancelOptions" Content="Отмена" IsCancel="True" MinWidth="85" Padding="10,5" Margin="0,0,8,0"/>
      <Button x:Name="ApplyOptions" Content="Готово" IsDefault="True" MinWidth="85" Padding="10,5"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
  $reader = New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml)
  $dialog = [Windows.Markup.XamlReader]::Load($reader)
  $dialog.Owner = $script:Window
  $exact = $dialog.FindName('ExactOption'); $series = $dialog.FindName('SeriesOption'); $blur = $dialog.FindName('BlurOption')
  $strict = $dialog.FindName('StrictOption'); $face = $dialog.FindName('FaceEyesOption'); $bird = $dialog.FindName('BirdEyesOption')
  $exact.IsChecked = $script:AnalysisPreferences.Exact; $series.IsChecked = $script:AnalysisPreferences.Series; $blur.IsChecked = $script:AnalysisPreferences.Blur
  $face.IsChecked = $script:AnalysisPreferences.FaceEyes; $bird.IsChecked = $script:AnalysisPreferences.BirdEyes
  foreach ($item in $strict.Items) { if ([string]$item.Tag -eq [string]$script:AnalysisPreferences.Strictness) { $strict.SelectedItem = $item; break } }
  $dialog.FindName('ApplyOptions').Add_Click({ param($sender,$eventArgs); $ownerWindow=[Windows.Window]::GetWindow($sender); $ownerWindow.DialogResult=$true; $ownerWindow.Close() })
  if ($dialog.ShowDialog() -ne $true) { return }
  $script:AnalysisPreferences.Exact = [bool]$exact.IsChecked; $script:AnalysisPreferences.Series = [bool]$series.IsChecked; $script:AnalysisPreferences.Blur = [bool]$blur.IsChecked
  $script:AnalysisPreferences.FaceEyes = [bool]$face.IsChecked; $script:AnalysisPreferences.BirdEyes = [bool]$bird.IsChecked
  $script:AnalysisPreferences.Strictness = [string]$strict.SelectedValue
  Set-Status 'Параметры анализа обновлены. Запустите анализ для применения.'
}

function Set-ReportRows($rows) {
  $script:ReportFilter.SelectedIndex=0
  $view=[System.Windows.Data.CollectionViewSource]::GetDefaultView($rows)
  $view.Filter=[System.Predicate[object]]{
    param($item)
    switch ([string]$script:ReportFilter.SelectedValue) {
      'Delete' { return [bool]$item.DeleteCandidate }
      'Keep' { return ![bool]$item.DeleteCandidate }
      default { return $true }
    }
  }
  $script:ReportView=$view
  $script:ReportGrid.ItemsSource=$view
}

function Refresh-ReportRows {
  if ($script:ReportView) { $script:ReportView.Refresh() }
}

function Set-ScanControlsEnabled([bool]$enabled) {
  foreach ($control in @($script:RecurseCheck,$script:RawCheck,$script:JpegCheck,$script:OtherCheck,$script:AnalysisSettingsButton)) { $control.IsEnabled=$enabled }
}

function Update-CacheScanSummary($scan,[bool]$completed=$false) {
  if (!$scan) { return }
  $marked=[int]$scan.DeleteMarked
  $protected=[int]$scan.Protected
  if ($completed) {
    $script:CountText.Text="Файлы: $($scan.Rows.Count)/$($scan.Files.Count) · удалить: $marked · защищено: $protected · кэш: $($scan.CacheHits) · вердикты: $($scan.VerdictMatches)"
  } else {
    $script:CountText.Text="Проверка: $($scan.Index)/$($scan.Files.Count) · список: $($scan.Rows.Count) · удалить: $marked · защищено: $protected · кэш: $($scan.CacheHits) · вердикты: $($scan.VerdictMatches)"
  }
}

function Show-DeleteDialog($marked,[long]$totalBytes,[bool]$allowEmptyFolders) {
  $dialogXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Подтверждение удаления" Width="480" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <StackPanel Margin="20" Width="440">
    <TextBlock Text="Удалить отмеченные фотографии?" FontSize="19" FontWeight="SemiBold" Foreground="#17212B" Margin="0,0,0,7"/>
    <TextBlock x:Name="DeleteSummary" Foreground="#536273" Margin="0,0,0,14"/>
    <TextBlock Text="При выборе Корзины Windows учитывайте её отдельный лимит на каждом диске. При заполнении Windows может окончательно удалить из неё старые файлы. Большой пакет не гарантирует, что все файлы останутся доступными для восстановления." TextWrapping="Wrap" Foreground="#8A4B08" Margin="0,0,0,14"/>
    <GroupBox Header="Способ удаления" Padding="10" Margin="0,0,0,10">
      <StackPanel>
        <RadioButton x:Name="RecycleOption" Content="Переместить в Корзину Windows" IsChecked="True" Margin="0,3"/>
        <RadioButton x:Name="PermanentOption" Content="Удалить без возможности восстановления" Margin="0,3"/>
      </StackPanel>
    </GroupBox>
    <CheckBox x:Name="EmptyFoldersOption" Content="После удаления убрать пустые подпапки" Margin="0,0,0,14"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
      <Button Content="Отмена" IsCancel="True" IsDefault="True" MinWidth="90" Padding="12,6" Margin="0,0,8,0"/>
      <Button x:Name="ConfirmDelete" Content="Удалить отмеченные" MinWidth="150" Padding="12,6" Background="#A33A3A" Foreground="White"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
  $reader=New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml); $dialog=[Windows.Markup.XamlReader]::Load($reader); $dialog.Owner=$script:Window
  $summary=$dialog.FindName('DeleteSummary'); $recycle=$dialog.FindName('RecycleOption'); $permanent=$dialog.FindName('PermanentOption'); $empty=$dialog.FindName('EmptyFoldersOption')
  $summary.Text=('Файлов: {0} · размер: {1:N2} ГБ. Файлы с маркерами обработки защищены.' -f $marked.Count,($totalBytes/1GB))
  $empty.IsEnabled=$allowEmptyFolders
  $dialog.FindName('ConfirmDelete').Add_Click({ param($sender,$eventArgs); $ownerWindow=[Windows.Window]::GetWindow($sender); $ownerWindow.DialogResult=$true; $ownerWindow.Close() })
  if ($dialog.ShowDialog() -ne $true) { return $null }
  return @{Permanent=[bool]$permanent.IsChecked;RemoveEmpty=[bool]$empty.IsChecked}
}

function Show-DeleteResultDialog([int]$deleted,[int]$skipped,[long]$freedBytes) {
  $dialogXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Результат удаления" Width="390" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <StackPanel Margin="20" Width="350">
    <TextBlock Text="Удаление завершено" FontSize="19" FontWeight="SemiBold" Foreground="#17212B" Margin="0,0,0,12"/>
    <TextBlock x:Name="ResultSummary" TextWrapping="Wrap" Foreground="#263442" Margin="0,0,0,16"/>
    <Button Content="Готово" IsDefault="True" IsCancel="True" MinWidth="90" Padding="12,6" HorizontalAlignment="Right"/>
  </StackPanel>
</Window>
'@
  $reader=New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml); $dialog=[Windows.Markup.XamlReader]::Load($reader); $dialog.Owner=$script:Window
  $dialog.FindName('ResultSummary').Text=("Удалено: {0}`nПропущено или ошибка: {1}`nОсвобождено: {2:N1} МБ" -f $deleted,$skipped,($freedBytes/1MB))
  $dialog.ShowDialog() | Out-Null
}

function Show-AppNotice([string]$title,[string]$message) {
  $dialogXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Clean Photos" Width="430" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <StackPanel Margin="20" Width="390">
    <TextBlock x:Name="NoticeTitle" FontSize="18" FontWeight="SemiBold" Foreground="#17212B" Margin="0,0,0,10"/>
    <TextBlock x:Name="NoticeMessage" TextWrapping="Wrap" Foreground="#263442" Margin="0,0,0,16"/>
    <Button Content="Понятно" IsDefault="True" IsCancel="True" MinWidth="90" Padding="12,6" HorizontalAlignment="Right"/>
  </StackPanel>
</Window>
'@
  $reader=New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml); $dialog=[Windows.Markup.XamlReader]::Load($reader); $dialog.Owner=$script:Window
  $dialog.Title=$title; $dialog.FindName('NoticeTitle').Text=$title; $dialog.FindName('NoticeMessage').Text=$message
  $dialog.ShowDialog() | Out-Null
}

function Test-SameScanOptions($left,$right) {
  if (!$left -or !$right) { return $false }
  try {
    if (![string]::Equals([IO.Path]::GetFullPath([string]$left.Root),[IO.Path]::GetFullPath([string]$right.Root),[StringComparison]::OrdinalIgnoreCase)) { return $false }
  } catch { return $false }
  foreach ($name in @('Recursive','Kinds','Exact','Series','Blur','FaceEyes','BirdEyes','Strictness')) {
    if ([string]$left.$name -ne [string]$right.$name) { return $false }
  }
  return $true
}

function Test-CachedReportReady($metadata,$savedOptions,$currentOptions,[int]$fileCount,[int]$matchedCount) {
  if (!$metadata -or !$savedOptions -or !$metadata.Complete -or $fileCount -le 0 -or $matchedCount -ne $fileCount) { return $false }
  return (Test-SameScanOptions $savedOptions $currentOptions)
}

function Test-LegacyVerdictCompletion($rows) {
  if (!$rows -or @($rows).Count -eq 0) { return $false }
  $unfinished = @('Сканирован','Проверить','AI недоступен','AI не завершён','Ошибка чтения','В кэше')
  foreach ($row in @($rows)) {
    if ([string]::IsNullOrWhiteSpace([string]$row.Status) -or $unfinished -contains [string]$row.Status) { return $false }
  }
  return $true
}

function Get-ExtensionKind([string]$extension) {
  $ext = $extension.ToLowerInvariant()
  $raw = @('.nef','.nrw','.cr2','.cr3','.arw','.dng','.raf','.orf','.rw2','.pef','.srw','.3fr','.iiq','.kdc','.dcr','.erf','.mef','.mos','.mrw','.rwl','.x3f','.fff','.cap','.eip')
  $jpeg = @('.jpg','.jpeg','.jpe','.jfif')
  $other = @('.bmp','.gif','.png','.tif','.tiff','.webp','.heic','.heif','.avif')
  if ($raw -contains $ext) { return 'RAW' }
  if ($jpeg -contains $ext) { return 'JPEG' }
  if ($other -contains $ext) { return 'OTHER' }
  return $null
}

function Get-CachePaths([string]$key) {
  $folder = Join-Path $script:CacheRoot $key.Substring(0,2)
  return [pscustomobject]@{
    Preview=(Join-Path $folder ($key + '.jpg'))
    Metadata=(Join-Path $folder ($key + '.json'))
  }
}

function Get-CacheKey([string]$path, $fileInfo, [string]$quickHash) {
  $identity = ([IO.Path]::GetFullPath($path).ToUpperInvariant() + '|' + $fileInfo.Length + '|' + $fileInfo.LastWriteTimeUtc.Ticks + '|' + $quickHash + '|analysis-v2')
  return [CleanPhotoCore]::HashText($identity)
}

function Get-LastFolderVerdictPath([string]$root) {
  $identity = [IO.Path]::GetFullPath($root).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar).ToUpperInvariant()
  $folder = Join-Path $env:LOCALAPPDATA 'CleanPhotos\FolderReports'
  return (Join-Path $folder (([CleanPhotoCore]::HashText($identity)) + '.json'))
}

function Read-LastFolderVerdicts([string]$root) {
  $map = @{}
  try {
    $path = Get-LastFolderVerdictPath $root
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return [pscustomobject]@{Metadata=$null;Rows=$map} }
    $report = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if (![string]::Equals([IO.Path]::GetFullPath([string]$report.Root),[IO.Path]::GetFullPath($root),[StringComparison]::OrdinalIgnoreCase)) { return [pscustomobject]@{Metadata=$null;Rows=$map} }
    if ($report.SchemaVersion -eq 1) { $metadata=$report }
    elseif ($null -eq $report.SchemaVersion) {
      $legacyComplete=Test-LegacyVerdictCompletion @($report.Rows)
      $metadata=[pscustomobject]@{SchemaVersion=0;Legacy=$true;Root=$report.Root;Complete=$legacyComplete;Options=$null;Rows=$report.Rows}
    }
    else { return [pscustomobject]@{Metadata=$null;Rows=$map} }
    foreach ($item in @($report.Rows)) {
      if ($item.Path) { $map[[string]$item.Path] = $item }
    }
    return [pscustomobject]@{Metadata=$metadata;Rows=$map}
  } catch {}
  return [pscustomobject]@{Metadata=$null;Rows=$map}
}

function Save-LastFolderVerdicts($state) {
  try {
    if (!$state -or !$state.Root -or !$state.Rows) { return }
    $path = Get-LastFolderVerdictPath $state.Root
    New-Item -ItemType Directory -Force -Path ([IO.Path]::GetDirectoryName($path)) | Out-Null
    $rows = @($state.Rows | ForEach-Object {
      [pscustomobject]@{
        Path=$_.Path; CacheKey=$_.CacheKey; QuickHash=$_.QuickHash; Length=$_.Length
        Status=$_.Status; DeleteCandidate=[bool]$_.DeleteCandidate; Reason=$_.Reason; GroupLabel=$_.GroupLabel
        Sharpness=$_.Sharpness; SharpnessText=$_.SharpnessText; Width=$_.Width; Height=$_.Height
        CaptureTime=if ($_.CaptureTime) { ([datetime]$_.CaptureTime).ToString('o',[Globalization.CultureInfo]::InvariantCulture) } else { '' }
        HasXmp=[bool]$_.HasXmp; IsProcessingProtected=[bool]$_.IsProcessingProtected; ProtectionMarkers=@($_.ProtectionMarkers); EmbeddedProcessingMarker=[string]$_.EmbeddedProcessingMarker
        PreviewPath=$_.PreviewPath; Kind=$_.Kind; Extension=$_.Extension
      }
    })
    [pscustomobject]@{
      SchemaVersion=1; Root=[IO.Path]::GetFullPath($state.Root); SavedAt=(Get-Date).ToString('o')
      Complete=[bool]$state.Complete; Options=$state.Options; Rows=$rows
    } |
      ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding UTF8
  } catch { Write-AppError 'save-folder-verdicts' $_ | Out-Null }
}

function Read-CachedAnalysis([string]$key,[string]$sourcePath='') {
  $paths = Get-CachePaths $key
  if (!(Test-Path -LiteralPath $paths.Preview -PathType Leaf) -or !(Test-Path -LiteralPath $paths.Metadata -PathType Leaf)) { return $null }
  try {
    $metadata = Get-Content -LiteralPath $paths.Metadata -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($metadata.CacheKey -ne $key -or $null -eq $metadata.PerceptualHash) { return $null }
    $capture = $null
    if ($metadata.CaptureTime) { $capture = [datetime]::Parse($metadata.CaptureTime,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind) }
    $processingMarker = ''
    if ($metadata.PSObject.Properties.Name -contains 'ProcessingMarker') { $processingMarker = [string]$metadata.ProcessingMarker }
    elseif ($sourcePath) { $processingMarker=$script:MarkerScanRequired }
    $metrics=$null
    if (!$metadata.DifferenceHash -or !$metadata.SceneDescriptor) {
      $metrics=[CleanPhotoCore]::AnalyzePreviewMetrics($paths.Preview)
      if ($metrics) {
        $metadata | Add-Member -NotePropertyName DifferenceHash -NotePropertyValue ([UInt64]$metrics.DifferenceHash).ToString('X16') -Force
        $metadata | Add-Member -NotePropertyName SceneDescriptor -NotePropertyValue ([Convert]::ToBase64String([byte[]]$metrics.SceneDescriptor)) -Force
        try { $metadata | ConvertTo-Json -Compress | Set-Content -LiteralPath $paths.Metadata -Encoding UTF8 } catch {}
      }
    }
    return [pscustomobject]@{
      PreviewPath=$paths.Preview; Error=''; Sharpness=[double]$metadata.Sharpness
      PerceptualHash=[UInt64]::Parse($metadata.PerceptualHash,[Globalization.NumberStyles]::HexNumber)
      DifferenceHash=if ($metadata.DifferenceHash) { [UInt64]::Parse([string]$metadata.DifferenceHash,[Globalization.NumberStyles]::HexNumber) } else { $metrics.DifferenceHash }
      SceneDescriptor=if ($metadata.SceneDescriptor) { [Convert]::FromBase64String([string]$metadata.SceneDescriptor) } else { $metrics.SceneDescriptor }
      Width=[int]$metadata.Width; Height=[int]$metadata.Height; CaptureTime=$capture; CacheKey=$key; CacheMetadataPath=$paths.Metadata
      CacheHit=$true; ProcessingMarker=$processingMarker
    }
  } catch { return $null }
}

function Get-FolderDisplay([string]$path,[int]$cacheCount,[int]$totalCount,[int]$recycleCount) {
  $labels = @()
  if ($cacheCount -gt 0) { $labels += "✓ кэш $cacheCount/$totalCount" }
  if ($recycleCount -gt 0) { $labels += "♻ восстановление: $recycleCount" }
  if (!$labels.Count) { return $path }
  return (($labels -join ' · ') + ' · ' + $path)
}

function Test-PathWithinFolder([string]$candidate,[string]$folder) {
  try {
    $candidatePath = [IO.Path]::GetFullPath($candidate)
    $folderPath = [IO.Path]::GetFullPath($folder)
    $separators = [char[]]@([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
    $candidatePath = $candidatePath.TrimEnd($separators)
    $folderPath = $folderPath.TrimEnd($separators)
    if ([string]::Equals($candidatePath,$folderPath,[StringComparison]::OrdinalIgnoreCase)) { return $true }
    $prefix = $folderPath
    if (!$prefix.EndsWith([IO.Path]::DirectorySeparatorChar) -and !$prefix.EndsWith([IO.Path]::AltDirectorySeparatorChar)) { $prefix += [IO.Path]::DirectorySeparatorChar }
    return $candidatePath.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)
  } catch { return $false }
}

function Get-RecycleBinRecords {
  $records = New-Object 'System.Collections.Generic.List[object]'
  try {
    $shell = New-Object -ComObject Shell.Application
    $bin = $shell.Namespace(10)
    if (!$bin) { return @() }
    $items = $bin.Items()
    for ($i=0; $i -lt $items.Count; $i++) {
      try {
        $item = $items.Item($i)
        $deletedFrom = [string]$item.ExtendedProperty('System.Recycle.DeletedFrom')
        $name = [string]$item.Name
        if ([string]::IsNullOrWhiteSpace($deletedFrom) -or [string]::IsNullOrWhiteSpace($name)) { continue }
        $originalPath = [IO.Path]::GetFullPath((Join-Path $deletedFrom $name))
        $records.Add([pscustomobject]@{OriginalPath=$originalPath;ParentPath=[IO.Path]::GetDirectoryName($originalPath);Item=$item})
      } catch { }
    }
  } catch { Write-AppError 'scan-recycle-bin' $_ | Out-Null }
  return $records.ToArray()
}

function Update-RecoveryButton {
  $count = 0
  if ($script:RecoveryFolder) {
    foreach ($record in $script:CurrentRecycleRecords) { if (Test-PathWithinFolder $record.OriginalPath $script:RecoveryFolder) { $count++ } }
  }
  $script:RestoreButton.IsEnabled = $count -gt 0
  $script:RestoreButton.Content = if ($count -gt 0) { "Восстановить ($count)…" } else { 'Восстановить…' }
  $script:RestoreButton.ToolTip = if ($count -gt 0) { "В Корзине Windows найдено элементов: $count. Нажмите для восстановления." } else { 'Для выбранной папки удалённые элементы в Корзине Windows не найдены.' }
}

function Set-RecoveryFolderEntry([string]$path,[int]$recycleCount) {
  if ([string]::IsNullOrWhiteSpace($path)) { return }
  try { $path=[IO.Path]::GetFullPath($path) } catch { return }
  $found = $null
  for ($i=$script:RecentFolders.Count-1; $i -ge 0; $i--) {
    if ([string]::Equals($script:RecentFolders[$i].Path,$path,[StringComparison]::OrdinalIgnoreCase)) { $found=$script:RecentFolders[$i]; break }
  }
  if ($found) {
    $found.RecycleCount=$recycleCount
    $found.Display=Get-FolderDisplay $found.Path ([int]$found.CacheCount) ([int]$found.TotalCount) $recycleCount
  } elseif ($recycleCount -gt 0) {
    $script:RecentFolders.Insert(0,[pscustomobject]@{Path=$path;CacheCount=0;TotalCount=0;LastCached='';RecycleCount=$recycleCount;Display=(Get-FolderDisplay $path 0 0 $recycleCount)})
  }
}

function Refresh-RecycleBinFolders([string]$selectedRoot) {
  $script:CurrentRecycleRecords = @(Get-RecycleBinRecords)
  for ($i=$script:RecentFolders.Count-1; $i -ge 0; $i--) {
    $folder = $script:RecentFolders[$i]
    $count = @($script:CurrentRecycleRecords | Where-Object { Test-PathWithinFolder $_.OriginalPath $folder.Path }).Count
    $folder.RecycleCount=$count
    $folder.Display=Get-FolderDisplay $folder.Path ([int]$folder.CacheCount) ([int]$folder.TotalCount) $count
    if ($count -eq 0 -and [int]$folder.CacheCount -le 0) { $script:RecentFolders.RemoveAt($i) }
  }
  if ($selectedRoot) {
    $selectedCount = @($script:CurrentRecycleRecords | Where-Object { Test-PathWithinFolder $_.OriginalPath $selectedRoot }).Count
    if ($selectedCount -gt 0) { Set-RecoveryFolderEntry $selectedRoot $selectedCount }
    $parents = @($script:CurrentRecycleRecords | Where-Object { Test-PathWithinFolder $_.OriginalPath $selectedRoot } | ForEach-Object { $_.ParentPath } | Where-Object { $_ } | Sort-Object -Unique)
    foreach ($parent in $parents) {
      $count = @($script:CurrentRecycleRecords | Where-Object { Test-PathWithinFolder $_.OriginalPath $parent }).Count
      Set-RecoveryFolderEntry $parent $count
    }
  }
  while ($script:RecentFolders.Count -gt 20) { $script:RecentFolders.RemoveAt($script:RecentFolders.Count-1) }
  Save-CacheIndex
  Update-RecoveryButton
}

function Save-CacheIndex {
  try {
    $folder = Split-Path -Parent $script:CacheIndexPath
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    @{CachedFolders=@($script:RecentFolders | Where-Object { [int]$_.CacheCount -gt 0 -or [int]$_.RecycleCount -gt 0 } | ForEach-Object { [pscustomobject]@{Path=$_.Path;CacheCount=$_.CacheCount;TotalCount=$_.TotalCount;LastCached=$_.LastCached;RecycleCount=$_.RecycleCount} })} |
      ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:CacheIndexPath -Encoding UTF8
  } catch { Write-AppError 'save-cache-index' $_ | Out-Null }
}

function Set-CachedFolderInfo([string]$path,[int]$cacheCount,[int]$totalCount) {
  if ([string]::IsNullOrWhiteSpace($path)) { return }
  try { $path=[IO.Path]::GetFullPath($path) } catch { return }
  $recycleCount=0; $lastCached=''
  for ($i=$script:RecentFolders.Count-1; $i -ge 0; $i--) {
    if ([string]::Equals($script:RecentFolders[$i].Path,$path,[StringComparison]::OrdinalIgnoreCase)) { $recycleCount=[int]$script:RecentFolders[$i].RecycleCount; $lastCached=[string]$script:RecentFolders[$i].LastCached; $script:RecentFolders.RemoveAt($i) }
  }
  if ($cacheCount -gt 0) { $lastCached=(Get-Date).ToString('o',[Globalization.CultureInfo]::InvariantCulture) }
  if ($cacheCount -le 0 -and $recycleCount -le 0) { Save-CacheIndex; return }
  $script:RecentFolders.Insert(0,[pscustomobject]@{Path=$path;CacheCount=$cacheCount;TotalCount=$totalCount;LastCached=$lastCached;RecycleCount=$recycleCount;Display=(Get-FolderDisplay $path $cacheCount $totalCount $recycleCount)})
  while ($script:RecentFolders.Count -gt 20) { $script:RecentFolders.RemoveAt($script:RecentFolders.Count-1) }
  Save-CacheIndex
}

function Register-CachedPreviewProgress($state) {
  if (!$state) { return }
  $state.CachedPreviewCount++
  if ($state.CachedPreviewCount -eq 1 -or $state.CachedPreviewCount % 25 -eq 0) {
    Set-CachedFolderInfo $state.Root $state.CachedPreviewCount $state.Files.Count
  }
}

function Load-CachedFolders {
  if (!(Test-Path -LiteralPath $script:CacheIndexPath -PathType Leaf)) { return }
  try {
    $index = Get-Content -LiteralPath $script:CacheIndexPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($item in @($index.CachedFolders)) {
      if ([string]::IsNullOrWhiteSpace([string]$item.Path)) { continue }
      $cacheCount=[int]$item.CacheCount; $totalCount=[int]$item.TotalCount; $recycleCount=[int]$item.RecycleCount
      if ($cacheCount -le 0 -and $recycleCount -le 0) { continue }
      if ($cacheCount -gt 0 -and !(Test-Path -LiteralPath ([string]$item.Path) -PathType Container) -and $recycleCount -le 0) { continue }
      $script:RecentFolders.Add([pscustomobject]@{Path=[string]$item.Path;CacheCount=$cacheCount;TotalCount=$totalCount;LastCached=$item.LastCached;RecycleCount=$recycleCount;Display=(Get-FolderDisplay ([string]$item.Path) $cacheCount $totalCount $recycleCount)})
      if ($script:RecentFolders.Count -ge 20) { break }
    }
  } catch { Write-AppError 'load-cache-index' $_ | Out-Null }
}
Load-CachedFolders
Update-RecoveryButton

function Write-CachedAnalysis([string]$key, $result) {
  if (!$result -or !$result.PreviewPath) { return $null }
  $paths = Get-CachePaths $key
  $captureText = if ($result.CaptureTime) { ([datetime]$result.CaptureTime).ToString('o',[Globalization.CultureInfo]::InvariantCulture) } else { '' }
  $metadata = [pscustomobject]@{
    CacheKey=$key; Sharpness=[double]$result.Sharpness; PerceptualHash=([UInt64]$result.PerceptualHash).ToString('X16')
    DifferenceHash=([UInt64]$result.DifferenceHash).ToString('X16'); SceneDescriptor=[Convert]::ToBase64String([byte[]]$result.SceneDescriptor)
    Width=[int]$result.Width; Height=[int]$result.Height; CaptureTime=$captureText; ProcessingMarker=[string]$result.ProcessingMarker
  }
  $metadata | ConvertTo-Json -Compress | Set-Content -LiteralPath $paths.Metadata -Encoding UTF8
  return $paths.Metadata
}

function Update-CacheButton {
  if (!$script:CacheSizeWorker) {
    $script:CacheSizeWorker = New-Object System.ComponentModel.BackgroundWorker
    $script:CacheSizeWorker.add_DoWork({
      param($sender,$eventArgs)
      $eventArgs.Result = [CleanPhotoCacheSizer]::GetSize([string]$eventArgs.Argument)
    })
    $script:CacheSizeWorker.add_RunWorkerCompleted({
      param($sender,$eventArgs)
      if (!$eventArgs.Error) {
        $script:CacheBytes = [long]$eventArgs.Result
        $script:ClearCacheButton.Content = 'Очистить кэш (' + ([math]::Round($script:CacheBytes / 1MB,1)) + ' МБ)…'
      } else {
        Write-AppError 'cache-size' $eventArgs.Error | Out-Null
        $script:ClearCacheButton.Content = 'Очистить кэш…'
      }
      if ($script:CacheSizeRefreshPending) {
        $script:CacheSizeRefreshPending = $false
        Update-CacheButton
      }
    })
  }
  if ($script:CacheSizeWorker.IsBusy) { $script:CacheSizeRefreshPending = $true; return }
  $script:CacheSizeRefreshPending = $false
  $script:ClearCacheButton.Content = if ($null -ne $script:CacheBytes) { 'Очистить кэш (' + ([math]::Round($script:CacheBytes / 1MB,1)) + ' МБ)…' } else { 'Очистить кэш (подсчёт)…' }
  $script:CacheSizeWorker.RunWorkerAsync($script:CacheRoot)
}

$script:CacheSizeWorker = $null
$script:CacheBytes = $null
$script:CacheSizeRefreshPending = $false

function Reset-ProcessingMarkerIndex {
  $script:ProcessingMarkerIndex=@{}
}

function Get-ProcessingMarkerIndex([string]$directory) {
  $key=$directory.ToUpperInvariant()
  if ($script:ProcessingMarkerIndex.ContainsKey($key)) { return $script:ProcessingMarkerIndex[$key] }
  $index=@{Direct=@{};DirectComplete=$true;CaptureOne=@{};CaptureOneComplete=$true;CaptureOneDirs=@();Nikon=@{};NikonComplete=$true;NikonDir='';DarktableVersions=@{}}
  try {
    foreach ($item in [IO.Directory]::EnumerateFiles($directory)) {
      $name=[IO.Path]::GetFileName($item).ToLowerInvariant()
      $extension=[IO.Path]::GetExtension($name)
      if (@('.xmp','.acr','.pp3','.arp','.dop','.dvp','.dtdata') -contains $extension) { $index.Direct[$name]=$true }
      if ($name -match '^(?<stem>.+)_(?<number>\d+)\.(?<imageext>[^.]+)\.(?<metadata>xmp|dtdata)$') {
        $variantKey=($Matches.stem+'.'+$Matches.imageext).ToLowerInvariant()
        $index.DarktableVersions[$variantKey]='.'+$Matches.metadata
      }
    }
  } catch { $index.DirectComplete=$false }
  $captureRoot=Join-Path $directory 'CaptureOne'
  if (Test-Path -LiteralPath $captureRoot -PathType Container) {
    try {
      $index.CaptureOneDirs=@([IO.Directory]::EnumerateDirectories($captureRoot,'Settings*'))
      foreach ($settings in $index.CaptureOneDirs) {
        foreach ($item in [IO.Directory]::EnumerateFiles($settings)) { $index.CaptureOne[[IO.Path]::GetFileName($item).ToLowerInvariant()]=$true }
      }
    } catch { $index.CaptureOneComplete=$false }
  }
  $nikonRoot=Join-Path $directory 'NKSC_PARAM'
  if (Test-Path -LiteralPath $nikonRoot -PathType Container) {
    $index.NikonDir=$nikonRoot
    try { foreach ($item in [IO.Directory]::EnumerateFiles($nikonRoot)) { $index.Nikon[[IO.Path]::GetFileName($item).ToLowerInvariant()]=$true } } catch { $index.NikonComplete=$false }
  }
  $script:ProcessingMarkerIndex[$key]=$index
  return $index
}

function Get-ProcessingProtection([string]$path,[string]$embeddedMarker='') {
  $directory=[IO.Path]::GetDirectoryName($path); $name=[IO.Path]::GetFileName($path); $base=[IO.Path]::GetFileNameWithoutExtension($path); $extension=[IO.Path]::GetExtension($path)
  $markers=New-Object 'System.Collections.Generic.List[string]'
  $direct=@{
    '.xmp'='XMP sidecar';'.acr'='Adobe Camera Raw sidecar (.acr)';'.pp3'='RawTherapee profile (.pp3)';'.arp'='ART processing profile (.arp)'
    '.dop'='DxO PhotoLab settings (.dop)';'.dvp'='DxO ViewPoint settings (.dvp)';'.dtdata'='Darktable data sidecar'
  }
  $index=Get-ProcessingMarkerIndex $directory
  $lowerBase=$base.ToLowerInvariant(); $lowerName=$name.ToLowerInvariant(); $lowerExtension=$extension.ToLowerInvariant()
  if (!$index.DirectComplete) {
    foreach ($suffix in $direct.Keys) {
      foreach ($stem in @($base,$name)) {
        if (Test-Path -LiteralPath (Join-Path $directory ($stem+$suffix)) -PathType Leaf) { if (!$markers.Contains($direct[$suffix])) { $markers.Add($direct[$suffix]) } }
      }
    }
  }
  foreach ($stem in @($lowerBase,$lowerName)) {
    foreach ($suffix in $direct.Keys) {
      if ($index.Direct.ContainsKey($stem+$suffix)) { if (!$markers.Contains($direct[$suffix])) { $markers.Add($direct[$suffix]) } }
    }
    foreach ($suffix in @('.cos','.comask')) {
      $found=$index.CaptureOne.ContainsKey($stem+$suffix)
      if (!$index.CaptureOneComplete) { foreach ($settings in $index.CaptureOneDirs) { if (Test-Path -LiteralPath (Join-Path $settings ($stem+$suffix)) -PathType Leaf) { $found=$true } } }
      if ($found) { $label=if($suffix -eq '.cos'){'Capture One adjustments (.cos)'}else{'Capture One masks (.comask)'}; if(!$markers.Contains($label)){$markers.Add($label)} }
    }
    $nikonFound=$index.Nikon.ContainsKey($stem+'.nksc')
    if (!$index.NikonComplete -and $index.NikonDir -and (Test-Path -LiteralPath (Join-Path $index.NikonDir ($stem+'.nksc')) -PathType Leaf)) { $nikonFound=$true }
    if ($nikonFound) { if(!$markers.Contains('Nikon NX Studio adjustments (.nksc)')){$markers.Add('Nikon NX Studio adjustments (.nksc)')} }
  }
  if ($index.DarktableVersions.ContainsKey($lowerBase+$lowerExtension)) {
    $darktableMarker=if($index.DarktableVersions[$lowerBase+$lowerExtension] -eq '.xmp'){'Darktable version history (.xmp)'}else{'Darktable data sidecar (.dtdata)'}
    if(!$markers.Contains($darktableMarker)){$markers.Add($darktableMarker)}
  }
  if ($embeddedMarker -and !$markers.Contains($embeddedMarker)) { $markers.Add($embeddedMarker) }
  $array=@($markers.ToArray() | Sort-Object -Unique)
  return [pscustomobject]@{Protected=($array.Count -gt 0);HasXmp=(@($array | Where-Object { $_ -like '*XMP*' -or $_ -like '*(.xmp)*' }).Count -gt 0);Markers=$array;Reason=($array -join '; ')}
}

function Add-AnalyzedFileRow($state,$pending,$result) {
  $protection=Get-ProcessingProtection $pending.File ([string]$result.ProcessingMarker)
  $why=[string]$result.Error
  $status=if($protection.Protected){'Защищён от удаления'}elseif($why){'Превью недоступно'}else{'Сканирован'}
  if($protection.Protected){$why='Найден маркер обработки: '+$protection.Reason}
  $state.Results.Add((New-ReportRow @{
    Path=$pending.File;Name=$pending.Info.Name;Directory=$pending.Info.DirectoryName;Extension=$pending.Info.Extension;Kind=$pending.Kind
    Length=$pending.Info.Length;LastWriteTime=$pending.Info.LastWriteTime;PreviewPath=$result.PreviewPath
    Sharpness=[double]$result.Sharpness;SharpnessText=if($result.PreviewPath){'{0:N1}' -f $result.Sharpness}else{'—'}
    Width=$result.Width;Height=$result.Height;PerceptualHash=[UInt64]$result.PerceptualHash;DifferenceHash=[UInt64]$result.DifferenceHash;SceneDescriptor=$result.SceneDescriptor;CaptureTime=$result.CaptureTime
    HasXmp=[bool]$protection.HasXmp;IsProcessingProtected=[bool]$protection.Protected;ProtectionMarkers=$protection.Markers;EmbeddedProcessingMarker=[string]$result.ProcessingMarker
    QuickHash=$pending.QuickHash;CacheKey=$pending.CacheKey;CacheMetadataPath=$result.CacheMetadataPath;CacheHit=[bool]$result.CacheHit
    Status=$status;Reason=$why;DeleteCandidate=$false;GroupLabel='';FileHash=''
  }))
  if($result.PreviewPath -and (Test-Path -LiteralPath $result.PreviewPath -PathType Leaf)){Register-CachedPreviewProgress $state}
}

function Add-SkippedAnalysisRow($state,$pending,[string]$status,[string]$reason) {
  $state.Results.Add((New-ReportRow @{
    Path=$pending.File;Name=$pending.Info.Name;Directory=$pending.Info.DirectoryName;Extension=$pending.Info.Extension;Kind=$pending.Kind
    Length=$pending.Info.Length;LastWriteTime=$pending.Info.LastWriteTime;PreviewPath='';Sharpness=0;SharpnessText='—';Width=0;Height=0
    PerceptualHash=[UInt64]0;DifferenceHash=[UInt64]0;SceneDescriptor=$null;CaptureTime=$null;HasXmp=$false;IsProcessingProtected=$false
    ProtectionMarkers=@();EmbeddedProcessingMarker='';QuickHash=$pending.QuickHash;CacheKey=$pending.CacheKey;CacheMetadataPath='';CacheHit=$false
    Status=$status;Reason=$reason;DeleteCandidate=$false;GroupLabel='';FileHash=''
  }))
}

function Get-DeletionBlockReason($row) {
  if (!(Test-Path -LiteralPath $row.Path -PathType Leaf)) { return 'missing' }
  $current = Get-Item -LiteralPath $row.Path
  if ($current.Length -ne $row.Length -or $current.LastWriteTime -ne $row.LastWriteTime -or [CleanPhotoCore]::QuickFingerprint($row.Path) -ne $row.QuickHash) { return 'changed' }
  $protection=Get-ProcessingProtection $row.Path
  if (!$protection.Protected -and $row.EmbeddedProcessingMarker) { $protection=Get-ProcessingProtection $row.Path ([string]$row.EmbeddedProcessingMarker) }
  if ($protection.Protected) { return ('protected:'+$protection.Reason) }
  return ''
}

function Get-FileNumber([string]$name) {
  if ($name -match '(\d+)') { try { return [long]$Matches[1] } catch {} }
  return $null
}

function Show-CachedFolderRows([string]$root) {
  try {
    Set-SleepBlock $true
    Reset-ProcessingMarkerIndex
    $root = [IO.Path]::GetFullPath($root)
    $lastVerdicts = Read-LastFolderVerdicts $root
    $savedOptions = if ($lastVerdicts.Metadata -and $lastVerdicts.Metadata.Options) { $lastVerdicts.Metadata.Options } else { $null }
    if ($savedOptions) { Set-ScanOptions $savedOptions }
    $kinds = @()
    if ($script:RawCheck.IsChecked) { $kinds += 'RAW' }
    if ($script:JpegCheck.IsChecked) { $kinds += 'JPEG' }
    if ($script:OtherCheck.IsChecked) { $kinds += 'OTHER' }
    $search = if ($script:RecurseCheck.IsChecked) { [IO.SearchOption]::AllDirectories } else { [IO.SearchOption]::TopDirectoryOnly }
    $files = New-Object 'System.Collections.Generic.List[string]'
    foreach ($file in [IO.Directory]::EnumerateFiles($root,'*',$search)) {
      $kind = Get-ExtensionKind ([IO.Path]::GetExtension($file))
      if (!$kind -or $kinds -notcontains $kind) { continue }
      $files.Add($file)
    }
    $rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    if (!$savedOptions -and $lastVerdicts.Metadata.Legacy) { $savedOptions=Get-CurrentScanOptions }
    $script:CacheScan=@{Root=$root;Files=$files;Index=0;Rows=$rows;CacheHits=0;VerdictMatches=0;DeleteMarked=0;Protected=0;Verdicts=$lastVerdicts;Options=$savedOptions}
    Set-ReportRows $rows
    $script:ReportGrid.IsReadOnly=$true
    $script:State=@{Root=$root;Rows=$rows;Results=$rows;Running=$true;Complete=$false;IsCachedPreview=$true;CacheLoading=$true;Options=$savedOptions}
    $script:PreviewImage.Source=$null; $script:DetailText.Text=''
    $script:DeleteButton.IsEnabled=$false
    $script:ClearMarksButton.IsEnabled=$false
    $script:Progress.Minimum=0; $script:Progress.Maximum=[Math]::Max(1,$files.Count); $script:Progress.Value=0; $script:Progress.IsIndeterminate=$false
    $script:AnalyzeButton.IsEnabled=$false; $script:StopButton.IsEnabled=$true; $script:BrowseButton.IsEnabled=$false; $script:FolderBox.IsEnabled=$false; $script:RecentFoldersCombo.IsEnabled=$false
    Set-ScanControlsEnabled $false
    Update-CacheScanSummary $script:CacheScan
    Set-Status ''
    $script:CacheScanTimer.Start()
  } catch {
    Set-SleepBlock $false
    $message = Write-AppError 'load-folder-cache' $_
    Set-Status ('Не удалось показать кэш папки: ' + $message)
  }
}

$script:CacheScanTimer.Add_Tick({
  $scan=$script:CacheScan
  if (!$scan) { $script:CacheScanTimer.Stop(); Set-SleepBlock $false; return }
  try {
    $limit=[Math]::Min($scan.Index+32,$scan.Files.Count)
    while ($scan.Index -lt $limit) {
      $file=$scan.Files[$scan.Index]; $scan.Index++
      try {
        $info=Get-Item -LiteralPath $file
        $quickHash=[CleanPhotoCore]::QuickFingerprint($file)
        $cacheKey=Get-CacheKey $file $info $quickHash
        $result=Read-CachedAnalysis $cacheKey $file
        if ($result) { $scan.CacheHits++ }
        $verdict=$scan.Verdicts.Rows[$file]
        $verdictMatches=$false
        if ($verdict -and $verdict.CacheKey -and $verdict.QuickHash) {
          $verdictMatches=([string]$verdict.CacheKey -eq $cacheKey -and [string]$verdict.QuickHash -eq $quickHash -and [long]$verdict.Length -eq [long]$info.Length)
        }
        $cachedTimeout=[bool]($verdictMatches -and [string]$verdict.Status -eq 'Пропущен по тайм-ауту')
        if (!$result -and !$verdictMatches) { continue }
        if (!$result) {
          $previewPath=[string]$verdict.PreviewPath
          if ($previewPath -and !(Test-Path -LiteralPath $previewPath -PathType Leaf)) { $previewPath='' }
          $capture=$null
          if ($verdict.CaptureTime) { try { $capture=[datetime]::Parse([string]$verdict.CaptureTime,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind) } catch {} }
          $metrics=if($previewPath){[CleanPhotoCore]::AnalyzePreviewMetrics($previewPath)}else{$null}
          $embeddedMarker=if($verdict.EmbeddedProcessingMarker){[string]$verdict.EmbeddedProcessingMarker}elseif(!$cachedTimeout){$script:MarkerScanRequired}else{''}
          $result=[pscustomobject]@{PreviewPath=$previewPath;Sharpness=[double]$verdict.Sharpness;Width=[int]$verdict.Width;Height=[int]$verdict.Height;CaptureTime=$capture;PerceptualHash=[UInt64]0;DifferenceHash=if($metrics){$metrics.DifferenceHash}else{[UInt64]0};SceneDescriptor=if($metrics){$metrics.SceneDescriptor}else{$null};CacheMetadataPath='';ProcessingMarker=$embeddedMarker}
        }
        if ($verdictMatches -and !$result.PreviewPath -and !$cachedTimeout) { $verdictMatches=$false }
        $protection=Get-ProcessingProtection $file ([string]$result.ProcessingMarker)
        $hasXmp=[bool]$protection.HasXmp
        if ($verdictMatches -and (([bool]$verdict.HasXmp) -ne $hasXmp)) { $verdictMatches=$false }
        if ($verdictMatches -and ($verdict.PSObject.Properties.Name -contains 'ProtectionMarkers')) {
          $savedMarkers=@($verdict.ProtectionMarkers | Where-Object { $_ } | Sort-Object -Unique) -join '; '
          if ($savedMarkers -ne $protection.Reason) { $verdictMatches=$false }
        }
        if ($verdictMatches) { $scan.VerdictMatches++ }
        $status=if($protection.Protected){'Защищён от удаления'}elseif($cachedTimeout){'Пропущен по тайм-ауту'}elseif($verdictMatches){[string]$verdict.Status}else{'В кэше'}
        $reason=if($protection.Protected){'Найден маркер обработки: '+$protection.Reason}elseif($cachedTimeout){[string]$verdict.Reason}elseif($verdictMatches){[string]$verdict.Reason}else{'Превью и метрики загружены из кэша; вердикты появятся после анализа'}
        $deleteCandidate=([bool]($verdictMatches -and $verdict.DeleteCandidate) -and !$protection.Protected -and !$cachedTimeout)
        if ($status -eq 'Удалён' -and (Test-Path -LiteralPath $file -PathType Leaf)) { $status='Восстановлен'; $reason='Файл снова находится в папке после удаления'; $deleteCandidate=$false }
        $groupLabel=if($verdictMatches){[string]$verdict.GroupLabel}else{''}
        $cachedRow=New-ReportRow @{
          Path=$file;Name=$info.Name;Directory=$info.DirectoryName;Extension=$info.Extension;Kind=(Get-ExtensionKind $info.Extension)
          Length=$info.Length;LastWriteTime=$info.LastWriteTime;PreviewPath=$result.PreviewPath
          Sharpness=[double]$result.Sharpness;SharpnessText=('{0:N1}' -f $result.Sharpness)
          Width=$result.Width;Height=$result.Height;PerceptualHash=[UInt64]$result.PerceptualHash;DifferenceHash=[UInt64]$result.DifferenceHash;SceneDescriptor=$result.SceneDescriptor;CaptureTime=$result.CaptureTime
          HasXmp=$hasXmp;IsProcessingProtected=$protection.Protected;ProtectionMarkers=$protection.Markers;EmbeddedProcessingMarker=[string]$result.ProcessingMarker
          QuickHash=$quickHash;CacheKey=$cacheKey;CacheMetadataPath=$result.CacheMetadataPath;CacheHit=$true
          Status=$status;Reason=$reason;DeleteCandidate=$deleteCandidate;GroupLabel=$groupLabel;FileHash=''
        }
        $scan.Rows.Add($cachedRow)
        if ($cachedRow.DeleteCandidate) { $scan.DeleteMarked++ }
        if ($cachedRow.IsProcessingProtected) { $scan.Protected++ }
      } catch { }
    }
    $script:Progress.Value=$scan.Index
    Update-CacheScanSummary $scan
    if ($scan.Index -lt $scan.Files.Count) { return }
    $script:CacheScanTimer.Stop()
    $script:State.Running=$false; $script:State.CacheLoading=$false
    Set-SleepBlock $false
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true; $script:RecentFoldersCombo.IsEnabled=$true
    Set-ScanControlsEnabled $true
    $canDeleteCached=Test-CachedReportReady $scan.Verdicts.Metadata $scan.Options (Get-CurrentScanOptions) $scan.Files.Count $scan.VerdictMatches
    $script:State.Options=$scan.Options
    $script:State.Complete=$canDeleteCached
    $script:ReportGrid.IsReadOnly=!$canDeleteCached
    $script:ClearMarksButton.IsEnabled=($canDeleteCached -and $scan.Rows.Count -gt 0)
    $marked=@($scan.Rows | Where-Object DeleteCandidate).Count
    $script:DeleteButton.IsEnabled=($canDeleteCached -and $marked -gt 0)
    Update-CacheScanSummary $scan $true
    Set-CachedFolderInfo $scan.Root $scan.Rows.Count $scan.Files.Count
    if ($canDeleteCached -and $scan.Verdicts.Metadata.Legacy) { Set-Status 'Старый отчёт: параметры анализа не сохранены. Проверьте список перед удалением.' }
    elseif ($canDeleteCached) { Set-Status 'Восстановлен завершённый отчёт; удаление доступно после подтверждения.' }
    elseif ($scan.Rows.Count -gt 0) { Set-Status 'Отчёт неполный или изменились настройки/файлы. Запустите анализ заново.' }
    else { Set-Status 'Для этой папки подходящий кэш не найден. Нажмите «Начать анализ».' }
    $script:CacheScan=$null
  } catch {
    $script:CacheScanTimer.Stop()
    Set-SleepBlock $false
    if ($script:State) { $script:State.Running=$false; $script:State.CacheLoading=$false }
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true; $script:RecentFoldersCombo.IsEnabled=$true
    Set-ScanControlsEnabled $true
    $message=Write-AppError 'load-folder-cache' $_; Set-Status ('Не удалось показать кэш: ' + $message)
  }
})

function Save-AnalysisReport {
  if (!$script:State -or !$script:State.Rows) { return $null }
  try {
    $reportRoot = Join-Path $env:LOCALAPPDATA 'CleanPhotos\Reports'
    New-Item -ItemType Directory -Force -Path $reportRoot | Out-Null
    if (!$script:State.ReportPath) {
      $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
      $script:State.ReportPath = Join-Path $reportRoot ('CleanPhotos-' + $stamp + '.csv')
    }
    $path = $script:State.ReportPath
    $latest = Join-Path $reportRoot 'Latest-report.csv'
    $script:State.Rows | Select-Object Path,Name,Directory,Kind,Status,DeleteCandidate,Reason,GroupLabel,Sharpness,Width,Height,Length,HasXmp,IsProcessingProtected,@{Name='ProtectionMarkers';Expression={ @($_.ProtectionMarkers) -join '; ' }},CaptureTime,CacheHit | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
    Copy-Item -LiteralPath $path -Destination $latest -Force
    $script:State.ReportPath = $path
    Save-LastFolderVerdicts $script:State
    $cachedCount = @($script:State.Rows | Where-Object { $_.PreviewPath -and (Test-Path -LiteralPath $_.PreviewPath -PathType Leaf) }).Count
    Set-CachedFolderInfo $script:State.Root $cachedCount $script:State.Rows.Count
    return $path
  } catch {
    Write-AppError 'save-analysis-report' $_ | Out-Null
    return $null
  }
}

function Apply-PrimaryRecommendations {
  if ($script:State.PrimaryRecommendationsApplied) { return }
  Set-VerdictProgress 0 'Подготовка к расстановке вердиктов…'
  $rows = @($script:State.Results)
  $valid = @($rows | Where-Object { $_.PreviewPath -and !$_.IsProcessingProtected })

  if ($script:State.Options.Exact -and $rows.Count -gt 1) {
    $lengthGroups = $valid | Group-Object Length | Where-Object Count -gt 1
    $exactQuickGroups=New-Object System.Collections.ArrayList
    foreach ($lg in $lengthGroups) {
      $quickGroups = $lg.Group | Where-Object { $_.QuickHash } | Group-Object QuickHash | Where-Object Count -gt 1
      foreach ($qg in $quickGroups) { [void]$exactQuickGroups.Add($qg) }
    }
    $exactTotal=0; foreach($qg in $exactQuickGroups){$exactTotal += $qg.Count}; $exactDone=0
    foreach ($qg in $exactQuickGroups) {
      # The sampled fingerprint is a lossless prefilter for exact duplicates:
      # identical files always share size and the sampled bytes. Only candidates
      # that pass both inexpensive checks need a full-file SHA-256 read.
      foreach ($row in $qg.Group) {
        try { $row.FileHash = [CleanPhotoCore]::HashFile($row.Path) } catch { $row.Reason = 'Не удалось прочитать файл для точной проверки'; $row.Status = 'Проверить' }
        $exactDone++
        if (($exactDone % 4) -eq 0 -or $exactDone -eq $exactTotal) { Set-VerdictProgress (10.0*$exactDone/[Math]::Max(1,$exactTotal)) ("Проверка точных дублей: {0}/{1}" -f $exactDone,$exactTotal) }
      }
      foreach ($hg in ($qg.Group | Where-Object FileHash | Group-Object FileHash | Where-Object Count -gt 1)) {
        $keeper = $hg.Group | Sort-Object @{Expression='Sharpness';Descending=$true}, @{Expression='Length';Descending=$true} | Select-Object -First 1
        foreach ($row in $hg.Group) { if ($row.Path -ne $keeper.Path) { $row.Status = 'Точный дубль'; $row.Reason = 'Содержимое файла полностью совпадает с ' + $keeper.Name; $row.DeleteCandidate = $true; $row.GroupLabel = 'Точный дубль' } }
      }
    }
  }
  Set-VerdictProgress 10 'Поиск похожих серий…'

  if ($script:State.Options.Series) {
    # Compare only within one directory. A matching timestamp across separate
    # folders must never turn unrelated keepers into one deletion series.
    $seriesKindGroups = @($valid | Where-Object { !$_.DeleteCandidate -and $_.PerceptualHash -ne 0 } | Group-Object { $_.Directory + '|' + $_.Kind })
    $threshold = switch ($script:State.Options.Strictness) { 'Осторожно' { 6 } 'Строго' { 20 } default { 12 } }
    $weakPerceptualThreshold = $threshold + 4
    $structureThreshold = switch ($script:State.Options.Strictness) { 'Осторожно' { 14 } 'Строго' { 24 } default { 18 } }
    $sceneStrongThreshold = switch ($script:State.Options.Strictness) { 'Осторожно' { 22 } 'Строго' { 30 } default { 26 } }
    $sceneWeakThreshold = $sceneStrongThreshold + 5
    # EXIF often stores only whole seconds. Numbered-file fallback is mapped
    # to the same interval assuming an 8 fps burst rate.
    $timeGap = switch ($script:State.Options.Strictness) { 'Осторожно' { 10 } 'Строго' { 30 } default { 20 } }
    $numberGap = switch ($script:State.Options.Strictness) { 'Осторожно' { 20 } 'Строго' { 60 } default { 40 } }
    $seriesGroupCount=[Math]::Max(1,$seriesKindGroups.Count); $seriesGroupIndex=0
    foreach ($kindGroup in $seriesKindGroups) {
      $kindRows = @($kindGroup.Group)
      if (@($kindRows | Where-Object { !$_.CaptureTime }).Count -eq 0) { $seriesRows = @($kindRows | Sort-Object CaptureTime,Directory,Name) }
      else { $seriesRows = @($kindRows | Sort-Object Directory,@{Expression={ $n = Get-FileNumber $_.Name; if ($null -eq $n) { [long]::MaxValue } else { $n } }},Name) }
      $components = New-Object System.Collections.ArrayList
      # First split only on a real time/number gap. A visually different frame
      # inside a burst must not end the search for matching frames after it.
      $sections = New-Object System.Collections.ArrayList
      $current = New-Object System.Collections.ArrayList
      foreach ($row in $seriesRows) {
        if ($current.Count -gt 0) {
          $prev = $current[$current.Count - 1]
          $anchor = $current[0]
          $gapOkay = $false
          if ($row.CaptureTime -and $prev.CaptureTime -and $anchor.CaptureTime) {
            $adjacentGap = [math]::Abs(($row.CaptureTime - $prev.CaptureTime).TotalSeconds)
            $seriesSpan = [math]::Abs(($row.CaptureTime - $anchor.CaptureTime).TotalSeconds)
            $gapOkay = ($adjacentGap -le $timeGap -and $seriesSpan -le $timeGap)
          }
          else {
            $n1 = Get-FileNumber $row.Name; $n2 = Get-FileNumber $prev.Name; $n0 = Get-FileNumber $anchor.Name
            $gapOkay = ($null -ne $n1 -and $null -ne $n2 -and $null -ne $n0 -and [math]::Abs($n1 - $n2) -le $numberGap -and [math]::Abs($n1 - $n0) -le $numberGap)
          }
          if (!$gapOkay) { [void]$sections.Add(@($current.ToArray())); $current.Clear() }
        }
        [void]$current.Add($row)
      }
      if ($current.Count -gt 0) { [void]$sections.Add(@($current.ToArray())) }

      $sectionIndex=0
      foreach ($section in $sections) {
        if ($section.Count -lt 2) { $sectionIndex++; continue }
        $union = [CleanPhotoUnionFind]::new($section.Count)
        $weakEdges = New-Object System.Collections.ArrayList
        $pairTotal=[double]$section.Count*($section.Count-1)/2; $pairDone=0
        for ($i = 0; $i -lt $section.Count; $i++) {
          $row = $section[$i]
          for ($j = $i + 1; $j -lt $section.Count; $j++) {
            $member = $section[$j]
            $pairDone++
            if (($pairDone % 512) -eq 0 -or $pairDone -eq $pairTotal) {
              $sectionFraction=($sectionIndex+($pairDone/[Math]::Max(1,$pairTotal)))/[Math]::Max(1,$sections.Count)
              $groupFraction=($seriesGroupIndex+$sectionFraction)/$seriesGroupCount
              Set-VerdictProgress (10+65*$groupFraction) ("Сопоставление серий: {0}/{1}" -f ($seriesGroupIndex+1),$seriesKindGroups.Count)
            }
            $perceptualDistance = [CleanPhotoCore]::Hamming([UInt64]$row.PerceptualHash,[UInt64]$member.PerceptualHash)
            if ($perceptualDistance -gt $weakPerceptualThreshold) { continue }
            $structureDistance = [CleanPhotoCore]::Hamming([UInt64]$row.DifferenceHash,[UInt64]$member.DifferenceHash)
            $sceneDistance = [CleanPhotoCore]::SceneDistance([byte[]]$row.SceneDescriptor,[byte[]]$member.SceneDescriptor)
            if ($perceptualDistance -le $threshold -and ($structureDistance -le $structureThreshold -or $sceneDistance -le $sceneStrongThreshold)) {
              $union.Union($i,$j)
            } elseif ($sceneDistance -le $sceneWeakThreshold) {
              [void]$weakEdges.Add([pscustomobject]@{A=$i;B=$j})
            }
          }
        }

        # A borderline visual match can bridge two already supported groups,
        # but cannot pull a lone outlier into a series (e.g. DSC_1609).
        $strongSizes = @{}
        foreach ($edge in $weakEdges) {
          $rootA = $union.Find([int]$edge.A); $rootB = $union.Find([int]$edge.B)
          if (!$strongSizes.ContainsKey($rootA)) { $strongSizes[$rootA] = $union.Size($rootA) }
          if (!$strongSizes.ContainsKey($rootB)) { $strongSizes[$rootB] = $union.Size($rootB) }
        }
        foreach ($edge in $weakEdges) {
          $rootA = $union.Find([int]$edge.A); $rootB = $union.Find([int]$edge.B)
          if ($rootA -ne $rootB -and $strongSizes[$rootA] -ge 2 -and $strongSizes[$rootB] -ge 2) { $union.Union([int]$edge.A,[int]$edge.B) }
        }

        $groups = @{}
        for ($i = 0; $i -lt $section.Count; $i++) {
          $root = $union.Find($i)
          if (!$groups.ContainsKey($root)) { $groups[$root] = New-Object System.Collections.ArrayList }
          [void]$groups[$root].Add($section[$i])
        }
        foreach ($group in $groups.Values) { if ($group.Count -gt 1) { [void]$components.Add(@($group.ToArray())) } }
        $sectionIndex++
      }
      foreach ($component in $components) {
        if ($component.Count -lt 2) { continue }
        $keeper = $component | Sort-Object @{Expression='Sharpness';Descending=$true}, @{Expression='Width';Descending=$true} | Select-Object -First 1
        $seriesLabel = 'Серия (' + $component.Count + ' кадров)'
        if (!$keeper.DeleteCandidate) {
          $keeper.GroupLabel = $seriesLabel + ' · лучший кадр'
          $keeper.Status = 'Лучший кадр серии'
          $keeper.Reason = 'Оставлен как наиболее резкий кадр из похожей серии (' + $component.Count + ' кадров)'
        }
        foreach ($row in $component) {
          if ($row.Path -eq $keeper.Path -or $row.DeleteCandidate) { continue }
          $row.GroupLabel = $seriesLabel
          if ($keeper.Sharpness -le 0 -or $row.Sharpness -le 0) {
            $row.Status = 'В серии — оставить'
            $row.Reason = 'Похожий кадр серии; резкости недостаточно для надёжного сравнения, оставлен'
            continue
          }
          if ($script:State.Options.Strictness -ne 'Строго' -and $row.Sharpness -gt ($keeper.Sharpness * 0.90)) {
            $row.Status = 'В серии — оставить'
            $row.Reason = 'Похожий кадр серии; резкость отличается менее чем на 10%, оставлен'
            continue
          }
          $row.GroupLabel = $seriesLabel
          $row.Status = 'Вариант серии'
          if ($script:State.Options.Strictness -eq 'Строго') {
            $row.Reason = 'В строгом режиме оставлен лучший кадр серии ' + $keeper.Name + '; этот похожий кадр отмечен'
          } else {
            $row.Reason = 'Оценка резкости минимум на 10% ниже похожего кадра ' + $keeper.Name
          }
          $row.DeleteCandidate = $true
        }
      }
      $seriesGroupIndex++
      Set-VerdictProgress (10+65*$seriesGroupIndex/$seriesGroupCount) ("Сопоставление серий: {0}/{1}" -f $seriesGroupIndex,$seriesKindGroups.Count)
    }
  }

  Set-VerdictProgress 80 'Проверка кадров на смаз…'
  if ($script:State.Options.Blur) {
    $blurBatches=@($valid | Where-Object { $_.Sharpness -gt 0 } | Group-Object { $_.Directory + '|' + $_.Kind })
    $blurBatchIndex=0
    foreach ($batch in $blurBatches) {
      $scores = @($batch.Group | ForEach-Object { $_.Sharpness } | Sort-Object)
      $floor = 0
      if ($scores.Count -ge 20) { $floor = $scores[[int][math]::Floor(($scores.Count - 1) * 0.05)] }
      $blurRowIndex=0
      foreach ($row in $batch.Group) {
        $blurRowIndex++
        if (($blurRowIndex % 64) -eq 0 -or $blurRowIndex -eq $batch.Count) {
          Set-VerdictProgress (80+10*($blurBatchIndex+($blurRowIndex/[Math]::Max(1,$batch.Count)))/[Math]::Max(1,$blurBatches.Count)) ("Проверка смаза: {0}/{1}" -f ($blurBatchIndex+1),$blurBatches.Count)
        }
        if ($row.DeleteCandidate -or $row.Status -eq 'Точный дубль') { continue }
        if ($floor -gt 0 -and $row.Sharpness -lt ($floor * 0.55)) {
          $row.Status = 'Кандидат: смаз'; $row.Reason = 'Оценка резкости аномально низкая для этой папки; кадр заметно смазан'; $row.DeleteCandidate = $true; $row.GroupLabel = 'Смазанный кадр'
        }
      }
      $blurBatchIndex++
    }
  }

  Set-VerdictProgress 90 'Формирование итоговых статусов…'
  $script:State.PrimaryRecommendationsApplied = $true

}

function Complete-Analysis {
  $rows = @($script:State.Results)
  Apply-PrimaryRecommendations

  if ($script:State.VisionComplete) {
    foreach ($row in $rows) {
      if ($row.IsProcessingProtected -or !$row.PreviewPath) { continue }
      $vision = $null
      if ($script:State.VisionResults) { $vision = $script:State.VisionResults[$row.Path] }
      if ($vision -and $vision.delete -and !$row.DeleteCandidate) {
        $row.Status = 'Нерезкие глаза'; $row.Reason = [string]$vision.reason; $row.DeleteCandidate = $true; $row.GroupLabel = 'Фокус на глазах'
      } elseif ($vision -and $vision.reason -and !$row.Reason) { $row.Reason = [string]$vision.reason }
    }
  }

  $finalRowIndex=0; $finalRowCount=[Math]::Max(1,$rows.Count)
  foreach ($row in $rows) {
    $finalRowIndex++
    if (($finalRowIndex % 128) -eq 0 -or $finalRowIndex -eq $rows.Count) {
      Set-VerdictProgress (90+10*$finalRowIndex/$finalRowCount) ("Финальные статусы: {0}/{1}" -f $finalRowIndex,$rows.Count)
    }
    if ($row.IsProcessingProtected) { $row.Status = 'Защищён от удаления'; $row.DeleteCandidate = $false; $row.Reason = 'Найден маркер обработки: ' + (@($row.ProtectionMarkers) -join '; ') }
    elseif (!$row.QuickHash -and $row.PreviewPath) { $row.Status = 'Не удалось проверить файл'; $row.DeleteCandidate = $false; $row.Reason = 'Не удалось зафиксировать состояние файла; удаление заблокировано' }
    elseif ($row.Status -in @('Пропущен по тайм-ауту','Ошибка анализатора','Остановлено')) { $row.DeleteCandidate = $false }
    elseif (!$row.PreviewPath) { $row.Status = 'Превью недоступно'; $row.DeleteCandidate = $false; if (!$row.Reason) { $row.Reason = 'Файл оставлен: не удалось получить изображение для оценки' } }
    elseif (!$row.DeleteCandidate -and $row.Status -eq 'Сканирован') {
      $row.Status = 'Сохранить'
      if ($script:State.Options.Series) { $row.Reason = 'Кадр проверен; похожая серия в пределах порога выбранной строгости не найдена' }
      else { $row.Reason = 'Кадр проверен; оснований предлагать удаление не найдено' }
    }
    elseif (!$row.DeleteCandidate -and !$row.Status) { $row.Status = 'Сохранить'; $row.Reason = 'Нет достаточных оснований предлагать удаление' }
  }
  $script:State.Rows = $rows
  Refresh-ReportRows
  $script:ReportGrid.IsReadOnly = $false
  $script:ClearMarksButton.IsEnabled = $rows.Count -gt 0
  $marked = @($rows | Where-Object DeleteCandidate).Count
  $protected = @($rows | Where-Object IsProcessingProtected).Count
  $script:CountText.Text = "Файлов: $($rows.Count) · отмечено: $marked · защищено: $protected"
  $script:Progress.IsIndeterminate = $false
  $script:Progress.Value = $script:Progress.Maximum
  $script:AnalyzeButton.IsEnabled = $true
  $script:StopButton.IsEnabled = $false
  $script:FolderBox.IsEnabled = $true
  $script:BrowseButton.IsEnabled = $true
  $script:RecentFoldersCombo.IsEnabled = $true
  Set-ScanControlsEnabled $true
  if (!$script:State.Complete -and !$script:State.PrimaryComplete) {
    foreach ($row in $rows) { if ($row.DeleteCandidate) { $row.DeleteCandidate = $false; $row.Status = 'Проверить'; $row.Reason = 'Анализ остановлен до завершения; рекомендация на удаление снята' } }
    $script:DeleteButton.IsEnabled = $false
  }
  Update-ReportSummary
  Update-CacheButton
  $reportPath = Save-AnalysisReport
  $optionsMatch=$false
  try { $optionsMatch=(Test-SameScanOptions $script:State.Options (Get-CurrentScanOptions)) } catch {}
  if ($reportPath -and $optionsMatch) { Set-Status ('Отчёт сохранён: ' + $reportPath) }
  elseif ($reportPath) { Set-Status 'Отчёт сохранён; параметры изменены после анализа. Запустите анализ заново перед удалением.' }
  else { Set-Status 'Анализ завершён, но CSV не удалось сохранить. Проверьте папку CleanPhotos\Reports.' }
  Set-SleepBlock $false
}

function Queue-CompleteAnalysis([string]$status='Сохраняются вердикты и отчёт…') {
  Set-Status $status
  $script:StopButton.IsEnabled = $false
  [void]$script:Window.Dispatcher.BeginInvoke([Action]{
    try { Complete-Analysis }
    catch {
      Set-SleepBlock $false
      $message = Write-AppError 'complete-analysis' $_
      Set-Status ('Не удалось сохранить результаты: ' + $message)
    }
  }, [Windows.Threading.DispatcherPriority]::Background)
}

function Start-VisionAnalysis {
  $options = $script:State.Options
  # Run all primary duplicate, series and blur rules before sending candidates to AI.
  Apply-PrimaryRecommendations
  $script:State.PrimaryComplete = $true
  $items = @($script:State.Rows | Where-Object { $_.PreviewPath -and !$_.IsProcessingProtected -and !$_.DeleteCandidate } | ForEach-Object { [pscustomobject]@{path=$_.Path;preview=$_.PreviewPath} })
  if ($items.Count -eq 0) {
    $script:State.VisionResults=@{}
    $script:State.VisionComplete=$true; $script:State.Running=$false; $script:State.Complete=$true
    Queue-CompleteAnalysis
    return
  }
  if (!$options.FaceEyes -and !$options.BirdEyes) {
    $script:State.VisionResults = @{}
    $script:State.VisionComplete = $true
    Queue-CompleteAnalysis
    return
  }
  $worker = Join-Path $PSScriptRoot 'VisionWorker.py'
  $runtimeRoot = Join-Path $env:LOCALAPPDATA 'CleanPhotos\VisionRuntime'
  $python = Join-Path $runtimeRoot 'Scripts\python.exe'
  if (!(Test-Path -LiteralPath $python)) {
    $systemPython = Get-Command python.exe -ErrorAction SilentlyContinue
    if (!$systemPython) { $systemPython = Get-Command py.exe -ErrorAction SilentlyContinue }
    $setup = Join-Path $PSScriptRoot 'VisionSetup.ps1'
    if (!$systemPython -or !(Test-Path -LiteralPath $setup)) {
      $script:State.VisionComplete = $false; $script:State.Complete = $false; $script:State.Running = $false
      Complete-Analysis
      Set-Status 'Основной анализ завершён, но AI недоступен. Рекомендации сохранены; удаление заблокировано до полного анализа.'; return
    }
    $sys = New-Object Diagnostics.ProcessStartInfo
    $sys.FileName = $env:SystemRoot + '\System32\WindowsPowerShell\v1.0\powershell.exe'
    $sys.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $setup + '" "' + $runtimeRoot + '"'
    $sys.UseShellExecute=$false; $sys.CreateNoWindow=$true
    $script:State.VisionProcess=[Diagnostics.Process]::Start($sys); $script:State.VisionMode='setup'; $script:State.Running=$true; $script:State.Complete=$false
    $script:Progress.IsIndeterminate=$true; Set-Status 'Первичная подготовка локального AI-модуля…'; $script:VisionTimer.Start(); return
  }
  if (!(Test-Path -LiteralPath $worker)) {
    $script:State.VisionComplete = $false; $script:State.Complete = $false; $script:State.Running = $false
    Complete-Analysis
    Set-Status 'Основной анализ завершён, но AI-модуль недоступен. Рекомендации сохранены; удаление заблокировано до полного анализа.'; return
  }
  $manifest = Join-Path $env:TEMP ('cleanphotos-' + [guid]::NewGuid().ToString('N') + '.json')
  $output = Join-Path $env:TEMP ('cleanphotos-' + [guid]::NewGuid().ToString('N') + '.result.json')
  @{items=$items;face=[bool]$options.FaceEyes;bird=[bool]$options.BirdEyes} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifest -Encoding UTF8
  $script:State.VisionManifest=$manifest; $script:State.VisionOutput=$output
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $python
  $psi.Arguments = '"' + $worker + '" "' + $manifest + '" "' + $output + '"'; $psi.UseShellExecute=$false; $psi.CreateNoWindow=$true; $psi.WorkingDirectory=$PSScriptRoot
  $script:State.VisionProcess=[Diagnostics.Process]::Start($psi)
  $script:State.Running=$true; $script:State.Complete=$false
  $script:Progress.IsIndeterminate=$true; Set-Status 'Проверяются глаза на локальном компьютере…'; $script:VisionTimer.Start()
}

$script:VisionTimer.Add_Tick({
  if (!$script:State -or !$script:State.VisionProcess) { $script:VisionTimer.Stop(); return }
  if (!$script:State.VisionProcess.HasExited) { return }
  $script:VisionTimer.Stop(); $s=$script:State
  if ($s.VisionMode -eq 'setup') {
    if ($s.VisionProcess.ExitCode -ne 0) {
      $s.VisionComplete=$false; $s.Running=$false; $s.Complete=$false
      Complete-Analysis
      Set-Status 'Основной анализ завершён; не удалось подготовить AI-модуль. Рекомендации сохранены, удаление заблокировано.'; return
    }
    $s.VisionMode='worker'; Start-VisionAnalysis; return
  }
  try {
    if ($script:State.VisionProcess.ExitCode -ne 0 -or !(Test-Path -LiteralPath $s.VisionOutput)) { throw 'VisionWorker не смог выполнить модели. Проверьте зависимости и журнал приложения.' }
    $data = Get-Content -LiteralPath $s.VisionOutput -Raw -Encoding UTF8 | ConvertFrom-Json
    $map = @{}; foreach ($item in $data.results) { $map[[string]$item.path]=$item }
    $s.VisionResults=$map; $s.VisionComplete=$true; $s.Running=$false; $s.Complete=$true
    Complete-Analysis
  } catch {
    $s.VisionComplete=$false; $s.Running=$false; $s.Complete=$false
    Complete-Analysis
    Set-Status ('Основной анализ завершён, AI-проверка не завершилась: ' + $_.Exception.Message + '. Рекомендации сохранены, удаление заблокировано.')
  } finally { Remove-Item -LiteralPath $s.VisionManifest,$s.VisionOutput -Force -ErrorAction SilentlyContinue }
})

$script:Timer.Add_Tick({
  try {
  if (!$script:State -or !$script:State.Running) { $script:Timer.Stop(); return }
  $s = $script:State
  if ($s.PendingAnalysis) {
    $pending=$s.PendingAnalysis
    $task=$pending.ResponseTask
    if ($task.IsCompleted) {
      try {
        $line=$task.GetAwaiter().GetResult()
        if ([string]::IsNullOrWhiteSpace([string]$line)) { throw 'Изолированный анализатор завершился без результата' }
        $data=$line | ConvertFrom-Json -ErrorAction Stop
        $capture=$null
        if($data.CaptureTime){$capture=[datetime]::Parse([string]$data.CaptureTime,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind)}
        $scene=if($data.SceneDescriptor){[Convert]::FromBase64String([string]$data.SceneDescriptor)}else{[byte[]]@()}
        $result=[pscustomobject]@{
          PreviewPath=[string]$data.PreviewPath;Error=[string]$data.Error;Sharpness=[double]$data.Sharpness
          PerceptualHash=[UInt64]::Parse([string]$data.PerceptualHash,[Globalization.NumberStyles]::HexNumber)
          DifferenceHash=[UInt64]::Parse([string]$data.DifferenceHash,[Globalization.NumberStyles]::HexNumber)
          SceneDescriptor=$scene;Width=[int]$data.Width;Height=[int]$data.Height;CaptureTime=$capture;ProcessingMarker=[string]$data.ProcessingMarker
          CacheKey=$pending.CacheKey;CacheHit=$false;CacheMetadataPath=''
        }
        $result.CacheMetadataPath=Write-CachedAnalysis $pending.CacheKey $result
        $s.PendingAnalysis=$null
        $s.WorkerProcessed++
        Add-AnalyzedFileRow $s $pending $result
        if($s.WorkerProcessed -ge $script:AnalysisWorkerRecycleAfter){Stop-PreviewWorker}
      } catch {
        Stop-PreviewWorker
        $s.PendingAnalysis=$null
        Add-SkippedAnalysisRow $s $pending 'Ошибка анализатора' ('Кадр оставлен: изолированный анализатор завершился с ошибкой — ' + $_.Exception.Message)
      }
    } elseif (((Get-Date)-$pending.StartedAt).TotalSeconds -ge $script:AnalysisTimeoutSeconds) {
      Stop-PreviewWorker
      $s.PendingAnalysis=$null
      Add-SkippedAnalysisRow $s $pending 'Пропущен по тайм-ауту' 'Обработка превысила 20 секунд. Файл оставлен и не отмечен на удаление.'
    } else {
      $seconds=[int][math]::Floor(((Get-Date)-$pending.StartedAt).TotalSeconds)
      if($seconds -ne $pending.LastStatusSecond){$pending.LastStatusSecond=$seconds;Set-Status ("Обрабатывается {0} ({1}/{2} с)…" -f $pending.Info.Name,$seconds,$script:AnalysisTimeoutSeconds)}
      return
    }
    $script:Progress.Value=$s.Index
    $script:CountText.Text="Обработано: $($s.Index) / $($s.Files.Count) · строк в отчёте: $($s.Results.Count)"
    return
  }
  if ($s.Index -ge $s.Files.Count) {
    Stop-PreviewWorker
    $script:Timer.Stop(); $s.Running = $false; $s.Complete = $true
    $script:Progress.Minimum=0; $script:Progress.Maximum=100; $script:Progress.Value=0; $script:Progress.IsIndeterminate=$false
    $script:LastVerdictProgressPaint=$null
    Set-VerdictProgress 0 'Расставляются вердикты по дублям, сериям и смазу…'
    $script:StopButton.IsEnabled = $false
    [void]$script:Window.Dispatcher.BeginInvoke([Action]{
      try { Start-VisionAnalysis }
      catch {
        $message = Write-AppError 'start-ai-analysis' $_
        $script:State.VisionComplete=$false; $script:State.Complete=$false; $script:State.Running=$false
        try { Complete-Analysis } catch {}
        Set-SleepBlock $false
        Set-Status ('Не удалось запустить следующий этап: ' + $message + '. Удаление заблокировано.')
      }
    }, [Windows.Threading.DispatcherPriority]::Background)
    return
  }
  $file = $s.Files[$s.Index]; $s.Index++
  try {
    $info = Get-Item -LiteralPath $file
    $kind = Get-ExtensionKind $info.Extension
    $raw = $kind -eq 'RAW'
    $quickHash = ''
    try { $quickHash = [CleanPhotoCore]::QuickFingerprint($file) } catch {}
    $cacheKey = Get-CacheKey $file $info $quickHash
    $cachePaths = Get-CachePaths $cacheKey
    $result = Read-CachedAnalysis $cacheKey $file
    if ($result -and [string]$result.ProcessingMarker -eq $script:MarkerScanRequired) {
      $result=$null
    }
    if (!$result) {
      Remove-Item -LiteralPath $cachePaths.Preview,$cachePaths.Metadata -Force -ErrorAction SilentlyContinue
      Start-PreviewWorker
      $pending=[pscustomobject]@{File=$file;Info=$info;Kind=$kind;QuickHash=$quickHash;CacheKey=$cacheKey;CachePaths=$cachePaths;StartedAt=(Get-Date);LastStatusSecond=-1;ResponseTask=$null}
      $requestJson=[pscustomobject]@{Path=$file;PreviewPath=$cachePaths.Preview;Raw=$raw} | ConvertTo-Json -Compress
      $request=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($requestJson))
      $s.WorkerProcess.StandardInput.WriteLine($request); $s.WorkerProcess.StandardInput.Flush()
      $pending.ResponseTask=$s.WorkerProcess.StandardOutput.ReadLineAsync()
      $s.PendingAnalysis=$pending
      Set-Status ("Обрабатывается {0} (лимит {1} с)…" -f $info.Name,$script:AnalysisTimeoutSeconds)
      return
    }
    $pending=[pscustomobject]@{File=$file;Info=$info;Kind=$kind;QuickHash=$quickHash;CacheKey=$cacheKey;CachePaths=$cachePaths}
    Add-AnalyzedFileRow $s $pending $result
  } catch {
    $s.Results.Add((New-ReportRow @{Path=$file;Name=[IO.Path]::GetFileName($file);Directory=[IO.Path]::GetDirectoryName($file);Extension=[IO.Path]::GetExtension($file);Kind='';Length=0;LastWriteTime=[datetime]::MinValue;PreviewPath='';Sharpness=0;SharpnessText='—';Width=0;Height=0;PerceptualHash=[UInt64]0;DifferenceHash=[UInt64]0;CaptureTime=$null;HasXmp=$false;IsProcessingProtected=$false;ProtectionMarkers=@();EmbeddedProcessingMarker='';QuickHash='';CacheKey='';CacheMetadataPath='';CacheHit=$false;Status='Ошибка чтения';Reason=$_.Exception.Message;DeleteCandidate=$false;GroupLabel='';FileHash=''}))
  }
  $script:Progress.Value = $s.Index
  $script:CountText.Text = "Обработано: $($s.Index) / $($s.Files.Count) · строк в отчёте: $($s.Results.Count)"
  } catch {
    $script:Timer.Stop()
    Stop-PreviewWorker
    Set-SleepBlock $false
    if ($script:State) {
      $script:State.Running = $false; $script:State.Complete = $false
      if ($script:State.CachedPreviewCount -gt 0) { Set-CachedFolderInfo $script:State.Root $script:State.CachedPreviewCount $script:State.Files.Count }
    }
    $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false; $script:FolderBox.IsEnabled = $true; $script:BrowseButton.IsEnabled = $true; $script:RecentFoldersCombo.IsEnabled = $true; Set-ScanControlsEnabled $true
    $message = Write-AppError 'timer' $_
    Set-Status ('Ошибка анализа: ' + $message)
    [System.Windows.MessageBox]::Show(('Ошибка анализа:`n' + $message + "`n`nПодробности записаны в " + (Join-Path $env:LOCALAPPDATA 'CleanPhotos\Logs\CleanPhotos.log')),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Error) | Out-Null
  }
})

$script:BrowseButton.Add_Click({
  Add-Type -AssemblyName System.Windows.Forms
  $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
  $dialog.Description = 'Выберите папку с фотографиями'
  $dialog.ShowNewFolderButton = $false
  if ($script:FolderBox.Text -and (Test-Path -LiteralPath $script:FolderBox.Text)) { $dialog.SelectedPath = $script:FolderBox.Text }
  if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
    $script:FolderBox.Text = $dialog.SelectedPath
    $script:RecoveryFolder = $dialog.SelectedPath
    Refresh-RecycleBinFolders $script:RecoveryFolder
    Show-CachedFolderRows $dialog.SelectedPath
  }
})

$script:FolderBox.Add_LostFocus({
  $path=$script:FolderBox.Text.Trim()
  if (Test-Path -LiteralPath $path -PathType Container) {
    $script:RecoveryFolder=$path
    Refresh-RecycleBinFolders $path
  }
  Update-ReportSummary
})

$script:FolderBox.Add_KeyDown({
  param($sender,$e)
  if ($e.Key -ne [System.Windows.Input.Key]::Enter) { return }
  $path=$script:FolderBox.Text.Trim()
  if (Test-Path -LiteralPath $path -PathType Container) {
    $e.Handled=$true; $script:RecoveryFolder=$path; Refresh-RecycleBinFolders $path; Show-CachedFolderRows $path
  }
})

$script:RecentFoldersCombo.Add_SelectionChanged({
  $recent = $script:RecentFoldersCombo.SelectedItem
  if (!$recent -or !$recent.Path) { return }
  $path = [string]$recent.Path
  $script:RecentFoldersCombo.SelectedItem = $null
  $script:RecoveryFolder = $path
  $script:FolderBox.Text = $path
  Refresh-RecycleBinFolders $path
  if (Test-Path -LiteralPath $path -PathType Container) { Show-CachedFolderRows $path }
  else {
    $script:ReportGrid.ItemsSource=$null; $script:ReportView=$null; $script:PreviewImage.Source=$null; $script:DetailText.Text=''
    $script:State=$null; $script:DeleteButton.IsEnabled=$false
    $script:ClearMarksButton.IsEnabled=$false
    Set-Status 'Исходная папка отсутствует; найденные в Корзине файлы можно восстановить.'
  }
})

$script:RestoreButton.Add_Click({
  $root=$script:RecoveryFolder
  if (!$root) { return }
  $matches=@(Get-RecycleBinRecords | Where-Object { Test-PathWithinFolder $_.OriginalPath $root })
  if (!$matches.Count) { Refresh-RecycleBinFolders $root; Set-Status 'В Корзине Windows больше нет файлов для этой папки.'; return }
  $answer=[System.Windows.MessageBox]::Show($script:Window,"Восстановить $($matches.Count) элементов в исходные папки?`n`nСуществующие файлы не будут перезаписаны.",'Восстановление из Корзины',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Question)
  if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
  $restored=0; $skipped=0
  foreach($record in $matches) {
    try {
      if (Test-Path -LiteralPath $record.OriginalPath) { $skipped++; continue }
      $parent=[IO.Path]::GetDirectoryName($record.OriginalPath)
      if ($parent -and !(Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
      $restoreVerb=$null
      foreach($verb in $record.Item.Verbs()) {
        $verbName=([string]$verb.Name).Replace('&','').Trim()
        if ($verbName -match '(?i)restore|восстанов') { $restoreVerb=$verbName; break }
      }
      if (!$restoreVerb) { throw 'Команда восстановления недоступна для элемента Корзины' }
      $record.Item.InvokeVerb($restoreVerb)
      for($attempt=0; $attempt -lt 20 -and !(Test-Path -LiteralPath $record.OriginalPath); $attempt++) { Start-Sleep -Milliseconds 100 }
      if (Test-Path -LiteralPath $record.OriginalPath) { $restored++ } else { $skipped++ }
    } catch { $skipped++ }
  }
  Refresh-RecycleBinFolders $root
  Set-Status ("Восстановлено: $restored · пропущено: $skipped")
  [System.Windows.MessageBox]::Show($script:Window,"Восстановлено: $restored`nПропущено: $skipped",'Результат восстановления',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null
})

$script:AnalyzeButton.Add_Click({
  try {
  $root = $script:FolderBox.Text.Trim()
  if (!(Test-Path -LiteralPath $root -PathType Container)) { [System.Windows.MessageBox]::Show('Выберите существующую папку.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning) | Out-Null; return }
  $selectedKinds = @(); if ($script:RawCheck.IsChecked) { $selectedKinds += 'RAW' }; if ($script:JpegCheck.IsChecked) { $selectedKinds += 'JPEG' }; if ($script:OtherCheck.IsChecked) { $selectedKinds += 'OTHER' }
  if (!$selectedKinds.Count) { [System.Windows.MessageBox]::Show('Выберите хотя бы одну группу форматов.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning) | Out-Null; return }
  $recursive = [bool]$script:RecurseCheck.IsChecked
  try {
    if ($recursive) { $all = [IO.Directory]::EnumerateFiles($root,'*',[IO.SearchOption]::AllDirectories) } else { $all = [IO.Directory]::EnumerateFiles($root,'*',[IO.SearchOption]::TopDirectoryOnly) }
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($file in $all) { $kind = Get-ExtensionKind ([IO.Path]::GetExtension($file)); if ($kind -and $selectedKinds -contains $kind) { $files.Add($file) } }
  } catch { [System.Windows.MessageBox]::Show(('Не удалось прочитать папку: ' + $_.Exception.Message),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Error) | Out-Null; return }
  if ($files.Count -eq 0) { [System.Windows.MessageBox]::Show('В выбранной папке не найдены файлы выбранных форматов.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null; return }
  $script:ReportGrid.ItemsSource = $null; $script:ReportView=$null; $script:ReportGrid.IsReadOnly = $true; $script:PreviewImage.Source = $null; $script:DetailText.Text = ''
  Reset-ProcessingMarkerIndex
  New-Item -ItemType Directory -Force -Path $script:CacheRoot | Out-Null
  $options = Get-CurrentScanOptions
  $collection = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
  $script:State = @{Root=$options.Root;Files=$files;Index=0;Results=$collection;Rows=$collection;Running=$true;Complete=$false;Options=$options;PrimaryRecommendationsApplied=$false;CachedPreviewCount=0;PendingAnalysis=$null;WorkerProcess=$null;WorkerProcessed=0}
  Reset-ProcessingMarkerIndex
  Set-ReportRows $collection
  $script:Progress.Minimum = 0; $script:Progress.Maximum = $files.Count; $script:Progress.Value = 0
  $script:AnalyzeButton.IsEnabled = $false; $script:StopButton.IsEnabled = $true; $script:DeleteButton.IsEnabled = $false
  $script:FolderBox.IsEnabled = $false; $script:BrowseButton.IsEnabled = $false; $script:RecentFoldersCombo.IsEnabled = $false
  Set-ScanControlsEnabled $false
  $script:CountText.Text = 'Файлов: 0'; Set-Status ("Найдено файлов: {0}" -f $files.Count); Set-SleepBlock $true; $script:Timer.Start()
  } catch {
    Set-SleepBlock $false
    $message = Write-AppError 'start-analysis' $_
    $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false; $script:FolderBox.IsEnabled = $true; $script:BrowseButton.IsEnabled = $true; $script:RecentFoldersCombo.IsEnabled = $true; Set-ScanControlsEnabled $true
    Set-Status ('Не удалось начать анализ: ' + $message)
    [System.Windows.MessageBox]::Show(('Не удалось начать анализ:`n' + $message + "`n`nПодробности записаны в " + (Join-Path $env:LOCALAPPDATA 'CleanPhotos\Logs\CleanPhotos.log')),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Error) | Out-Null
  }
})

$script:StopButton.Add_Click({
  if ($script:State -and $script:State.CacheLoading) {
    $script:CacheScanTimer.Stop()
    $scan=$script:CacheScan
    if ($scan) { Set-CachedFolderInfo $scan.Root $scan.Rows.Count $scan.Index }
    $script:CacheScan=$null; $script:State.Running=$false; $script:State.CacheLoading=$false; $script:State.Complete=$false
    Set-SleepBlock $false
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true; $script:RecentFoldersCombo.IsEnabled=$true; Set-ScanControlsEnabled $true
    Set-Status 'Проверка кэша остановлена. Удаление по этим строкам недоступно.'; return
  }
  $script:Timer.Stop()
  if ($script:State -and $script:State.PendingAnalysis) {
    Add-SkippedAnalysisRow $script:State $script:State.PendingAnalysis 'Остановлено' 'Анализ остановлен пользователем; файл оставлен без рекомендации об удалении.'
    $script:State.PendingAnalysis=$null
  }
  Stop-PreviewWorker
  $script:VisionTimer.Stop()
  if ($script:State -and $script:State.VisionProcess -and !$script:State.VisionProcess.HasExited) { try { $script:State.VisionProcess.Kill() } catch {} }
  if ($script:State) { $script:State.Running = $false; if ($script:State.CachedPreviewCount -gt 0) { Set-CachedFolderInfo $script:State.Root $script:State.CachedPreviewCount $script:State.Files.Count } }
  $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false
  if ($script:State -and $script:State.Results.Count -gt 0) { $script:State.Complete=$false; $script:State.VisionComplete=$false; Complete-Analysis; Set-Status 'Анализ остановлен; удаление по неполному анализу заблокировано.' }
  else { Set-SleepBlock $false; $script:FolderBox.IsEnabled=$true; $script:BrowseButton.IsEnabled=$true; $script:RecentFoldersCombo.IsEnabled=$true; Set-ScanControlsEnabled $true; Set-Status 'Анализ остановлен.' }
})

$script:ReportGrid.Add_SelectionChanged({
  $row = $script:ReportGrid.SelectedItem
  if (!$row) { return }
  $script:DetailText.Text = "Путь: $($row.Path)`nФормат: $($row.Kind) · $($row.Width) × $($row.Height)`nОценка резкости: $($row.SharpnessText)`nВремя съёмки: $($row.CaptureTime)`nПричина: $($row.Reason)"
  if ($row.PreviewPath -and (Test-Path -LiteralPath $row.PreviewPath)) {
    try { $bmp = New-Object Windows.Media.Imaging.BitmapImage; $bmp.BeginInit(); $bmp.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad; $bmp.UriSource = [Uri]$row.PreviewPath; $bmp.EndInit(); $bmp.Freeze(); $script:PreviewImage.Source = $bmp } catch { $script:PreviewImage.Source = $null }
  } else { $script:PreviewImage.Source = $null }
})

$script:ReportFilter.Add_SelectionChanged({ Refresh-ReportRows })
$script:AnalysisSettingsButton.Add_Click({ Show-AnalysisOptionsDialog; Update-ReportSummary })
foreach ($control in @($script:RecurseCheck,$script:RawCheck,$script:JpegCheck,$script:OtherCheck)) { $control.Add_Click({ Update-ReportSummary }) }

$script:ReportGrid.Add_PreviewMouseWheel({
  param($sender,$e)
  $viewer=Find-VisualChildOfType $sender ([System.Windows.Controls.ScrollViewer])
  if (!$viewer) { return }
  $e.Handled=$true
  $offset=$viewer.VerticalOffset - ($e.Delta / 120.0 * 3.0)
  $viewer.ScrollToVerticalOffset([Math]::Max(0,[Math]::Min($viewer.ScrollableHeight,$offset)))
})

$script:ReportGrid.Add_CellEditEnding({
  [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Refresh-ReportRows; Update-ReportSummary; Save-AnalysisReport | Out-Null })
})

$script:ClearMarksButton.Add_Click({
  foreach ($row in $script:State.Rows) {
    if ($row.DeleteCandidate -and $row.Status -notlike 'Защищён*') { $row.Status='Оставить'; $row.Reason='Отметка снята пользователем' }
    $row.DeleteCandidate = $false
  }
  Save-AnalysisReport | Out-Null
  Refresh-ReportRows; $script:DeleteButton.IsEnabled = $false; $script:CountText.Text = "Файлов: $($script:State.Rows.Count) · отмечено: 0 · защищено: $(@($script:State.Rows | Where-Object IsProcessingProtected).Count)"
})

$script:ClearCacheButton.Add_Click({
  if ($script:State -and $script:State.Running) { [System.Windows.MessageBox]::Show('Сначала остановите или завершите анализ.','Очистка кэша',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null; return }
  $bytes = [long]0
  if (Test-Path -LiteralPath $script:CacheRoot) { $bytes = (Get-ChildItem -LiteralPath $script:CacheRoot -File -Recurse -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum }
  $answer = [System.Windows.MessageBox]::Show("Удалить сохранённые превью и результаты анализа?`nРазмер кэша: $([math]::Round($bytes/1MB,1)) МБ`n`nФотофайлы это не затронет; отчёт текущего анализа закроется.",'Очистить кэш',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Warning)
  if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
  $script:ReportGrid.ItemsSource = $null; $script:ReportView=$null; $script:PreviewImage.Source = $null; $script:DetailText.Text = ''
  if (Test-Path -LiteralPath $script:CacheRoot) { Remove-Item -LiteralPath $script:CacheRoot -Recurse -Force -ErrorAction SilentlyContinue }
  if (Test-Path -LiteralPath $script:CacheIndexPath) { Remove-Item -LiteralPath $script:CacheIndexPath -Force -ErrorAction SilentlyContinue }
  $script:RecentFolders.Clear()
  $script:State = $null; $script:DeleteButton.IsEnabled = $false; $script:ClearMarksButton.IsEnabled = $false
  $script:CountText.Text = 'Кэш и текущий отчёт очищены.'; Set-Status 'Кэш удалён. Фотофайлы не изменены.'; Update-CacheButton
})

$script:DeleteButton.Add_Click({
  if (!$script:State) { return }
  $current = Get-CurrentScanOptions
  if ($current.Root -ne $script:State.Options.Root -or $current.Recursive -ne $script:State.Options.Recursive -or $current.Kinds -ne $script:State.Options.Kinds -or $current.Exact -ne $script:State.Options.Exact -or $current.Series -ne $script:State.Options.Series -or $current.Blur -ne $script:State.Options.Blur -or $current.FaceEyes -ne $script:State.Options.FaceEyes -or $current.BirdEyes -ne $script:State.Options.BirdEyes -or $current.Strictness -ne $script:State.Options.Strictness) {
    Show-AppNotice 'Параметры изменились' 'Запустите анализ заново перед удалением.'
    return
  }
  if (!$script:State.Complete) { Show-AppNotice 'Анализ не завершён' 'Запустите анализ заново и дождитесь завершения.'; return }
  $marked = @($script:State.Rows | Where-Object DeleteCandidate)
  if (!$marked.Count) { return }
  $total = ($marked | Measure-Object Length -Sum).Sum
  $deleteOptions=Show-DeleteDialog $marked ([long]$total) ([bool]$script:RecurseCheck.IsChecked)
  if (!$deleteOptions) { return }
  Reset-ProcessingMarkerIndex
  $script:DeletionState = @{
    Rows=$marked; Index=0; Deleted=0; Freed=[long]0; Skipped=0; Permanent=[bool]$deleteOptions.Permanent
    Root=$script:State.Root; RemoveEmpty=[bool]$deleteOptions.RemoveEmpty; Recursive=[bool]$script:RecurseCheck.IsChecked; CleanupStarted=$false
  }
  $script:State.Running = $true
  $script:DeleteButton.IsEnabled = $false; $script:DeleteButton.Content = 'Удаление…'
  $script:AnalyzeButton.IsEnabled = $false; $script:ClearCacheButton.IsEnabled = $false
  $script:ClearMarksButton.IsEnabled = $false; $script:ReportGrid.IsReadOnly = $true
  $script:FolderBox.IsEnabled = $false; $script:BrowseButton.IsEnabled = $false; $script:RecentFoldersCombo.IsEnabled = $false
  Set-ScanControlsEnabled $false
  Set-SleepBlock $true
  $script:Progress.Minimum = 0
  $script:Progress.Maximum = [Math]::Max(1,$marked.Count)
  $script:Progress.Value = 0
  $script:Progress.IsIndeterminate = $false
  $script:CountText.Text = "Удаление: 0/$($marked.Count) · успешно: 0 · пропущено: 0"
  Set-Status ("Удаление 0/{0}…" -f $marked.Count)
  $script:DeleteTimer.Start()
})

$script:DeleteTimer.Add_Tick({
  $work = $script:DeletionState
  if (!$work) { $script:DeleteTimer.Stop(); return }
  if ($work.Index -lt $work.Rows.Count) {
    $row = $work.Rows[$work.Index]; $work.Index++
    try {
      $blockReason=Get-DeletionBlockReason $row
      if ($blockReason -eq 'missing') { $work.Skipped++; $row.DeleteCandidate=$false; $row.Status='Файл не найден'; $row.Reason='Файл уже отсутствует; рекомендация снята' }
      elseif ($blockReason -eq 'changed') { $work.Skipped++; $row.DeleteCandidate=$false; $row.Status='Изменён после анализа'; $row.Reason='Файл изменился после проверки; рекомендация снята, выполните анализ заново' }
      elseif ($blockReason -like 'protected:*') {
        $work.Skipped++; $row.DeleteCandidate=$false; $row.IsProcessingProtected=$true
        $row.HasXmp=($blockReason -like '*XMP*'); $row.ProtectionMarkers=@($blockReason.Substring(10))
        $row.Status='Защищён от удаления'; $row.Reason='После анализа найден маркер обработки: '+$blockReason.Substring(10)
      }
      else {
          if ($work.Permanent) { Remove-Item -LiteralPath $row.Path -Force }
          else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($row.Path,[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) }
          $work.Deleted++; $work.Freed += $row.Length; $row.DeleteCandidate = $false; $row.Status = 'Удалён'; $row.Reason = 'Удалён пользователем после подтверждения'
          foreach ($cachedFile in @($row.PreviewPath,$row.CacheMetadataPath)) { if ($cachedFile -and (Test-Path -LiteralPath $cachedFile)) { Remove-Item -LiteralPath $cachedFile -Force -ErrorAction SilentlyContinue } }
      }
    } catch { $work.Skipped++; $row.DeleteCandidate=$false; $row.Status = 'Ошибка удаления'; $row.Reason = $_.Exception.Message }
    $script:Progress.Value = $work.Index
    $script:CountText.Text = "Удаление: $($work.Index)/$($work.Rows.Count) · успешно: $($work.Deleted) · пропущено: $($work.Skipped)"
    Set-Status ("Удаление {0}/{1}: {2}" -f $work.Index,$work.Rows.Count,$row.Name)
    return
  }

  if ($work.RemoveEmpty -and $work.Recursive -and !$work.CleanupStarted) {
    $work.CleanupStarted = $true
    $script:Progress.IsIndeterminate = $true
    Set-Status 'Удаление файлов завершено; убираются пустые подпапки…'
    return
  }
  $script:DeleteTimer.Stop()
  if ($work.RemoveEmpty -and $work.Recursive) {
    Set-Status 'Удаление завершено; убираются пустые подпапки…'
    $dirs = @(Get-ChildItem -LiteralPath $work.Root -Directory -Recurse -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending)
    foreach ($dir in $dirs) { try { if (@(Get-ChildItem -LiteralPath $dir.FullName -Force -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $dir.FullName -Force } } catch {} }
  }
  $script:State.Running = $false
  $script:DeletionState = $null
  $script:DeleteButton.Content = 'Удалить отмеченные…'
  $script:AnalyzeButton.IsEnabled = $true; $script:ClearCacheButton.IsEnabled = $true
  $script:FolderBox.IsEnabled = $true; $script:BrowseButton.IsEnabled = $true; $script:RecentFoldersCombo.IsEnabled = $true
  $script:ReportGrid.IsReadOnly = $false; $script:ClearMarksButton.IsEnabled = ($script:State.Rows.Count -gt 0)
  Set-ScanControlsEnabled $true
  $script:Progress.IsIndeterminate = $false; $script:Progress.Value = $script:Progress.Maximum
  Refresh-ReportRows; $remaining = @($script:State.Rows | Where-Object DeleteCandidate).Count; $script:DeleteButton.IsEnabled = ($remaining -gt 0 -and $script:State.Complete)
  Refresh-RecycleBinFolders $work.Root
  Update-CacheButton
  $script:CountText.Text = "Удалено: $($work.Deleted) · пропущено/ошибка: $($work.Skipped) · освобождено: $([math]::Round($work.Freed/1MB,1)) МБ"
  $reportPath=Save-AnalysisReport
  if ($reportPath) { Set-Status ('Обработка завершена. Отчёт обновлён: ' + $reportPath) } else { Set-Status 'Обработка завершена; не удалось обновить CSV-отчёт.' }
  Set-SleepBlock $false
  Show-DeleteResultDialog $work.Deleted $work.Skipped $work.Freed
})

$script:Window.Add_Closing({
  try { $script:Timer.Stop() } catch {}
  try { Stop-PreviewWorker } catch {}
  try { $script:CacheScanTimer.Stop() } catch {}
  try { $script:VisionTimer.Stop() } catch {}
  try { $script:DeleteTimer.Stop() } catch {}
  try { Set-SleepBlock $false } catch {}
})

$script:Window.Add_ContentRendered({
  [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Update-CacheButton },[Windows.Threading.DispatcherPriority]::Background)
  [void]$script:Window.Dispatcher.BeginInvoke([Action]{
    try { Refresh-RecycleBinFolders '' }
    catch { Write-AppError 'startup-recycle-scan' $_ | Out-Null }
  },[Windows.Threading.DispatcherPriority]::ApplicationIdle)
})

$script:Window.Dispatcher.add_UnhandledException({
  try {
    $eventArgs = $args[1]
    $message = Write-AppError 'dispatcher' $eventArgs.Exception
    Set-SleepBlock $false
    $eventArgs.Handled = $true
    Set-Status ('Ошибка интерфейса: ' + $message)
    [System.Windows.MessageBox]::Show(('Ошибка интерфейса:`n' + $message + "`n`nПодробности записаны в " + (Join-Path $env:LOCALAPPDATA 'CleanPhotos\Logs\CleanPhotos.log')),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Error) | Out-Null
  } catch {}
})

$script:Window.ShowDialog() | Out-Null
