; WVT Windows installer (Inno Setup).
; Same AppId for every version/channel -> setup exe upgrades in
; place, settings in AppData are preserved. This AppId is the
; app's overlay-update identity: NEVER change it.
; CI passes /DMyAppVersion=<version> and /DSourceDir=<release dir>.

#ifndef MyAppVersion
  #define MyAppVersion "0.1.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif
#ifndef MyVersionInfo
  #define MyVersionInfo "0.1.0.1"
#endif

[Setup]
AppId={{60056F73-47FF-41B2-8135-0F94991F46CC}
AppName=Wei Video Toolbox
AppVersion={#MyAppVersion}
AppPublisher=Wei
AppPublisherURL=https://github.com/william12233/wei-video-toolbox
VersionInfoVersion={#MyVersionInfo}
VersionInfoProductVersion={#MyVersionInfo}
MinVersion=10.0
CloseApplications=yes
RestartApplications=no
DefaultDirName={autopf}\Wei Video Toolbox
DefaultGroupName=Wei Video Toolbox
DisableProgramGroupPage=yes
OutputBaseFilename=WVT-{#MyAppVersion}-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
UninstallDisplayIcon={app}\WVT.exe
SetupIconFile=..\windows\runner\resources\app_icon.ico

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesetraditional"; MessagesFile: "ChineseTraditional.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Wei Video Toolbox"; Filename: "{app}\WVT.exe"
Name: "{autodesktop}\Wei Video Toolbox"; Filename: "{app}\WVT.exe"; Tasks: desktopicon

[Run]
; No skipifsilent: the in-app updater runs this installer with
; /SILENT and exits; the app must come back by itself.
Filename: "{app}\WVT.exe"; Description: "{cm:LaunchProgram,Wei Video Toolbox}"; Flags: nowait postinstall
