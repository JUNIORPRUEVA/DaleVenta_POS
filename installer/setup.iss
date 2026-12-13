; Nombre visible del producto (accesos directos, Menu Inicio, Panel de control).
#ifndef MyAppName
#define MyAppName "FullPOS"
#endif
; Carpeta de instalacion. Se mantiene "DaleVentas POS" por compatibilidad: el
; cliente resuelve la base de datos, media_cache, logs y config en
; %ProgramFiles%\DaleVentas POS (ver lib/core/storage/windows_product_paths.dart).
#ifndef MyAppFolderName
#define MyAppFolderName "DaleVentas POS"
#endif
#ifndef MyAppPublisher
#define MyAppPublisher "FullPOS"
#endif
#ifndef MyAppPublisherURL
#define MyAppPublisherURL "https://daleventa-pos.local"
#endif
#ifndef MyAppSupportURL
#define MyAppSupportURL "https://daleventa-pos.local"
#endif
#ifndef MyAppExeName
#define MyAppExeName "fullpos_cloud.exe"
#endif
#ifndef MyAppVersion
#define MyAppVersion "0.0.0"
#endif
#ifndef MyAppBuildNumber
#define MyAppBuildNumber "0"
#endif
#ifndef MyAppVersionInfo
#define MyAppVersionInfo "0.0.0.0"
#endif
#ifndef MyAppId
#define MyAppId "{{0ED49D5E-6E78-4F11-8E78-6D37FDE2078A}"
#endif
#ifndef MyAppOutputBaseFilename
#define MyAppOutputBaseFilename "FullPOS-Setup"
#endif

; Nivel de privilegios del instalador. Por defecto `admin` (instalación por
; equipo, la del cliente real). Se puede compilar una variante per-usuario
; (`/DMyAppPrivileges=lowest`) para ensayar el ciclo instalar/reinstalar/
; desinstalar sin UAC; esa variante NO es el candidato de publicación.
#ifndef MyAppPrivileges
#define MyAppPrivileges "admin"
#endif
#ifndef MyAppMutex
#define MyAppMutex "Local\DaleVentasPOSSingleInstance"
#endif

#ifdef MyAppUatMayoreo
#undef MyAppMutex
#define MyAppMutex "Local\DaleVentasPOSUATMayoreoSingleInstance"
#undef MyAppName
#define MyAppName "FullPOS UAT Mayoreo"
#undef MyAppFolderName
#define MyAppFolderName "DaleVentas POS UAT Mayoreo"
#undef MyAppExeName
#define MyAppExeName "fullpos_cloud_uat_mayoreo.exe"
#undef MyAppId
#define MyAppId "{{9B4EC7B1-8B53-4C50-A9E4-2F7F5A0D0E4A}"
#undef MyAppOutputBaseFilename
#define MyAppOutputBaseFilename "FullPOS-UAT-Mayoreo-Setup"
#endif

#ifdef MyAppUat
;
; Variante UAT (aislada): AppId, carpeta y entrada de desinstalación PROPIAS.
; Objetivo: una instalación UAT nunca puede sobrescribir la instalación real
; de FullPOS Cloud en el mismo equipo.
#ifndef MyAppUatName
#define MyAppUatName "FullPOS UAT"
#endif
#ifndef MyAppUatAppId
#define MyAppUatAppId "{{4C1F9E6A-2D74-4E33-9B57-7A0E5F1C8D21}"
#endif
#ifndef MyAppUatMutex
#define MyAppUatMutex "Local\DaleVentasPOSSingleInstance_UAT"
#endif
#undef MyAppMutex
#define MyAppMutex MyAppUatMutex
#undef MyAppName
#define MyAppName MyAppUatName
#undef MyAppFolderName
#define MyAppFolderName "DaleVentas POS UAT"
#undef MyAppId
#define MyAppId MyAppUatAppId
#undef MyAppOutputBaseFilename
#define MyAppOutputBaseFilename "FullPOS-UAT-Setup"
#endif

#ifndef MyAppSourceDir
#define MyAppSourceDir "..\apps\fulltech_app\build\windows\x64\runner\Release"
#endif
#define BrandSetupIcon "..\apps\fulltech_app\windows\runner\resources\app_icon.ico"
#define VcRedistPath "redist\VC_redist.x64.exe"
#ifnexist VcRedistPath
  #error Falta redist\VC_redist.x64.exe. Ejecute scripts/build/ensure_vc_redist.ps1. No se permite generar un instalador sin Visual C++ x64.
#endif
#if Exec("powershell.exe", "-NoProfile -NonInteractive -File " + AddQuotes(SourcePath + "..\scripts\build\ensure_vc_redist.ps1") + " -VerifyOnly -RedistPath " + AddQuotes(SourcePath + VcRedistPath), "", True, SW_HIDE) != 0
  #error Visual C++ x64 no supera la validacion de firma y producto Microsoft. Compilacion detenida.
