param([switch]$WidgetOnly,[switch]$SettingsMenuOnly,[string]$PreviewDirectory)

$ErrorActionPreference='Stop'

if($SettingsMenuOnly){

  $source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'settings-menu.test.ps1'),[Text.Encoding]::UTF8)

  & ([ScriptBlock]::Create($source)) -TestRoot $PSScriptRoot

  return

}

if($WidgetOnly){

  $source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'widget.test.ps1'),[Text.Encoding]::UTF8)

  & ([ScriptBlock]::Create($source)) -TestRoot $PSScriptRoot -PreviewDirectory $PreviewDirectory

  return

}

$powerShell=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'

& $powerShell -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'dashboard.test.ps1')
if($LASTEXITCODE-ne 0){throw "Dashboard tests failed ($LASTEXITCODE)"}

foreach($name in @('host-identity.test.ps1','peer-layer.test.ps1','host-occlusion.test.ps1','occlusion-reminder.test.ps1','quota-selection.test.ps1','installation.test.ps1','update.test.ps1','lifecycle.test.ps1','entrypoint.test.ps1','character-startup.test.ps1','character-rendering.test.ps1','sound-player.test.ps1','menu-icon.test.ps1','quote-layout.test.ps1','manual-quotes.test.ps1','completion-notifications.test.ps1','completion-current-position.test.ps1','completion-layer-restore.test.ps1','completion-pipe.test.ps1','independent-size.test.ps1','size.test.ps1','display.test.ps1','desktop-mode.test.ps1','drag-sizing.test.ps1','drag-facing.test.ps1','drag-horizontal.test.ps1','drag-vertical.test.ps1','fixed-relative-position.test.ps1','settings-menu.test.ps1','menu-dismiss.test.ps1','placement-settings.test.ps1','host-ready.test.ps1','completion-animation.test.ps1','working-animation.test.ps1','completion-voice.test.ps1','quote-voice.test.ps1','pixel-menu-dismiss.test.ps1')){
  if($name-eq 'settings-menu.test.ps1'){& $powerShell -NoProfile -STA -ExecutionPolicy Bypass -File $PSCommandPath -SettingsMenuOnly}

  else {& $powerShell -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $name)}

  if($LASTEXITCODE-ne 0){throw "$name failed ($LASTEXITCODE)"}

}

$widgetTestArgs=@('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',$PSCommandPath,'-WidgetOnly')

if($PreviewDirectory){$widgetTestArgs+=@('-PreviewDirectory',$PreviewDirectory)}

& $powerShell @widgetTestArgs

if($LASTEXITCODE-ne 0){throw "Widget tests failed ($LASTEXITCODE)"}
