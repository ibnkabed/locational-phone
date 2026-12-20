; Locational Phone for Windows installer (Inno Setup 6). Built by tools/build.py, which passes AppVersion, SourceDir,
; OutputDir and IconFile. Installs for the current user only: no administrator rights needed.
#define AppName "Locational Phone"
#define AppExe "LocationalPhone.exe"

[Setup]
AppId={{059CD0FB-67F3-4FA1-B313-FAD0427F947D}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=IbnKabed
AppCopyright=Copyright (c) 2026 IbnKabed
DefaultDirName={localappdata}\Programs\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
DisableDirPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=LocationalPhone-Setup
SetupIconFile={#IconFile}
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
AppMutex=IbnKabed.LocationalPhone
CloseApplications=force
LicenseFile={#SourceDir}\NOTICE.txt
VersionInfoVersion={#AppVersion}.0
VersionInfoCompany=IbnKabed
VersionInfoProductName={#AppName}
VersionInfoDescription={#AppName} Setup

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"; Parameters: "--show"; AppUserModelID: "IbnKabed.LocationalPhone"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Parameters: "--show"; Tasks: desktopicon; AppUserModelID: "IbnKabed.LocationalPhone"

[Registry]
; The customer's PC: starts with Windows (tray only, no window) so the iPhone app is renewed every 3 days by itself.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#AppName}"; ValueData: """{app}\{#AppExe}"""; Flags: uninsdeletevalue

[Run]
Filename: "{app}\{#AppExe}"; Parameters: "--show"; Description: "Launch {#AppName}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM {#AppExe}"; Flags: runhidden; RunOnceId: "StopApp"

[UninstallDelete]
Type: filesandordirs; Name: "{localappdata}\{#AppName}"
