#define MyAppName "Clean Photos"
#ifndef MyAppVersion
  #define MyAppVersion "0.1.0"
#endif
#define MyAppPublisher "Clean Photos"
#define MyAppExeName "CleanPhotos.ps1"

[Setup]
AppId={{8C4994E7-CCF9-41A6-9C27-51222E0A84E6}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={localappdata}\Programs\CleanPhotos
DefaultGroupName=Clean Photos
DisableProgramGroupPage=yes
UsePreviousAppDir=yes
PrivilegesRequired=lowest
OutputBaseFilename=CleanPhotos-Setup
SetupIconFile=CleanPhotos.ico
UninstallDisplayIcon={app}\CleanPhotos.ico
UninstallDisplayName=Clean Photos
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
ShowLanguageDialog=no
CloseApplications=yes
RestartApplications=no
ArchitecturesInstallIn64BitMode=x64
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductName=Clean Photos
VersionInfoDescription=Установка Clean Photos
LicenseFile=LICENSE

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "Создать ярлык на рабочем столе"; GroupDescription: "Дополнительные параметры:"; Flags: unchecked

[Files]
Source: "CleanPhotos.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "CleanPhotos.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "VisionWorker.py"; DestDir: "{app}"; Flags: ignoreversion
Source: "ClassicSeriesWorker.py"; DestDir: "{app}"; Flags: ignoreversion
Source: "VisionSetup.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "LICENSE"; DestDir: "{app}"; Flags: ignoreversion

[InstallDelete]
; Remove shortcuts created by the previous script-based installer.
Type: files; Name: "{autoprograms}\Clean Photos.lnk"
Type: files; Name: "{autoprograms}\Uninstall Clean Photos.lnk"
Type: files; Name: "{app}\Install.ps1"
Type: files; Name: "{app}\Uninstall.ps1"

[Icons]
Name: "{autoprograms}\Clean Photos\Clean Photos"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ""{app}\CleanPhotos.ps1"""; WorkingDir: "{app}"; IconFilename: "{app}\CleanPhotos.ico"; Comment: "Анализ и очистка фотографий"
Name: "{autoprograms}\Clean Photos\Удалить Clean Photos"; Filename: "{uninstallexe}"; WorkingDir: "{app}"; IconFilename: "{app}\CleanPhotos.ico"
Name: "{autodesktop}\Clean Photos"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ""{app}\CleanPhotos.ps1"""; WorkingDir: "{app}"; IconFilename: "{app}\CleanPhotos.ico"; Tasks: desktopicon; Comment: "Анализ и очистка фотографий"

[Run]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ""{app}\CleanPhotos.ps1"""; WorkingDir: "{app}"; Description: "Запустить Clean Photos"; Flags: postinstall nowait skipifsilent

[UninstallDelete]
; Remove generated cache and local analysis dependencies, but retain user reports and photos.
Type: filesandordirs; Name: "{localappdata}\CleanPhotos\PreviewCache"
Type: filesandordirs; Name: "{localappdata}\CleanPhotos\VisionRuntime"
Type: filesandordirs; Name: "{localappdata}\CleanPhotos\VisionModels"
Type: files; Name: "{localappdata}\CleanPhotos\Settings.json"
Type: files; Name: "{localappdata}\CleanPhotos\CacheIndex.json"
Type: files; Name: "{localappdata}\CleanPhotos\FolderScopes.json"
