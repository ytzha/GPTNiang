param([string]$TestRoot=$PSScriptRoot)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$appDir=Split-Path $TestRoot -Parent
. ([ScriptBlock]::Create([IO.File]::ReadAllText((Join-Path $appDir 'runtime\ui-settings.ps1'),[Text.Encoding]::UTF8)))
. (Join-Path $appDir 'runtime\completion-notifications.ps1')
Initialize-CompletionNotificationState $null
function Assert-Equal($actual,$expected,[string]$message){if($actual-ne $expected){throw "$message : expected '$expected', got '$actual'"}}
function Save-Settings {}
function Set-WidgetAgyIntegrationEnabled([bool]$Enabled){$script:agyIntegrationEnabled=$Enabled}
function Set-WidgetFollowHost([bool]$Follow){$script:followHost=$Follow}
function Set-WidgetMenuBounds {}
function Position-WidgetMenuToHost {}
function Set-Appearance {}
function Restart-SceneTtl {}
$widgetSource=[IO.File]::ReadAllText((Join-Path $appDir 'widget.ps1'),[Text.Encoding]::UTF8)
$tokens=$null;$errors=$null
$widgetAst=[Management.Automation.Language.Parser]::ParseInput($widgetSource,[ref]$tokens,[ref]$errors)
foreach($name in @('Set-AnimatedValue','Set-BubbleState')){
  $definition=$widgetAst.Find({param($n)$n-is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name-eq $name},$true)
  . ([ScriptBlock]::Create($definition.Extent.Text))
}
$poseWindow=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $appDir 'widget.xaml'),[Text.Encoding]::UTF8))
$script:ui=@{}
foreach($name in @('Bubble','Tail','TailNear','SceneText')){$script:ui[$name]=$poseWindow.FindName($name)}
function Set-WidgetAudioVolume {$script:clickAudioVolume=$script:soundVolume}
function Stop-WidgetAudio {$script:clickAudioStopCount++}
function Set-CompletionNotificationEnabled([bool]$Enabled){$script:completionNotificationsEnabled=$Enabled}
function Set-CompletionVoiceEnabled([bool]$Enabled){$script:completionVoiceEnabled=$Enabled}
function Set-QuoteVoiceEnabled([bool]$Enabled){$script:quoteVoiceEnabled=$Enabled}
. (Join-Path $appDir 'runtime\supervisor-task.ps1')
. (Join-Path $appDir 'runtime\update-common.ps1')
. ([ScriptBlock]::Create([IO.File]::ReadAllText((Join-Path $appDir 'runtime\update-ui.ps1'),[Text.Encoding]::UTF8)))
$script:dataDir=Join-Path ([IO.Path]::GetTempPath()) ('gpt-niang-menu-'+[Guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $script:dataDir
$script:config=@{version='1.3.2'}
Initialize-WidgetUpdater
$script:window=New-Object Windows.Window
$script:collapsed=$true;$script:bubbleMode='quota';$script:followHost=$true;$script:desktopTopmost=$true
$script:scale=1.0;$script:bubbleScale=1.0;$script:soundOn=$true;$script:soundVolume=0.9;$script:bubbleTapAdvance=$false;$script:hideMenu=$false
try{
  Initialize-WidgetSettingsMenu
  $audioLabels=@($script:settingsMenuUi.Audio.Items|ForEach-Object{
    $header=$_.Header
    if($header-is [string]){$header}
    elseif($header-is [Windows.Controls.StackPanel] -and $header.Children[0]-is [Windows.Controls.TextBlock]){$header.Children[0].Text}
  })
  Assert-Equal ($audioLabels-join '|') '语录拟声|任务完成拟声|点击音效|点角色也切换内容' 'Audio menu keeps built-in sound controls and voice switches'
  $script:clickAudioStopCount=0
  $sound=$script:settingsMenuUi.Sound
  $sound.IsChecked=$false
  $sound.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  Assert-Equal $script:clickAudioStopCount 1 'Muting stops the current click sound'
  Assert-Equal $script:settingsMenuUi.Volume.IsEnabled $false 'Mute disables the click volume slider'
  $sound.IsChecked=$true
  $sound.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  $script:settingsMenuUi.Volume.Value=0.4
  Assert-Equal $script:clickAudioVolume 0.4 'Volume slider still updates the built-in sound player'
  $script:updatePackageDialogOpen=$true
  Assert-Equal (Test-WidgetUpdateEditor) $true 'Update package picker defers reminder and update activity'
  $script:updatePackageDialogOpen=$false
  Assert-Equal (Test-WidgetUpdateEditor) $false 'Closing the package picker returns to updater idle'
  $expected=@('查看额度','控制面板','刷新额度','反重力联动','换一句台词','外观设置','声音与点击','编辑我的语录','回答结束提醒','显示与位置','更新','退出 GPT 娘')
  $actual=@($script:context.Items|Where-Object{$_.Header-is [string]}|ForEach-Object{$_.Header})
  Assert-Equal ($actual-join '|') ($expected-join '|') 'Menu entries and removed title block'
  $appearanceLabels=@($script:settingsMenuUi.Appearance.Items | Where-Object {$_.Header -is [string]} | ForEach-Object {$_.Header})
  Assert-Equal ($appearanceLabels -contains '显示模式') $false 'Appearance settings have no portrait mode picker'
  function Open-WidgetDashboard {$script:dashboardOpened=$true}
  $dashboard=@($script:context.Items|Where-Object{$_.Header-eq '控制面板'})[0]
  $dashboard.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  Assert-Equal $script:dashboardOpened $true 'Menu opens the control panel'
  $agySwitch=$script:settingsMenuUi.AgyIntegration
  Assert-Equal $agySwitch.ToolTip '允许 Codex 派发新任务给反重力，并显示反重力额度和协作副屏' 'Antigravity toggle describes dispatch and display'
  Assert-Equal $agySwitch.IsChecked $true 'Antigravity starts enabled for prior settings'
  Assert-Equal $agySwitch.StaysOpenOnClick $true 'Antigravity toggle retains the menu'
  foreach($enabled in @($false,$true)){
    $agySwitch.IsChecked=$enabled
    $agySwitch.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
    Assert-Equal $script:agyIntegrationEnabled $enabled 'Antigravity menu invokes the selected setting'
    Update-WidgetSettingsMenu
    Assert-Equal $agySwitch.IsChecked $enabled 'Menu reflects the antigravity setting'
  }
  Assert-Equal $script:settingsMenuUi.Completion.IsChecked $false 'Reply reminders default off'
  Assert-Equal $script:settingsMenuUi.Completion.StaysOpenOnClick $true 'Reply reminder toggle retains menu interaction'
  Assert-Equal $script:settingsMenuUi.UpdateVersion.Header '当前版本：1.3.2' 'Update menu shows actual version'
  $updateLabels=@($script:settingsMenuUi.Updates.Items | Where-Object {$_.Header -is [string]} | ForEach-Object {$_.Header})
  Assert-Equal ($updateLabels-join '|') '当前版本：1.3.2|从本地 ZIP 更新…' 'Update menu offers the installed version and local ZIP action'
  Assert-Equal $script:settingsMenuUi.Topmost.Visibility Collapsed 'Window mode hides topmost'
  Assert-Equal $script:settingsMenuUi.TopmostDivider.Visibility Collapsed 'Window mode hides its divider'
  foreach($name in @('Follow','Desktop','Topmost','Hide','Sound','Tap')){
    Assert-Equal $script:settingsMenuUi[$name].StaysOpenOnClick $true 'All settings retain menu interaction'
    Assert-Equal $script:settingsMenuUi[$name].Style $script:settingsMenuResources['SettingsItem'] 'Rows share the same style'
  }
  $script:settingsMenuUi.Desktop.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  Assert-Equal $script:followHost $false 'Desktop row selects desktop mode'
  Assert-Equal $script:settingsMenuUi.Follow.IsChecked $false 'Modes are mutually exclusive'
  Assert-Equal $script:settingsMenuUi.Desktop.IsChecked $true 'Selected desktop indicator'
  Assert-Equal $script:settingsMenuUi.Topmost.Visibility Visible 'Desktop mode exposes topmost'
  Assert-Equal $script:settingsMenuUi.Topmost.IsChecked $true 'Remembered desktop preference'
  $script:settingsMenuUi.Follow.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  Assert-Equal $script:followHost $true 'Window row selects window mode'
  Assert-Equal $script:settingsMenuUi.Desktop.IsChecked $false 'Desktop indicator clears'
  Assert-Equal $script:settingsMenuUi.Topmost.Visibility Collapsed 'Topmost disappears immediately'
  Assert-Equal $script:desktopTopmost $true 'Switching modes retains desktop preference'
  $script:settingsMenuUi.SizeButtons[2].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
  Assert-Equal $script:scale 1.4 'Preset updates actual size'
  Assert-Equal $script:sizeSlider.Value 1.4 'Preset and slider stay synchronized'
  $script:bubbleSizeSlider.Value=1.2
  Assert-Equal $script:bubbleScale 1.2 'Bubble slider changes bubble size'
  Assert-Equal $script:scale 1.4 'Bubble slider preserves character size'
  $script:sizeSlider.Value=0.6
  Assert-Equal $script:scale 0.6 'Character slider changes character size'
  Assert-Equal $script:bubbleScale 1.2 'Character slider preserves bubble size'
  Update-WidgetSettingsMenu
  Assert-Equal $script:settingsMenuUi.SizeText.Text '60%' 'Character label follows character size'
  Assert-Equal $script:settingsMenuUi.BubbleSizeText.Text '120%' 'Bubble label follows bubble size'
  $script:settingsMenuUi.Appearance.ApplyTemplate()|Out-Null
  $appearancePopup=$script:settingsMenuUi.Appearance.Template.FindName('PART_Popup',$script:settingsMenuUi.Appearance)
  if(!$appearancePopup.Child){throw 'The actual appearance popup template must exist for preview testing'}
  foreach($slider in @($script:sizeSlider,$script:bubbleSizeSlider)){
    $started=[Windows.Controls.Primitives.DragStartedEventArgs]::new(0,0)
    $started.RoutedEvent=[Windows.Controls.Primitives.Thumb]::DragStartedEvent
    $script:collapsed=$true;Set-BubbleState
    $slider.RaiseEvent($started)
    $expectedBubble=if($slider-eq $script:bubbleSizeSlider){[Windows.Visibility]::Visible}else{[Windows.Visibility]::Hidden}
    foreach($name in @('Bubble','Tail','TailNear')){Assert-Equal $script:ui[$name].Visibility $expectedBubble 'Bubble-size drag temporarily shows the actual bubble and tails'}
    Assert-Equal $script:collapsed $true 'Preview must not change the persisted collapsed preference'
    Assert-Equal $script:context.Opacity 0.08 'Dragging fades the main settings menu'
    Assert-Equal $appearancePopup.Child.Opacity 0.08 'Dragging also fades the separate submenu popup'
    Assert-Equal $script:context.IsHitTestVisible $true 'Transparent settings retain mouse interaction'
    $completed=[Windows.Controls.Primitives.DragCompletedEventArgs]::new(0,0,$false)
    $completed.RoutedEvent=[Windows.Controls.Primitives.Thumb]::DragCompletedEvent
    $slider.RaiseEvent($completed)
    Assert-Equal $script:ui.Bubble.Visibility Hidden 'Release restores the originally closed bubble'
    Assert-Equal $script:context.Opacity 1 'Releasing restores the main menu'
    Assert-Equal $appearancePopup.Child.Opacity 1 'Releasing restores the submenu'
    $slider.RaiseEvent($started)
    $lost=[Windows.Input.MouseEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice,0)
    $lost.RoutedEvent=[Windows.UIElement]::LostMouseCaptureEvent
    $slider.RaiseEvent($lost)
    Assert-Equal $script:ui.Bubble.Visibility Hidden 'Lost capture restores the originally closed bubble'
    Assert-Equal $script:context.Opacity 1 'Lost capture also restores settings'
  }
  $pressed=[Windows.Input.MouseButtonEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice,0,[Windows.Input.MouseButton]::Left)
  $pressed.RoutedEvent=[Windows.UIElement]::PreviewMouseLeftButtonDownEvent
  $script:sizeSlider.RaiseEvent($pressed)
  Assert-Equal $script:context.Opacity 0.08 'Clicking the track previews size too'
  $released=[Windows.Input.MouseButtonEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice,0,[Windows.Input.MouseButton]::Left)
  $released.RoutedEvent=[Windows.UIElement]::PreviewMouseLeftButtonUpEvent
  $script:sizeSlider.RaiseEvent($released)
  Assert-Equal $script:context.Opacity 1 'Track release restores settings'
  $script:sizeSlider.RaiseEvent($pressed)
  $script:context.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.ContextMenu]::ClosedEvent))
  Assert-Equal $script:context.Opacity 1 'Closing the menu cannot leave it transparent'
  Assert-Equal $appearancePopup.Child.Opacity 1 'Closing restores the independent popup too'
  $script:collapsed=$false;Set-BubbleState
  $script:bubbleSizeSlider.RaiseEvent($started)
  $script:bubbleSizeSlider.RaiseEvent($completed)
  Assert-Equal $script:ui.Bubble.Visibility Visible 'An originally open bubble remains open after preview'
  Assert-Equal $script:collapsed $false 'Open preference stays open'
  $script:collapsed=$true;Set-BubbleState
  $script:bubbleSizeSlider.RaiseEvent($pressed)
  Assert-Equal $script:ui.Bubble.Visibility Visible 'Clicking the bubble track previews a closed bubble'
  $script:context.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.ContextMenu]::ClosedEvent))
  Assert-Equal $script:ui.Bubble.Visibility Hidden 'Closing the menu restores a temporary bubble'
  $script:bubbleSizeSlider.RaiseEvent($started)
  $handle=([Windows.Interop.WindowInteropHelper]::new($script:window)).EnsureHandle()
  $inputSource=[Windows.Interop.HwndSource]::FromHwnd($handle)
  $escape=[Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice,$inputSource,0,[Windows.Input.Key]::Escape)
  $escape.RoutedEvent=[Windows.UIElement]::PreviewKeyDownEvent
  $script:bubbleSizeSlider.RaiseEvent($escape)
  Assert-Equal $script:context.Opacity 1 'Escape restores size-preview opacity'
  Assert-Equal $script:ui.Bubble.Visibility Hidden 'Escape restores the originally collapsed bubble'
  $script:bubbleSizeSlider.RaiseEvent($started)
  $script:bubbleSizeSlider.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.FrameworkElement]::UnloadedEvent))
  Assert-Equal $script:context.Opacity 1 'Unloading the slider restores size-preview opacity'
  Assert-Equal $script:settingsSizePreview $false 'Unloading does not leave an active preview'
  $script:settingsMenuUi.Sound.IsChecked=$false
  $script:settingsMenuUi.Sound.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  Assert-Equal $script:settingsMenuUi.Volume.IsEnabled $false 'Muted sound disables volume control'
  $script:settingsMenuUi.QuoteVoice.IsChecked=$false
  $script:settingsMenuUi.QuoteVoice.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  Assert-Equal $script:quoteVoiceEnabled $false 'Quote voice can be muted independently'
  $script:settingsMenuUi.CompletionVoice.IsChecked=$true
  $script:settingsMenuUi.CompletionVoice.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
  Assert-Equal $script:completionVoiceEnabled $true 'Completion voice remains independent'
  Write-Output 'PASS: menu modes, conditional topmost, shared row styling, presets and sound controls'
}finally{
  $poseWindow.Close()
  $script:window.Close()
  Assert-WidgetUpdateChildPath $script:dataDir ([IO.Path]::GetTempPath())
  Remove-Item -LiteralPath $script:dataDir -Recurse -Force
}
