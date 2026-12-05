# SPDX-License-Identifier: GPL-3.0-only
param([switch]$PreviewWorker)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml,System.Drawing,System.Windows.Forms,Microsoft.VisualBasic

$coreSource = @'
using System;
using System.IO;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Globalization;
using System.Security.Cryptography;
using System.Collections;
using System.Collections.Generic;
using System.Linq;
using System.ComponentModel;
using System.Windows.Media.Imaging;

public sealed class CleanPreviewResult {
  public string PreviewPath;
  public string Error;
  public double Sharpness;
  public double Tenengrad;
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
  public double Tenengrad;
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
  public static System.ComponentModel.BackgroundWorker CreateWorker() {
    var worker = new System.ComponentModel.BackgroundWorker();
    worker.DoWork += delegate(object sender, System.ComponentModel.DoWorkEventArgs e) {
      e.Result = GetSize(Convert.ToString(e.Argument));
    };
    return worker;
  }
}

public sealed class CleanPhotoFolderScope {
  public string Root;
  public bool Recursive;
  public string[] ExcludedPaths;
}

public sealed class CleanPhotoFolderScanRequest {
  public CleanPhotoFolderScope[] Scopes;
  public string[] Kinds;
  public DateTime? DateFrom;
  public DateTime? DateTo;
  public double? MinSizeMB;
  public double? MaxSizeMB;
}

public sealed class CleanPhotoFolderScanResult {
  public string[] Files;
  public int CandidateFiles;
  public int FilteredFiles;
  public int ScannedDirectories;
  public int SkippedDirectories;
  public string[] ErrorSamples;
}