#endif
#define WebView2RedistPath "redist\MicrosoftEdgeWebView2RuntimeInstallerX64.exe"

[Setup]
AppId={#MyAppId}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion} (build {#MyAppBuildNumber})
VersionInfoVersion={#MyAppVersionInfo}
VersionInfoProductVersion={#MyAppVersionInfo}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppPublisherURL}
AppSupportURL={#MyAppSupportURL}
#ifdef MyAppUat
#ifdef MyAppUatInstallDir
DefaultDirName={#MyAppUatInstallDir}
#else
DefaultDirName={autopf}\{#MyAppFolderName}
#endif
#else
DefaultDirName={autopf}\{#MyAppFolderName}
#endif
UsePreviousAppDir=no
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=output
OutputBaseFilename={#MyAppOutputBaseFilename}-{#MyAppVersion}-{#MyAppBuildNumber}
Compression=lzma
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
SetupIconFile={#BrandSetupIcon}
PrivilegesRequired={#MyAppPrivileges}
; Recheck after UAC: another instance could have opened during consent.
; The installer never closes a live POS; the helper owns safe shutdown.
AppMutex={#MyAppMutex}
CloseApplications=no
RestartApplications=no
UninstallDisplayIcon={app}\app\{#MyAppExeName}

[Messages]
; Revelación explícita del monitoreo técnico (APPYRA Guardian AI) antes de instalar.
; Solo describe lo que el agente envía: diagnósticos de errores depurados.
WelcomeLabel2=Este asistente instalará [name/ver] en su equipo.%n%nAl usar FullPOS Cloud se activa el monitoreo técnico APPYRA Guardian AI: se envían únicamente diagnósticos de errores (tipo de error, módulo, mensaje y traza depurada) para detectar fallos y avisar al equipo de soporte. No se envían ventas, clientes, inventario ni datos fiscales.%n%nPuede desactivarlo en Ajustes > Actualizaciones > Monitoreo APPYRA Guardian AI.

[Dirs]
Name: "{app}\app"
Name: "{app}\updater"
Name: "{app}\databases"; Permissions: users-modify; Flags: uninsneveruninstall
Name: "{app}\media_cache"; Permissions: users-modify; Flags: uninsneveruninstall
Name: "{app}\logs"; Permissions: users-modify; Flags: uninsneveruninstall
Name: "{app}\config"; Permissions: users-modify; Flags: uninsneveruninstall
Name: "{app}\updates"; Permissions: users-modify; Flags: uninsneveruninstall

[Files]
Source: "{#MyAppSourceDir}\*"; DestDir: "{app}\app"; Excludes: "*.pdb,*.ilk,*.exp,*.lib,updater\*"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#MyAppSourceDir}\updater\FullposUpdater.exe"; DestDir: "{app}\updater"; Flags: ignoreversion
Source: "{#VcRedistPath}"; DestDir: "{tmp}"; Flags: deleteafterinstall
#ifexist WebView2RedistPath
Source: "{#WebView2RedistPath}"; DestDir: "{tmp}"; Flags: deleteafterinstall
#endif

; IMPORTANTE: este bloque SOLO aplica a la instalacion estable. Las variantes
; UAT tienen identidad propia y no deben borrar jamas los accesos directos de la
; instalacion real del cliente (aqui `{commonprograms}` es de todos los usuarios).
#ifndef MyAppUat
#ifndef MyAppUatMayoreo
[InstallDelete]
; El nombre visible cambio de "DaleVentas POS" a "FullPOS": al actualizar una
; instalacion previa se eliminan sus accesos directos para no dejar entradas
; huerfanas duplicadas en el Menu Inicio ni en el escritorio.
Type: filesandordirs; Name: "{commonprograms}\DaleVentas POS"
Type: files; Name: "{commondesktop}\DaleVentas POS.lnk"
#endif
#endif

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\app\{#MyAppExeName}"; WorkingDir: "{app}\app"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\app\{#MyAppExeName}"; WorkingDir: "{app}\app"; Tasks: desktopicon


[Tasks]
Name: "desktopicon"; Description: "Crear icono en el escritorio"; GroupDescription: "Opciones adicionales:"; Flags: unchecked

[Run]
Filename: "{tmp}\VC_redist.x64.exe"; Parameters: "/install /quiet /norestart"; StatusMsg: "Instalando Microsoft Visual C++ Runtime..."; Flags: waituntilterminated
#ifexist WebView2RedistPath
Filename: "{tmp}\MicrosoftEdgeWebView2RuntimeInstallerX64.exe"; Parameters: "/silent /install"; StatusMsg: "Instalando Microsoft Edge WebView2 Runtime..."; Flags: waituntilterminated
#endif
Filename: "{app}\app\{#MyAppExeName}"; Description: "Abrir {#MyAppName}"; WorkingDir: "{app}\app"; Flags: nowait postinstall skipifsilent
