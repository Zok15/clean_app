# SPDX-License-Identifier: GPL-3.0-only
param()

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
using System.Windows.Data;
using System.Windows.Media.Imaging;

public sealed class CleanPreviewResult {
  public string PreviewPath;
  public string Error;
  public double Sharpness;
  public ulong PerceptualHash;
  public int Width;
  public int Height;
  public DateTime? CaptureTime;
}

public static class CleanPhotoCore {
  private static readonly byte[] rawBuffer = new byte[16 * 1024 * 1024];
  public static CleanPreviewResult Analyze(string path, string previewPath, bool raw) {
    try {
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
          using (Bitmap preview = Resize(image, 1000)) preview.Save(previewPath, ImageFormat.Jpeg);
          return new CleanPreviewResult { PreviewPath = previewPath, Sharpness = sharpness, PerceptualHash = hash, Width = width, Height = height, CaptureTime = capture };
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
      MemoryStream result = new MemoryStream(data, bestStart, bestLength, false);
      try { return Image.FromStream(result, true, true); }
      catch { result.Dispose(); throw; }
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

public sealed class CleanPreviewPathConverter : IValueConverter {
  public object Convert(object value, Type targetType, object parameter, CultureInfo culture) {
    string path = value as string;
    if (String.IsNullOrEmpty(path) || !File.Exists(path)) return null;
    try {
      BitmapImage bitmap = new BitmapImage();
      bitmap.BeginInit();
      bitmap.CacheOption = BitmapCacheOption.OnLoad;
      bitmap.DecodePixelWidth = 164;
      bitmap.UriSource = new Uri(Path.GetFullPath(path), UriKind.Absolute);
      bitmap.EndInit();
      bitmap.Freeze();
      return bitmap;
    } catch { return null; }
  }
  public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) { return Binding.DoNothing; }
}
'@

$wpfReferences = @([Windows.Media.Imaging.BitmapImage].Assembly.Location,[Windows.Data.Binding].Assembly.Location,[Windows.FrameworkElementFactory].Assembly.Location,[Windows.DependencyObject].Assembly.Location,[Windows.Markup.XamlReader].Assembly.Location,[System.Windows.Markup.IUriContext].Assembly.Location) | Select-Object -Unique
Add-Type -TypeDefinition $coreSource -ReferencedAssemblies (@('System.dll','System.Drawing.dll','System.Core.dll') + $wpfReferences)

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
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="220"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <TextBox x:Name="FolderBox" Grid.Row="0" Grid.Column="0" Height="30" VerticalContentAlignment="Center" Margin="0,0,8,0"/>
        <ComboBox x:Name="RecentFoldersCombo" Grid.Row="0" Grid.Column="1" Height="30" VerticalContentAlignment="Center" Margin="0,0,8,0" DisplayMemberPath="Display" ToolTip="Папки, для которых Clean Photos сохранил превью"/>
        <Button x:Name="BrowseButton" Grid.Row="0" Grid.Column="2" Content="Выбрать папку…" Padding="12,4"/>
        <WrapPanel Grid.Row="1" Grid.ColumnSpan="2" Margin="0,8,0,0">
          <CheckBox x:Name="RecurseCheck" Content="Проверять подпапки" IsChecked="True" Margin="0,0,20,0"/>
          <CheckBox x:Name="RawCheck" Content="RAW" IsChecked="True" Margin="0,0,12,0"/>
          <CheckBox x:Name="JpegCheck" Content="JPEG" Margin="0,0,12,0"/>
          <CheckBox x:Name="OtherCheck" Content="Другие изображения" Margin="0,0,20,0"/>
          <CheckBox x:Name="ExactCheck" Content="Точные дубли" IsChecked="True" Margin="0,0,12,0"/>
          <CheckBox x:Name="SeriesCheck" Content="Слабые варианты серий" IsChecked="True" Margin="0,0,12,0"/>
          <CheckBox x:Name="BlurCheck" Content="Проверить смаз" IsChecked="True"/>
          <CheckBox x:Name="FaceEyesCheck" Content="Фокус на глазах в портретах" IsChecked="True" Margin="12,0,12,0"/>
          <CheckBox x:Name="BirdEyesCheck" Content="Фокус на глазах птиц" IsChecked="True"/>
        </WrapPanel>
        <WrapPanel Grid.Row="2" Grid.ColumnSpan="2" Margin="0,8,0,0" VerticalAlignment="Center">
          <TextBlock Text="Строгость:" VerticalAlignment="Center" Margin="0,0,6,0"/>
          <ComboBox x:Name="StrictCombo" Width="150" SelectedIndex="1" Margin="0,0,20,0"><ComboBoxItem Content="Осторожно"/><ComboBoxItem Content="Обычно"/><ComboBoxItem Content="Строго"/></ComboBox>
          <CheckBox x:Name="PermanentCheck" Content="Безвозвратно удалить" Margin="0,0,18,0"/>
          <CheckBox x:Name="EmptyFoldersCheck" Content="Удалить опустевшие подпапки"/>
        </WrapPanel>
      </Grid>
    </GroupBox>
    <DockPanel Grid.Row="2" Margin="0,0,0,8">
      <StackPanel Orientation="Horizontal" DockPanel.Dock="Left">
        <Button x:Name="AnalyzeButton" Content="Начать анализ" Padding="14,7" Background="#146C94" Foreground="White" FontWeight="SemiBold" Margin="0,0,8,0"/>
        <Button x:Name="StopButton" Content="Остановить" Padding="14,7" IsEnabled="False" Margin="0,0,8,0"/>
        <Button x:Name="SaveButton" Content="Сохранить отчёт…" Padding="14,7" IsEnabled="False"/>
      </StackPanel>
      <ProgressBar x:Name="Progress" Height="22" Width="210" IsIndeterminate="False" DockPanel.Dock="Right" Margin="8,0,0,0"/>
      <TextBlock x:Name="StatusText" Text="Выберите папку и параметры." VerticalAlignment="Center" Margin="12,0,0,0" Foreground="#536273"/>
    </DockPanel>
    <Grid Grid.Row="3">
      <Grid.ColumnDefinitions><ColumnDefinition Width="2.1*"/><ColumnDefinition Width="10"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions>
      <DataGrid x:Name="ReportGrid" Grid.Column="0" AutoGenerateColumns="False" IsReadOnly="False" CanUserAddRows="False" SelectionMode="Extended" SelectionUnit="FullRow" HeadersVisibility="Column" GridLinesVisibility="Horizontal" Background="White" RowHeight="66" EnableRowVirtualization="True">
        <DataGrid.Columns>
          <DataGridTemplateColumn Header="Превью" Width="94" IsReadOnly="True">
            <DataGridTemplateColumn.CellTemplate><DataTemplate><Image Source="{Binding PreviewPath}" Width="82" Height="56" Stretch="Uniform"/></DataTemplate></DataGridTemplateColumn.CellTemplate>
          </DataGridTemplateColumn>
          <DataGridCheckBoxColumn Header="Удалить" Binding="{Binding DeleteCandidate, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Width="60"/>
          <DataGridTextColumn Header="Статус" Binding="{Binding Status}" Width="115" IsReadOnly="True"/>
          <DataGridTextColumn Header="Файл" Binding="{Binding Name}" Width="170" IsReadOnly="True"/>
          <DataGridTextColumn Header="Оценка резкости" Binding="{Binding SharpnessText}" Width="105" IsReadOnly="True"/>
          <DataGridTextColumn Header="Причина" Binding="{Binding Reason}" Width="*" IsReadOnly="True"/>
        </DataGrid.Columns>
      </DataGrid>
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
        <Button x:Name="KeepSelectedButton" Content="Оставить выбранные" Padding="12,6" IsEnabled="False" Margin="0,0,8,0"/>
        <Button x:Name="ClearMarksButton" Content="Снять все отметки" Padding="12,6" IsEnabled="False" Margin="0,0,8,0"/>
        <Button x:Name="ClearCacheButton" Content="Очистить кэш…" Padding="12,6"/>
      </StackPanel>
      <TextBlock x:Name="CountText" Text="Отчёт ещё не сформирован." VerticalAlignment="Center" Margin="14,0,0,0" Foreground="#536273"/>
      <Button x:Name="DeleteButton" DockPanel.Dock="Right" Content="Удалить отмеченные…" Padding="16,7" Background="#A33A3A" Foreground="White" FontWeight="SemiBold" IsEnabled="False"/>
    </DockPanel>
  </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)
$names = 'FolderBox RecentFoldersCombo BrowseButton RecurseCheck RawCheck JpegCheck OtherCheck ExactCheck SeriesCheck BlurCheck FaceEyesCheck BirdEyesCheck StrictCombo PermanentCheck EmptyFoldersCheck AnalyzeButton StopButton SaveButton Progress StatusText ReportGrid PreviewImage DetailText KeepSelectedButton ClearMarksButton ClearCacheButton CountText DeleteButton'.Split(' ')
foreach ($name in $names) { Set-Variable -Scope Script -Name $name -Value $script:Window.FindName($name) }
$previewFactory = [Windows.FrameworkElementFactory]::new([Windows.Controls.Image])
$previewFactory.SetValue([Windows.Controls.Image]::WidthProperty,[double]82)
$previewFactory.SetValue([Windows.Controls.Image]::HeightProperty,[double]56)
$previewFactory.SetValue([Windows.Controls.Image]::StretchProperty,[Windows.Media.Stretch]::Uniform)
$previewBinding = New-Object Windows.Data.Binding('PreviewPath')
$previewBinding.Converter = New-Object CleanPreviewPathConverter
$previewFactory.SetBinding([Windows.Controls.Image]::SourceProperty,$previewBinding)
$previewTemplate = New-Object Windows.DataTemplate
$previewTemplate.VisualTree = $previewFactory
$script:ReportGrid.Columns[0].CellTemplate = $previewTemplate
$script:CacheRoot = Join-Path $env:LOCALAPPDATA 'CleanPhotos\PreviewCache'
$script:CacheIndexPath = Join-Path $env:LOCALAPPDATA 'CleanPhotos\CacheIndex.json'
$script:LegacyRecentPath = Join-Path $env:LOCALAPPDATA 'CleanPhotos\Settings.json'
$script:RecentFolders = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
$script:RecentFoldersCombo.ItemsSource = $script:RecentFolders
Remove-Item -LiteralPath $script:LegacyRecentPath -Force -ErrorAction SilentlyContinue
$script:State = $null
$script:Timer = New-Object Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(20)
$script:VisionTimer = New-Object Windows.Threading.DispatcherTimer
$script:VisionTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:CacheScanTimer = New-Object Windows.Threading.DispatcherTimer
$script:CacheScanTimer.Interval = [TimeSpan]::FromMilliseconds(15)

function Set-Status([string]$text) { $script:StatusText.Text = $text }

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
  $protected = @($rows | Where-Object HasXmp).Count
  $script:CountText.Text = "Файлов: $($rows.Count) · отмечено: $marked · защищено XMP: $protected"
  $script:DeleteButton.IsEnabled = ($marked -gt 0 -and $script:State.Complete)
}