public static class CleanPhotoFolderScanner {
  public static string GetKindFromExtension(string extension) {
    string ext=(extension ?? "").ToLowerInvariant();
    if (new string[]{".nef",".nrw",".cr2",".cr3",".arw",".dng",".raf",".orf",".rw2",".pef",".srw",".3fr",".iiq",".kdc",".dcr",".erf",".mef",".mos",".mrw",".rwl",".x3f",".fff",".cap",".eip"}.Contains(ext)) return "RAW";
    if (new string[]{".jpg",".jpeg",".jpe",".jfif"}.Contains(ext)) return "JPEG";
    if (new string[]{".bmp",".gif",".png",".tif",".tiff",".webp",".heic",".heif",".avif"}.Contains(ext)) return "OTHER";
    return null;
  }
  private static string GetKind(string path) { return GetKindFromExtension(Path.GetExtension(path)); }
  private static string Normalize(string path) { return Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar,Path.AltDirectorySeparatorChar); }
  private static bool IsWithin(string path,string root) {
    string p=Normalize(path), r=Normalize(root);
    if (String.Equals(p,r,StringComparison.OrdinalIgnoreCase)) return true;
    string prefix=r + Path.DirectorySeparatorChar;
    return p.StartsWith(prefix,StringComparison.OrdinalIgnoreCase);
  }
  private static bool IsExcluded(string path,string[] excluded) {
    foreach(string root in excluded) if (!String.IsNullOrWhiteSpace(root) && IsWithin(path,root)) return true;
    return false;
  }
  public static BackgroundWorker CreateWorker() {
    var worker=new BackgroundWorker { WorkerSupportsCancellation=true, WorkerReportsProgress=true };
    worker.DoWork += delegate(object sender,DoWorkEventArgs e) {
      var request=e.Argument as CleanPhotoFolderScanRequest;
      var result=new CleanPhotoFolderScanResult { Files=new string[0], ErrorSamples=new string[0] };
      if (request==null || request.Scopes==null) { e.Result=result; return; }
      var kinds=new HashSet<string>(request.Kinds ?? new string[0],StringComparer.OrdinalIgnoreCase);
      var files=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      var skipped=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      var errors=new List<string>();
      var bg=(BackgroundWorker)sender;
      var clock=System.Diagnostics.Stopwatch.StartNew();
      foreach(var scope in request.Scopes) {
        if (bg.CancellationPending) { e.Cancel=true; return; }
        if (scope==null || String.IsNullOrWhiteSpace(scope.Root)) continue;
        string root;
        try { root=Path.GetFullPath(scope.Root); } catch { continue; }
        var excluded=(scope.ExcludedPaths ?? new string[0]).Where(x=>!String.IsNullOrWhiteSpace(x)).ToArray();
        var pending=new Stack<string>(); pending.Push(root);
        while(pending.Count>0) {
          if (bg.CancellationPending) { e.Cancel=true; return; }
          string directory=pending.Pop();
          if (IsExcluded(directory,excluded)) continue;
          result.ScannedDirectories++;
          if (clock.ElapsedMilliseconds>=350) {
            bg.ReportProgress(0,result.ScannedDirectories.ToString()+"|"+directory);
            clock.Restart();
          }
          try {
            foreach(string file in Directory.EnumerateFiles(directory,"*",SearchOption.TopDirectoryOnly)) {
              if (bg.CancellationPending) { e.Cancel=true; return; }
              if (clock.ElapsedMilliseconds>=350) { bg.ReportProgress(0,result.ScannedDirectories.ToString()+"|"+directory); clock.Restart(); }
              string kind=GetKind(file);
              if (kind==null || !kinds.Contains(kind)) continue;
              result.CandidateFiles++;
              try {
                var info=new FileInfo(file);
                double sizeMB=(double)info.Length/(1024.0*1024.0);
                if ((request.MinSizeMB.HasValue && sizeMB<request.MinSizeMB.Value) || (request.MaxSizeMB.HasValue && sizeMB>request.MaxSizeMB.Value)) { result.FilteredFiles++; continue; }
                if (request.DateFrom.HasValue || request.DateTo.HasValue) {
                  DateTime date=info.LastWriteTime;
                  DateTime? capture=CleanPhotoCore.ReadCaptureTimeFromFile(file,kind=="RAW");
                  if (capture.HasValue) date=capture.Value;
                  date=date.Date;
                  if ((request.DateFrom.HasValue && date<request.DateFrom.Value.Date) || (request.DateTo.HasValue && date>request.DateTo.Value.Date)) { result.FilteredFiles++; continue; }
                }
                files.Add(file);
              } catch {
                if (request.DateFrom.HasValue || request.DateTo.HasValue || request.MinSizeMB.HasValue || request.MaxSizeMB.HasValue) result.FilteredFiles++;
                else files.Add(file);
              }
            }
          } catch(UnauthorizedAccessException) { skipped.Add(directory); if(errors.Count<8) errors.Add(directory); }
            catch(IOException) { skipped.Add(directory); if(errors.Count<8) errors.Add(directory); }
            catch(System.Security.SecurityException) { skipped.Add(directory); if(errors.Count<8) errors.Add(directory); }
          if (!scope.Recursive) continue;
          try {
            foreach(string child in Directory.EnumerateDirectories(directory,"*",SearchOption.TopDirectoryOnly)) {
              if (bg.CancellationPending) { e.Cancel=true; return; }
              try { if ((File.GetAttributes(child)&FileAttributes.ReparsePoint)!=0) continue; } catch { skipped.Add(child); if(errors.Count<8) errors.Add(child); continue; }
              if (!IsExcluded(child,excluded)) pending.Push(child);
            }
          } catch(UnauthorizedAccessException) { skipped.Add(directory); if(errors.Count<8) errors.Add(directory); }
            catch(IOException) { skipped.Add(directory); if(errors.Count<8) errors.Add(directory); }
            catch(System.Security.SecurityException) { skipped.Add(directory); if(errors.Count<8) errors.Add(directory); }
        }
      }
      result.Files=files.ToArray(); result.SkippedDirectories=skipped.Count; result.ErrorSamples=errors.Distinct(StringComparer.OrdinalIgnoreCase).ToArray(); e.Result=result;
    };
    return worker;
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
          double tenengrad = TenengradScore(small);
          ulong hash = PerceptualHash(small);
          Directory.CreateDirectory(Path.GetDirectoryName(previewPath));
          ulong differenceHash; byte[] sceneDescriptor;
          using (Bitmap preview = Resize(image, 1000)) {
            preview.Save(previewPath, ImageFormat.Jpeg);
            differenceHash = DifferenceHash(preview);
            sceneDescriptor = SceneDescriptor(preview);
          }
          return new CleanPreviewResult { PreviewPath = previewPath, Sharpness = sharpness, Tenengrad = tenengrad, PerceptualHash = hash, DifferenceHash = differenceHash, SceneDescriptor = sceneDescriptor, Width = width, Height = height, CaptureTime = capture, ProcessingMarker = processingMarker };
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
    double tenengrad;
    using (Bitmap small = Resize(image, 512)) tenengrad = TenengradScore(small);
    return new CleanPreviewMetrics { DifferenceHash=DifferenceHash(image), SceneDescriptor=SceneDescriptor(image), Tenengrad=tenengrad };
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

  public static DateTime? ReadCaptureTimeFromFile(string path, bool raw) {
    try {
      using (Image image = raw ? FindRawPreview(path) : Image.FromFile(path)) {
        return image == null ? (DateTime?)null : ReadCaptureTime(image);
      }
    } catch { return null; }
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

  public static double TenengradScore(string path) {
    using (Bitmap image = new Bitmap(path)) return TenengradScore(image);
  }

  private static double TenengradScore(Bitmap bitmap) {
    int w, h; byte[] g = Gray(bitmap, out w, out h);
    double sum = 0; long count = 0;
    for (int y = 1; y < h - 1; y++) for (int x = 1; x < w - 1; x++) {
      int k=y*w+x;
      int gx=-g[k-w-1]+g[k-w+1]-2*g[k-1]+2*g[k+1]-g[k+w-1]+g[k+w+1];
      int gy=-g[k-w-1]-2*g[k-w]-g[k-w+1]+g[k+w-1]+2*g[k+w]+g[k+w+1];
      sum += (double)gx*gx + (double)gy*gy; count++;
    }
    return count == 0 ? 0 : sum/count;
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

public sealed class CleanPhotoRow : INotifyPropertyChanged {
  public event PropertyChangedEventHandler PropertyChanged;
  private object previewImage;
  private bool selected;
  public object Path { get; set; }
  public object Name { get; set; }
  public object Directory { get; set; }
  public object Extension { get; set; }
  public object Kind { get; set; }
  public object Length { get; set; }
  public object LastWriteTime { get; set; }
  public object PreviewPath { get; set; }
  public object PreviewImage {
    get { return previewImage; }
    set { previewImage = value; var handler = PropertyChanged; if (handler != null) handler(this, new PropertyChangedEventArgs("PreviewImage")); }
  }
  public object Sharpness { get; set; }
  public object Tenengrad { get; set; }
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
  public bool Selected {
    get { return selected; }
    set { if (selected != value) { selected = value; var handler = PropertyChanged; if (handler != null) handler(this, new PropertyChangedEventArgs("Selected")); } }
  }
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
        PreviewPath=[string]$result.PreviewPath; Error=[string]$result.Error; Sharpness=[double]$result.Sharpness; Tenengrad=[double]$result.Tenengrad
        PerceptualHash=([UInt64]$result.PerceptualHash).ToString('X16'); DifferenceHash=([UInt64]$result.DifferenceHash).ToString('X16')
        SceneDescriptor=$sceneDescriptor; Width=[int]$result.Width; Height=[int]$result.Height
        CaptureTime=$capture; ProcessingMarker=[string]$result.ProcessingMarker
      }
    } catch {
      $payload = [pscustomobject]@{PreviewPath='';Error=$_.Exception.Message;Sharpness=0;Tenengrad=0;PerceptualHash='0000000000000000';DifferenceHash='0000000000000000';SceneDescriptor='';Width=0;Height=0;CaptureTime='';ProcessingMarker=''}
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
        <StackPanel Grid.Row="0" Grid.ColumnSpan="3" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BrowseButton" Content="Выбрать папку…" Padding="12,5" Margin="0,0,10,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="SelectedFolderText" Text="Папка не выбрана" VerticalAlignment="Center" Foreground="#536273" TextWrapping="Wrap" MaxWidth="980" MaxHeight="72" TextTrimming="CharacterEllipsis"/>
          <TextBox x:Name="FolderBox" Visibility="Collapsed"/>
        </StackPanel>
        <StackPanel Grid.Row="1" Grid.ColumnSpan="3" Orientation="Horizontal" Margin="0,8,0,0" VerticalAlignment="Center">
          <CheckBox x:Name="RawCheck" Content="RAW" IsChecked="True" Margin="0,0,12,0"/>
          <CheckBox x:Name="JpegCheck" Content="JPEG" Margin="0,0,12,0"/>
          <CheckBox x:Name="OtherCheck" Content="Другие изображения" Margin="0,0,16,0"/>
          <Button x:Name="AnalysisSettingsButton" Content="Параметры анализа…" Padding="10,4" ToolTip="Дубли, серии, смаз, строгость и дополнительные проверки"/>
          <Button x:Name="StorageSettingsButton" Content="Хранилище…" Padding="10,4" Margin="8,0,0,0" ToolTip="Кэш и локальные данные приложения"/>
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
        <WrapPanel Grid.Row="0" Margin="0,0,0,5" VerticalAlignment="Center">
          <StackPanel Orientation="Horizontal" Margin="2,0,9,3"><TextBlock Text="Формат:" VerticalAlignment="Center" Margin="0,0,5,0"/><ComboBox x:Name="FormatFilter" Width="112" SelectedIndex="0" SelectedValuePath="Tag" IsEnabled="False" ToolTip="Фильтр списка доступен после анализа"><ComboBoxItem Content="Все форматы" Tag="All"/><ComboBoxItem Content="RAW" Tag="RAW"/><ComboBoxItem Content="JPEG" Tag="JPEG"/><ComboBoxItem Content="Другие" Tag="OTHER"/></ComboBox></StackPanel>
          <StackPanel Orientation="Horizontal" Margin="0,0,9,3"><TextBlock Text="Вердикт:" VerticalAlignment="Center" Margin="0,0,5,0"/><ComboBox x:Name="ReportFilter" Width="205" SelectedIndex="0" SelectedValuePath="Tag" IsEnabled="False" ToolTip="Фильтр списка доступен после анализа"><ComboBoxItem Content="Все" Tag="All"/><ComboBoxItem Content="Отмеченные на удаление" Tag="Delete"/><ComboBoxItem Content="Смаз" Tag="Blur"/><ComboBoxItem Content="Точный дубль" Tag="ExactDuplicate"/><ComboBoxItem Content="Кадр из похожей серии" Tag="Series"/><ComboBoxItem Content="Нерезкие глаза" Tag="Eyes"/><ComboBoxItem Content="Другие причины удаления" Tag="OtherDelete"/><ComboBoxItem Content="Оставляемые" Tag="Keep"/><ComboBoxItem Content="Защищённые" Tag="Protected"/><ComboBoxItem Content="Требуют проверки" Tag="Review"/></ComboBox></StackPanel>
          <StackPanel Orientation="Horizontal" Margin="0,0,9,3"><TextBlock Text="Дата с:" VerticalAlignment="Center" Margin="0,0,4,0"/><DatePicker x:Name="DateFromFilter" Width="112" SelectedDateFormat="Short" ToolTip="Ограничивает анализ и список. Сначала используется дата съёмки, затем дата изменения файла"/></StackPanel>
          <StackPanel Orientation="Horizontal" Margin="0,0,9,3"><TextBlock Text="по:" VerticalAlignment="Center" Margin="0,0,4,0"/><DatePicker x:Name="DateToFilter" Width="112" SelectedDateFormat="Short" ToolTip="Включительная дата; ограничивает анализ и список"/></StackPanel>
          <StackPanel Orientation="Horizontal" Margin="0,0,9,3"><TextBlock Text="Размер, МБ:" VerticalAlignment="Center" Margin="0,0,4,0"/><TextBox x:Name="MinSizeFilter" Width="58" Padding="3" ToolTip="Минимальный размер; ограничивает анализ и список"/><TextBlock Text="—" VerticalAlignment="Center" Margin="3,0"/><TextBox x:Name="MaxSizeFilter" Width="58" Padding="3" ToolTip="Максимальный размер; ограничивает анализ и список"/></StackPanel>
          <Button x:Name="ClearReportFiltersButton" Content="Сбросить" Padding="8,3" Margin="0,0,0,3" ToolTip="Очистить все фильтры"/>
          <Button x:Name="SelectVisibleButton" Content="Выбрать показанные" Padding="8,3" Margin="6,0,0,3" ToolTip="Выбрать только строки, видимые при текущих фильтрах" IsEnabled="False"/>
        </WrapPanel>
      <DataGrid x:Name="ReportGrid" Grid.Row="1" AutoGenerateColumns="False" IsReadOnly="False" CanUserAddRows="False" SelectionMode="Single" SelectionUnit="FullRow" HeadersVisibility="Column" GridLinesVisibility="Horizontal" Background="White" RowHeight="66" EnableRowVirtualization="True" VirtualizingPanel.VirtualizationMode="Recycling" ScrollViewer.CanContentScroll="True" ScrollViewer.HorizontalScrollBarVisibility="Auto">
        <DataGrid.Resources>
          <Style TargetType="DataGridRow">
            <Setter Property="Background" Value="White"/>
            <Setter Property="Foreground" Value="#17212B"/>
            <Style.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter Property="Background" Value="#E5F1F8"/>
                <Setter Property="Foreground" Value="#17212B"/>
              </Trigger>
            </Style.Triggers>
          </Style>
        </DataGrid.Resources>
        <DataGrid.Columns>
          <DataGridTemplateColumn Header="Превью" Width="94" IsReadOnly="True">
            <DataGridTemplateColumn.CellTemplate><DataTemplate><Image Source="{Binding PreviewImage}" Width="82" Height="56" Stretch="Uniform"/></DataTemplate></DataGridTemplateColumn.CellTemplate>
          </DataGridTemplateColumn>
          <DataGridTemplateColumn Header="Выбрать" Width="64" IsReadOnly="True">
            <DataGridTemplateColumn.CellTemplate>
              <DataTemplate><CheckBox IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" IsThreeState="False" HorizontalAlignment="Center" VerticalAlignment="Center" Focusable="False"/></DataTemplate>
            </DataGridTemplateColumn.CellTemplate>
          </DataGridTemplateColumn>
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
          <Border Background="#E9EDF1" ClipToBounds="True"><Image x:Name="PreviewImage" Stretch="Uniform" Cursor="Hand" ToolTip="Дважды щёлкните, чтобы открыть крупное превью"/></Border>
          <TextBox x:Name="DetailText" Grid.Row="1" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" BorderThickness="0" Padding="4" MinHeight="95"/>
        </Grid>
      </Border>
    </Grid>
    <DockPanel Grid.Row="4" Margin="0,10,0,0" LastChildFill="False">
      <StackPanel Orientation="Horizontal" DockPanel.Dock="Left">
        <Button x:Name="ClearMarksButton" Content="Снять выбор" Padding="12,6" IsEnabled="False" Margin="0,0,8,0"/>
        <Button x:Name="CopySelectedButton" Content="Копировать выбранные…" Padding="10,6" IsEnabled="False" Margin="0,0,8,0"/>
        <Button x:Name="MoveSelectedButton" Content="Переместить выбранные…" Padding="10,6" IsEnabled="False" Margin="0,0,8,0"/>
        <Button x:Name="RestoreButton" Content="Восстановить…" Padding="9,6" Margin="8,0,0,0" IsEnabled="False" ToolTip="Восстановить удалённые файлы выбранной папки из Корзины Windows"/>
      </StackPanel>
      <TextBlock x:Name="CountText" Text="Отчёт ещё не сформирован." VerticalAlignment="Center" Margin="14,0,0,0" Foreground="#536273"/>
      <Button x:Name="DeleteButton" DockPanel.Dock="Right" Content="Удалить выбранные…" Padding="16,7" Background="#A33A3A" Foreground="White" FontWeight="SemiBold" IsEnabled="False"/>
    </DockPanel>
  </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)
$names = 'FolderBox SelectedFolderText RestoreButton BrowseButton RawCheck JpegCheck OtherCheck AnalysisSettingsButton StorageSettingsButton FormatFilter ReportFilter DateFromFilter DateToFilter MinSizeFilter MaxSizeFilter ClearReportFiltersButton SelectVisibleButton AnalyzeButton StopButton Progress StatusText ReportGrid PreviewImage DetailText ClearMarksButton CopySelectedButton MoveSelectedButton CountText DeleteButton'.Split(' ')
foreach ($name in $names) { Set-Variable -Scope Script -Name $name -Value $script:Window.FindName($name) }
$script:ClearCacheButton = $null
$script:StorageCacheSizeText = $null
$script:StorageSettingsDialog = $null
$script:ReportGrid.Add_LoadingRow({
  param($sender,$eventArgs)
  $row=$eventArgs.Row.Item
  if($row -and $row.PreviewPath){$row.PreviewImage=Get-PreviewBitmap ([string]$row.PreviewPath)}
})
$script:ReportGrid.Add_UnloadingRow({
  param($sender,$eventArgs)
  $row=$eventArgs.Row.Item
  if($row){$row.PreviewImage=$null}
})
$script:CacheRoot = Join-Path $env:LOCALAPPDATA 'CleanPhotos\PreviewCache'
$script:CacheIndexPath = Join-Path $env:LOCALAPPDATA 'CleanPhotos\CacheIndex.json'
$script:FolderScopeSettingsPath = Join-Path $env:LOCALAPPDATA 'CleanPhotos\FolderScopes.json'
$script:FolderScopeSettings = @{}
$script:FolderScopeSettingsLoaded = $false
$script:CurrentScopeRoot = ''
$script:IncludeSubfolders = $true
$script:ExcludedSubfolders = @()
$script:SelectedRootScopes = @()
$script:RecentFolders = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
$script:RecoveryFolder = ''
$script:RecoveryFolders = @()
$script:CurrentRecycleRecords = @()
$script:AnalysisPreferences = [pscustomobject]@{Exact=$true;Series=$true;Blur=$true;FaceEyes=$false;BirdEyes=$false;Strictness='Обычно'}
$script:ReportView = $null
$script:ProcessingMarkerIndex = @{}
$script:State = $null
$script:FolderScanWorker = $null
$script:FolderScanState = $null
$script:PendingFolderScan = $null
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

function Set-Status([string]$text) { $script:StatusText.Text = $text; $script:StatusText.ToolTip=$null }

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

function Get-PreviewBitmap([string]$path) {
  if (!$path -or !(Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  try {
    $bitmap = New-Object Windows.Media.Imaging.BitmapImage
    $bitmap.BeginInit()
    $bitmap.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $bitmap.UriSource = [Uri]$path
    $bitmap.EndInit()
    $bitmap.Freeze()
    return $bitmap
  } catch { return $null }
}

function Show-LargePreview($row) {
  if(!$row){return}
  $bitmap=$script:PreviewImage.Source
  if(!$bitmap -and $row.PreviewPath){$bitmap=Get-PreviewBitmap ([string]$row.PreviewPath)}
  if(!$bitmap){return}
  $workArea=[System.Windows.SystemParameters]::WorkArea
  $previewWindow=New-Object System.Windows.Window
  $previewWindow.Title="Просмотр — $($row.Name)"
  $previewWindow.Owner=$script:Window
  $previewWindow.WindowStartupLocation=[System.Windows.WindowStartupLocation]::CenterOwner
  $previewWindow.Width=[Math]::Max(480,[Math]::Min(1200,$workArea.Width*0.9))
  $previewWindow.Height=[Math]::Max(360,[Math]::Min(900,$workArea.Height*0.9))
  $previewWindow.Background=[System.Windows.Media.Brushes]::Black
  $previewWindow.Content=New-Object System.Windows.Controls.Image -Property @{Source=$bitmap;Stretch=[System.Windows.Media.Stretch]::Uniform}
  [void]$previewWindow.ShowDialog()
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

$iconPath = Join-Path $PSScriptRoot 'CleanPhotos.ico'
if (Test-Path -LiteralPath $iconPath -PathType Leaf) {
  try {
    $iconDecoder = [Windows.Media.Imaging.BitmapDecoder]::Create([Uri]$iconPath,[Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,[Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
    $script:Window.Icon = $iconDecoder.Frames[$iconDecoder.Frames.Count - 1]
  } catch { Write-AppError 'load-app-icon' $_ | Out-Null }
}

function Update-ReportSummary {
  if (!$script:State -or !$script:State.Rows) { return }
  $rows=@($script:State.Rows);$visible=@(Get-VisibleReportRows)
  $selectedVisible=@($visible|Where-Object Selected).Count
  $protected=@($rows|Where-Object IsProcessingProtected).Count
  $script:CountText.Text="Показано: $($visible.Count)/$($rows.Count) · выбрано: $selectedVisible · защищено: $protected"
  $optionsMatch=$false
  try { $optionsMatch=(Test-SameScanOptions $script:State.Options (Get-CurrentScanOptions)) } catch {}
  $script:DeleteButton.IsEnabled = ($selectedVisible -gt 0 -and $script:State.Complete -and $optionsMatch -and !$script:State.Running)
  $script:ClearMarksButton.IsEnabled=($selectedVisible -gt 0 -and !$script:State.Running)
  if ($script:State.Complete -and !$optionsMatch) { Set-Status 'Параметры изменились. Запустите анализ заново.' }
  Update-TransferButtons
}

function Get-CurrentScanOptions {
  $kinds = @(); if ($script:RawCheck.IsChecked) { $kinds += 'RAW' }; if ($script:JpegCheck.IsChecked) { $kinds += 'JPEG' }; if ($script:OtherCheck.IsChecked) { $kinds += 'OTHER' }
  $rootScopes=@($script:SelectedRootScopes)
  if(!$rootScopes.Count -and $script:FolderBox.Text.Trim()){$rootScopes=@([pscustomobject]@{Root=[IO.Path]::GetFullPath($script:FolderBox.Text.Trim());Recursive=[bool]$script:IncludeSubfolders;ExcludedPaths=@($script:ExcludedSubfolders)})}
  $root=if($rootScopes.Count){[IO.Path]::GetFullPath([string]$rootScopes[0].Root)}else{''}
  return [pscustomobject]@{
    Root=$root
    RootScopes=$rootScopes
    Recursive=[bool]($rootScopes.Count -gt 0 -and @($rootScopes|Where-Object{!$_.Recursive}).Count -eq 0)
    ExcludedSubfolders=if($rootScopes.Count -eq 1 -and $rootScopes[0].Recursive){@($rootScopes[0].ExcludedPaths)}else{@()}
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
  $script:IncludeSubfolders = [bool]$options.Recursive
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

function Test-ReportRowMatchesFilters($item) {
  if(!$item){return $false}
  $filters=$script:ReportFilterState
  if(!$filters){return $true}
  if($filters.Format -ne 'All' -and [string]$item.Kind -ne [string]$filters.Format){return $false}
  $isProtected=[bool]$item.IsProcessingProtected -or ([string]$item.Status -like 'Защищён*')
  $needsReview=([string]$item.Status -in @('Проверить','Не удалось проверить файл','Превью недоступно','Ошибка чтения','Ошибка анализатора','Пропущен по тайм-ауту','Остановлено','Ошибка удаления','Файл не найден','Изменён после анализа'))
  $reason=[string]$item.Reason;$group=[string]$item.GroupLabel;$status=[string]$item.Status
  $isBlur=($status -eq 'Кандидат: смаз' -or $group -eq 'Смазанный кадр')
  $isExactDuplicate=($status -eq 'Точный дубль' -or $group -eq 'Точный дубль' -or $reason -like 'Содержимое файла полностью совпадает с *')
  $isSeries=($group -like 'Серия*' -or $reason -like '*кадр серии*' -or $reason -like '*серии*похож*')
  $isEyes=($status -eq 'Нерезкие глаза' -or $group -like '*глаз*' -or $reason -like '*глаз*')
  switch([string]$filters.Verdict){
    'Delete' {if(!$item.DeleteCandidate){return $false}}
    'Blur' {if(!$item.DeleteCandidate -or !$isBlur){return $false}}
    'ExactDuplicate' {if(!$item.DeleteCandidate -or !$isExactDuplicate){return $false}}
    'Series' {if(!$item.DeleteCandidate -or !$isSeries){return $false}}
    'Eyes' {if(!$item.DeleteCandidate -or !$isEyes){return $false}}
    'OtherDelete' {if(!$item.DeleteCandidate -or $isBlur -or $isExactDuplicate -or $isSeries -or $isEyes){return $false}}
    'Protected' {if(!$isProtected){return $false}}
    'Review' {if(!$needsReview){return $false}}
    'Keep' {if($item.DeleteCandidate -or $isProtected -or $needsReview){return $false}}
  }
  if($filters.DateFrom -or $filters.DateTo){
    $rowDate=$item.CaptureTime
    if(!$rowDate){$rowDate=$item.LastWriteTime}
    if(!$rowDate){return $false}
    try{if($rowDate -is [string]){$rowDate=[datetime]::Parse([string]$rowDate,[Globalization.CultureInfo]::CurrentCulture)}else{$rowDate=[datetime]$rowDate}}catch{return $false}
    if($filters.DateFrom -and $rowDate.Date -lt $filters.DateFrom.Date){return $false}
    if($filters.DateTo -and $rowDate.Date -gt $filters.DateTo.Date){return $false}
  }
  $sizeMb=([double]$item.Length)/1MB
  if($null -ne $filters.MinSizeMB -and $sizeMb -lt [double]$filters.MinSizeMB){return $false}
  if($null -ne $filters.MaxSizeMB -and $sizeMb -gt [double]$filters.MaxSizeMB){return $false}
  return $true
}

function Get-VisibleReportRows {
  $visible=New-Object 'System.Collections.Generic.List[object]'
  if($script:ReportView){foreach($item in $script:ReportView){$visible.Add($item)}}
  elseif($script:State -and $script:State.Rows){foreach($item in $script:State.Rows){$visible.Add($item)}}
  return $visible.ToArray()
}

function Update-TransferButtons {
  $enabled=[bool]($script:State -and $script:State.Rows -and !$script:State.Running)
  $visibleRows=@(Get-VisibleReportRows)
  $count=0;foreach($row in $visibleRows){if($row.Selected){$count++}}
  $script:SelectVisibleButton.IsEnabled=($enabled -and $visibleRows.Count -gt 0)
  $script:CopySelectedButton.IsEnabled=($enabled -and $count -gt 0)
  $script:MoveSelectedButton.IsEnabled=($enabled -and $count -gt 0)
}

function Get-VisibleSelectedRows {
  return @(Get-VisibleReportRows|Where-Object Selected)
}

function Clear-DatePickerWatermark($picker) {
  if(!$picker){return}
  [void]$picker.ApplyTemplate()
  $textBox=$picker.Template.FindName('PART_TextBox',$picker)
  if(!$textBox){
    $textBoxType=$picker.GetType().Assembly.GetType('System.Windows.Controls.Primitives.DatePickerTextBox')
    if($textBoxType){$textBox=Find-VisualChildOfType $picker $textBoxType}
  }
  if(!$textBox){return}
  $flags=[Reflection.BindingFlags]::Instance -bor [Reflection.BindingFlags]::NonPublic
  $property=$textBox.GetType().GetProperty('Watermark',$flags)
  if($property){try{$property.SetValue($textBox,'')}catch{}}
}

function Reset-ReportFilters {
  $script:SuppressReportFilterEvents=$true
  $script:FormatFilter.SelectedIndex=0;$script:ReportFilter.SelectedIndex=0
  $script:DateFromFilter.SelectedDate=$null;$script:DateToFilter.SelectedDate=$null
  $script:MinSizeFilter.Text='';$script:MaxSizeFilter.Text=''
  $script:MinSizeFilter.BorderBrush=[Windows.Media.BrushConverter]::new().ConvertFromString('#AAB4BE')
  $script:MaxSizeFilter.BorderBrush=[Windows.Media.BrushConverter]::new().ConvertFromString('#AAB4BE')
  $script:DateFromFilter.BorderBrush=[Windows.Media.BrushConverter]::new().ConvertFromString('#AAB4BE')
  $script:DateToFilter.BorderBrush=[Windows.Media.BrushConverter]::new().ConvertFromString('#AAB4BE')
  Clear-DatePickerWatermark $script:DateFromFilter;Clear-DatePickerWatermark $script:DateToFilter
  $script:ReportFilterState=@{Format='All';Verdict='All';DateFrom=$null;DateTo=$null;MinSizeMB=$null;MaxSizeMB=$null}
  $script:ReportFiltersValid=$true
  $script:SuppressReportFilterEvents=$false
}

function Read-SizeFilterValue($textBox) {
  $text=[string]$textBox.Text
  if([string]::IsNullOrWhiteSpace($text)){return [pscustomobject]@{Valid=$true;Value=$null}}
  $value=0.0
  $valid=[double]::TryParse($text.Trim(),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::CurrentCulture,[ref]$value)
  if(!$valid){$normalized=$text.Trim().Replace(',','.');$valid=[double]::TryParse($normalized,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$value)}
  $valid=$valid -and $value -ge 0
  return [pscustomobject]@{Valid=$valid;Value=$(if($valid){$value}else{$null})}
}

function Update-ReportFilters {
  if($script:SuppressReportFilterEvents){return}
  $script:ReportFiltersValid=$false
  $min=Read-SizeFilterValue $script:MinSizeFilter;$max=Read-SizeFilterValue $script:MaxSizeFilter
  $normalBrush=[Windows.Media.BrushConverter]::new().ConvertFromString('#AAB4BE')
  $errorBrush=[Windows.Media.BrushConverter]::new().ConvertFromString('#D64545')
  $script:MinSizeFilter.BorderBrush=if($min.Valid){$normalBrush}else{$errorBrush}
  $script:MaxSizeFilter.BorderBrush=if($max.Valid){$normalBrush}else{$errorBrush}
  if(!$min.Valid -or !$max.Valid){Set-Status 'Размер вводится числом в мегабайтах, например 10 или 1,5.';return}
  if($null -ne $min.Value -and $null -ne $max.Value -and $min.Value -gt $max.Value){
    $script:MinSizeFilter.BorderBrush=$errorBrush;$script:MaxSizeFilter.BorderBrush=$errorBrush
    Set-Status 'Минимальный размер не может быть больше максимального.';return
  }
  $fromDate=$null;$toDate=$null
  if($null -ne $script:DateFromFilter.SelectedDate){$fromDate=([datetime]$script:DateFromFilter.SelectedDate).Date}
  if($null -ne $script:DateToFilter.SelectedDate){$toDate=([datetime]$script:DateToFilter.SelectedDate).Date}
  if($fromDate -and $toDate -and $fromDate -gt $toDate){Set-Status 'Начальная дата не может быть позже конечной.';return}
  $script:ReportFilterState=@{Format=[string]$script:FormatFilter.SelectedValue;Verdict=[string]$script:ReportFilter.SelectedValue;DateFrom=$fromDate;DateTo=$toDate;MinSizeMB=$min.Value;MaxSizeMB=$max.Value}
  $script:ReportFiltersValid=$true
  Refresh-ReportRows
}

function Set-ReportRows($rows) {
  $view=[System.Windows.Data.CollectionViewSource]::GetDefaultView($rows)
  $view.Filter=[System.Predicate[object]]{param($item) return (Test-ReportRowMatchesFilters $item)}
  $script:ReportView=$view
  $script:ReportGrid.ItemsSource=$view
}

function Refresh-ReportRows {
  if($script:ReportView){$script:ReportView.Refresh()}
  if($script:State -and $script:State.Rows){Update-ReportSummary}
  Update-TransferButtons
}

function Set-ScanControlsEnabled([bool]$enabled) {
  $script:BrowseButton.IsEnabled=$enabled
  foreach ($control in @($script:RawCheck,$script:JpegCheck,$script:OtherCheck,$script:AnalysisSettingsButton,$script:StorageSettingsButton)) { $control.IsEnabled=$enabled }
}

function Set-ReportFilterAvailability([bool]$hasResults,[bool]$busy=$false) {
  if(!$hasResults){
    $script:SuppressReportFilterEvents=$true;$script:FormatFilter.SelectedIndex=0;$script:ReportFilter.SelectedIndex=0;$script:SuppressReportFilterEvents=$false
    if($script:ReportFilterState){$script:ReportFilterState.Format='All';$script:ReportFilterState.Verdict='All'}
  }
  $script:FormatFilter.IsEnabled=($hasResults -and !$busy)
  $script:ReportFilter.IsEnabled=($hasResults -and !$busy)
  foreach($control in @($script:DateFromFilter,$script:DateToFilter,$script:MinSizeFilter,$script:MaxSizeFilter,$script:ClearReportFiltersButton)){$control.IsEnabled=!$busy}
  Update-TransferButtons
}

function Update-CacheScanSummary($scan,[bool]$completed=$false) {
  if (!$scan) { return }
  $marked=[int]$scan.DeleteMarked
  $protected=[int]$scan.Protected
  $visible=@(Get-VisibleReportRows)
  $markedVisible=@($visible|Where-Object DeleteCandidate).Count
  if ($completed) {
    $script:CountText.Text="Показано: $($visible.Count)/$($scan.Rows.Count) · удалить в списке: $markedVisible (всего $marked) · защищено: $protected · кэш: $($scan.CacheHits)"
  } else {
    $script:CountText.Text="Проверка: $($scan.Index)/$($scan.Files.Count) · показано: $($visible.Count) · удалить в списке: $markedVisible · защищено: $protected · кэш: $($scan.CacheHits)"
  }
}

function Invoke-TransferSelectedFiles([ValidateSet('Copy','Move')][string]$operation) {
  if(!$script:State -or $script:State.Running){Show-AppNotice 'Список недоступен' 'Дождитесь загрузки кеша или завершения анализа.';return}
  $visiblePaths=@{};foreach($row in @(Get-VisibleReportRows)){$visiblePaths[[string]$row.Path]=$row}
  $selected=@(Get-VisibleSelectedRows)
  if(!$selected.Count){Show-AppNotice 'Ничего не выбрано' 'Выберите строки в списке. Для нескольких строк используйте Ctrl или Shift.';return}
  $dialogXaml=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Папка назначения" Width="570" SizeToContent="Height" MinWidth="520" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <StackPanel Margin="18">
    <TextBlock x:Name="TransferHeading" FontSize="19" FontWeight="SemiBold" Foreground="#17212B" Margin="0,0,0,8"/>
    <TextBlock x:Name="TransferCount" Foreground="#536273" Margin="0,0,0,12"/>
    <TextBlock Text="Файлы с таким же именем будут пропущены, существующие файлы не перезаписываются." TextWrapping="Wrap" Foreground="#8A4B08" Margin="0,0,0,10"/>
    <TextBlock Text="Папка назначения:" Margin="0,0,0,4"/>
    <DockPanel Margin="0,0,0,14">
      <Button x:Name="TransferBrowse" DockPanel.Dock="Right" Content="Выбрать или создать…" Padding="8,4" Margin="6,0,0,0"/>
      <TextBox x:Name="TransferPath" Padding="5" VerticalContentAlignment="Center"/>
    </DockPanel>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
      <Button Content="Отмена" IsCancel="True" IsDefault="True" MinWidth="90" Padding="12,6" Margin="0,0,8,0"/>
      <Button x:Name="TransferConfirm" MinWidth="150" Padding="12,6"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
  $dialog=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml)));$dialog.Owner=$script:Window
  $dialog.FindName('TransferHeading').Text=if($operation -eq 'Copy'){'Копировать выбранные файлы'}else{'Переместить выбранные файлы'}
  $dialog.FindName('TransferCount').Text="Выбрано файлов: $($selected.Count). Будут обработаны только строки, видимые при текущих фильтрах."
  $confirm=$dialog.FindName('TransferConfirm');$confirm.Content=if($operation -eq 'Copy'){'Копировать'}else{'Переместить'}
  $dialog.FindName('TransferBrowse').Add_Click({$picker=New-Object System.Windows.Forms.FolderBrowserDialog;$picker.Description='Выберите папку назначения';$picker.ShowNewFolderButton=$true;$current=$dialog.FindName('TransferPath').Text.Trim();if($current -and (Test-Path -LiteralPath $current -PathType Container)){$picker.SelectedPath=$current};if($picker.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK){$dialog.FindName('TransferPath').Text=$picker.SelectedPath};$picker.Dispose()})
  $confirm.Add_Click({$path=$dialog.FindName('TransferPath').Text.Trim();if([string]::IsNullOrWhiteSpace($path) -or !(Test-Path -LiteralPath $path -PathType Container)){Show-AppNotice 'Папка не найдена' 'Выберите или создайте существующую папку назначения.';return};$dialog.Tag=$path;$dialog.DialogResult=$true;$dialog.Close()})
  if($dialog.ShowDialog() -ne $true){return}
  $destination=[string]$dialog.Tag
  $verb=if($operation -eq 'Copy'){'скопировать'}else{'переместить'}
  $answer=[System.Windows.MessageBox]::Show($script:Window,"$verb $($selected.Count) файлов в:`n$destination`n`nПродолжить?",'Подтверждение',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Question)
  if($answer -ne [System.Windows.MessageBoxResult]::Yes){return}
  $done=0;$skipped=0
  foreach($row in $selected){
    try{
      if(!(Test-Path -LiteralPath $row.Path -PathType Leaf)){$skipped++;continue}
      $target=Join-Path $destination ([IO.Path]::GetFileName([string]$row.Path))
      if([string]::Equals([IO.Path]::GetFullPath([string]$row.Path),[IO.Path]::GetFullPath($target),[StringComparison]::OrdinalIgnoreCase) -or (Test-Path -LiteralPath $target)){$skipped++;continue}
      if($operation -eq 'Copy'){Copy-Item -LiteralPath $row.Path -Destination $target -ErrorAction Stop}else{Move-Item -LiteralPath $row.Path -Destination $target -ErrorAction Stop;$row.Selected=$false;$row.DeleteCandidate=$false;$row.Status='Перемещён';$row.Reason='Перемещён пользователем в '+$destination}
      $done++
    }catch{$skipped++}
  }
  if($operation -eq 'Move' -and $script:State.Complete){Save-AnalysisReport|Out-Null}
  Refresh-ReportRows;Update-ReportSummary
  [System.Windows.MessageBox]::Show($script:Window,"Успешно: $done`nПропущено или ошибка: $skipped",'Результат',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information)|Out-Null
}

function Show-DeleteDialog($marked,[long]$totalBytes,[bool]$allowEmptyFolders) {
  $dialogXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Подтверждение удаления" Width="480" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <StackPanel Margin="20" Width="440">
    <TextBlock Text="Удалить выбранные фотографии из текущего списка?" FontSize="19" FontWeight="SemiBold" Foreground="#17212B" Margin="0,0,0,7"/>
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
      <Button x:Name="ConfirmDelete" Content="Удалить выбранные" MinWidth="150" Padding="12,6" Background="#A33A3A" Foreground="White"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
  $reader=New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml); $dialog=[Windows.Markup.XamlReader]::Load($reader); $dialog.Owner=$script:Window
  $summary=$dialog.FindName('DeleteSummary'); $recycle=$dialog.FindName('RecycleOption'); $permanent=$dialog.FindName('PermanentOption'); $empty=$dialog.FindName('EmptyFoldersOption')
  $summary.Text=('В текущем фильтре выбрано: {0} · размер: {1:N2} ГБ. Файлы с маркерами обработки защищены.' -f $marked.Count,($totalBytes/1GB))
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
  $leftExcluded=if($left.PSObject.Properties.Name -contains 'ExcludedSubfolders'){@($left.ExcludedSubfolders|ForEach-Object{[IO.Path]::GetFullPath([string]$_).ToUpperInvariant()}|Sort-Object -Unique)}else{@()}
  $rightExcluded=if($right.PSObject.Properties.Name -contains 'ExcludedSubfolders'){@($right.ExcludedSubfolders|ForEach-Object{[IO.Path]::GetFullPath([string]$_).ToUpperInvariant()}|Sort-Object -Unique)}else{@()}
  if ((ConvertTo-Json -InputObject $leftExcluded -Compress) -ne (ConvertTo-Json -InputObject $rightExcluded -Compress)) { return $false }
  $leftScopes=if($left.PSObject.Properties.Name -contains 'RootScopes' -and @($left.RootScopes).Count){@($left.RootScopes)}else{@([pscustomobject]@{Root=$left.Root;Recursive=$left.Recursive;ExcludedPaths=$leftExcluded})}
  $rightScopes=if($right.PSObject.Properties.Name -contains 'RootScopes' -and @($right.RootScopes).Count){@($right.RootScopes)}else{@([pscustomobject]@{Root=$right.Root;Recursive=$right.Recursive;ExcludedPaths=$rightExcluded})}
  $normalizeScopes={param($scopes) @($scopes|ForEach-Object{[pscustomobject]@{Root=[IO.Path]::GetFullPath([string]$_.Root).ToUpperInvariant();Recursive=[bool]$_.Recursive;ExcludedPaths=@($_.ExcludedPaths|ForEach-Object{[IO.Path]::GetFullPath([string]$_).ToUpperInvariant()}|Sort-Object -Unique)}}|Sort-Object Root)}
  if ((ConvertTo-Json -InputObject (&$normalizeScopes $leftScopes) -Compress -Depth 5) -ne (ConvertTo-Json -InputObject (&$normalizeScopes $rightScopes) -Compress -Depth 5)) { return $false }
  return $true
}

function Test-CachedReportReady($metadata,$savedOptions,$currentOptions,[int]$fileCount,[int]$matchedCount) {
  if (!$metadata -or !$savedOptions -or !$metadata.Complete -or $fileCount -le 0 -or $matchedCount -ne $fileCount) { return $false }
  # The saved report may cover a wider folder scope than the current selection.
  # Cached rows are verified individually by cache key and fingerprint, so a
  # narrower scope is safe when every file currently in scope has a matching verdict.
  try {
    if (![string]::Equals([IO.Path]::GetFullPath([string]$savedOptions.Root),[IO.Path]::GetFullPath([string]$currentOptions.Root),[StringComparison]::OrdinalIgnoreCase)) { return $false }
  } catch { return $false }
  foreach ($name in @('Exact','Series','Blur','FaceEyes','BirdEyes','Strictness')) {
    if ([string]$savedOptions.$name -ne [string]$currentOptions.$name) { return $false }
  }
  if($savedOptions.PSObject.Properties.Name -contains 'RootScopes' -and @($savedOptions.RootScopes).Count){
    $savedRoots=@($savedOptions.RootScopes|ForEach-Object{[IO.Path]::GetFullPath([string]$_.Root).ToUpperInvariant()}|Sort-Object -Unique)
    $currentRoots=if($currentOptions.PSObject.Properties.Name -contains 'RootScopes' -and @($currentOptions.RootScopes).Count){@($currentOptions.RootScopes|ForEach-Object{[IO.Path]::GetFullPath([string]$_.Root).ToUpperInvariant()}|Sort-Object -Unique)}else{@([IO.Path]::GetFullPath([string]$currentOptions.Root).ToUpperInvariant())}
    if((ConvertTo-Json -InputObject $savedRoots -Compress) -ne (ConvertTo-Json -InputObject $currentRoots -Compress)){return $false}
  }
  return $true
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
  return [CleanPhotoFolderScanner]::GetKindFromExtension($extension)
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
    $scopes=@($state.RootScopes);if(!$scopes.Count){$scopes=@([pscustomobject]@{Root=$state.Root;Recursive=$state.Options.Recursive;ExcludedPaths=@($state.Options.ExcludedSubfolders)})}
    foreach($scope in $scopes){
    $scopeRoot=[IO.Path]::GetFullPath([string]$scope.Root)
    $path = Get-LastFolderVerdictPath $scopeRoot
    New-Item -ItemType Directory -Force -Path ([IO.Path]::GetDirectoryName($path)) | Out-Null
    $rows = @($state.Rows | Where-Object { Test-PathWithinFolder $_.Path $scopeRoot } | ForEach-Object {
      [pscustomobject]@{
        Path=$_.Path; CacheKey=$_.CacheKey; QuickHash=$_.QuickHash; Length=$_.Length
        Status=$_.Status; DeleteCandidate=[bool]$_.DeleteCandidate; Reason=$_.Reason; GroupLabel=$_.GroupLabel
        Sharpness=$_.Sharpness; SharpnessText=$_.SharpnessText; Tenengrad=$_.Tenengrad; Width=$_.Width; Height=$_.Height
        CaptureTime=if ($_.CaptureTime) { ([datetime]$_.CaptureTime).ToString('o',[Globalization.CultureInfo]::InvariantCulture) } else { '' }
        HasXmp=[bool]$_.HasXmp; IsProcessingProtected=[bool]$_.IsProcessingProtected; ProtectionMarkers=@($_.ProtectionMarkers); EmbeddedProcessingMarker=[string]$_.EmbeddedProcessingMarker
        PreviewPath=$_.PreviewPath; Kind=$_.Kind; Extension=$_.Extension
      }
    })
    $options=[pscustomobject]@{};foreach($property in $state.Options.PSObject.Properties){$options|Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value -Force};$options.Root=$scopeRoot;$options.RootScopes=@($state.RootScopes);$options.Recursive=[bool]$scope.Recursive;$options.ExcludedSubfolders=@($scope.ExcludedPaths)
    [pscustomobject]@{
      SchemaVersion=1; Root=$scopeRoot; SavedAt=(Get-Date).ToString('o')
      Complete=[bool]$state.Complete; Options=$options; Rows=$rows
    } |
      ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding UTF8
    }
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
    if (!$metadata.DifferenceHash -or !$metadata.SceneDescriptor -or !$metadata.Tenengrad) {
      $metrics=[CleanPhotoCore]::AnalyzePreviewMetrics($paths.Preview)
      if ($metrics) {
        $metadata | Add-Member -NotePropertyName DifferenceHash -NotePropertyValue ([UInt64]$metrics.DifferenceHash).ToString('X16') -Force
        $metadata | Add-Member -NotePropertyName SceneDescriptor -NotePropertyValue ([Convert]::ToBase64String([byte[]]$metrics.SceneDescriptor)) -Force
        $metadata | Add-Member -NotePropertyName Tenengrad -NotePropertyValue ([double]$metrics.Tenengrad) -Force
        try { $metadata | ConvertTo-Json -Compress | Set-Content -LiteralPath $paths.Metadata -Encoding UTF8 } catch {}
      }
    }
    return [pscustomobject]@{
      PreviewPath=$paths.Preview; Error=''; Sharpness=[double]$metadata.Sharpness; Tenengrad=if($metadata.Tenengrad){[double]$metadata.Tenengrad}elseif($metrics){[double]$metrics.Tenengrad}else{0}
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

function Get-FolderScopeKey([string]$root) {
  return ([IO.Path]::GetFullPath($root).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar).ToUpperInvariant())
}

function Read-FolderScopeSettings {
  if ($script:FolderScopeSettingsLoaded) { return }
  $script:FolderScopeSettingsLoaded=$true
  if (!(Test-Path -LiteralPath $script:FolderScopeSettingsPath -PathType Leaf)) { return }
  try {
    $settings=Get-Content -LiteralPath $script:FolderScopeSettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($entry in @($settings)) {
      if (!$entry.Root) { continue }
      $root=[IO.Path]::GetFullPath([string]$entry.Root)
      $paths=@($entry.ExcludedPaths | Where-Object { $_ -and (Test-PathWithinFolder ([string]$_) $root) -and ![string]::Equals([IO.Path]::GetFullPath([string]$_),$root,[StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $_ -PathType Container) })
      $script:FolderScopeSettings[(Get-FolderScopeKey $root)]=[pscustomobject]@{Root=$root;Recursive=[bool]$entry.Recursive;ExcludedPaths=$paths}
    }
  } catch { $script:FolderScopeSettings=@{} }
}

function Save-FolderScopeSettings {
  try {
    $directory=Split-Path -Parent $script:FolderScopeSettingsPath
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    $records=@($script:FolderScopeSettings.Values | ForEach-Object { [pscustomobject]@{Root=$_.Root;Recursive=[bool]$_.Recursive;ExcludedPaths=@($_.ExcludedPaths)} })
    ConvertTo-Json -InputObject $records -Depth 4 | Set-Content -LiteralPath $script:FolderScopeSettingsPath -Encoding UTF8
  } catch { Write-AppError 'save-folder-scope' $_ | Out-Null }
}

function Get-FolderScopePreference([string]$root) {
  Read-FolderScopeSettings
  $key=Get-FolderScopeKey $root
  if ($script:FolderScopeSettings.ContainsKey($key)) { return $script:FolderScopeSettings[$key] }
  return [pscustomobject]@{Root=[IO.Path]::GetFullPath($root);Recursive=$true;ExcludedPaths=@()}
}

function Set-FolderScopePreference([string]$root,[bool]$recursive,$excludedPaths) {
  Read-FolderScopeSettings
  $root=[IO.Path]::GetFullPath($root)
  $normalized=New-Object 'System.Collections.Generic.List[string]'
  $seen=@{}
  foreach ($candidate in @($excludedPaths | Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath([string]$_) } | Sort-Object @{Expression={ $_.Length }})) {
    if ($seen.ContainsKey($candidate)) { continue };$seen[$candidate]=$true
    if (![string]::Equals($candidate,$root,[StringComparison]::OrdinalIgnoreCase) -and (Test-PathWithinFolder $candidate $root) -and (Test-Path -LiteralPath $candidate -PathType Container)) {
      $covered=$false
      foreach ($parent in $normalized) { if (Test-PathWithinFolder $candidate $parent) { $covered=$true;break } }
      if (!$covered) { $normalized.Add($candidate) }
    }
  }
  $script:FolderScopeSettings[(Get-FolderScopeKey $root)]=[pscustomobject]@{Root=$root;Recursive=$recursive;ExcludedPaths=$normalized.ToArray()}
  Save-FolderScopeSettings
}

function Set-FolderScopeControls([string]$root) {
  if (!(Test-Path -LiteralPath $root -PathType Container)) { return }
  $fullRoot=[IO.Path]::GetFullPath($root)
  $key=Get-FolderScopeKey $fullRoot
  if ($script:CurrentScopeRoot -eq $key) { return }
  $preference=Get-FolderScopePreference $fullRoot
  $script:CurrentScopeRoot=$key
  $script:IncludeSubfolders=[bool]$preference.Recursive
  $script:ExcludedSubfolders=@($preference.ExcludedPaths)
}

function Get-DescendantDirectories([string]$root) {
  $result=New-Object 'System.Collections.Generic.List[string]'
  $pending=New-Object 'System.Collections.Generic.Stack[string]'
  $pending.Push([IO.Path]::GetFullPath($root))
  while ($pending.Count -gt 0) {
    $parent=$pending.Pop()
    try { $children=[IO.Directory]::GetDirectories($parent) } catch { continue }
    [Array]::Sort($children,[StringComparer]::OrdinalIgnoreCase)
    for ($index=$children.Length-1;$index -ge 0;$index--) {
      $child=$children[$index]
      try { if (([IO.File]::GetAttributes($child) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue } } catch { continue }
      $result.Add($child);$pending.Push($child)
    }
  }
  return ,$result
}

function Get-DirectScopeDirectories([string]$path) {
  try { $children=[IO.Directory]::GetDirectories($path) } catch { return @() }
  $result=New-Object 'System.Collections.Generic.List[string]'
  foreach($child in $children){try{if((([IO.File]::GetAttributes($child)-band[IO.FileAttributes]::ReparsePoint)-eq 0)){$result.Add($child)}}catch{}}
  $array=$result.ToArray();[Array]::Sort($array,[StringComparer]::OrdinalIgnoreCase);return ,$array
}

function Test-PickerHasSubfolders([string]$path) {
  try {
    foreach($child in [IO.Directory]::EnumerateDirectories($path)) {
      try { if((([IO.File]::GetAttributes($child)-band[IO.FileAttributes]::ReparsePoint)-eq 0)){return $true} } catch {}
    }
  } catch {}
  return $false
}

function Update-FolderRootPickerSummary {
  if (!$script:FolderPickerSummary -or !$script:FolderPickerRows) { return }
  $rows=@($script:FolderPickerRows)
  $recursiveCount=@($rows|Where-Object{[bool]$_.Recursive}).Count
  $script:FolderPickerSummary.Text="Папок: $($rows.Count) · с подпапками: $recursiveCount"
  $selected=$script:FolderPickerGrid.SelectedItem
  $script:FolderPickerRemoveButton.IsEnabled=($null -ne $selected)
  $script:FolderPickerExclusionsButton.IsEnabled=($null -ne $selected -and [bool]$selected.Recursive)
  $script:FolderPickerRecentButton.IsEnabled=(@($script:RecentFolders|Where-Object{Test-Path -LiteralPath ([string]$_.Path) -PathType Container}).Count -gt 0)
  $script:FolderPickerApplyButton.IsEnabled=($rows.Count -gt 0)
}

function Add-FolderPickerRoot([string]$path) {
  if(!$path -or !(Test-Path -LiteralPath $path -PathType Container)){return}
  $root=[IO.Path]::GetFullPath($path)
  foreach($existing in $script:FolderPickerRows){if([string]::Equals([string]$existing.Root,$root,[StringComparison]::OrdinalIgnoreCase)){$script:FolderPickerGrid.SelectedItem=$existing;Update-FolderRootPickerSummary;return}}
  $preference=Get-FolderScopePreference $root
  $row=[pscustomobject]@{Root=$root;Recursive=[bool]$preference.Recursive;ExcludedPaths=@($preference.ExcludedPaths);ExcludedCount=@($preference.ExcludedPaths).Count}
  $script:FolderPickerRows.Add($row);$script:FolderPickerGrid.SelectedItem=$row;Update-FolderRootPickerSummary
}

function Show-RecentFolderDialog {
  $available=@($script:RecentFolders|Where-Object{Test-Path -LiteralPath ([string]$_.Path) -PathType Container})
  if(!$available.Count){return $null}
  $dialogXaml=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Недавние папки" Width="620" Height="420" MinWidth="480" MinHeight="320" ResizeMode="CanResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <Grid Margin="16"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <TextBlock Grid.Row="0" Text="Выберите папку, для которой уже сохранён кэш." TextWrapping="Wrap" Margin="0,0,0,10"/>
    <ListBox x:Name="RecentFolderList" Grid.Row="1" Background="White" BorderBrush="#D8DEE5" DisplayMemberPath="Display"/>
    <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,10,0,0"><Button Content="Отмена" IsCancel="True" MinWidth="90" Padding="12,6" Margin="0,0,8,0"/><Button x:Name="RecentFolderAdd" Content="Добавить папку" IsDefault="True" MinWidth="125" Padding="12,6" IsEnabled="False"/></StackPanel>
  </Grid>
</Window>
'@
  $dialog=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml)))
  $dialog.Owner=$script:FolderScopePickerDialog
  $script:RecentFolderDialog=$dialog
  $script:RecentFolderList=$dialog.FindName('RecentFolderList')
  $script:RecentFolderList.ItemsSource=$available
  $button=$dialog.FindName('RecentFolderAdd')
  $script:RecentFolderList.Add_SelectionChanged({$script:RecentFolderDialog.FindName('RecentFolderAdd').IsEnabled=($null -ne $script:RecentFolderList.SelectedItem)})
  $button.Add_Click({if($script:RecentFolderList.SelectedItem){$script:RecentFolderDialog.DialogResult=$true}})
  if($script:RecentFolderList.Items.Count){$script:RecentFolderList.SelectedIndex=0}
  $accepted=[bool]$dialog.ShowDialog()
  $path=if($accepted){[string]$script:RecentFolderList.SelectedItem.Path}else{$null}
  $script:RecentFolderDialog=$null;$script:RecentFolderList=$null
  return $path
}

function Test-FolderIsExcluded([string]$path,$excludedPaths) {
  foreach($excluded in @($excludedPaths)){
    if($excluded -and ([string]::Equals([IO.Path]::GetFullPath($path),[IO.Path]::GetFullPath([string]$excluded),[StringComparison]::OrdinalIgnoreCase) -or (Test-PathWithinFolder $path ([string]$excluded)))){return $true}
  }
  return $false
}

function Update-ExclusionTreeStates($parent) {
  foreach($node in $parent.Items){
    if([string]$node.Tag -eq '__EXCLUSION_LAZY__'){continue}
    $path=[string]$node.Tag
    if(!$path){continue}
    $excluded=@($script:ExclusionDraft|Where-Object{[string]::Equals([IO.Path]::GetFullPath($path),[IO.Path]::GetFullPath([string]$_),[StringComparison]::OrdinalIgnoreCase) -or (Test-PathWithinFolder $path ([string]$_))})
    $nodeCheck=$node.Header
    if($nodeCheck -is [Windows.Controls.CheckBox]){
      $nodeCheck.IsChecked=($excluded.Count -eq 0)
      $nodeCheck.IsEnabled=$true
      foreach($ancestor in $excluded){
        if(![string]::Equals([IO.Path]::GetFullPath([string]$ancestor),[IO.Path]::GetFullPath($path),[StringComparison]::OrdinalIgnoreCase)){$nodeCheck.IsEnabled=$false;break}
      }
    }
    Update-ExclusionTreeStates $node
  }
}

function Add-ExclusionTreeNode($parent,[string]$path) {
  $node=New-Object Windows.Controls.TreeViewItem
  $node.Tag=[IO.Path]::GetFullPath($path)
  $label=[IO.Path]::GetFileName($path);if(!$label){$label=$path}
  $check=New-Object Windows.Controls.CheckBox
  $check.Content=$label;$check.Tag=$node.Tag;$check.ToolTip=$node.Tag;$check.Margin='2,1,2,1'
  $node.Header=$check
  $check.Add_Click({
    param($sender,$eventArgs)
    $path=[string]$sender.Tag
    if([bool]$sender.IsChecked){
      $script:ExclusionDraft=@($script:ExclusionDraft|Where-Object{![string]::Equals([IO.Path]::GetFullPath([string]$_),[IO.Path]::GetFullPath($path),[StringComparison]::OrdinalIgnoreCase) -and !(Test-PathWithinFolder ([string]$_) $path)})
    }else{
      $remaining=@($script:ExclusionDraft|Where-Object{![string]::Equals([IO.Path]::GetFullPath([string]$_),[IO.Path]::GetFullPath($path),[StringComparison]::OrdinalIgnoreCase) -and !(Test-PathWithinFolder ([string]$_) $path)})
      $script:ExclusionDraft=@($remaining)+@($path)
    }
    Update-ExclusionTreeStates $script:ExclusionTree
  })
  if(Test-PickerHasSubfolders $path){$placeholder=New-Object Windows.Controls.TreeViewItem;$placeholder.Header='…';$placeholder.Tag='__EXCLUSION_LAZY__';[void]$node.Items.Add($placeholder)}
  $node.AddHandler([Windows.Controls.TreeViewItem]::ExpandedEvent,[Windows.RoutedEventHandler]{
    param($sender,$eventArgs)
    $lazy=$false;foreach($child in @($sender.Items)){if([string]$child.Tag -eq '__EXCLUSION_LAZY__'){$lazy=$true;break}}
    if(!$lazy){return}
    $sender.Items.Clear()
    foreach($childPath in (Get-DirectScopeDirectories ([string]$sender.Tag))){[void](Add-ExclusionTreeNode $sender $childPath)}
    Update-ExclusionTreeStates $script:ExclusionTree
  },$true)
  [void]$parent.Items.Add($node)
}

function Show-FolderExclusionsDialog($scope) {
  $dialogXaml=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Исключения подпапок" Width="620" Height="560" MinWidth="500" MinHeight="400" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <Grid Margin="16"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <StackPanel Grid.Row="0" Margin="0,0,0,10"><TextBlock Text="Снимите флажок, чтобы исключить папку и всё её содержимое." TextWrapping="Wrap" FontSize="14"/><TextBlock x:Name="ExclusionRootText" Margin="0,5,0,0" Foreground="#536273" TextWrapping="Wrap"/></StackPanel>
    <TreeView x:Name="ExclusionTree" Grid.Row="1" Background="White" BorderBrush="#D8DEE5" BorderThickness="1" Padding="6"/>
    <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,10,0,0"><Button Content="Отмена" IsCancel="True" MinWidth="90" Padding="12,6" Margin="0,0,8,0"/><Button x:Name="ExclusionApply" Content="Готово" IsDefault="True" MinWidth="90" Padding="12,6"/></StackPanel>
  </Grid>
</Window>
'@
  $dialog=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml)))
  $dialog.Owner=$script:FolderScopePickerDialog
  $script:ExclusionTree=$dialog.FindName('ExclusionTree')
  $script:ExclusionRoot=[IO.Path]::GetFullPath([string]$scope.Root)
  $script:ExclusionDraft=@($scope.ExcludedPaths)
  $dialog.FindName('ExclusionRootText').Text=$script:ExclusionRoot
  foreach($path in (Get-DirectScopeDirectories $script:ExclusionRoot)){[void](Add-ExclusionTreeNode $script:ExclusionTree $path)}
  Update-ExclusionTreeStates $script:ExclusionTree
  $dialog.FindName('ExclusionApply').Add_Click({$script:ExclusionDialog.DialogResult=$true})
  $script:ExclusionDialog=$dialog
  $accepted=[bool]$dialog.ShowDialog()
  $result=if($accepted){@($script:ExclusionDraft|Sort-Object -Unique)}else{$null}
  $script:ExclusionTree=$null;$script:ExclusionDraft=@();$script:ExclusionRoot='';$script:ExclusionDialog=$null
  return ,$result
}

function Show-FolderScopePickerDialog([string]$initialRoot) {
  Read-FolderScopeSettings
  $dialogXaml=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Папки для анализа" Width="820" Height="520" MinWidth="650" MinHeight="420" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <Grid Margin="16"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <StackPanel Grid.Row="0" Margin="0,0,0,10"><TextBlock Text="Добавьте одну или несколько папок. Для каждой отдельно задаются подпапки." FontSize="15" TextWrapping="Wrap"/><TextBlock Text="Для новых папок подпапки включены по умолчанию. Снимите отметку, если нужно проверить только саму папку." Foreground="#536273" Margin="0,4,0,0" TextWrapping="Wrap"/></StackPanel>
    <DataGrid x:Name="FolderRootsGrid" Grid.Row="1" AutoGenerateColumns="False" CanUserAddRows="False" IsReadOnly="False" SelectionMode="Single" SelectionUnit="FullRow" HeadersVisibility="Column" GridLinesVisibility="Horizontal" Background="White" RowHeight="34">
      <DataGrid.Columns><DataGridTextColumn Header="Папка" Binding="{Binding Root}" IsReadOnly="True" Width="*"/><DataGridCheckBoxColumn Header="Включая подпапки" Binding="{Binding Recursive, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Width="150"/><DataGridTextColumn Header="Исключено" Binding="{Binding ExcludedCount}" IsReadOnly="True" Width="85"/></DataGrid.Columns>
    </DataGrid>
    <DockPanel Grid.Row="2" Margin="0,10,0,0"><StackPanel Orientation="Horizontal" DockPanel.Dock="Left"><Button x:Name="FolderAddButton" Content="Добавить папку…" Padding="12,6" Margin="0,0,8,0"/><Button x:Name="FolderRecentButton" Content="Добавить недавнюю…" Padding="12,6" Margin="0,0,8,0"/><Button x:Name="FolderRemoveButton" Content="Удалить выбранную" Padding="12,6" IsEnabled="False" Margin="0,0,8,0"/><Button x:Name="FolderExclusionsButton" Content="Исключения…" Padding="12,6" IsEnabled="False"/></StackPanel><TextBlock x:Name="FolderPickerSummary" VerticalAlignment="Center" Foreground="#536273"/></DockPanel>
    <DockPanel Grid.Row="3" Margin="0,12,0,0"><TextBlock Text="Можно добавить папки с разных дисков." VerticalAlignment="Center" Foreground="#536273"/><StackPanel Orientation="Horizontal" DockPanel.Dock="Right"><Button Content="Отмена" IsCancel="True" MinWidth="90" Padding="12,6" Margin="0,0,8,0"/><Button x:Name="FolderPickerApply" Content="Использовать папки" IsDefault="True" IsEnabled="False" MinWidth="145" Padding="12,6"/></StackPanel></DockPanel>
  </Grid>
</Window>
'@
  $dialog=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml)))
  $dialog.Owner=$script:Window
  $script:FolderScopePickerDialog=$dialog
  $script:FolderPickerGrid=$dialog.FindName('FolderRootsGrid')
  $script:FolderPickerInitialRoot=$initialRoot
  $script:FolderPickerRows=New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
  $script:FolderPickerGrid.ItemsSource=$script:FolderPickerRows
  $script:FolderPickerSummary=$dialog.FindName('FolderPickerSummary')
  $script:FolderPickerRemoveButton=$dialog.FindName('FolderRemoveButton')
  $script:FolderPickerRecentButton=$dialog.FindName('FolderRecentButton')
  $script:FolderPickerExclusionsButton=$dialog.FindName('FolderExclusionsButton')
  $script:FolderPickerApplyButton=$dialog.FindName('FolderPickerApply')
  $initialScopes=@($script:SelectedRootScopes)
  if(!$initialScopes.Count -and $initialRoot -and (Test-Path -LiteralPath $initialRoot -PathType Container)){$initialScopes=@(Get-FolderScopePreference $initialRoot)}
  foreach($scope in $initialScopes){
    if(!$scope.Root -or !(Test-Path -LiteralPath $scope.Root -PathType Container)){continue}
    $root=[IO.Path]::GetFullPath([string]$scope.Root)
    $preference=Get-FolderScopePreference $root
    $recursive=if($scope.PSObject.Properties.Name -contains 'Recursive'){$scope.Recursive}else{$preference.Recursive}
    $excluded=if($scope.PSObject.Properties.Name -contains 'ExcludedPaths'){@($scope.ExcludedPaths)}else{@($preference.ExcludedPaths)}
    $script:FolderPickerRows.Add([pscustomobject]@{Root=$root;Recursive=[bool]$recursive;ExcludedPaths=@($excluded);ExcludedCount=@($excluded).Count})
  }
  $script:FolderPickerGrid.Add_SelectionChanged({Update-FolderRootPickerSummary})
  $script:FolderPickerGrid.Add_CurrentCellChanged({Update-FolderRootPickerSummary})
  $dialog.FindName('FolderAddButton').Add_Click({
    $folderDialog=New-Object System.Windows.Forms.FolderBrowserDialog
    $folderDialog.Description='Выберите папку для анализа'
    $folderDialog.ShowNewFolderButton=$false
    $selected=$script:FolderPickerGrid.SelectedItem
    if($selected){$folderDialog.SelectedPath=[string]$selected.Root}elseif($script:FolderPickerInitialRoot -and (Test-Path -LiteralPath $script:FolderPickerInitialRoot -PathType Container)){$folderDialog.SelectedPath=$script:FolderPickerInitialRoot}else{$folderDialog.SelectedPath=$env:USERPROFILE}
    if($folderDialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK){$folderDialog.Dispose();return}
    $root=[IO.Path]::GetFullPath($folderDialog.SelectedPath);$folderDialog.Dispose()
    Add-FolderPickerRoot $root
  })
  $dialog.FindName('FolderRecentButton').Add_Click({
    $path=Show-RecentFolderDialog
    if($path){Add-FolderPickerRoot $path}
  })
  $dialog.FindName('FolderRemoveButton').Add_Click({
    $selected=$script:FolderPickerGrid.SelectedItem
    if($selected){$script:FolderPickerRows.Remove($selected)|Out-Null}
    Update-FolderRootPickerSummary
  })
  $dialog.FindName('FolderExclusionsButton').Add_Click({
    $selected=$script:FolderPickerGrid.SelectedItem
    if(!$selected -or !$selected.Recursive){return}
    $excluded=Show-FolderExclusionsDialog $selected
    if($null -ne $excluded){$selected.ExcludedPaths=@($excluded);$selected.ExcludedCount=@($excluded).Count;$script:FolderPickerGrid.Items.Refresh()}
    Update-FolderRootPickerSummary
  })
  $dialog.FindName('FolderPickerApply').Add_Click({if($script:FolderPickerRows.Count -gt 0){$script:FolderScopePickerDialog.DialogResult=$true}})
  Update-FolderRootPickerSummary
  $previousRoot=$script:FolderBox.Text.Trim()
  $accepted=[bool]$dialog.ShowDialog()
  if($accepted){
    $scopes=New-Object 'System.Collections.Generic.List[object]'
    foreach($row in $script:FolderPickerRows){
      Set-FolderScopePreference ([string]$row.Root) ([bool]$row.Recursive) @($row.ExcludedPaths)
      $scopes.Add([pscustomobject]@{Root=[string]$row.Root;Recursive=[bool]$row.Recursive;ExcludedPaths=@($row.ExcludedPaths)})
    }
    $first=$scopes[0]
    $result=[pscustomobject]@{Accepted=$true;RootScopes=$scopes.ToArray();Root=$first.Root;Recursive=[bool]$first.Recursive;ExcludedPaths=@($first.ExcludedPaths)}
  }else{
    $result=[pscustomobject]@{Accepted=$false;Root=$previousRoot;Recursive=$false;ExcludedPaths=@()}
    if($previousRoot -and (Test-Path -LiteralPath $previousRoot -PathType Container)){$script:CurrentScopeRoot='';Set-FolderScopeControls $previousRoot}
  }
  $script:FolderScopePickerDialog=$null;$script:FolderPickerGrid=$null;$script:FolderPickerRows=$null;$script:FolderPickerSummary=$null;$script:FolderPickerRemoveButton=$null;$script:FolderPickerRecentButton=$null;$script:FolderPickerExclusionsButton=$null;$script:FolderPickerApplyButton=$null;$script:FolderPickerInitialRoot=$null
  return $result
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
  $roots=@($script:RecoveryFolders);if(!$roots.Count -and $script:RecoveryFolder){$roots=@($script:RecoveryFolder)}
  foreach ($record in $script:CurrentRecycleRecords) { foreach($root in $roots){if (Test-PathWithinFolder $record.OriginalPath ([string]$root)) { $count++;break } } }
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
    CacheKey=$key; Sharpness=[double]$result.Sharpness; Tenengrad=[double]$result.Tenengrad; PerceptualHash=([UInt64]$result.PerceptualHash).ToString('X16')
    DifferenceHash=([UInt64]$result.DifferenceHash).ToString('X16'); SceneDescriptor=[Convert]::ToBase64String([byte[]]$result.SceneDescriptor)
    Width=[int]$result.Width; Height=[int]$result.Height; CaptureTime=$captureText; ProcessingMarker=[string]$result.ProcessingMarker
  }
  $metadata | ConvertTo-Json -Compress | Set-Content -LiteralPath $paths.Metadata -Encoding UTF8
  return $paths.Metadata
}

