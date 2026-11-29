$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$app=Split-Path $PSScriptRoot -Parent
$testDir=Join-Path ([IO.Path]::GetTempPath()) ('gpt-agy-side-screen-'+[Guid]::NewGuid().ToString('N'))
$workDir=Join-Path $testDir 'agy-work'
$null=New-Item -ItemType Directory -Path $workDir

function Assert($condition,[string]$message){if(!$condition){throw $message}}
function Pump([int]$Ms){
  $frame=[Windows.Threading.DispatcherFrame]::new()
  $timer=[Windows.Threading.DispatcherTimer]::new()
  $timer.Interval=[TimeSpan]::FromMilliseconds($Ms)
  $timer.Tag=$frame
  $timer.Add_Tick({param($sender,$event)$sender.Stop();$sender.Tag.Continue=$false})
  $timer.Start()
  [Windows.Threading.Dispatcher]::PushFrame($frame)
}
function Write-Marker([string]$Name,[string]$Model,[string]$State,[long]$Started,[long]$Updated,[string]$Mode='single'){
  @{schema=1;model=$Model;state=$State;startedAt=$Started;updatedAt=$Updated;mode=$Mode}|
    ConvertTo-Json -Compress|Set-Content -LiteralPath (Join-Path $workDir ($Name+'.json')) -Encoding UTF8
}
function Show-State([string]$State,[string]$Model,[string]$Pose){
  $display=Get-WidgetAgySideScreenStatus
  Assert ($display.visible -and $display.state-eq $State -and $display.model-eq $Model -and $display.pose-eq $Pose) "Expected $State $Model $Pose, got $($display|ConvertTo-Json -Compress)"
}

try {
  . (Join-Path $app 'runtime\character-animation.ps1')
  . (Join-Path $app 'runtime\agy-side-screen.ps1')
  function Get-Random([int]$Maximum){return 0}
  $script:appDir=$app
  $script:dataDir=$testDir
  $script:characterMode='pixel'
  $script:agyIntegrationEnabled=$true
  $script:window=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $app 'widget.xaml'),[Text.Encoding]::UTF8))
  $script:window.Left=-10000
  $script:window.Top=-10000
  $script:ui=@{Girl=$script:window.FindName('Girl')}
  $script:bitmap=[Windows.Media.Imaging.BitmapImage]::new([Uri](Join-Path $app 'assets\pixel-dragon\idle-01.png'))
  Initialize-WidgetCharacter
  Initialize-WidgetAgySideScreen
  $script:window.Show()
  $girl=$script:ui.Girl
  $panel=$script:agySideScreen.Image
  Assert (!$panel.IsHitTestVisible -and !$panel.Focusable) 'Overlay took character hit testing or focus'
  $now=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  Write-Marker 'finished' 'Gemini 4 Hydrogen' 'completed' ($now-600) $now
  Write-Marker 'stale' 'claude-sonnet' 'running' ($now-17000) ($now-6001)
  Write-Marker 'future' 'claude-sonnet' 'running' $now ($now+2000)
  Write-Marker 'unsupported' 'gpt-oss' 'running' ($now-200) $now
  Set-Content -LiteralPath (Join-Path $workDir 'broken.json') -Value 'not json'
  Set-WidgetCharacterWorking $true
  Assert ($script:characterAnimation.WorkingClipId-eq 'working') 'Standing clip unavailable'
  Update-WidgetAgySideScreen $now
  Assert (!(Get-WidgetAgySideScreenStatus).visible) 'Unseen completion, stale/invalid work, or future state showed a panel'

  Write-Marker 'gemini' 'Gemini 4 Hydrogen (High)' 'running' ($now-300) $now
  Set-WidgetCharacterWorking $false
  Update-WidgetAgySideScreen $now
  Assert (!(Get-WidgetAgySideScreenStatus).visible) 'Agent work forced the original character into work mode'
  Set-WidgetCharacterWorking $true
  Update-WidgetAgySideScreen $now
  Show-State 'running' 'gemini' 'standing'
  Assert ([object]::ReferenceEquals($girl.Source,$script:bitmap)) 'Panel changed the approved base bitmap'
  Assert ($panel.Source.PixelWidth-eq 192 -and $panel.Source.PixelHeight-eq 192 -and ![object]::ReferenceEquals($panel.Source,$girl.Source)) 'Overlay PNG was not a separate source'
  $geminiStanding=$panel.Source
  $girl.Width=156
  $girl.Height=156
  [Windows.Controls.Canvas]::SetLeft($girl,194)
  [Windows.Controls.Canvas]::SetTop($girl,194)
  Pump 25
  Assert ($panel.Width-eq 156 -and $panel.Height-eq 156 -and [Windows.Controls.Canvas]::GetLeft($panel)-eq 194 -and [Windows.Controls.Canvas]::GetTop($panel)-eq 194) 'Overlay sizing or position is out of sync'

  $script:characterAnimation.WorkingClipId='working-seated-center'
  Set-WidgetCharacterFrameAt 0
  Show-State 'running' 'gemini' 'seated'
  Assert (![object]::ReferenceEquals($panel.Source,$geminiStanding)) 'Seated overlay retained standing pixel coordinates'
  $null=Set-WidgetCharacterInteraction 'drag'
  Assert (!(Get-WidgetAgySideScreenStatus).visible) 'Overlay remained in drag sprite'
  $null=Set-WidgetCharacterInteraction 'idle'
  Show-State 'running' 'gemini' 'seated'

  Write-Marker 'claude' 'claude-sonnet-4.6' 'running' ($now-50) $now 'swarm'
  Update-WidgetAgySideScreen $now
  Show-State 'running' 'claude' 'seated'
  Assert ((Get-WidgetAgySideScreenStatus).mode-eq 'swarm') 'Wrong tracked mode'
  $script:agyIntegrationEnabled=$false
  Update-WidgetAgySideScreen $now
  Assert (!(Get-WidgetAgySideScreenStatus).visible) 'Turning off left the overlay visible'
  $script:agyIntegrationEnabled=$true
  Update-WidgetAgySideScreen $now
  Show-State 'running' 'claude' 'seated'
  [IO.File]::Delete((Join-Path $workDir 'gemini.json'))
  Write-Marker 'claude' 'claude-sonnet-4.6' 'completed' ($now-50) $now 'swarm'
  Update-WidgetAgySideScreen $now
  Show-State 'completed' 'claude' 'seated'
  Pump 700
  Update-WidgetAgySideScreen $now
  Assert (!(Get-WidgetAgySideScreenStatus).visible) 'Completion flashes did not retire or replayed'

  Write-Marker 'cancelled' 'gemini-4-hydrogen' 'running' $now $now
  Update-WidgetAgySideScreen $now
  Show-State 'running' 'gemini' 'seated'
  [IO.File]::Delete((Join-Path $workDir 'cancelled.json'))
  Update-WidgetAgySideScreen $now
  Assert (!(Get-WidgetAgySideScreenStatus).visible) 'Cancel left an overlay or produced a completion'

  Write-Output 'PASS: WPF layer follows original bitmap bounds, independent visible source, temporal validation, current model and pose, drag, on/off, completion and cancel.'
}finally{
  if($script:window){Stop-WidgetAgySideScreen;Stop-WidgetCharacterAnimation;$script:window.Close()}
  $full=[IO.Path]::GetFullPath($testDir)
  $prefix=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
  if(!$full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full)-notlike 'gpt-agy-side-screen-*'){throw 'Unsafe test cleanup'}
  Remove-Item -LiteralPath $full -Recurse -Force
}