function Get-CurrentScanOptions {
  $kinds = @(); if ($script:RawCheck.IsChecked) { $kinds += 'RAW' }; if ($script:JpegCheck.IsChecked) { $kinds += 'JPEG' }; if ($script:OtherCheck.IsChecked) { $kinds += 'OTHER' }
  return [pscustomobject]@{
    Root=[IO.Path]::GetFullPath($script:FolderBox.Text.Trim())
    Recursive=[bool]$script:RecurseCheck.IsChecked
    Kinds=($kinds -join ',')
    Exact=[bool]$script:ExactCheck.IsChecked
    Series=[bool]$script:SeriesCheck.IsChecked
    Blur=[bool]$script:BlurCheck.IsChecked
    FaceEyes=[bool]$script:FaceEyesCheck.IsChecked
    BirdEyes=[bool]$script:BirdEyesCheck.IsChecked
    Strictness=$script:StrictCombo.Text
  }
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

function Read-CachedAnalysis([string]$key) {
  $paths = Get-CachePaths $key
  if (!(Test-Path -LiteralPath $paths.Preview -PathType Leaf) -or !(Test-Path -LiteralPath $paths.Metadata -PathType Leaf)) { return $null }
  try {
    $metadata = Get-Content -LiteralPath $paths.Metadata -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($metadata.CacheKey -ne $key -or $null -eq $metadata.PerceptualHash) { return $null }
    $capture = $null
    if ($metadata.CaptureTime) { $capture = [datetime]::Parse($metadata.CaptureTime,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind) }
    return [pscustomobject]@{
      PreviewPath=$paths.Preview; Error=''; Sharpness=[double]$metadata.Sharpness
      PerceptualHash=[UInt64]::Parse($metadata.PerceptualHash,[Globalization.NumberStyles]::HexNumber)
      Width=[int]$metadata.Width; Height=[int]$metadata.Height; CaptureTime=$capture; CacheKey=$key; CacheMetadataPath=$paths.Metadata
      CacheHit=$true
    }
  } catch { return $null }
}

function Save-CacheIndex {
  try {
    $folder = Split-Path -Parent $script:CacheIndexPath
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    @{CachedFolders=@($script:RecentFolders | ForEach-Object { [pscustomobject]@{Path=$_.Path;CacheCount=$_.CacheCount;TotalCount=$_.TotalCount;LastCached=$_.LastCached} })} |
      ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:CacheIndexPath -Encoding UTF8
  } catch { Write-AppError 'save-cache-index' $_ | Out-Null }
}

function Set-CachedFolderInfo([string]$path,[int]$cacheCount,[int]$totalCount) {
  if ([string]::IsNullOrWhiteSpace($path)) { return }
  try { $path=[IO.Path]::GetFullPath($path) } catch { return }
  for ($i=$script:RecentFolders.Count-1; $i -ge 0; $i--) {
    if ([string]::Equals($script:RecentFolders[$i].Path,$path,[StringComparison]::OrdinalIgnoreCase)) { $script:RecentFolders.RemoveAt($i) }
  }
  if ($cacheCount -le 0) { Save-CacheIndex; return }
  $lastCached=(Get-Date).ToString('o',[Globalization.CultureInfo]::InvariantCulture)
  $script:RecentFolders.Insert(0,[pscustomobject]@{Path=$path;CacheCount=$cacheCount;TotalCount=$totalCount;LastCached=$lastCached;Display=("✓ кэш $cacheCount/$totalCount · " + $path)})
  while ($script:RecentFolders.Count -gt 10) { $script:RecentFolders.RemoveAt($script:RecentFolders.Count-1) }
  Save-CacheIndex
}

function Load-CachedFolders {
  if (!(Test-Path -LiteralPath $script:CacheIndexPath -PathType Leaf)) { return }
  try {
    $index = Get-Content -LiteralPath $script:CacheIndexPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($item in @($index.CachedFolders)) {
      if ([string]::IsNullOrWhiteSpace([string]$item.Path)) { continue }
      $cacheCount=[int]$item.CacheCount; $totalCount=[int]$item.TotalCount
      if ($cacheCount -le 0 -or !(Test-Path -LiteralPath ([string]$item.Path) -PathType Container)) { continue }
      $script:RecentFolders.Add([pscustomobject]@{Path=[string]$item.Path;CacheCount=$cacheCount;TotalCount=$totalCount;LastCached=$item.LastCached;Display=("✓ кэш $cacheCount/$totalCount · " + [string]$item.Path)})
      if ($script:RecentFolders.Count -ge 10) { break }
    }
  } catch { Write-AppError 'load-cache-index' $_ | Out-Null }
}
Load-CachedFolders

function Write-CachedAnalysis([string]$key, $result) {
  if (!$result -or !$result.PreviewPath) { return $null }
  $paths = Get-CachePaths $key
  $captureText = if ($result.CaptureTime) { ([datetime]$result.CaptureTime).ToString('o',[Globalization.CultureInfo]::InvariantCulture) } else { '' }
  $metadata = [pscustomobject]@{
    CacheKey=$key; Sharpness=[double]$result.Sharpness; PerceptualHash=([UInt64]$result.PerceptualHash).ToString('X16')
    Width=[int]$result.Width; Height=[int]$result.Height; CaptureTime=$captureText
  }
  $metadata | ConvertTo-Json -Compress | Set-Content -LiteralPath $paths.Metadata -Encoding UTF8
  return $paths.Metadata
}

function Update-CacheButton {
  $bytes = [long]0
  if (Test-Path -LiteralPath $script:CacheRoot) {
    try { $bytes = (Get-ChildItem -LiteralPath $script:CacheRoot -File -Recurse -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch {}
  }
  $script:ClearCacheButton.Content = 'Очистить кэш (' + ([math]::Round($bytes / 1MB,1)) + ' МБ)…'
}
Update-CacheButton

function Test-HasXmp([string]$path) {
  $sidecar = [IO.Path]::ChangeExtension($path, '.xmp')
  return (Test-Path -LiteralPath $sidecar -PathType Leaf)
}

function Get-FileNumber([string]$name) {
  if ($name -match '(\d+)') { try { return [long]$Matches[1] } catch {} }
  return $null
}

function Show-CachedFolderRows([string]$root) {
  try {
    $root = [IO.Path]::GetFullPath($root)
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
    $script:CacheScan=@{Root=$root;Files=$files;Index=0;Rows=$rows;Kinds=$kinds}
    $script:ReportGrid.ItemsSource=$rows
    $script:ReportGrid.IsReadOnly=$true
    $script:State=@{Root=$root;Rows=$rows;Results=$rows;Running=$true;Complete=$false;IsCachedPreview=$true;CacheLoading=$true}
    $script:PreviewImage.Source=$null; $script:DetailText.Text=''
    $script:DeleteButton.IsEnabled=$false; $script:SaveButton.IsEnabled=$false
    $script:KeepSelectedButton.IsEnabled=$false; $script:ClearMarksButton.IsEnabled=$false
    $script:Progress.Minimum=0; $script:Progress.Maximum=[Math]::Max(1,$files.Count); $script:Progress.Value=0; $script:Progress.IsIndeterminate=$false
    $script:AnalyzeButton.IsEnabled=$false; $script:StopButton.IsEnabled=$true; $script:BrowseButton.IsEnabled=$false; $script:FolderBox.IsEnabled=$false; $script:RecentFoldersCombo.IsEnabled=$false
    $script:CountText.Text="Проверка кэша: файлов $($files.Count)"
    Set-Status 'Проверяю кэш небольшими порциями…'
    $script:CacheScanTimer.Start()
  } catch {
    $message = Write-AppError 'load-folder-cache' $_
    Set-Status ('Не удалось показать кэш папки: ' + $message)
  }
}

$script:CacheScanTimer.Add_Tick({
  $scan=$script:CacheScan
  if (!$scan) { $script:CacheScanTimer.Stop(); return }
  try {
    $limit=[Math]::Min($scan.Index+8,$scan.Files.Count)
    while ($scan.Index -lt $limit) {
      $file=$scan.Files[$scan.Index]; $scan.Index++
      try {
        $info=Get-Item -LiteralPath $file
        $quickHash=[CleanPhotoCore]::QuickFingerprint($file)
        $cacheKey=Get-CacheKey $file $info $quickHash
        $result=Read-CachedAnalysis $cacheKey
        if (!$result) { continue }
        $hasXmp=Test-HasXmp $file
        $status=if($hasXmp){'Защищён XMP'}else{'В кэше'}
        $reason=if($hasXmp){'Найден одноимённый .xmp; исходник защищён'}else{'Превью и метрики загружены из кэша; рекомендации обновятся при запуске анализа'}
        $scan.Rows.Add([pscustomobject]@{
          Path=$file;Name=$info.Name;Directory=$info.DirectoryName;Extension=$info.Extension;Kind=(Get-ExtensionKind $info.Extension)
          Length=$info.Length;LastWriteTime=$info.LastWriteTime;PreviewPath=$result.PreviewPath
          Sharpness=[double]$result.Sharpness;SharpnessText=('{0:N1}' -f $result.Sharpness)
          Width=$result.Width;Height=$result.Height;PerceptualHash=[UInt64]$result.PerceptualHash;CaptureTime=$result.CaptureTime
          HasXmp=$hasXmp;QuickHash=$quickHash;CacheKey=$cacheKey;CacheMetadataPath=$result.CacheMetadataPath;CacheHit=$true
          Status=$status;Reason=$reason;DeleteCandidate=$false;GroupLabel='';FileHash=''
        })
      } catch { }
    }
    $script:Progress.Value=$scan.Index
    $script:CountText.Text="Проверка кэша: $($scan.Index) / $($scan.Files.Count) · найдено превью: $($scan.Rows.Count)"
    if ($scan.Index -lt $scan.Files.Count) { return }
    $script:CacheScanTimer.Stop()
    $script:State.Running=$false; $script:State.CacheLoading=$false; $script:State.Complete=$false
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true; $script:RecentFoldersCombo.IsEnabled=$true
    $script:SaveButton.IsEnabled=($scan.Rows.Count -gt 0)
    Set-CachedFolderInfo $scan.Root $scan.Rows.Count $scan.Files.Count
    if ($scan.Rows.Count -gt 0) { Set-Status ("Показан кэш: {0}. Нажмите «Начать анализ», чтобы обновить рекомендации." -f $scan.Rows.Count) }
    else { Set-Status 'Для этой папки подходящий кэш не найден. Нажмите «Начать анализ».' }
    $script:CacheScan=$null
  } catch {
    $script:CacheScanTimer.Stop()
    if ($script:State) { $script:State.Running=$false; $script:State.CacheLoading=$false }
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true; $script:RecentFoldersCombo.IsEnabled=$true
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
    $script:State.Rows | Select-Object Path,Name,Directory,Kind,Status,DeleteCandidate,Reason,GroupLabel,Sharpness,Width,Height,Length,HasXmp,CaptureTime,CacheHit | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
    Copy-Item -LiteralPath $path -Destination $latest -Force
    $script:State.ReportPath = $path
    $cachedCount = @($script:State.Rows | Where-Object { $_.PreviewPath -and (Test-Path -LiteralPath $_.PreviewPath -PathType Leaf) }).Count
    Set-CachedFolderInfo $script:State.Root $cachedCount $script:State.Rows.Count
    return $path
  } catch {
    Write-AppError 'save-analysis-report' $_ | Out-Null
    return $null
  }
}

function Complete-Analysis {
  $rows = @($script:State.Results)
  $valid = @($rows | Where-Object { $_.PreviewPath -and !$_.HasXmp })

  if ($script:State.Options.Exact -and $rows.Count -gt 1) {
    $lengthGroups = $valid | Group-Object Length | Where-Object Count -gt 1
    foreach ($lg in $lengthGroups) {
      foreach ($row in $lg.Group) {
        try { $row.FileHash = [CleanPhotoCore]::HashFile($row.Path) } catch { $row.Reason = 'Не удалось прочитать файл для точной проверки'; $row.Status = 'Проверить' }
      }
      foreach ($hg in ($lg.Group | Where-Object FileHash | Group-Object FileHash | Where-Object Count -gt 1)) {
        $keeper = $hg.Group | Sort-Object @{Expression='Sharpness';Descending=$true}, @{Expression='Length';Descending=$true} | Select-Object -First 1
        foreach ($row in $hg.Group) { if ($row.Path -ne $keeper.Path) { $row.Status = 'Точный дубль'; $row.Reason = 'Содержимое файла полностью совпадает с ' + $keeper.Name; $row.DeleteCandidate = $true; $row.GroupLabel = 'Точный дубль' } }
      }
    }
  }

  if ($script:State.Options.Series) {
    # Compare only within one directory. A matching timestamp across separate
    # folders must never turn unrelated keepers into one deletion series.
    $seriesKindGroups = @($valid | Where-Object { !$_.DeleteCandidate -and $_.PerceptualHash -ne 0 } | Group-Object { $_.Directory + '|' + $_.Kind })
    # Smaller Hamming distance means a closer visual match. The old strict
    # value (24/64) joined unrelated frames; series are now also span-bounded.
    $threshold = switch ($script:State.Options.Strictness) { 'Осторожно' { 6 } 'Строго' { 16 } default { 12 } }
    # EXIF often stores only whole seconds. Numbered-file fallback is mapped
    # to the same interval assuming an 8 fps burst rate.
    $timeGap = switch ($script:State.Options.Strictness) { 'Осторожно' { 10 } 'Строго' { 30 } default { 20 } }
    $numberGap = switch ($script:State.Options.Strictness) { 'Осторожно' { 20 } 'Строго' { 60 } default { 40 } }
    foreach ($kindGroup in $seriesKindGroups) {
      $kindRows = @($kindGroup.Group)
      if (@($kindRows | Where-Object { !$_.CaptureTime }).Count -eq 0) { $seriesRows = @($kindRows | Sort-Object CaptureTime,Directory,Name) }
      else { $seriesRows = @($kindRows | Sort-Object Directory,@{Expression={ $n = Get-FileNumber $_.Name; if ($null -eq $n) { [long]::MaxValue } else { $n } }},Name) }
      $components = New-Object System.Collections.ArrayList
      $current = New-Object System.Collections.ArrayList
      foreach ($row in $seriesRows) {
        $join = $false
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
          if ($gapOkay) {
            $recentMembers = @($current | Select-Object -Last 5)
            foreach ($member in $recentMembers) {
              if ([CleanPhotoCore]::Hamming([UInt64]$row.PerceptualHash,[UInt64]$member.PerceptualHash) -le $threshold) { $join=$true; break }
            }
          }
        }
        if (!$join -and $current.Count -gt 0) { [void]$components.Add(@($current.ToArray())); $current.Clear() }
        [void]$current.Add($row)
      }
      if ($current.Count -gt 0) { [void]$components.Add(@($current.ToArray())) }
      foreach ($component in $components) {
        if ($component.Count -lt 2) { continue }
        $keeper = $component | Sort-Object @{Expression='Sharpness';Descending=$true}, @{Expression='Width';Descending=$true} | Select-Object -First 1
        foreach ($row in $component) {
          if ($row.Path -eq $keeper.Path -or $row.DeleteCandidate) { continue }
          if ($keeper.Sharpness -le 0 -or $row.Sharpness -le 0 -or $row.Sharpness -gt ($keeper.Sharpness * 0.90)) { continue }
          $row.GroupLabel = 'Похожая серия'
          $row.Status = 'Вариант серии'
          $row.Reason = 'Оценка резкости минимум на 10% ниже похожего кадра ' + $keeper.Name
          $row.DeleteCandidate = $true
        }
      }
    }
  }

  if ($script:State.Options.Blur) {
    foreach ($batch in ($valid | Where-Object { $_.Sharpness -gt 0 } | Group-Object { $_.Directory + '|' + $_.Kind })) {
      $scores = @($batch.Group | ForEach-Object { $_.Sharpness } | Sort-Object)
      $floor = 0
      if ($scores.Count -ge 20) { $floor = $scores[[int][math]::Floor(($scores.Count - 1) * 0.05)] }
      foreach ($row in $batch.Group) {
        if ($row.DeleteCandidate -or $row.Status -eq 'Точный дубль') { continue }
        if ($floor -gt 0 -and $row.Sharpness -lt ($floor * 0.55)) {
          $row.Status = 'Кандидат: смаз'; $row.Reason = 'Оценка резкости аномально низкая для этой папки; кадр заметно смазан'; $row.DeleteCandidate = $true; $row.GroupLabel = 'Смазанный кадр'
        }
      }
    }
  }

  if ($script:State.VisionComplete) {
    foreach ($row in $rows) {
      if ($row.HasXmp -or !$row.PreviewPath) { continue }
      $vision = $script:State.VisionResults[$row.Path]
      if ($vision -and $vision.delete -and !$row.DeleteCandidate) {
        $row.Status = 'Нерезкие глаза'; $row.Reason = [string]$vision.reason; $row.DeleteCandidate = $true; $row.GroupLabel = 'Фокус на глазах'
      } elseif ($vision -and $vision.reason -and !$row.Reason) { $row.Reason = [string]$vision.reason }
    }
  }

  foreach ($row in $rows) {
    if ($row.HasXmp) { $row.Status = 'Защищён XMP'; $row.DeleteCandidate = $false; $row.Reason = 'Найден одноимённый .xmp; исходник не предлагается к удалению' }
    elseif (!$row.QuickHash -and $row.PreviewPath) { $row.Status = 'Не удалось проверить файл'; $row.DeleteCandidate = $false; $row.Reason = 'Не удалось зафиксировать состояние файла; удаление заблокировано' }
    elseif (!$row.PreviewPath) { $row.Status = 'Превью недоступно'; $row.DeleteCandidate = $false; if (!$row.Reason) { $row.Reason = 'Файл оставлен: не удалось получить изображение для оценки' } }
    elseif (!$row.DeleteCandidate -and !$row.Status) { $row.Status = 'Сохранить'; $row.Reason = 'Нет достаточных оснований предлагать удаление' }
  }
  $script:State.Rows = $rows
  $script:ReportGrid.Items.Refresh()
  $script:ReportGrid.IsReadOnly = $false
  $script:SaveButton.IsEnabled = $rows.Count -gt 0
  $script:KeepSelectedButton.IsEnabled = $rows.Count -gt 0
  $script:ClearMarksButton.IsEnabled = $rows.Count -gt 0
  $marked = @($rows | Where-Object DeleteCandidate).Count
  $protected = @($rows | Where-Object HasXmp).Count
  $script:CountText.Text = "Файлов: $($rows.Count) · отмечено: $marked · защищено XMP: $protected"
  $script:Progress.IsIndeterminate = $false
  $script:Progress.Value = $script:Progress.Maximum
  $script:AnalyzeButton.IsEnabled = $true
  $script:StopButton.IsEnabled = $false
  $script:FolderBox.IsEnabled = $true
  $script:BrowseButton.IsEnabled = $true
  if (!$script:State.Complete) {
    foreach ($row in $rows) { if ($row.DeleteCandidate) { $row.DeleteCandidate = $false; $row.Status = 'Проверить'; $row.Reason = 'Анализ остановлен до завершения; рекомендация на удаление снята' } }
    $script:DeleteButton.IsEnabled = $false
  }
  Update-ReportSummary
  Update-CacheButton
  $reportPath = Save-AnalysisReport
  if ($reportPath) { Set-Status ('Отчёт сохранён: ' + $reportPath) }
  else { Set-Status 'Анализ завершён, но CSV не удалось сохранить. Проверьте папку CleanPhotos\Reports.' }
}

function Start-VisionAnalysis {
  $options = $script:State.Options
  if (!$options.FaceEyes -and !$options.BirdEyes) { $script:State.VisionComplete = $true; Complete-Analysis; return }
  $worker = Join-Path $PSScriptRoot 'VisionWorker.py'
  $runtimeRoot = Join-Path $env:LOCALAPPDATA 'CleanPhotos\VisionRuntime'
  $python = Join-Path $runtimeRoot 'Scripts\python.exe'
  if (!(Test-Path -LiteralPath $python)) {
    $systemPython = Get-Command python.exe -ErrorAction SilentlyContinue
    if (!$systemPython) { $systemPython = Get-Command py.exe -ErrorAction SilentlyContinue }
    $setup = Join-Path $PSScriptRoot 'VisionSetup.ps1'
    if (!$systemPython -or !(Test-Path -LiteralPath $setup)) {
      $script:State.VisionComplete = $false; $script:State.Complete = $false
      foreach ($row in $script:State.Rows) { $row.DeleteCandidate=$false; $row.Status='AI недоступен'; $row.Reason='Не найден Python 3.11+; AI-анализ не завершён, удаление заблокировано' }
      $script:State.Running = $false; $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:FolderBox.IsEnabled=$true; $script:BrowseButton.IsEnabled=$true
      $script:DeleteButton.IsEnabled=$false; $reportPath=Save-AnalysisReport; Set-Status ('AI недоступен. Отчёт сохранён: ' + $reportPath); return
    }
    $sys = New-Object Diagnostics.ProcessStartInfo
    $sys.FileName = $env:SystemRoot + '\System32\WindowsPowerShell\v1.0\powershell.exe'
    $sys.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $setup + '" "' + $runtimeRoot + '"'
    $sys.UseShellExecute=$false; $sys.CreateNoWindow=$true
    $script:State.VisionProcess=[Diagnostics.Process]::Start($sys); $script:State.VisionMode='setup'; $script:State.Running=$true; $script:State.Complete=$false
    $script:Progress.IsIndeterminate=$true; Set-Status 'Первичная подготовка локального AI-модуля…'; $script:VisionTimer.Start(); return
  }
  if (!(Test-Path -LiteralPath $worker)) {
    $script:State.VisionComplete = $false; $script:State.Complete = $false
    foreach ($row in $script:State.Rows) { $row.DeleteCandidate=$false; $row.Status='AI недоступен'; $row.Reason='Для AI-проверки установите Python 3.11+ и зависимости из README; удаление по неполному AI-анализу заблокировано' }
    $script:State.Running = $false; $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:FolderBox.IsEnabled=$true; $script:BrowseButton.IsEnabled=$true
    $script:DeleteButton.IsEnabled=$false; $reportPath=Save-AnalysisReport; Set-Status ('AI-анализ не запущен. Отчёт сохранён: ' + $reportPath); return
  }
  $manifest = Join-Path $env:TEMP ('cleanphotos-' + [guid]::NewGuid().ToString('N') + '.json')
  $output = Join-Path $env:TEMP ('cleanphotos-' + [guid]::NewGuid().ToString('N') + '.result.json')
  $items = @($script:State.Rows | Where-Object { $_.PreviewPath -and !$_.HasXmp } | ForEach-Object { [pscustomobject]@{path=$_.Path;preview=$_.PreviewPath} })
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
      foreach ($row in $s.Rows) { $row.DeleteCandidate=$false; $row.Status='AI недоступен'; $row.Reason='Не удалось подготовить AI-зависимости; установите Python 3.11+ и запустите анализ снова' }
      $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:FolderBox.IsEnabled=$true; $script:BrowseButton.IsEnabled=$true; $script:DeleteButton.IsEnabled=$false; $script:Progress.IsIndeterminate=$false
      $reportPath=Save-AnalysisReport; Set-Status ('Не удалось подготовить AI-модуль. Отчёт: ' + $reportPath); return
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
    foreach ($row in $s.Rows) { $row.DeleteCandidate=$false; $row.Status='AI не завершён'; $row.Reason='Удаление заблокировано: ' + $_.Exception.Message }
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:FolderBox.IsEnabled=$true; $script:BrowseButton.IsEnabled=$true; $script:DeleteButton.IsEnabled=$false; $script:Progress.IsIndeterminate=$false
    $reportPath=Save-AnalysisReport; Set-Status ('AI не завершён. Отчёт сохранён: ' + $reportPath)
  } finally { Remove-Item -LiteralPath $s.VisionManifest,$s.VisionOutput -Force -ErrorAction SilentlyContinue }
})

$script:Timer.Add_Tick({
  try {
  if (!$script:State -or !$script:State.Running) { $script:Timer.Stop(); return }
  $s = $script:State
  if ($s.Index -ge $s.Files.Count) {
    $script:Timer.Stop(); $s.Running = $false; $s.Complete = $true
    try { Start-VisionAnalysis } catch { Set-Status ('Ошибка запуска AI-анализа: ' + $_.Exception.Message); $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false }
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
    $result = Read-CachedAnalysis $cacheKey
    if (!$result) {
      $result = [CleanPhotoCore]::Analyze($file,$cachePaths.Preview,$raw)
      $result | Add-Member -NotePropertyName CacheKey -NotePropertyValue $cacheKey
      $result | Add-Member -NotePropertyName CacheHit -NotePropertyValue $false
      $result | Add-Member -NotePropertyName CacheMetadataPath -NotePropertyValue (Write-CachedAnalysis $cacheKey $result)
    }
    $hasXmp = Test-HasXmp $file
    $capture = $result.CaptureTime
    $why = $result.Error
    $status = if ($hasXmp) { 'Защищён XMP' } elseif ($why) { 'Превью недоступно' } else { 'Сканирован' }
    if ($hasXmp) { $why = 'Найден одноимённый .xmp; исходник не предлагается к удалению' }
    $s.Results.Add([pscustomobject]@{
      Path=$file; Name=$info.Name; Directory=$info.DirectoryName; Extension=$info.Extension; Kind=$kind
      Length=$info.Length; LastWriteTime=$info.LastWriteTime; PreviewPath=$result.PreviewPath
      Sharpness=[double]$result.Sharpness; SharpnessText=if($result.PreviewPath){'{0:N1}' -f $result.Sharpness}else{'—'}
      Width=$result.Width; Height=$result.Height; PerceptualHash=[UInt64]$result.PerceptualHash; CaptureTime=$capture
      HasXmp=$hasXmp; QuickHash=$quickHash; CacheKey=$cacheKey; CacheMetadataPath=$result.CacheMetadataPath; CacheHit=[bool]$result.CacheHit
      Status=$status; Reason=$why; DeleteCandidate=$false; GroupLabel=''; FileHash=''
    })
  } catch {
    $s.Results.Add([pscustomobject]@{Path=$file;Name=[IO.Path]::GetFileName($file);Directory=[IO.Path]::GetDirectoryName($file);Extension=[IO.Path]::GetExtension($file);Kind='';Length=0;LastWriteTime=[datetime]::MinValue;PreviewPath='';Sharpness=0;SharpnessText='—';Width=0;Height=0;PerceptualHash=[UInt64]0;CaptureTime=$null;HasXmp=$false;QuickHash='';CacheKey='';CacheMetadataPath='';CacheHit=$false;Status='Ошибка чтения';Reason=$_.Exception.Message;DeleteCandidate=$false;GroupLabel='';FileHash=''})
  }
  $script:Progress.Value = $s.Index
  $cacheNote = if ($s.Results.Count -gt 0 -and $s.Results[$s.Results.Count - 1].CacheHit) { ' · кэш' } else { '' }
  Set-Status ("Обработано {0} из {1}{2}" -f $s.Index,$s.Files.Count,$cacheNote)
  $script:CountText.Text = "Обработано: $($s.Index) / $($s.Files.Count) · строк в отчёте: $($s.Results.Count)"
  if ($s.Index % 250 -eq 0) { Update-CacheButton }
  } catch {
    $script:Timer.Stop()
    if ($script:State) { $script:State.Running = $false; $script:State.Complete = $false }
    $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false; $script:FolderBox.IsEnabled = $true; $script:BrowseButton.IsEnabled = $true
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
    Show-CachedFolderRows $dialog.SelectedPath
  }
})

$script:RecentFoldersCombo.Add_SelectionChanged({
  $recent = $script:RecentFoldersCombo.SelectedItem
  if (!$recent -or !$recent.Path) { return }
  $path = [string]$recent.Path
  $script:RecentFoldersCombo.SelectedItem = $null
  if (!(Test-Path -LiteralPath $path -PathType Container)) { Set-Status ('Папка больше не найдена: ' + $path); return }
  $script:FolderBox.Text = $path
  Show-CachedFolderRows $path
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
  $script:ReportGrid.ItemsSource = $null; $script:ReportGrid.IsReadOnly = $true; $script:PreviewImage.Source = $null; $script:DetailText.Text = ''
  New-Item -ItemType Directory -Force -Path $script:CacheRoot | Out-Null
  $options = Get-CurrentScanOptions
  $collection = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
  $script:State = @{Root=$options.Root;Files=$files;Index=0;Results=$collection;Rows=$collection;Running=$true;Complete=$false;CacheDir=$script:CacheRoot;Options=$options}
  $script:ReportGrid.ItemsSource = $collection
  $script:Progress.Minimum = 0; $script:Progress.Maximum = $files.Count; $script:Progress.Value = 0
  $script:AnalyzeButton.IsEnabled = $false; $script:StopButton.IsEnabled = $true; $script:SaveButton.IsEnabled = $false; $script:DeleteButton.IsEnabled = $false
  $script:FolderBox.IsEnabled = $false; $script:BrowseButton.IsEnabled = $false
  $script:CountText.Text = 'Файлов: 0'; Update-CacheButton; Set-Status ("Найдено файлов: {0}" -f $files.Count); $script:Timer.Start()
  } catch {
    $message = Write-AppError 'start-analysis' $_
    $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false; $script:FolderBox.IsEnabled = $true; $script:BrowseButton.IsEnabled = $true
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
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true; $script:RecentFoldersCombo.IsEnabled=$true
    Set-Status 'Проверка кэша остановлена. Удаление по этим строкам недоступно.'; return
  }
  $script:Timer.Stop()
  $script:VisionTimer.Stop()
  if ($script:State -and $script:State.VisionProcess -and !$script:State.VisionProcess.HasExited) { try { $script:State.VisionProcess.Kill() } catch {} }
  if ($script:State) { $script:State.Running = $false }
  $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false
  if ($script:State -and $script:State.Results.Count -gt 0) { $script:State.Complete=$false; $script:State.VisionComplete=$false; Complete-Analysis; Set-Status 'Анализ остановлен; удаление по неполному анализу заблокировано.' } else { Set-Status 'Анализ остановлен.' }
})