function Update-CacheButton {
  if (!$script:CacheSizeWorker) {
    $script:CacheSizeWorker = [CleanPhotoCacheSizer]::CreateWorker()
    $script:CacheSizeWorker.add_RunWorkerCompleted({
      param($sender,$eventArgs)
      if (!$eventArgs.Error) {
        $script:CacheBytes = [long]$eventArgs.Result
      } else {
        Write-AppError 'cache-size' $eventArgs.Error | Out-Null
        $script:CacheBytes = $null
      }
      if ($script:StorageCacheSizeText) {
        $script:StorageCacheSizeText.Text = if ($null -ne $script:CacheBytes) { 'Размер кэша всех папок: {0:N1} МБ' -f ($script:CacheBytes / 1MB) } else { 'Не удалось определить размер кэша.' }
      }
      if ($script:ClearCacheButton) {
        $script:ClearCacheButton.Content = if ($null -ne $script:CacheBytes) { 'Очистить кэш всех папок (' + ([math]::Round($script:CacheBytes / 1MB,1)) + ' МБ)…' } else { 'Очистить кэш всех папок…' }
        $script:ClearCacheButton.IsEnabled = !($script:State -and $script:State.Running)
      }
      if ($script:CacheSizeRefreshPending) {
        $script:CacheSizeRefreshPending = $false
        Update-CacheButton
      }
    })
  }
  if ($script:CacheSizeWorker.IsBusy) { $script:CacheSizeRefreshPending = $true; return }
  $script:CacheSizeRefreshPending = $false
  if ($script:StorageCacheSizeText) { $script:StorageCacheSizeText.Text = 'Подсчитываю размер кэша…' }
  if ($script:ClearCacheButton) {
    $script:ClearCacheButton.Content = if ($null -ne $script:CacheBytes) { 'Очистить кэш всех папок (' + ([math]::Round($script:CacheBytes / 1MB,1)) + ' МБ)…' } else { 'Очистить кэш всех папок…' }
    $script:ClearCacheButton.IsEnabled = !($script:State -and $script:State.Running)
  }
  $script:CacheSizeWorker.RunWorkerAsync($script:CacheRoot)
}

