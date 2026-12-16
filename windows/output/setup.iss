; Genesys 1.0 installer script
#define AppName "Genesys"
#define AppVer "1.0"

[Setup]
AppId={{B6B1F5B2-3C7E-4B67-9D55-6F2C9E3A1D10}
AppName={#AppName}
AppVersion={#AppVer}
AppPublisher=Genesys
DefaultDirName={autopf}\Genesys
DefaultGroupName=Genesys
AllowNoIcons=yes
DisableDirPage=no
DisableProgramGroupPage=no
PrivilegesRequired=admin
OutputDir=result
OutputBaseFilename=Genesys-1.0-Setup
SetupIconFile=..\engine\genesys.ico
UninstallDisplayIcon={app}\genesys.ico
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern dynamic
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
AppMutex=Genesys_single
ShowLanguageDialog=auto

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
russian.FullInstall=Полная установка
russian.CompactInstall=Минимальная (без Telegram-прокси)
russian.CompCore=Genesys (обход блокировок, интерфейс)
russian.CompTg=Telegram-прокси (TgWsProxy)
russian.TaskAutostart=Запускать вместе с Windows
russian.StatusTasks=Настройка быстрого запуска...
russian.ConfirmData=Удалить также настройки и списки доменов?
english.FullInstall=Full installation
english.CompactInstall=Minimal (no Telegram proxy)
english.CompCore=Genesys (bypass engine, interface)
english.CompTg=Telegram proxy (TgWsProxy)
english.TaskAutostart=Start with Windows
english.StatusTasks=Setting up quick launch...
english.ConfirmData=Also remove settings and domain lists?

[Types]
Name: "full"; Description: "{cm:FullInstall}"
Name: "compact"; Description: "{cm:CompactInstall}"
Name: "custom"; Description: "{code:CustomName}"; Flags: iscustom

[Components]
Name: "core"; Description: "{cm:CompCore}"; Types: full compact custom; Flags: fixed
Name: "tg"; Description: "{cm:CompTg}"; Types: full custom

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "{cm:TaskAutostart}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
Type: filesandordirs; Name: "{app}\engine"
Type: filesandordirs; Name: "{app}\tgws"

[Files]
Source: "..\engine\Genesys.ps1"; DestDir: "{app}"; Flags: ignoreversion; Components: core
Source: "..\engine\launch.vbs"; DestDir: "{app}"; Flags: ignoreversion; Components: core
Source: "..\engine\genesys.ico"; DestDir: "{app}"; Flags: ignoreversion; Components: core
Source: "..\engine\host\*"; DestDir: "{app}\host"; Flags: ignoreversion; Components: core
Source: "..\engine\zapret\strategies.json"; DestDir: "{app}\zapret"; Flags: ignoreversion; Components: core
Source: "..\engine\zapret\bin\*"; DestDir: "{app}\zapret\bin"; Flags: ignoreversion; Components: core
Source: "..\engine\zapret\lists\*"; DestDir: "{app}\zapret\lists"; Flags: ignoreversion; Components: core
Source: "..\engine\zapret\lua\*"; DestDir: "{app}\zapret\lua"; Flags: ignoreversion; Components: core
Source: "..\engine\assets\bg\*"; DestDir: "{app}\assets\bg"; Flags: ignoreversion; Components: core
Source: "..\engine\assets\lang\*"; DestDir: "{app}\assets\lang"; Flags: ignoreversion; Components: core
Source: "..\engine\proxy\*"; DestDir: "{app}\proxy"; Flags: ignoreversion; Components: tg

[Icons]
Name: "{group}\Genesys"; Filename: "{sys}\wscript.exe"; Parameters: """{app}\launch.vbs"""; WorkingDir: "{app}"; IconFilename: "{app}\genesys.ico"
Name: "{autodesktop}\Genesys"; Filename: "{sys}\wscript.exe"; Parameters: """{app}\launch.vbs"""; WorkingDir: "{app}"; IconFilename: "{app}\genesys.ico"; Tasks: desktopicon

[Run]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\Genesys.ps1"" --setup-tasks --autostart"; StatusMsg: "{cm:StatusTasks}"; Flags: runhidden waituntilterminated; Tasks: autostart
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\Genesys.ps1"" --setup-tasks"; StatusMsg: "{cm:StatusTasks}"; Flags: runhidden waituntilterminated; Tasks: not autostart
Filename: "{sys}\wscript.exe"; Parameters: """{app}\launch.vbs"""; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,Genesys}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM Genesys.exe"; Flags: runhidden; RunOnceId: "KillGenesys"
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM winws2.exe"; Flags: runhidden; RunOnceId: "KillWinws2"
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM winws.exe"; Flags: runhidden; RunOnceId: "KillWinws"
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM TgWsProxy.exe"; Flags: runhidden; RunOnceId: "KillTg"
Filename: "{sys}\schtasks.exe"; Parameters: "/Delete /TN Genesys /F"; Flags: runhidden; RunOnceId: "DelTask"
Filename: "{sys}\schtasks.exe"; Parameters: "/Delete /TN GenesysRun /F"; Flags: runhidden; RunOnceId: "DelRunTask"

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
function CustomName(Param: String): String;
begin
  Result := SetupMessage(msgCustomInstallation);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
    if MsgBox(ExpandConstant('{cm:ConfirmData}'), mbConfirmation, MB_YESNO) = IDYES then
      DelTree(ExpandConstant('{userappdata}\Genesys'), True, True, True);
end;