$script:ReportGrid.Add_SelectionChanged({
  $row = $script:ReportGrid.SelectedItem
  if (!$row) { return }
  $script:DetailText.Text = "Путь: $($row.Path)`nФормат: $($row.Kind) · $($row.Width) × $($row.Height)`nОценка резкости: $($row.SharpnessText)`nВремя съёмки: $($row.CaptureTime)`nПричина: $($row.Reason)"
  if ($row.PreviewPath -and (Test-Path -LiteralPath $row.PreviewPath)) {
    try { $bmp = New-Object Windows.Media.Imaging.BitmapImage; $bmp.BeginInit(); $bmp.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad; $bmp.UriSource = [Uri]$row.PreviewPath; $bmp.EndInit(); $bmp.Freeze(); $script:PreviewImage.Source = $bmp } catch { $script:PreviewImage.Source = $null }
  } else { $script:PreviewImage.Source = $null }
})

$script:ReportGrid.Add_CellEditEnding({
  [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Update-ReportSummary; Save-AnalysisReport | Out-Null })
})

$script:KeepSelectedButton.Add_Click({
  foreach ($row in @($script:ReportGrid.SelectedItems)) { $row.DeleteCandidate = $false; if ($row.Status -notlike 'Защищён*') { $row.Status = 'Оставить'; $row.Reason = 'Снята отметка на удаление пользователем' } }
  Save-AnalysisReport | Out-Null
  $script:ReportGrid.Items.Refresh(); $n = @($script:State.Rows | Where-Object DeleteCandidate).Count; $script:CountText.Text = "Файлов: $($script:State.Rows.Count) · отмечено: $n · защищено XMP: $(@($script:State.Rows | Where-Object HasXmp).Count)"; $script:DeleteButton.IsEnabled = $n -gt 0
})