function Show-StorageSettingsDialog {
  $dialogXaml=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Хранилище и кэш" Width="520" SizeToContent="Height" MinWidth="460" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" Background="#F4F6F8" FontFamily="Segoe UI">
  <StackPanel Margin="18">
    <TextBlock Text="Локальные данные приложения" FontSize="19" FontWeight="SemiBold" Foreground="#17212B" Margin="0,0,0,8"/>
    <TextBlock Text="Кэш хранится на этом компьютере и ускоряет повторный просмотр папок. Он общий для всех папок." TextWrapping="Wrap" Foreground="#536273" Margin="0,0,0,12"/>
    <Border Background="White" BorderBrush="#D8DEE5" BorderThickness="1" Padding="12" Margin="0,0,0,12">
      <StackPanel><TextBlock x:Name="StorageCacheSizeText" Text="Размер кэша ещё не подсчитан." Foreground="#263442" Margin="0,0,0,8"/><Button x:Name="ClearCacheButton" Content="Очистить кэш всех папок…" HorizontalAlignment="Left" Padding="12,6"/></StackPanel>
    </Border>
    <TextBlock Text="Очистка удаляет превью и сохранённые метрики. Фотографии, CSV-отчёты и отметки отчётов остаются." TextWrapping="Wrap" Foreground="#536273" Margin="0,0,0,14"/>
    <Button Content="Готово" IsDefault="True" IsCancel="True" MinWidth="90" Padding="12,6" HorizontalAlignment="Right"/>
  </StackPanel>
</Window>
'@
  $dialog=[Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$dialogXaml)))
  $dialog.Owner=$script:Window
  $script:StorageSettingsDialog=$dialog
  $script:StorageCacheSizeText=$dialog.FindName('StorageCacheSizeText')
  $script:ClearCacheButton=$dialog.FindName('ClearCacheButton')
  $script:ClearCacheButton.Add_Click({ Clear-PreviewCache })
  Update-CacheButton
  try { [void]$dialog.ShowDialog() }
  finally { $script:ClearCacheButton=$null;$script:StorageCacheSizeText=$null;$script:StorageSettingsDialog=$null }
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
    Sharpness=[double]$result.Sharpness;Tenengrad=[double]$result.Tenengrad;SharpnessText=if($result.PreviewPath){'{0:N1}' -f $result.Sharpness}else{'—'}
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
    Length=$pending.Info.Length;LastWriteTime=$pending.Info.LastWriteTime;PreviewPath='';Sharpness=0;Tenengrad=0;SharpnessText='—';Width=0;Height=0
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

