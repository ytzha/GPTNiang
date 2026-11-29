function Initialize-WidgetUpdater {
  $script:updateProcess=$null;$script:updateLastTick=0;$script:updateStartedAt=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds();$script:updateCleanupChecked=$false
  $script:updatePackageDialogOpen=$false
}
function Test-WidgetUpdateEditor {
  return [bool]($script:updatePackageDialogOpen -or ($script:quoteEditor -and $script:quoteEditor.IsVisible))
}
function Start-WidgetUpdate([string]$Mode='manual') {
  if($Mode -notin @('manual','cleanup')){return}
  if($script:updateProcess){if(!$script:updateProcess.HasExited){return};$script:updateProcess.Dispose();$script:updateProcess=$null}
  if(!$script:config.nodePath){return}
  $packagePath=$null
  if($Mode-eq 'manual' -and (Test-WidgetUpdateEditor)){
    [Windows.MessageBox]::Show($script:window,'请先保存并关闭编辑窗口，再选择本地更新包。','龙娘更新')|Out-Null;return
  }
  if($Mode-eq 'manual') {
    $dialog=New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title='选择龙娘更新包（同目录需有 SHA256SUMS.txt）'
    $dialog.Filter='龙娘更新包|dragon-niang-v*-windows.zip'
    $dialog.CheckFileExists=$true
    $script:updatePackageDialogOpen=$true
    try{if(!$dialog.ShowDialog($script:window)){return};$packagePath=$dialog.FileName}
    finally{$script:updatePackageDialogOpen=$false}
  }
  $info=New-Object Diagnostics.ProcessStartInfo
  $info.FileName=$script:config.nodePath
  $info.Arguments='"'+(Join-Path $script:appDir 'runtime\update.mjs')+'" "'+$script:configPath+'" '+$Mode
  if($packagePath){$info.Arguments+=' "'+$packagePath+'"'}
  $info.UseShellExecute=$false;$info.CreateNoWindow=$true
  $process=New-Object Diagnostics.Process;$process.StartInfo=$info
  try{if(!$process.Start()){throw 'Updater process did not start.'};$script:updateProcess=$process}
  catch{$process.Dispose();Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='failed';message=$_.Exception.Message}}
}
function Update-WidgetUpdateMenu {
  if(!$script:settingsMenuUi.UpdateVersion){return}
  $script:settingsMenuUi.UpdateVersion.Header='当前版本：'+$script:config.version
  $state=Read-WidgetUpdateJson (Join-Path $script:dataDir 'update-status.json')
  $label=switch($state.phase){
    'checking' {'正在校验本地更新包…'}
    'waiting' {'已校验，等待挂件空闲'}
    'installing' {'正在安装更新…'}
    'updated' {'已更新至 '+$state.version}
    'rolled-back' {'更新失败，已恢复上一版'}
    'failed' {'更新失败：'+$state.message}
    'source' {'请在已安装的龙娘中更新'}
    'cancelled' {'本地更新已取消'}
    default {'本地更新包需附 SHA256SUMS.txt'}
  }
  $script:settingsMenuUi.UpdateStatus.Header.Text=$label
  $script:settingsMenuUi.UpdateStatus.ToolTip=$label
}
function Tick-WidgetUpdater([long]$Now) {
  if($Now-$script:updateLastTick-lt 1000){return};$script:updateLastTick=$Now
  Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-idle.json') @{at=$Now;pid=$PID;editor=(Test-WidgetUpdateEditor);menu=[bool]$script:context.IsOpen;drag=[bool]$script:drag}
  if($script:updateProcess -and $script:updateProcess.HasExited){
    if($script:updateProcess.ExitCode-ne 0){Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='failed';message='更新进程异常退出，请检查安装配置后再重试。'}}
    $script:updateProcess.Dispose();$script:updateProcess=$null
  }
  # Reclaim cached files from an interrupted transaction after startup.
  if(!$script:updateCleanupChecked -and $Now-ge $script:updateStartedAt+30000 -and !$script:updateProcess -and !$script:updatePackageDialogOpen){
    $script:updateCleanupChecked=$true;Start-WidgetUpdate 'cleanup'
  }
  if($script:context.IsOpen){Update-WidgetUpdateMenu}
}