$script:ClearMarksButton.Add_Click({
  foreach ($row in $script:State.Rows) {
    if ($row.DeleteCandidate -and $row.Status -notlike 'Защищён*') { $row.Status='Оставить'; $row.Reason='Отметка снята пользователем' }
    $row.DeleteCandidate = $false
  }
  Save-AnalysisReport | Out-Null
  $script:ReportGrid.Items.Refresh(); $script:DeleteButton.IsEnabled = $false; $script:CountText.Text = "Файлов: $($script:State.Rows.Count) · отмечено: 0 · защищено XMP: $(@($script:State.Rows | Where-Object HasXmp).Count)"
})

$script:ClearCacheButton.Add_Click({
  if ($script:State -and $script:State.Running) { [System.Windows.MessageBox]::Show('Сначала остановите или завершите анализ.','Очистка кэша',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null; return }
  $bytes = [long]0
  if (Test-Path -LiteralPath $script:CacheRoot) { $bytes = (Get-ChildItem -LiteralPath $script:CacheRoot -File -Recurse -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum }
  $answer = [System.Windows.MessageBox]::Show("Удалить сохранённые превью и результаты анализа?`nРазмер кэша: $([math]::Round($bytes/1MB,1)) МБ`n`nФотофайлы это не затронет; отчёт текущего анализа закроется.",'Очистить кэш',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Warning)
  if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
  $script:ReportGrid.ItemsSource = $null; $script:PreviewImage.Source = $null; $script:DetailText.Text = ''
  if (Test-Path -LiteralPath $script:CacheRoot) { Remove-Item -LiteralPath $script:CacheRoot -Recurse -Force -ErrorAction SilentlyContinue }
  if (Test-Path -LiteralPath $script:CacheIndexPath) { Remove-Item -LiteralPath $script:CacheIndexPath -Force -ErrorAction SilentlyContinue }
  if (Test-Path -LiteralPath $script:LegacyRecentPath) { Remove-Item -LiteralPath $script:LegacyRecentPath -Force -ErrorAction SilentlyContinue }
  $script:RecentFolders.Clear()
  $script:State = $null; $script:DeleteButton.IsEnabled = $false; $script:SaveButton.IsEnabled = $false; $script:KeepSelectedButton.IsEnabled = $false; $script:ClearMarksButton.IsEnabled = $false
  $script:CountText.Text = 'Кэш и текущий отчёт очищены.'; Set-Status 'Кэш удалён. Фотофайлы не изменены.'; Update-CacheButton
})

$script:SaveButton.Add_Click({
  if (!$script:State -or !$script:State.Rows) { return }
  Add-Type -AssemblyName System.Windows.Forms
  $dialog = New-Object System.Windows.Forms.SaveFileDialog; $dialog.Filter = 'Отчёт CSV (*.csv)|*.csv'; $dialog.FileName = 'CleanPhotos-report.csv'
  if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $script:State.Rows | Select-Object Path,Status,DeleteCandidate,Reason,Sharpness,Width,Height,Length,HasXmp,CaptureTime | Export-Csv -LiteralPath $dialog.FileName -NoTypeInformation -Encoding UTF8; Set-Status ('Отчёт сохранён: ' + $dialog.FileName) }
})

$script:DeleteButton.Add_Click({
  if (!$script:State) { return }
  $current = Get-CurrentScanOptions
  if ($current.Root -ne $script:State.Options.Root -or $current.Recursive -ne $script:State.Options.Recursive -or $current.Kinds -ne $script:State.Options.Kinds -or $current.Exact -ne $script:State.Options.Exact -or $current.Series -ne $script:State.Options.Series -or $current.Blur -ne $script:State.Options.Blur -or $current.FaceEyes -ne $script:State.Options.FaceEyes -or $current.BirdEyes -ne $script:State.Options.BirdEyes -or $current.Strictness -ne $script:State.Options.Strictness) {
    [System.Windows.MessageBox]::Show('Параметры анализа изменились. Запустите анализ заново перед удалением.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning) | Out-Null
    return
  }
  if (!$script:State.Complete) { [System.Windows.MessageBox]::Show('Нельзя удалять по неполному анализу. Запустите анализ заново и дождитесь завершения.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning) | Out-Null; return }
  $marked = @($script:State.Rows | Where-Object DeleteCandidate)
  if (!$marked.Count) { return }
  $permanent = [bool]$script:PermanentCheck.IsChecked
  $total = ($marked | Measure-Object Length -Sum).Sum
  $mode = if ($permanent) { 'БЕЗВОЗВРАТНО удалить' } else { 'переместить в Корзину Windows' }
  $prompt = "Будет $mode файлов: $($marked.Count)`nОбщий размер: $([math]::Round($total/1GB,2)) ГБ`n`nJPG и файлы с XMP-защитой не включены. Продолжить?"
  $answer = [System.Windows.MessageBox]::Show($prompt,'Подтвердите удаление',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Warning)
  if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
  $deleted = 0; $freed = [long]0; $skipped = 0
  foreach ($row in $marked) {
    try {
      if (!(Test-Path -LiteralPath $row.Path -PathType Leaf)) { $skipped++; continue }
      $now = Get-Item -LiteralPath $row.Path
      if ($now.Length -ne $row.Length -or $now.LastWriteTime -ne $row.LastWriteTime -or [CleanPhotoCore]::QuickFingerprint($row.Path) -ne $row.QuickHash -or (Test-HasXmp $row.Path)) { $skipped++; continue }
      if ($permanent) { Remove-Item -LiteralPath $row.Path -Force } else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($row.Path,[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) }
      $deleted++; $freed += $row.Length; $row.DeleteCandidate = $false; $row.Status = 'Удалён'; $row.Reason = 'Удалён пользователем после подтверждения'
      foreach ($cachedFile in @($row.PreviewPath,$row.CacheMetadataPath)) { if ($cachedFile -and (Test-Path -LiteralPath $cachedFile)) { Remove-Item -LiteralPath $cachedFile -Force -ErrorAction SilentlyContinue } }
    } catch { $skipped++; $row.Status = 'Ошибка удаления'; $row.Reason = $_.Exception.Message }
  }
  if ($script:EmptyFoldersCheck.IsChecked -and $script:RecurseCheck.IsChecked) {
    $dirs = @(Get-ChildItem -LiteralPath $script:State.Root -Directory -Recurse -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending)
    foreach ($dir in $dirs) { try { if (@(Get-ChildItem -LiteralPath $dir.FullName -Force -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $dir.FullName -Force } } catch {} }
  }
  $script:ReportGrid.Items.Refresh(); $remaining = @($script:State.Rows | Where-Object DeleteCandidate).Count; $script:DeleteButton.IsEnabled = $remaining -gt 0
  Update-CacheButton
  $script:CountText.Text = "Удалено: $deleted · пропущено/ошибка: $skipped · освобождено: $([math]::Round($freed/1MB,1)) МБ"
  $reportPath=Save-AnalysisReport
  if ($reportPath) { Set-Status ('Обработка завершена. Отчёт обновлён: ' + $reportPath) } else { Set-Status 'Обработка завершена; не удалось обновить CSV-отчёт.' }
  [System.Windows.MessageBox]::Show("Удалено: $deleted`nПропущено или ошибка: $skipped`nОсвобождено: $([math]::Round($freed/1MB,1)) МБ",'Результат') | Out-Null
})

$script:Window.Add_Closing({
  try { $script:Timer.Stop() } catch {}
  try { $script:CacheScanTimer.Stop() } catch {}
  try { $script:VisionTimer.Stop() } catch {}
})

$script:Window.Dispatcher.add_UnhandledException({
  try {
    $eventArgs = $args[1]
    $message = Write-AppError 'dispatcher' $eventArgs.Exception
    $eventArgs.Handled = $true
    Set-Status ('Ошибка интерфейса: ' + $message)
    [System.Windows.MessageBox]::Show(('Ошибка интерфейса:`n' + $message + "`n`nПодробности записаны в " + (Join-Path $env:LOCALAPPDATA 'CleanPhotos\Logs\CleanPhotos.log')),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Error) | Out-Null
  } catch {}
})

$script:Window.ShowDialog() | Out-Null