function Get-SelectedImageKinds {
  $kinds=@()
  if($script:RawCheck.IsChecked){$kinds+='RAW'}
  if($script:JpegCheck.IsChecked){$kinds+='JPEG'}
  if($script:OtherCheck.IsChecked){$kinds+='OTHER'}
  return ,$kinds
}

function Get-FolderScanSignature($scopes,[string[]]$kinds) {
  $scopeParts=@(foreach($scope in @($scopes)){ '{0}|{1}|{2}' -f [IO.Path]::GetFullPath([string]$scope.Root),[bool]$scope.Recursive,(@($scope.ExcludedPaths)-join ';') })
  return (($scopeParts -join '||')+'##'+(@($kinds)-join ','))
}

function New-FolderScanRequest($scopes,[string[]]$kinds,$filters=$null) {
  $typedScopes=New-Object 'System.Collections.Generic.List[CleanPhotoFolderScope]'
  foreach($scope in @($scopes)){
    $entry=New-Object CleanPhotoFolderScope
    $entry.Root=[IO.Path]::GetFullPath([string]$scope.Root)
    $entry.Recursive=[bool]$scope.Recursive
    $entry.ExcludedPaths=@($scope.ExcludedPaths|Where-Object{$_}|ForEach-Object{[IO.Path]::GetFullPath([string]$_)})
    $typedScopes.Add($entry)
  }
  $request=New-Object CleanPhotoFolderScanRequest
  $request.Scopes=$typedScopes.ToArray();$request.Kinds=[string[]]$kinds
  if($filters){
    if($filters.DateFrom){$request.DateFrom=[datetime]$filters.DateFrom}
    if($filters.DateTo){$request.DateTo=[datetime]$filters.DateTo}
    if($null -ne $filters.MinSizeMB){$request.MinSizeMB=[double]$filters.MinSizeMB}
    if($null -ne $filters.MaxSizeMB){$request.MaxSizeMB=[double]$filters.MaxSizeMB}
  }
  return $request
}

function Set-FolderScanUi([string]$mode) {
  $script:Progress.IsIndeterminate=$true
  $script:StopButton.IsEnabled=$true
  if($mode -eq 'Analysis'){
    $script:AnalyzeButton.IsEnabled=$false;$script:FolderBox.IsEnabled=$false;Set-ScanControlsEnabled $false;Set-ReportFilterAvailability $false $true
  }else{
    $script:AnalyzeButton.IsEnabled=$true;$script:FolderBox.IsEnabled=$true;Set-ScanControlsEnabled $true
  }
}

function Start-FolderScanNow($scan) {
  $worker=[CleanPhotoFolderScanner]::CreateWorker()
  $script:FolderScanWorker=$worker;$script:FolderScanState=$scan
  Set-FolderScanUi ([string]$scan.Mode)
  if($scan.Mode -eq 'Analysis'){Set-Status 'Отбираю файлы по выбранным форматам, дате и размеру; окно остаётся доступным.'}
  else{Set-Status 'Проверяю сохранённые результаты в фоне. Можно менять форматы или начать анализ.'}
  $worker.add_ProgressChanged({
    param($sender,$eventArgs)
    if(!$script:FolderScanState){return}
    $parts=[string]$eventArgs.UserState -split '\|',2
    $location=if($parts.Count -gt 1){$parts[1]}else{''}
    if($location.Length -gt 64){$location='…'+$location.Substring($location.Length-61)}
    $prefix=if($script:FolderScanState.Mode -eq 'Analysis'){'Отбираю файлы'}else{'Ищу сохранённые результаты'}
    Set-Status ("{0}: каталогов просмотрено {1} · {2}" -f $prefix,$parts[0],$location)
  })
  $worker.add_RunWorkerCompleted({
    param($sender,$eventArgs)
    $completed=$script:FolderScanState
    $script:FolderScanWorker=$null;$script:FolderScanState=$null
    $pending=$script:PendingFolderScan;$script:PendingFolderScan=$null
    if($pending){Start-FolderScanNow $pending;return}
    $script:Progress.IsIndeterminate=$false
    if(!$completed){return}
    if($eventArgs.Cancelled){
      $script:StopButton.IsEnabled=$false;$script:AnalyzeButton.IsEnabled=$true;$script:FolderBox.IsEnabled=$true;Set-ScanControlsEnabled $true
      $hasReport=[bool]($script:State -and $script:State.Rows -and $script:State.Rows.Count -gt 0);Set-ReportFilterAvailability $hasReport $false
      Set-Status 'Просмотр папок остановлен.';return
    }
    if($eventArgs.Error){
      $message=Write-AppError 'folder-scan' $eventArgs.Error
      $script:StopButton.IsEnabled=$false;$script:AnalyzeButton.IsEnabled=$true;$script:FolderBox.IsEnabled=$true;Set-ScanControlsEnabled $true
      $hasReport=[bool]($script:State -and $script:State.Rows -and $script:State.Rows.Count -gt 0);Set-ReportFilterAvailability $hasReport $false
      Set-Status ('Не удалось просмотреть папки: '+$message);return
    }
    $result=$eventArgs.Result
    if($completed.Mode -eq 'Analysis'){
      Complete-AnalysisFolderScan $completed $result
      return
    }
    if((Get-FolderScanSignature $script:SelectedRootScopes (Get-SelectedImageKinds)) -ne $completed.Signature){
      $script:StopButton.IsEnabled=$false;$script:Progress.IsIndeterminate=$false
      $hasReport=[bool]($script:State -and $script:State.Rows -and $script:State.Rows.Count -gt 0);Set-ReportFilterAvailability $hasReport $false
      Set-Status 'Параметры папок или форматов изменились. Нажмите «Начать анализ», чтобы проверить выбранные файлы.';return
    }
    Show-CachedFolderRows -root $completed.Root -files $result.Files -scanResult $result -rootScopes $completed.RootScopes -Prepared
  })
  $worker.RunWorkerAsync($scan.Request)
}

