function Initialize-WidgetAgySideScreen {
  $image=$script:window.FindName('AgySideScreen')
  if(!$image){return}
  $girl=$script:ui.Girl
  $sourceProperty=[ComponentModel.DependencyPropertyDescriptor]::FromProperty([Windows.Controls.Image]::SourceProperty,[Windows.Controls.Image])
  $sourceChanged=[EventHandler]{Sync-WidgetAgySideScreen}
  $visibilityChanged=[Windows.DependencyPropertyChangedEventHandler]{Sync-WidgetAgySideScreen}
  $script:agySideScreen=@{
    Image=$image
    Girl=$girl
    SourceProperty=$sourceProperty
    SourceChanged=$sourceChanged
    VisibilityChanged=$visibilityChanged
    Assets=@{}
    Marker=$null
    ObservedKey=$null
    ConsumedKey=$null
    RenderedKey=$null
    Pose=$null
  }
  $sourceProperty.AddValueChanged($girl,$sourceChanged)
  $script:window.add_IsVisibleChanged($visibilityChanged)
}

function Get-WidgetAgyWorkModel([string]$Model) {
  if($Model-match '^(?:google[/ :])?gemini(?:[- ._]|$)'){return 'gemini'}
  if($Model-match '^(?:anthropic[/ :])?claude(?:[- ._]|$)'){return 'claude'}
}

function Get-WidgetAgyWorkMarkers([long]$Now) {
  $directory=Join-Path $script:dataDir 'agy-work'
  $deadline=[DateTimeOffset]::FromUnixTimeMilliseconds($Now-6500).UtcDateTime
  $files=@(Get-ChildItem -LiteralPath $directory -Filter '*.json' -File -ErrorAction SilentlyContinue |
    Where-Object {$_.Length-gt 0 -and $_.Length-le 4096 -and $_.LastWriteTimeUtc-ge $deadline -and !($_.Attributes-band [IO.FileAttributes]::ReparsePoint)} |
    Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 32)
  foreach($file in $files){
    try {
      $record=[IO.File]::ReadAllText($file.FullName,[Text.Encoding]::UTF8)|ConvertFrom-Json -ErrorAction Stop
      if($record.schema-ne 1 -or $record.state-notin @('running','completed') -or $record.model-isnot [string] -or $record.model.Length-gt 100){continue}
      if(($record.startedAt-isnot [int] -and $record.startedAt-isnot [long]) -or ($record.updatedAt-isnot [int] -and $record.updatedAt-isnot [long])){continue}
      $started=[long]$record.startedAt
      $updated=[long]$record.updatedAt
      $limit=if($record.state-eq 'running'){6000}else{2000}
      if($started-le 0 -or $updated-lt $started -or $updated-gt $Now+500 -or $Now-$updated-gt $limit){continue}
      $family=Get-WidgetAgyWorkModel $record.model
      if(!$family){continue}
      [pscustomobject]@{
        Key=$file.BaseName+':'+$started
        Family=$family
        Model=$record.model
        Mode=if($record.mode-eq 'swarm'){'swarm'}else{'single'}
        State=$record.state
        StartedAt=$started
        UpdatedAt=$updated
      }
    } catch {
      # An atomic replacement can race the scan. Read it on the next tick.
    }
  }
}

function Hide-WidgetAgySideScreen {
  $screen=$script:agySideScreen
  if(!$screen){return}
  $screen.Image.Visibility=[Windows.Visibility]::Collapsed
  if($screen.RenderedKey){$screen.Image.BeginAnimation([Windows.UIElement]::OpacityProperty,$null)}
  $screen.Image.Opacity=1
  $screen.RenderedKey=$null
  $screen.Pose=$null
}

