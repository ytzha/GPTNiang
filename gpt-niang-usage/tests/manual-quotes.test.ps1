param([string]$TestRoot=$PSScriptRoot,[string]$PreviewDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$appDir=Split-Path $TestRoot -Parent
. (Join-Path $appDir 'runtime\quotes.ps1')
foreach($module in @('quote-layout.ps1')){
  . ([ScriptBlock]::Create([IO.File]::ReadAllText((Join-Path (Join-Path $appDir 'runtime') $module),[Text.Encoding]::UTF8)))
}
Initialize-WidgetQuoteLayouts $appDir
$source=[IO.File]::ReadAllText((Join-Path $appDir 'widget.ps1'),[Text.Encoding]::UTF8)
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseInput($source,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
$ease=$ast.Find({param($node)$node-is [Management.Automation.Language.CommandAst] -and $node.GetCommandName()-eq 'Add-Type' -and $node.Extent.Text.Contains('class GptBezierEase')},$true)
. ([ScriptBlock]::Create($ease.Extent.Text))
foreach($name in @('Set-AnimatedValue','Animate-Value','Set-BubbleState','Get-WidgetLayoutScale','Set-WidgetIndependentLayout','Reset-Label','Format-ResetTime','Format-ResetDisplay','Get-QuotaWindowLabel','Get-QuotaRows','Set-ResetTimeMode','Restart-SceneTtl','Tick-Scene','Apply-Scene','Update-BubbleTooltip','Switch-Scene','Show-Quote','Show-Quota','Open-WidgetBubble','Hide-Quota','Write-WidgetJson','Save-Settings','Read-DisplayRequest','Request-Refresh','Next-Bubble','Click-Character')){
  $definition=$ast.Find({param($node)$node-is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name-eq $name},$true)
  if(!$definition){throw ('Missing real widget function: '+$name)}
  . ([ScriptBlock]::Create($definition.Extent.Text))
}
$script:checks=0
function Assert($condition,[string]$message){$script:checks++;if(!$condition){throw $message}}
function Drain-Wpf([int]$Milliseconds){
  $script:drainFrame=[Windows.Threading.DispatcherFrame]::new()
  $timer=[Windows.Threading.DispatcherTimer]::new();$timer.Interval=[TimeSpan]::FromMilliseconds($Milliseconds)
  $timer.Add_Tick({param($sender,$event)$sender.Stop();$script:drainFrame.Continue=$false})
  $timer.Start();[Windows.Threading.Dispatcher]::PushFrame($script:drainFrame)
}
$script:dataDir=Join-Path ([IO.Path]::GetTempPath()) ('gpt-niang-manual-quote-'+[Guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($script:dataDir)
$settingsFile=Join-Path $script:dataDir 'settings.json'
$refreshFile=Join-Path $script:dataDir 'refresh.flag'
$script:window=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $appDir 'widget.xaml'),[Text.Encoding]::UTF8))
$script:ui=@{}
foreach($name in @('Root','Bubble','Tail','TailNear','SceneText','QuotaText','QuoteText','BubbleShape','Girl','PressScale','FacingScale','TextFacingScale','Header','Refresh','MenuButton','Status','LiveDot','ShortRow','WeekRow','ShortLabel','WeekLabel','ShortUsed','ShortLeft','ShortReset','ShortBar','WeekUsed','WeekLeft','WeekReset','WeekBar')){$script:ui[$name]=$script:window.FindName($name)}
$script:ui.Girl.Source=[Windows.Media.Imaging.BitmapImage]::new([Uri](Join-Path $appDir 'assets\pixel-dragon\idle-01.png'))
$script:status=@{windows=@()};$script:collapsed=$true;$script:bubbleMode='quota';$script:bubbleEpoch=0;$script:sceneRevision=0
$script:sceneStartedAt=0;$script:sceneDeadline=0;$script:sceneTimer=$null;$script:resetPhaseTimer=$null;$script:closeTimer=$null
$script:resetTimeMode='countdown';$script:drag=$null;$script:context=@{IsOpen=$false};$script:settingsSizePreview=$false
$script:quoteEditor=$null
$script:scale=0.6;$script:bubbleScale=1.0;$script:displayScale=1.0;$script:offsetRight=781.6;$script:offsetLeft=54.4;$script:offsetBottom=87.2
$script:anchor='free';$script:side='left';$script:soundOn=$false;$script:soundVolume=0.37
$script:bubbleTapAdvance=$true;$script:hideMenu=$true;$script:followHost=$true;$script:desktopTopmost=$true;$script:desktopLeft=1088;$script:desktopTop=813
try{
  $pool=@('龙娘从这里读取自定义台词。','工作时也会保留你的语录。')
  $savedQuotes=Save-WidgetQuotes $script:dataDir $pool
  Assert ($savedQuotes.source-eq 'custom' -and $savedQuotes.quotes.Count-eq 2) 'The saved personal quote pool is available to manual display'
  $script:window.Opacity=0;$script:window.Show()
  Assert (!$script:window.IsActive) 'Test overlay must not take focus'
  Show-Quote
  Assert (!$script:collapsed -and $script:bubbleMode-eq 'quote') 'Manual action directly opens one quote'
  Assert (!(Test-Path -LiteralPath $refreshFile)) 'Manual quote must not trigger a quota refresh'
  Assert ($script:ui.QuotaText.Visibility-eq [Windows.Visibility]::Collapsed -and $script:ui.QuoteText.Visibility-eq [Windows.Visibility]::Visible) 'Manual quote must use the quote scene immediately'
  Assert ($script:ui.Refresh.Visibility-eq [Windows.Visibility]::Collapsed) 'Quote scene must not expose quota refresh'
  Assert ($script:sceneTimer-eq $null -and $script:resetPhaseTimer-eq $null) 'Manual quote must not enter quota or switch-scene timers'
  Assert (($script:sceneDeadline-$script:sceneStartedAt)-eq 5000) 'Quote must retain five full seconds after its opening animation'
  Assert ($pool-contains $script:ui.QuoteText.Tag) 'Manual quote must use the saved personal pool'
  $firstQuote=$script:ui.QuoteText.Tag
  Drain-Wpf 650
  Assert ($script:ui.Bubble.Opacity-gt 0.99 -and $script:ui.SceneText.Opacity-gt 0.99) 'Existing native WPF animation must finish cleanly'
  Assert (!$script:window.IsActive) 'Manual quote must not activate the window'
  if($PreviewDirectory){
    $null=[IO.Directory]::CreateDirectory($PreviewDirectory)
    Set-WidgetIndependentLayout (Get-WidgetLayoutScale)
    $viewport=$script:window.Content;$viewport.Measure([Windows.Size]::new(350,350));$viewport.Arrange([Windows.Rect]::new(0,0,350,350));$viewport.UpdateLayout()
    $render=[Windows.Media.Imaging.RenderTargetBitmap]::new(350,350,96,96,[Windows.Media.PixelFormats]::Pbgra32);$render.Render($viewport)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new();$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($render))
    $stream=[IO.File]::Create((Join-Path $PreviewDirectory 'manual-quote.png'));try{$encoder.Save($stream)}finally{$stream.Dispose()}
  }
  Tick-Scene ($script:sceneDeadline-1)
  Assert (!$script:collapsed) 'Quote must remain open through its entire readable interval'
  Tick-Scene $script:sceneDeadline
  Assert ($script:collapsed -and $script:closeTimer.IsEnabled) 'Deadline must start the existing closing animation'
  Drain-Wpf 550
  Assert ($script:ui.Bubble.Visibility-eq [Windows.Visibility]::Hidden -and !$script:closeTimer.IsEnabled) 'Closing timer must fully hide the quote'
  Show-Quote
  Assert ($script:ui.QuoteText.Tag-ne $firstQuote) 'Consecutive manual quote requests must avoid an immediate repeat'
  Assert (!(Test-Path -LiteralPath $refreshFile)) 'Direct manual quote also avoids a quota query'
  Show-Quota
  Drain-Wpf 300
  Assert ($script:bubbleMode-eq 'quota' -and $script:ui.QuotaText.Visibility-eq [Windows.Visibility]::Visible) 'Manual quota must take over an open quote'
  Hide-Quota;Drain-Wpf 550
  $script:displayRequestToken=$null
  Write-WidgetJson (Join-Path $script:dataDir 'display-request.json') @{mode='quota';nonce=[Guid]::NewGuid().ToString('N');at=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()}
  Read-DisplayRequest
  Assert ($script:bubbleMode-eq 'quota' -and !$script:collapsed) 'Explicit quota request opens the quota scene'
  Assert (Test-Path -LiteralPath $refreshFile) 'Manual quota opening must retain its refresh request'
  $script:agyIntegrationEnabled=$false
  Click-Character;Drain-Wpf 350
  Assert ($script:bubbleMode-eq 'quote' -and $script:ui.QuoteText.Visibility-eq [Windows.Visibility]::Visible) 'Clicking the character advances from quota to the quote scene when only Codex is active'
  Assert ($pool-contains $script:ui.QuoteText.Tag) 'Switching from quota uses the same personal pool'
  Write-Output ('PASS: '+$script:checks+' manual quote checks, including native WPF open/close animation, saved personal quotes, refresh isolation and quota-to-quote navigation')
}finally{
  foreach($timer in @($script:sceneTimer,$script:resetPhaseTimer,$script:closeTimer)){if($timer){$timer.Stop()}}
  $script:window.Close()
  $resolved=[IO.Path]::GetFullPath($script:dataDir)
  $allowed=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
  if(!$resolved.StartsWith($allowed,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($resolved)-notlike 'gpt-niang-manual-quote-*'){throw 'Unsafe manual quote test cleanup path'}
  Remove-Item -LiteralPath $resolved -Recurse -Force
}