function Request-FolderScan([string]$mode,$scopes,[string[]]$kinds,$filters=$null) {
  $scopeCopy=@(foreach($scope in @($scopes)){[pscustomobject]@{Root=[IO.Path]::GetFullPath([string]$scope.Root);Recursive=[bool]$scope.Recursive;ExcludedPaths=@($scope.ExcludedPaths)}})
  $scan=@{Mode=$mode;Root=[string]$scopeCopy[0].Root;RootScopes=$scopeCopy;Kinds=@($kinds);Filters=$filters;Signature=(Get-FolderScanSignature $scopeCopy $kinds);Request=(New-FolderScanRequest $scopeCopy $kinds $filters)}
  if($script:FolderScanWorker -and $script:FolderScanWorker.IsBusy){
    $script:PendingFolderScan=$scan
    Set-FolderScanUi $mode
    if($mode -eq 'Analysis'){Set-Status 'Останавливаю поиск сохранённого отчёта, затем начну анализ…'}else{Set-Status 'Переключаюсь на выбранные папки…'}
    $script:FolderScanWorker.CancelAsync()
    return
  }
  Start-FolderScanNow $scan
}

function Show-CachedFolderRows([string]$root,$files=$null,$scanResult=$null,$rootScopes=$null,[switch]$Prepared) {
  if(!$Prepared){
    $scopes=@($script:SelectedRootScopes)
    if(!$scopes.Count){Set-FolderScopeControls $root;$scopes=@([pscustomobject]@{Root=$root;Recursive=[bool]$script:IncludeSubfolders;ExcludedPaths=@($script:ExcludedSubfolders)})}
    $hasSavedData=$false;$storedFilterValues=New-Object 'System.Collections.Generic.List[object]';$hasCompleteStoredFilterScope=$true
    foreach($scope in $scopes){
      $recent=@($script:RecentFolders|Where-Object{[string]::Equals([IO.Path]::GetFullPath([string]$_.Path),[IO.Path]::GetFullPath([string]$scope.Root),[StringComparison]::OrdinalIgnoreCase) -and ([int]$_.CacheCount -gt 0 -or [int]$_.RecycleCount -gt 0)})
      $report=Read-LastFolderVerdicts ([string]$scope.Root)
      $reportOptions=if($report.Metadata){$report.Metadata.Options}else{$null}
      if($reportOptions -and ($reportOptions.PSObject.Properties.Name -contains 'AnalysisFilters')){$storedFilterValues.Add($reportOptions.AnalysisFilters)}else{$hasCompleteStoredFilterScope=$false}
      if($recent.Count -or (Test-Path -LiteralPath (Get-LastFolderVerdictPath ([string]$scope.Root)) -PathType Leaf)){$hasSavedData=$true}
    }
    if(!$hasSavedData){
      $script:State=$null;$script:CacheScan=$null;$script:ReportView=$null;$script:ReportGrid.ItemsSource=$null;$script:PreviewImage.Source=$null;$script:DetailText.Text=''
      Set-ReportFilterAvailability $false $false
      $script:DeleteButton.IsEnabled=$false;$script:ClearMarksButton.IsEnabled=$false;$script:CountText.Text='Отчёт ещё не сформирован.'
      $script:Progress.IsIndeterminate=$false;$script:StopButton.IsEnabled=$false;$script:AnalyzeButton.IsEnabled=$true;Set-ScanControlsEnabled $true
      Set-Status 'Папка выбрана. Выберите форматы и нажмите «Начать анализ».'
      return
    }
    $storedAnalysisFilters=$null
    if($hasCompleteStoredFilterScope -and $storedFilterValues.Count -eq $scopes.Count){
      $serializedFilters=@($storedFilterValues|ForEach-Object{ConvertTo-Json -InputObject $_ -Compress -Depth 4}|Sort-Object -Unique)
      if($serializedFilters.Count -eq 1){$storedAnalysisFilters=$storedFilterValues[0]}
    }
    Set-ReportFilterAvailability $false $true
    Request-FolderScan 'Cache' $scopes (Get-SelectedImageKinds) $storedAnalysisFilters
    return
  }
  try {
    Reset-ProcessingMarkerIndex
    $root = [IO.Path]::GetFullPath($root)
    $scopes=@($rootScopes);$verdictRows=@{};$scopeReports=New-Object 'System.Collections.Generic.List[object]'
    foreach($scope in $scopes){$report=Read-LastFolderVerdicts ([string]$scope.Root);$scopeReports.Add([pscustomobject]@{Scope=$scope;Report=$report});foreach($key in $report.Rows.Keys){$verdictRows[$key]=$report.Rows[$key]}}
    $currentOptions=Get-CurrentScanOptions
    if($scopes.Count -eq 1){$lastVerdicts=$scopeReports[0].Report;$savedOptions=if($lastVerdicts.Metadata -and $lastVerdicts.Metadata.Options){$lastVerdicts.Metadata.Options}else{$null}}
    else{
      $allComplete=$true;$legacy=$false
      foreach($entry in $scopeReports){$metadata=$entry.Report.Metadata;if(!$metadata -or !$metadata.Complete){$allComplete=$false;break};if($metadata.Legacy){$legacy=$true;continue};$oldOptions=$metadata.Options;if(!$oldOptions){$allComplete=$false;break};foreach($name in @('Exact','Series','Blur','FaceEyes','BirdEyes','Strictness')){if([string]$oldOptions.$name -ne [string]$currentOptions.$name){$allComplete=$false;break}};if($oldOptions.PSObject.Properties.Name -contains 'RootScopes' -and @($oldOptions.RootScopes).Count -gt 1){$oldRoots=@($oldOptions.RootScopes|ForEach-Object{[IO.Path]::GetFullPath([string]$_.Root).ToUpperInvariant()}|Sort-Object -Unique);$newRoots=@($currentOptions.RootScopes|ForEach-Object{[IO.Path]::GetFullPath([string]$_.Root).ToUpperInvariant()}|Sort-Object -Unique);if((ConvertTo-Json -InputObject $oldRoots -Compress) -ne (ConvertTo-Json -InputObject $newRoots -Compress)){$allComplete=$false;break}}}
      $lastVerdicts=[pscustomobject]@{Rows=$verdictRows;Metadata=[pscustomobject]@{Complete=$allComplete;Legacy=$legacy;Root=$root;Options=$currentOptions}}
      $savedOptions=if($allComplete){$currentOptions}else{$null}
    }
    $rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    if (!$savedOptions -and $lastVerdicts.Metadata.Legacy) { $savedOptions=Get-CurrentScanOptions }
    $script:CacheScan=@{Root=$root;RootScopes=$scopes;Files=@($files);Index=0;Rows=$rows;CacheHits=0;VerdictMatches=0;DeleteMarked=0;Protected=0;Verdicts=$lastVerdicts;Options=$savedOptions;SkippedDirectories=[int]$scanResult.SkippedDirectories;ErrorSamples=@($scanResult.ErrorSamples)}
    Set-ReportRows $rows
    Set-ReportFilterAvailability $false $true
    $script:ReportGrid.IsReadOnly=$true
    $script:State=@{Root=$root;RootScopes=$scopes;Rows=$rows;Results=$rows;Running=$true;Complete=$false;IsCachedPreview=$true;CacheLoading=$true;Options=$savedOptions}
    $script:PreviewImage.Source=$null; $script:DetailText.Text=''
    $script:DeleteButton.IsEnabled=$false
    $script:ClearMarksButton.IsEnabled=$false
    $script:Progress.Minimum=0; $script:Progress.Maximum=[Math]::Max(1,$files.Count); $script:Progress.Value=0; $script:Progress.IsIndeterminate=$false
    $script:AnalyzeButton.IsEnabled=$false; $script:StopButton.IsEnabled=$true; $script:BrowseButton.IsEnabled=$false; $script:FolderBox.IsEnabled=$false
    Set-ScanControlsEnabled $false
    Update-CacheScanSummary $script:CacheScan
    Set-Status 'Идёт проверка кеша превью и сохранённых вердиктов…'
    $script:CacheScanTimer.Start()
  } catch {
    $script:Progress.IsIndeterminate=$false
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
        if (!$result -or !$result.PreviewPath -or !(Test-Path -LiteralPath ([string]$result.PreviewPath) -PathType Leaf)) { continue }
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
          Sharpness=[double]$result.Sharpness;Tenengrad=[double]$result.Tenengrad;SharpnessText=('{0:N1}' -f $result.Sharpness)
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
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true
    Set-ScanControlsEnabled $true
    $canDeleteCached=Test-CachedReportReady $scan.Verdicts.Metadata $scan.Options (Get-CurrentScanOptions) $scan.Files.Count $scan.VerdictMatches
    # Bind the restored state to the verified current scope. The source report
    # can include additional folders that were intentionally omitted this time.
    $script:State.Options=if($canDeleteCached){Get-CurrentScanOptions}else{$scan.Options}
    $script:State.Complete=$canDeleteCached
    $script:ReportGrid.IsReadOnly=$false
    $script:ClearMarksButton.IsEnabled=($canDeleteCached -and $scan.Rows.Count -gt 0)
    Update-CacheScanSummary $scan $true
    Update-ReportSummary
    Set-ReportFilterAvailability ($scan.Rows.Count -gt 0) $false
    foreach($scope in @($scan.RootScopes)){$scopeRows=@($scan.Rows|Where-Object{Test-PathWithinFolder $_.Path $scope.Root});$scopeFiles=@($scan.Files|Where-Object{Test-PathWithinFolder $_ $scope.Root}).Count;Set-CachedFolderInfo ([string]$scope.Root) $scopeRows.Count $scopeFiles}
    if ($canDeleteCached -and $scan.Verdicts.Metadata.Legacy) { Set-Status 'Старый отчёт: параметры анализа не сохранены. Проверьте список перед удалением.' }
    elseif ($canDeleteCached) { Set-Status 'Восстановлен завершённый отчёт; удаление доступно после подтверждения.' }
    elseif ($scan.Rows.Count -gt 0) { Set-Status 'Отчёт неполный или изменились настройки/файлы. Запустите анализ заново.' }
    else { Set-Status 'Для этой папки подходящий кэш не найден. Нажмите «Начать анализ».' }
    if($scan.SkippedDirectories -gt 0){Set-Status (([string]$script:StatusText.Text)+" Пропущено недоступных каталогов: $($scan.SkippedDirectories). Наведите курсор для списка.");$script:StatusText.ToolTip=@($scan.ErrorSamples)-join "`n"}
    $script:CacheScan=$null
  } catch {
    $script:CacheScanTimer.Stop()
    $script:Progress.IsIndeterminate=$false
    Set-SleepBlock $false
    if ($script:State) { $script:State.Running=$false; $script:State.CacheLoading=$false }
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true
    Set-ScanControlsEnabled $true
    $hasReport=[bool]($script:State -and $script:State.Rows -and $script:State.Rows.Count -gt 0);Set-ReportFilterAvailability $hasReport $false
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
    $script:State.Rows | Select-Object Path,Name,Directory,Kind,Status,DeleteCandidate,Reason,GroupLabel,Sharpness,Tenengrad,Width,Height,Length,HasXmp,IsProcessingProtected,@{Name='ProtectionMarkers';Expression={ @($_.ProtectionMarkers) -join '; ' }},CaptureTime,CacheHit | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8
    Copy-Item -LiteralPath $path -Destination $latest -Force
    $script:State.ReportPath = $path
    Save-LastFolderVerdicts $script:State
    $scopes=@($script:State.RootScopes);if(!$scopes.Count){$scopes=@([pscustomobject]@{Root=$script:State.Root})}
    foreach($scope in $scopes){$scopeRows=@($script:State.Rows|Where-Object{Test-PathWithinFolder $_.Path $scope.Root});$cachedCount=@($scopeRows|Where-Object{$_.PreviewPath -and (Test-Path -LiteralPath $_.PreviewPath -PathType Leaf)}).Count;Set-CachedFolderInfo ([string]$scope.Root) $cachedCount $scopeRows.Count}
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
            if($script:State.ClassicPairMatches -and $script:State.ClassicPairMatches.ContainsKey((Get-SeriesPairKey $row.Path $member.Path))){$union.Union($i,$j);continue}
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
        $sharpOrder=@($component | Sort-Object @{Expression='Sharpness';Descending=$true},@{Expression='Width';Descending=$true})
        $sharpRanks=@{}; for($rankIndex=0;$rankIndex -lt $sharpOrder.Count;$rankIndex++){ $sharpRanks[[string]$sharpOrder[$rankIndex].Path]=($sharpOrder.Count-$rankIndex)/[double]$sharpOrder.Count }
        $focusOrder=@($component | Where-Object { [double]$_.Tenengrad -gt 0 } | Sort-Object @{Expression='Tenengrad';Descending=$true},@{Expression='Width';Descending=$true})
        $focusRanks=@{}; for($rankIndex=0;$rankIndex -lt $focusOrder.Count;$rankIndex++){ $focusRanks[[string]$focusOrder[$rankIndex].Path]=($focusOrder.Count-$rankIndex)/[double][Math]::Max(1,$focusOrder.Count) }
        $keeper = $component | Sort-Object @{Expression={
          $sharpRank=[double]$sharpRanks[[string]$_.Path]
          if($focusRanks.ContainsKey([string]$_.Path)){($sharpRank+[double]$focusRanks[[string]$_.Path])/2}else{$sharpRank}
        };Descending=$true},@{Expression='Width';Descending=$true} | Select-Object -First 1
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
      $focusScores = @($batch.Group | Where-Object { [double]$_.Tenengrad -gt 0 } | ForEach-Object { [double]$_.Tenengrad } | Sort-Object)
      $floor = 0
      if ($scores.Count -ge 20) { $floor = $scores[[int][math]::Floor(($scores.Count - 1) * 0.05)] }
      $focusFloor = 0
      if ($focusScores.Count -ge 20) { $focusFloor = $focusScores[[int][math]::Floor(($focusScores.Count - 1) * 0.05)] }
      $blurRowIndex=0
      foreach ($row in $batch.Group) {
        $blurRowIndex++
        if (($blurRowIndex % 64) -eq 0 -or $blurRowIndex -eq $batch.Count) {
          Set-VerdictProgress (80+10*($blurBatchIndex+($blurRowIndex/[Math]::Max(1,$batch.Count)))/[Math]::Max(1,$blurBatches.Count)) ("Проверка смаза: {0}/{1}" -f ($blurBatchIndex+1),$blurBatches.Count)
        }
        if ($row.DeleteCandidate -or $row.Status -eq 'Точный дубль') { continue }
        if ($floor -gt 0 -and $focusFloor -gt 0 -and $row.Sharpness -lt ($floor * 0.55) -and [double]$row.Tenengrad -lt ($focusFloor * 0.55)) {
          $row.Status = 'Кандидат: смаз'; $row.Reason = 'Оценка резкости аномально низкая по двум показателям для этой папки'; $row.DeleteCandidate = $true; $row.GroupLabel = 'Смазанный кадр'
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
  # Complete-Analysis is the common finalizer for both the regular path and
  # the no-AI path. Keep the state flags in sync with the controls it enables.
  $script:State.Running=$false
  $script:State.Complete=[bool]($script:State.PrimaryComplete -and $script:State.VisionComplete)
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
  $script:BrowseButton.IsEnabled = $true
  Set-ScanControlsEnabled $true
  Set-ReportFilterAvailability ($rows.Count -gt 0) $false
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
  if($script:State.SkippedDirectoryCount -gt 0){Set-Status (([string]$script:StatusText.Text)+" Пропущено недоступных каталогов: $($script:State.SkippedDirectoryCount). Наведите курсор для списка.");$script:StatusText.ToolTip=@($script:State.SkippedDirectorySamples)-join "`n"}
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

function Get-SeriesPairKey([string]$pathA,[string]$pathB) {
  if ([StringComparer]::OrdinalIgnoreCase.Compare($pathA,$pathB) -le 0) { return ($pathA.ToUpperInvariant()+'|'+$pathB.ToUpperInvariant()) }
  return ($pathB.ToUpperInvariant()+'|'+$pathA.ToUpperInvariant())
}

function Get-ClassicSeriesGroups($rows,$options) {
  $valid=@($rows | Where-Object { $_.PreviewPath -and !$_.IsProcessingProtected -and $_.PerceptualHash -ne 0 })
  $groups=New-Object 'System.Collections.Generic.List[object]'
  $kindGroups=@($valid | Group-Object { $_.Directory+'|'+$_.Kind })
  $threshold=switch($options.Strictness){'Осторожно'{6}'Строго'{20}default{12}}
  $weakThreshold=$threshold+4
  $structureThreshold=switch($options.Strictness){'Осторожно'{14}'Строго'{24}default{18}}
  $sceneStrong=switch($options.Strictness){'Осторожно'{22}'Строго'{30}default{26}}
  $sceneWeak=$sceneStrong+5
  $timeGap=switch($options.Strictness){'Осторожно'{10}'Строго'{30}default{20}}
  $numberGap=switch($options.Strictness){'Осторожно'{20}'Строго'{60}default{40}}
  foreach($kindGroup in $kindGroups){
    $kindRows=@($kindGroup.Group)
    if(@($kindRows|Where-Object{!$_.CaptureTime}).Count -eq 0){$seriesRows=@($kindRows|Sort-Object CaptureTime,Directory,Name)}
    else{$seriesRows=@($kindRows|Sort-Object Directory,@{Expression={ $n=Get-FileNumber $_.Name;if($null -eq $n){[long]::MaxValue}else{$n} }},Name)}
    $sections=New-Object System.Collections.ArrayList; $current=New-Object System.Collections.ArrayList
    foreach($row in $seriesRows){
      if($current.Count -gt 0){
        $prev=$current[$current.Count-1];$anchor=$current[0];$gapOkay=$false
        if($row.CaptureTime -and $prev.CaptureTime -and $anchor.CaptureTime){
          $adjacent=[math]::Abs(($row.CaptureTime-$prev.CaptureTime).TotalSeconds);$span=[math]::Abs(($row.CaptureTime-$anchor.CaptureTime).TotalSeconds)
          $gapOkay=($adjacent -le $timeGap -and $span -le $timeGap)
        }else{
          $n1=Get-FileNumber $row.Name;$n2=Get-FileNumber $prev.Name;$n0=Get-FileNumber $anchor.Name
          $gapOkay=($null -ne $n1 -and $null -ne $n2 -and $null -ne $n0 -and [math]::Abs($n1-$n2) -le $numberGap -and [math]::Abs($n1-$n0) -le $numberGap)
        }
        if(!$gapOkay){[void]$sections.Add(@($current.ToArray()));$current.Clear()}
      }
      [void]$current.Add($row)
    }
    if($current.Count -gt 0){[void]$sections.Add(@($current.ToArray()))}

    foreach($section in $sections){
      if($section.Count -lt 2){continue}
      $perRow=@{}; $pairData=@{}
      for($i=0;$i -lt $section.Count;$i++){
        for($j=$i+1;$j -lt $section.Count;$j++){
          if($j -gt ($i+8)){break}
          $a=$section[$i];$b=$section[$j]
          $pd=[CleanPhotoCore]::Hamming([UInt64]$a.PerceptualHash,[UInt64]$b.PerceptualHash)
          $dd=[CleanPhotoCore]::Hamming([UInt64]$a.DifferenceHash,[UInt64]$b.DifferenceHash)
          $sd=[CleanPhotoCore]::SceneDistance([byte[]]$a.SceneDescriptor,[byte[]]$b.SceneDescriptor)
          if($pd -le $threshold -and ($dd -le $structureThreshold -or $sd -le $sceneStrong)){continue}
          $plausible=(($pd -le ($weakThreshold+10) -and ($dd -le ($structureThreshold+14) -or $sd -le ($sceneWeak+18))) -or ($dd -le ($structureThreshold+10) -and $sd -le ($sceneWeak+14)))
          if(!$plausible){continue}
          $pairKey="$i|$j";$score=$pd+(0.7*$dd)+(0.18*[math]::Min(255,$sd))
          $entry=[pscustomobject]@{Key=$pairKey;Score=$score}
          if(!$perRow.ContainsKey($i)){$perRow[$i]=New-Object System.Collections.ArrayList};if(!$perRow.ContainsKey($j)){$perRow[$j]=New-Object System.Collections.ArrayList}
          [void]$perRow[$i].Add($entry);[void]$perRow[$j].Add($entry);$pairData[$pairKey]=@($i,$j)
        }
      }
      $selected=@{}
      foreach($index in $perRow.Keys){foreach($entry in @($perRow[$index]|Sort-Object Score|Select-Object -First 2)){$selected[$entry.Key]=$true}}
      if(!$selected.Count){continue}
      $pairs=New-Object 'System.Collections.Generic.List[object]'
      foreach($key in $selected.Keys){$indices=$pairData[$key];$pairs.Add([int[]]@($indices[0],$indices[1]))}
      $groups.Add([pscustomobject]@{Paths=@($section|ForEach-Object{[string]$_.PreviewPath});SourcePaths=@($section|ForEach-Object{[string]$_.Path});Pairs=$pairs.ToArray()})
    }
  }
  return $groups.ToArray()
}

function Start-ClassicSeriesWorker {
  $state=$script:State;$python=Join-Path (Join-Path $env:LOCALAPPDATA 'CleanPhotos\VisionRuntime') 'Scripts\python.exe'
  $worker=Join-Path $PSScriptRoot 'ClassicSeriesWorker.py'
  if(!(Test-Path -LiteralPath $python) -or !(Test-Path -LiteralPath $worker)){
    $state.ClassicSeriesReady=$true;$state.ClassicPairMatches=@{};Start-VisionAnalysis;return
  }
  $manifest=Join-Path $env:TEMP ('cleanphotos-classic-'+[guid]::NewGuid().ToString('N')+'.json')
  $output=Join-Path $env:TEMP ('cleanphotos-classic-'+[guid]::NewGuid().ToString('N')+'.result.json')
  @{groups=@($state.ClassicSeriesGroups)}|ConvertTo-Json -Depth 6|Set-Content -LiteralPath $manifest -Encoding UTF8
  $psi=New-Object Diagnostics.ProcessStartInfo
  $psi.FileName=$python;$psi.Arguments='"'+$worker+'" "'+$manifest+'" "'+$output+'"';$psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.WorkingDirectory=$PSScriptRoot
  $state.ClassicManifest=$manifest;$state.ClassicOutput=$output;$state.ClassicStartedAt=Get-Date
  $state.VisionProcess=[Diagnostics.Process]::Start($psi);$state.VisionMode='classic-worker';$state.Running=$true;$state.Complete=$false
  $script:Progress.IsIndeterminate=$true;Set-Status ("Сравниваются локальные признаки в похожих кадрах: {0} групп…" -f $state.ClassicSeriesGroups.Count);$script:VisionTimer.Start()
}

function Start-ClassicSeriesPass {
  $state=$script:State
  $groups=@(Get-ClassicSeriesGroups $state.Rows $state.Options)
  $state.ClassicSeriesGroups=$groups
  if(!$groups.Count){$state.ClassicSeriesReady=$true;$state.ClassicPairMatches=@{};Start-VisionAnalysis;return}
  $python=Join-Path (Join-Path $env:LOCALAPPDATA 'CleanPhotos\VisionRuntime') 'Scripts\python.exe'
  if(Test-Path -LiteralPath $python){Start-ClassicSeriesWorker;return}
  $systemPython=Get-Command python.exe -ErrorAction SilentlyContinue
  if(!$systemPython){$systemPython=Get-Command py.exe -ErrorAction SilentlyContinue}
  $setup=Join-Path $PSScriptRoot 'VisionSetup.ps1'
  if(!$systemPython -or !(Test-Path -LiteralPath $setup)){$state.ClassicSeriesReady=$true;$state.ClassicPairMatches=@{};Start-VisionAnalysis;return}
  $runtimeRoot=Join-Path $env:LOCALAPPDATA 'CleanPhotos\VisionRuntime'
  $psi=New-Object Diagnostics.ProcessStartInfo;$psi.FileName=$env:SystemRoot+'\System32\WindowsPowerShell\v1.0\powershell.exe'
  $psi.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+$setup+'" "'+$runtimeRoot+'"';$psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
  $state.VisionProcess=[Diagnostics.Process]::Start($psi);$state.VisionMode='classic-setup';$state.Running=$true;$state.Complete=$false
  $script:Progress.IsIndeterminate=$true;Set-Status 'Подготавливается OpenCV для сравнения кадров (без моделей)…';$script:VisionTimer.Start()
}

function Start-VisionAnalysis {
  $options = $script:State.Options
  if($options.Series -and !$script:State.ClassicSeriesReady){Start-ClassicSeriesPass;return}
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
  if (!$script:State.VisionProcess.HasExited) {
    if($script:State.VisionMode -eq 'classic-worker' -and ((Get-Date)-$script:State.ClassicStartedAt).TotalMinutes -ge 5){try{$script:State.VisionProcess.Kill();[void]$script:State.VisionProcess.WaitForExit(2000)}catch{}}
    else{return}
  }
  $script:VisionTimer.Stop(); $s=$script:State
  if($s.VisionMode -eq 'classic-setup'){
    $setupExit=$s.VisionProcess.ExitCode;try{$s.VisionProcess.Dispose()}catch{};$s.VisionProcess=$null
    if($setupExit -ne 0){$s.ClassicSeriesReady=$true;$s.ClassicPairMatches=@{};Write-AppError 'classic-opencv-setup' 'OpenCV setup failed; using existing series analysis.'|Out-Null;$s.VisionMode='';Start-VisionAnalysis;return}
    Start-ClassicSeriesWorker;return
  }
  if($s.VisionMode -eq 'classic-worker'){
    try{
      if($s.VisionProcess.ExitCode -ne 0 -or !(Test-Path -LiteralPath $s.ClassicOutput)){throw 'OpenCV ORB worker failed'}
      $classic=Get-Content -LiteralPath $s.ClassicOutput -Raw -Encoding UTF8|ConvertFrom-Json
      $matches=@{}
      foreach($match in $classic.matches){
        $group=$s.ClassicSeriesGroups[[int]$match[0]];$pathA=[string]$group.SourcePaths[[int]$match[1]];$pathB=[string]$group.SourcePaths[[int]$match[2]]
        $matches[(Get-SeriesPairKey $pathA $pathB)]=$true
      }
      $s.ClassicPairMatches=$matches
    }catch{
      $s.ClassicPairMatches=@{};Write-AppError 'classic-series-matching' $_|Out-Null
    }finally{
      try{$s.VisionProcess.Dispose()}catch{};$s.VisionProcess=$null
      Remove-Item -LiteralPath $s.ClassicManifest,$s.ClassicOutput -Force -ErrorAction SilentlyContinue
      $s.ClassicManifest=$null;$s.ClassicOutput=$null;$s.ClassicSeriesReady=$true;$s.VisionMode=''
    }
    Start-VisionAnalysis;return
  }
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
          PreviewPath=[string]$data.PreviewPath;Error=[string]$data.Error;Sharpness=[double]$data.Sharpness;Tenengrad=[double]$data.Tenengrad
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
    $s.Results.Add((New-ReportRow @{Path=$file;Name=[IO.Path]::GetFileName($file);Directory=[IO.Path]::GetDirectoryName($file);Extension=[IO.Path]::GetExtension($file);Kind='';Length=0;LastWriteTime=[datetime]::MinValue;PreviewPath='';Sharpness=0;Tenengrad=0;SharpnessText='—';Width=0;Height=0;PerceptualHash=[UInt64]0;DifferenceHash=[UInt64]0;CaptureTime=$null;HasXmp=$false;IsProcessingProtected=$false;ProtectionMarkers=@();EmbeddedProcessingMarker='';QuickHash='';CacheKey='';CacheMetadataPath='';CacheHit=$false;Status='Ошибка чтения';Reason=$_.Exception.Message;DeleteCandidate=$false;GroupLabel='';FileHash=''}))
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
    $script:AnalyzeButton.IsEnabled = $true; $script:StopButton.IsEnabled = $false; $script:FolderBox.IsEnabled = $true; Set-ScanControlsEnabled $true
    $message = Write-AppError 'timer' $_
    Set-Status ('Ошибка анализа: ' + $message)
    [System.Windows.MessageBox]::Show(('Ошибка анализа:`n' + $message + "`n`nПодробности записаны в " + (Join-Path $env:LOCALAPPDATA 'CleanPhotos\Logs\CleanPhotos.log')),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Error) | Out-Null
  }
})

$script:BrowseButton.Add_Click({
  $selection=Show-FolderScopePickerDialog $script:FolderBox.Text.Trim()
  if(!$selection.Accepted -or !@($selection.RootScopes).Count){return}
  $scopes=@($selection.RootScopes);$root=[IO.Path]::GetFullPath([string]$scopes[0].Root)
  $script:SelectedRootScopes=$scopes;$script:FolderBox.Text=$root;$script:RecoveryFolder=$root;$script:RecoveryFolders=@($scopes|ForEach-Object{[string]$_.Root})
  $selectedPaths=@($scopes|ForEach-Object{[string]$_.Root})
  $script:SelectedFolderText.Text=if($scopes.Count -eq 1){$root}else{"Выбрано корневых папок: $($scopes.Count)`n"+($selectedPaths -join "`n")}
  $script:SelectedFolderText.ToolTip=($selectedPaths -join "`n")
  $script:CurrentScopeRoot=Get-FolderScopeKey $root;$script:IncludeSubfolders=[bool]$scopes[0].Recursive;$script:ExcludedSubfolders=@($scopes[0].ExcludedPaths)
  Set-Status ("Выбрано корневых папок: {0}. Проверяю сохранённые результаты…" -f $scopes.Count)
  Update-RecoveryButton
  Show-CachedFolderRows $root
})
$script:RestoreButton.Add_Click({
  $roots=@($script:RecoveryFolders);if(!$roots.Count -and $script:RecoveryFolder){$roots=@($script:RecoveryFolder)}
  if (!$roots.Count) { return }
  $matches=@(Get-RecycleBinRecords | Where-Object { $record=$_;$match=$false;foreach($root in $roots){if(Test-PathWithinFolder $record.OriginalPath ([string]$root)){$match=$true;break}};$match })
  if (!$matches.Count) { foreach($root in $roots){Refresh-RecycleBinFolders ([string]$root)}; Set-Status 'В Корзине Windows больше нет файлов для выбранных папок.'; return }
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
  foreach($root in $roots){Refresh-RecycleBinFolders ([string]$root)}
  Set-Status ("Восстановлено: $restored · пропущено: $skipped")
  [System.Windows.MessageBox]::Show($script:Window,"Восстановлено: $restored`nПропущено: $skipped",'Результат восстановления',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null
})

function Complete-AnalysisFolderScan($scan,$scanResult) {
  try {
    $files=@($scanResult.Files)
    if(!$files.Count){
      $script:State=$null;$script:CacheScan=$null;$script:ReportView=$null;$script:ReportGrid.ItemsSource=$null;$script:PreviewImage.Source=$null;$script:DetailText.Text=''
      $script:DeleteButton.IsEnabled=$false;$script:ClearMarksButton.IsEnabled=$false
      $script:AnalyzeButton.IsEnabled=$true;$script:StopButton.IsEnabled=$false;$script:FolderBox.IsEnabled=$true;Set-ScanControlsEnabled $true;Set-ReportFilterAvailability $false $false
      $message=if($scanResult.CandidateFiles -gt 0){'По выбранным фильтрам файлов не найдено. Измените дату или размер.'}else{'В выбранных папках не найдены файлы отмеченных форматов.'}
      if($scanResult.SkippedDirectories -gt 0){$message+="`nПропущено недоступных каталогов: $($scanResult.SkippedDirectories)."}
      $script:CountText.Text=$message
      [System.Windows.MessageBox]::Show($message,'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information)|Out-Null
      Set-Status $message;return
    }
    $rootScopes=@($scan.RootScopes)
    $script:ReportGrid.ItemsSource=$null;$script:ReportView=$null;$script:ReportGrid.IsReadOnly=$true;$script:PreviewImage.Source=$null;$script:DetailText.Text=''
    Reset-ProcessingMarkerIndex
    New-Item -ItemType Directory -Force -Path $script:CacheRoot|Out-Null
    $options=Get-CurrentScanOptions
    $options|Add-Member -NotePropertyName AnalysisFilters -NotePropertyValue $scan.Filters -Force
    $collection=New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    $script:State=@{Root=$options.Root;RootScopes=$rootScopes;Files=$files;Index=0;Results=$collection;Rows=$collection;Running=$true;Complete=$false;Options=$options;PrimaryRecommendationsApplied=$false;CachedPreviewCount=0;PendingAnalysis=$null;WorkerProcess=$null;WorkerProcessed=0;SkippedDirectoryCount=[int]$scanResult.SkippedDirectories;SkippedDirectorySamples=@($scanResult.ErrorSamples)}
    Reset-ProcessingMarkerIndex
    Set-ReportRows $collection
    $script:Progress.Minimum=0;$script:Progress.Maximum=$files.Count;$script:Progress.Value=0;$script:Progress.IsIndeterminate=$false
    $script:AnalyzeButton.IsEnabled=$false;$script:StopButton.IsEnabled=$true;$script:DeleteButton.IsEnabled=$false;$script:FolderBox.IsEnabled=$false
    Set-ScanControlsEnabled $false
    $script:CountText.Text='Файлов: 0'
    $status="Под фильтрами найдено файлов: $($files.Count)"
    if($scanResult.FilteredFiles -gt 0){$status+=" · исключено фильтрами: $($scanResult.FilteredFiles)"}
    if($scanResult.SkippedDirectories -gt 0){$status+=" · недоступных каталогов пропущено: $($scanResult.SkippedDirectories)"}
    $status+=' · дубли и серии будут сравниваться внутри этой выборки'
    Set-Status $status;Set-SleepBlock $true;$script:Timer.Start()
  } catch {
    Set-SleepBlock $false
    $message=Write-AppError 'start-analysis' $_
    $script:AnalyzeButton.IsEnabled=$true;$script:StopButton.IsEnabled=$false;$script:FolderBox.IsEnabled=$true;Set-ScanControlsEnabled $true
    $hasReport=[bool]($script:State -and $script:State.Rows -and $script:State.Rows.Count -gt 0);Set-ReportFilterAvailability $hasReport $false
    Set-Status ('Не удалось начать анализ: '+$message)
    [System.Windows.MessageBox]::Show(('Не удалось начать анализ:`n'+$message+"`n`nПодробности записаны в "+(Join-Path $env:LOCALAPPDATA 'CleanPhotos\Logs\CleanPhotos.log')),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Error)|Out-Null
  }
}

$script:AnalyzeButton.Add_Click({
  $rootScopes=@($script:SelectedRootScopes)
  if(!$rootScopes.Count -and $script:FolderBox.Text.Trim()){$root=$script:FolderBox.Text.Trim();Set-FolderScopeControls $root;$rootScopes=@([pscustomobject]@{Root=[IO.Path]::GetFullPath($root);Recursive=[bool]$script:IncludeSubfolders;ExcludedPaths=@($script:ExcludedSubfolders)})}
  if(!$rootScopes.Count){[System.Windows.MessageBox]::Show('Выберите хотя бы одну корневую папку.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning)|Out-Null;return}
  foreach($scope in $rootScopes){if(!(Test-Path -LiteralPath $scope.Root -PathType Container)){[System.Windows.MessageBox]::Show(('Папка не найдена: '+$scope.Root),'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning)|Out-Null;return}}
  $selectedKinds=Get-SelectedImageKinds
  if(!$selectedKinds.Count){[System.Windows.MessageBox]::Show('Выберите хотя бы одну группу форматов.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning)|Out-Null;return}
  Update-ReportFilters
  if(!$script:ReportFiltersValid){return}
  $analysisFilters=@{DateFrom=$script:ReportFilterState.DateFrom;DateTo=$script:ReportFilterState.DateTo;MinSizeMB=$script:ReportFilterState.MinSizeMB;MaxSizeMB=$script:ReportFilterState.MaxSizeMB}
  $script:SuppressReportFilterEvents=$true;$script:FormatFilter.SelectedIndex=0;$script:ReportFilter.SelectedIndex=0;$script:SuppressReportFilterEvents=$false
  Update-ReportFilters
  Request-FolderScan 'Analysis' $rootScopes $selectedKinds $analysisFilters
})

$script:StopButton.Add_Click({
  if($script:FolderScanWorker -and $script:FolderScanWorker.IsBusy){
    $script:PendingFolderScan=$null
    if($script:FolderScanState){$script:FolderScanState.CancelledByUser=$true}
    $script:FolderScanWorker.CancelAsync();$script:StopButton.IsEnabled=$false
    Set-Status 'Останавливаю просмотр папок…';return
  }
  if ($script:State -and $script:State.CacheLoading) {
    $script:CacheScanTimer.Stop()
    $script:Progress.IsIndeterminate=$false
    $scan=$script:CacheScan
    if ($scan) { Set-CachedFolderInfo $scan.Root $scan.Rows.Count $scan.Index }
    $script:CacheScan=$null; $script:State.Running=$false; $script:State.CacheLoading=$false; $script:State.Complete=$false
    Set-SleepBlock $false
    $script:AnalyzeButton.IsEnabled=$true; $script:StopButton.IsEnabled=$false; $script:BrowseButton.IsEnabled=$true; $script:FolderBox.IsEnabled=$true; Set-ScanControlsEnabled $true
    Set-ReportFilterAvailability ($scan -and $scan.Rows.Count -gt 0) $false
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
  else { Set-SleepBlock $false; $script:FolderBox.IsEnabled=$true; $script:BrowseButton.IsEnabled=$true; Set-ScanControlsEnabled $true; Set-Status 'Анализ остановлен.' }
})

$script:ReportGrid.Add_SelectionChanged({
  Update-TransferButtons
  $row = $script:ReportGrid.SelectedItem
  if (!$row) { return }
  $script:DetailText.Text = "Путь: $($row.Path)`nФормат: $($row.Kind) · $($row.Width) × $($row.Height)`nОценка резкости: $($row.SharpnessText)`nВремя съёмки: $($row.CaptureTime)`nПричина: $($row.Reason)"
  if ($row.PreviewPath -and (Test-Path -LiteralPath $row.PreviewPath)) {
    try { $bmp = New-Object Windows.Media.Imaging.BitmapImage; $bmp.BeginInit(); $bmp.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad; $bmp.UriSource = [Uri]$row.PreviewPath; $bmp.EndInit(); $bmp.Freeze(); $script:PreviewImage.Source = $bmp } catch { $script:PreviewImage.Source = $null }
  } else { $script:PreviewImage.Source = $null }
})

$script:PreviewImage.Add_MouseLeftButtonDown({
  param($sender,$e)
  if($e.ClickCount -eq 2 -and $script:ReportGrid.SelectedItem){
    $e.Handled=$true
    Show-LargePreview $script:ReportGrid.SelectedItem
  }
})

$selectionCheckChanged = [System.Windows.RoutedEventHandler]{
  param($sender,$e)
  if($e.OriginalSource -is [System.Windows.Controls.CheckBox]){Update-ReportSummary}
}
$script:ReportGrid.AddHandler([System.Windows.Controls.Primitives.ToggleButton]::CheckedEvent,$selectionCheckChanged,$true)
$script:ReportGrid.AddHandler([System.Windows.Controls.Primitives.ToggleButton]::UncheckedEvent,$selectionCheckChanged,$true)

$script:FormatFilter.Add_SelectionChanged({ Update-ReportFilters })
$script:ReportFilter.Add_SelectionChanged({ Update-ReportFilters })
$script:DateFromFilter.Add_SelectedDateChanged({ Update-ReportFilters;Clear-DatePickerWatermark $script:DateFromFilter;Clear-DatePickerWatermark $script:DateToFilter })
$script:DateToFilter.Add_SelectedDateChanged({ Update-ReportFilters;Clear-DatePickerWatermark $script:DateFromFilter;Clear-DatePickerWatermark $script:DateToFilter })
$script:DateFromFilter.Add_Loaded({[void]$script:Window.Dispatcher.BeginInvoke([Action]{Clear-DatePickerWatermark $script:DateFromFilter;Clear-DatePickerWatermark $script:DateToFilter},[Windows.Threading.DispatcherPriority]::Loaded)})
$script:MinSizeFilter.Add_TextChanged({ Update-ReportFilters })
$script:MaxSizeFilter.Add_TextChanged({ Update-ReportFilters })
$script:ClearReportFiltersButton.Add_Click({ Reset-ReportFilters; Refresh-ReportRows })
$script:SelectVisibleButton.Add_Click({
  if(!$script:State -or !$script:State.Rows -or $script:State.Running){return}
  foreach($row in @($script:State.Rows)){$row.Selected=$false}
  foreach($row in @(Get-VisibleReportRows)){$row.Selected=$true}
  Update-ReportSummary
})
$script:AnalysisSettingsButton.Add_Click({ Show-AnalysisOptionsDialog; Update-ReportSummary })
$script:StorageSettingsButton.Add_Click({ Show-StorageSettingsDialog })
foreach ($control in @($script:RawCheck,$script:JpegCheck,$script:OtherCheck)) { $control.Add_Click({ Update-ReportSummary }) }

$script:ReportGrid.Add_PreviewMouseWheel({
  param($sender,$e)
  $viewer=Find-VisualChildOfType $sender ([System.Windows.Controls.ScrollViewer])
  if (!$viewer) { return }
  $e.Handled=$true
  $offset=$viewer.VerticalOffset - ($e.Delta / 120.0 * 3.0)
  $viewer.ScrollToVerticalOffset([Math]::Max(0,[Math]::Min($viewer.ScrollableHeight,$offset)))
})

$script:ReportGrid.Add_CellEditEnding({
  [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Update-ReportSummary },[Windows.Threading.DispatcherPriority]::Background)
})

$script:ClearMarksButton.Add_Click({
  if($script:State -and $script:State.Rows){foreach($row in @($script:State.Rows)){$row.Selected=$false}}
  Refresh-ReportRows;Update-ReportSummary
})
$script:CopySelectedButton.Add_Click({Invoke-TransferSelectedFiles 'Copy'})
$script:MoveSelectedButton.Add_Click({Invoke-TransferSelectedFiles 'Move'})

function Clear-PreviewCache {
  if ($script:State -and $script:State.Running) {
    [System.Windows.MessageBox]::Show($script:StorageSettingsDialog,'Сначала остановите или завершите анализ.','Очистка кэша',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null
    return
  }
  $bytes=[long]0
  if(Test-Path -LiteralPath $script:CacheRoot){$bytes=[CleanPhotoCacheSizer]::GetSize($script:CacheRoot)}
  $answer=[System.Windows.MessageBox]::Show($script:StorageSettingsDialog,"Очистить кэш всех папок?`nРазмер: $([math]::Round($bytes/1MB,1)) МБ`n`nПревью и метрики будут удалены. Фотографии, CSV-отчёты и сохранённые отметки останутся.",'Очистка кэша',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Warning)
  if($answer -ne [System.Windows.MessageBoxResult]::Yes){return}

  $script:ClearCacheButton.IsEnabled=$false;$script:ClearCacheButton.Content='Очистка кэша…'
  foreach($row in @($script:State.Rows)){try{$row.PreviewImage=$null}catch{}}
  $script:ReportGrid.ItemsSource=$null;$script:ReportView=$null;$script:ReportGrid.SelectedItem=$null
  $script:PreviewImage.Source=$null;$script:DetailText.Text=''
  $script:Window.Dispatcher.Invoke([Action]{$script:ReportGrid.UpdateLayout()},[Windows.Threading.DispatcherPriority]::Render)
  try { Stop-PreviewWorker } catch {}
  [GC]::Collect();[GC]::WaitForPendingFinalizers()
  try {
    if(Test-Path -LiteralPath $script:CacheRoot){Remove-Item -LiteralPath $script:CacheRoot -Recurse -Force -ErrorAction Stop}
    if(Test-Path -LiteralPath $script:CacheIndexPath){Remove-Item -LiteralPath $script:CacheIndexPath -Force -ErrorAction Stop}
  } catch {
    $remaining=0
    if(Test-Path -LiteralPath $script:CacheRoot){$remaining=@(Get-ChildItem -LiteralPath $script:CacheRoot -File -Recurse -ErrorAction SilentlyContinue).Count}
    $message="Не удалось полностью очистить кэш. Осталось файлов: $remaining. Закройте окна с превью и повторите попытку."
    Set-Status $message
    [System.Windows.MessageBox]::Show($script:StorageSettingsDialog,$message,'Кэш очищен не полностью',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Warning) | Out-Null
    $script:ClearCacheButton.IsEnabled=$true;Update-CacheButton
    return
  }
  $script:RecentFolders.Clear();$script:CacheBytes=[long]0
  $script:State=$null;$script:CacheScan=$null;$script:DeleteButton.IsEnabled=$false;$script:ClearMarksButton.IsEnabled=$false
  Set-ReportFilterAvailability $false $false
  $script:CountText.Text='Кэш и текущий отчёт очищены.';Set-Status 'Кэш всех папок удалён. Фотографии и отчёты не изменены.'
  Update-CacheButton
}

$script:DeleteButton.Add_Click({
  if (!$script:State) { return }
  $current = Get-CurrentScanOptions
  if (!(Test-SameScanOptions $script:State.Options $current)) {
    Show-AppNotice 'Параметры изменились' 'Запустите анализ заново перед удалением.'
    return
  }
  if (!$script:State.Complete) { Show-AppNotice 'Анализ не завершён' 'Запустите анализ заново и дождитесь завершения.'; return }
  $visibleRows=Get-VisibleReportRows
  $marked=@($visibleRows|Where-Object Selected)
  if (!$marked.Count) { return }
  $total = ($marked | Measure-Object Length -Sum).Sum
  $deleteScopes=@($script:State.RootScopes);if(!$deleteScopes.Count){$deleteScopes=@([pscustomobject]@{Root=$script:State.Root;Recursive=[bool]$script:IncludeSubfolders;ExcludedPaths=@($script:ExcludedSubfolders)})}
  $hasSubfoldersScope=@($deleteScopes|Where-Object{$_.Recursive}).Count -gt 0
  $affectedDirectories=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach($row in $marked){
    foreach($scope in $deleteScopes){
      if(!$scope.Recursive -or !(Test-PathWithinFolder ([string]$row.Path) ([string]$scope.Root))){continue}
      $directory=[IO.Path]::GetDirectoryName([string]$row.Path)
      while($directory -and (Test-PathWithinFolder $directory ([string]$scope.Root)) -and ![string]::Equals([IO.Path]::GetFullPath($directory),[IO.Path]::GetFullPath([string]$scope.Root),[StringComparison]::OrdinalIgnoreCase)){
        [void]$affectedDirectories.Add([IO.Path]::GetFullPath($directory))
        $parent=[IO.Directory]::GetParent($directory);if(!$parent){break};$directory=$parent.FullName
      }
    }
  }
  $deleteOptions=Show-DeleteDialog $marked ([long]$total) $hasSubfoldersScope
  if (!$deleteOptions) { return }
  Reset-ProcessingMarkerIndex
  $script:DeletionState = @{
    Rows=$marked; Index=0; Deleted=0; Freed=[long]0; Skipped=0; Permanent=[bool]$deleteOptions.Permanent
    Root=$script:State.Root; RootScopes=$deleteScopes; RemoveEmpty=[bool]$deleteOptions.RemoveEmpty; Recursive=$hasSubfoldersScope; CleanupDirectories=@($affectedDirectories); ExcludedSubfolders=@($script:ExcludedSubfolders); CleanupStarted=$false
  }
  $script:State.Running = $true
  $script:DeleteButton.IsEnabled = $false; $script:DeleteButton.Content = 'Удаление…'
  Update-TransferButtons
  $script:AnalyzeButton.IsEnabled = $false; if ($script:ClearCacheButton) { $script:ClearCacheButton.IsEnabled = $false }
  $script:ClearMarksButton.IsEnabled = $false; $script:ReportGrid.IsReadOnly = $true
  $script:FolderBox.IsEnabled = $false; $script:BrowseButton.IsEnabled = $false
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
    $row.Selected=$false
    $script:Progress.Value = $work.Index
    $script:CountText.Text = "Удаление: $($work.Index)/$($work.Rows.Count) · успешно: $($work.Deleted) · пропущено: $($work.Skipped)"
    Set-Status ("Удаление {0}/{1}: {2}" -f $work.Index,$work.Rows.Count,$row.Name)
    return
  }

  $hasSubfoldersScope=[bool]$work.Recursive
  if ($work.RemoveEmpty -and $hasSubfoldersScope -and !$work.CleanupStarted) {
    $work.CleanupStarted = $true
    $script:Progress.IsIndeterminate = $true
    Set-Status 'Удаление файлов завершено; убираются пустые подпапки…'
    return
  }
  $script:DeleteTimer.Stop()
  if ($work.RemoveEmpty -and $hasSubfoldersScope) {
    Set-Status 'Удаление завершено; убираются пустые подпапки…'
    foreach ($dir in @($work.CleanupDirectories | Sort-Object @{Expression={ $_.Length };Descending=$true})) {
      $withinScope=$false;$excluded=$false
      foreach($scope in @($work.RootScopes)){
        if(!$scope.Recursive -or !(Test-PathWithinFolder $dir ([string]$scope.Root))){continue}
        $withinScope=$true
        foreach($excludedRoot in @($scope.ExcludedPaths)){if(Test-PathWithinFolder $dir ([string]$excludedRoot)){$excluded=$true;break}}
        if($excluded){break}
      }
      if(!$withinScope -or $excluded){continue}
      try { if (@(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $dir -Force } } catch {}
    }
  }
  $script:State.Running = $false
  $script:DeletionState = $null
  $script:DeleteButton.Content = 'Удалить выбранные…'
  $script:AnalyzeButton.IsEnabled = $true; if ($script:ClearCacheButton) { $script:ClearCacheButton.IsEnabled = $true }
  $script:FolderBox.IsEnabled = $true; $script:BrowseButton.IsEnabled = $true
  $script:ReportGrid.IsReadOnly = $false; $script:ClearMarksButton.IsEnabled = $false
  Set-ScanControlsEnabled $true
  $script:Progress.IsIndeterminate = $false; $script:Progress.Value = $script:Progress.Maximum
  Refresh-ReportRows;Update-ReportSummary
  foreach($scope in @($work.RootScopes)){Refresh-RecycleBinFolders ([string]$scope.Root)}
  Update-CacheButton
  $script:CountText.Text = "Удалено: $($work.Deleted) · пропущено/ошибка: $($work.Skipped) · освобождено: $([math]::Round($work.Freed/1MB,1)) МБ"
  $reportPath=Save-AnalysisReport
  if ($reportPath) { Set-Status ('Обработка завершена. Отчёт обновлён: ' + $reportPath) } else { Set-Status 'Обработка завершена; не удалось обновить CSV-отчёт.' }
  Set-SleepBlock $false
  Show-DeleteResultDialog $work.Deleted $work.Skipped $work.Freed
})

$script:Window.Add_Closing({
  try { if($script:FolderScanWorker -and $script:FolderScanWorker.IsBusy){$script:FolderScanWorker.CancelAsync()} } catch {}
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

$script:ReportFilterState=@{Format='All';Verdict='All';DateFrom=$null;DateTo=$null;MinSizeMB=$null;MaxSizeMB=$null}
$script:ReportFiltersValid=$true
Set-ReportFilterAvailability $false $false
$script:Window.ShowDialog() | Out-Null