function Get-WidgetAgySideScreenAsset([string]$Family,[string]$Pose) {
  $assets=$script:agySideScreen.Assets
  $key="$Family-$Pose"
  if(!$assets.ContainsKey($key)){
    $assets[$key]=$null
    try{
      $path=Join-Path $script:appDir ('assets\pixel-dragon\agy-side-screen\'+$key+'.png')
      $frame=[Windows.Media.Imaging.BitmapImage]::new()
      $frame.BeginInit()
      $frame.CacheOption=[Windows.Media.Imaging.BitmapCacheOption]::OnLoad
      $frame.UriSource=[Uri]::new($path,[UriKind]::Absolute)
      $frame.EndInit()
      if($frame.PixelWidth-eq 192 -and $frame.PixelHeight-eq 192){
        $frame.Freeze()
        $assets[$key]=$frame
      }
    }catch{}
  }
  return $assets[$key]
}

function Sync-WidgetAgySideScreen {
  $screen=$script:agySideScreen
  if(!$screen){return}
  $animation=$script:characterAnimation
  if(!$script:agyIntegrationEnabled -or !$script:window.IsVisible -or $script:characterMode-ne 'pixel' -or !$animation.Working -or $animation.CurrentAction-ne 'working'){
    if($screen.Marker -and $screen.Marker.State-eq 'completed'){$screen.Marker=$null}
    $screen.ObservedKey=$null
    Hide-WidgetAgySideScreen
    return
  }
  $marker=$screen.Marker
  if(!$marker){Hide-WidgetAgySideScreen;return}
  $pose=if($animation.WorkingClipId-like 'working-seated-*'){'seated'}else{'standing'}
  $renderedKey=$marker.Key+':'+$marker.State+':'+$marker.Family+':'+$pose
  if($screen.RenderedKey-eq $renderedKey){return}
  $frame=Get-WidgetAgySideScreenAsset $marker.Family $pose
  if(!$frame){Hide-WidgetAgySideScreen;return}
  $image=$screen.Image
  $image.Source=$frame
  $image.BeginAnimation([Windows.UIElement]::OpacityProperty,$null)
  $image.Opacity=1
  $image.Visibility=[Windows.Visibility]::Visible
  $screen.Pose=$pose
  $screen.RenderedKey=$renderedKey
  if($marker.State-eq 'running'){$screen.ObservedKey=$marker.Key}
  if(![Windows.SystemParameters]::ClientAreaAnimation){return}
  if($marker.State-eq 'running'){
    $pulse=[Windows.Media.Animation.DoubleAnimation]::new(1.0,0.76,[Windows.Duration]::new([TimeSpan]::FromMilliseconds(1100)))
    $pulse.AutoReverse=$true
    $pulse.RepeatBehavior=[Windows.Media.Animation.RepeatBehavior]::Forever
    $pulse.EasingFunction=[Windows.Media.Animation.SineEase]::new()
    $image.BeginAnimation([Windows.UIElement]::OpacityProperty,$pulse)
    return
  }
  $fade=[Windows.Media.Animation.DoubleAnimation]::new(1.0,0.0,[Windows.Duration]::new([TimeSpan]::FromMilliseconds(420)))
  $fade.BeginTime=[TimeSpan]::FromMilliseconds(120)
  $fade.Add_Completed({
    $screen=$script:agySideScreen
    if($screen -and $screen.Marker -and $screen.Marker.State-eq 'completed'){
      $screen.Marker=$null
      Hide-WidgetAgySideScreen
    }
  })
  $image.BeginAnimation([Windows.UIElement]::OpacityProperty,$fade)
}

function Update-WidgetAgySideScreen([long]$Now=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) {
  $screen=$script:agySideScreen
  if(!$screen){return}
  if(!$script:agyIntegrationEnabled){
    $screen.Marker=$null
    Sync-WidgetAgySideScreen
    return
  }
  $markers=@(Get-WidgetAgyWorkMarkers $Now)
  $running=$markers | Where-Object State -eq 'running' | Sort-Object -Property StartedAt,UpdatedAt -Descending | Select-Object -First 1
  if($running){
    $screen.Marker=$running
  }else{
    $completion=$markers | Where-Object {$_.State-eq 'completed' -and $_.Key-eq $screen.ObservedKey -and $_.Key-ne $screen.ConsumedKey} | Select-Object -First 1
    if($completion){
      $screen.ConsumedKey=$completion.Key
      $screen.Marker=$completion
    }elseif(!$screen.Marker -or $screen.Marker.State-ne 'completed' -or ![Windows.SystemParameters]::ClientAreaAnimation){
      $screen.Marker=$null
    }
  }
  Sync-WidgetAgySideScreen
}

function Get-WidgetAgySideScreenStatus {
  $screen=$script:agySideScreen
  $visible=[bool]($screen -and $screen.Image.Visibility-eq [Windows.Visibility]::Visible -and $screen.RenderedKey -and $screen.Marker)
  if(!$visible){return @{visible=$false;state='idle';model=$null;pose=$null;mode=$null;startedAt=$null}}
  return @{visible=$true;state=$screen.Marker.State;model=$screen.Marker.Family;modelId=$screen.Marker.Model;pose=$screen.Pose;mode=$screen.Marker.Mode;startedAt=$screen.Marker.StartedAt}
}

function Stop-WidgetAgySideScreen {
  $screen=$script:agySideScreen
  if(!$screen){return}
  $screen.SourceProperty.RemoveValueChanged($screen.Girl,$screen.SourceChanged)
  $script:window.remove_IsVisibleChanged($screen.VisibilityChanged)
  Hide-WidgetAgySideScreen
  $script:agySideScreen=$null
}
