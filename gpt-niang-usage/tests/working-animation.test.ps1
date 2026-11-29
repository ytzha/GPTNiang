$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$app=Split-Path $PSScriptRoot -Parent
$testDir=Join-Path ([IO.Path]::GetTempPath()) ('gpt-working-animation-'+[Guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $testDir
function Assert($condition,[string]$message){if(!$condition){throw $message}}
function Pump([int]$ms){$f=[Windows.Threading.DispatcherFrame]::new();$t=[Windows.Threading.DispatcherTimer]::new();$t.Interval=[TimeSpan]::FromMilliseconds($ms);$t.Tag=$f;$t.Add_Tick({param($sender,$e)$sender.Stop();$sender.Tag.Continue=$false});$t.Start();[Windows.Threading.Dispatcher]::PushFrame($f)}
$script:workDraws=[Collections.Generic.Queue[int]]::new()
function Get-Random([int]$Maximum){
 if(!$script:workDraws.Count){return 0}
 $draw=$script:workDraws.Dequeue()
 Assert ($draw-ge 0 -and $draw-lt $Maximum) 'Unexpected random draw bounds'
 return $draw
}
try{
 . (Join-Path $app 'runtime\character-animation.ps1')
 $script:appDir=$app;$script:dataDir=$testDir;$script:characterMode='pixel';$script:runtimeClosed=$false
 $script:window=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $app 'widget.xaml'),[Text.Encoding]::UTF8))
 $script:window.Left=-10000;$script:window.Top=-10000;$script:window.ShowInTaskbar=$false;$script:window.ShowActivated=$false
 $script:ui=@{Girl=$script:window.FindName('Girl')};$script:bitmap=[Windows.Media.Imaging.BitmapImage]::new([Uri](Join-Path $app 'assets\pixel-dragon\idle-01.png'))
 Initialize-WidgetCharacter;$script:window.Show();$state=$script:characterAnimation
 Assert ((($state.Clips.Keys | Sort-Object) -join ',')-eq 'click,drag,idle,sleep,working,working-seated-center,working-seated-left,working-seated-right') 'Production actions differ from the registered set'
 Assert ($state.Clips.working.Frames.Count-eq 12 -and $state.Clips.drag.Frames.Count-eq 12) 'New action frames did not load'
 Set-WidgetCharacterFrameAt 4;Set-WidgetCharacterWorking $true
 Assert ($state.CurrentAction-eq 'working' -and $state.WorkingClipId-eq 'working' -and $state.Timer.IsEnabled) 'Standing work did not start'
 foreach($i in 1..3){Advance-WidgetCharacterAnimation};$workIndex=$state.Index
 Set-WidgetCharacterWorking $true
 Assert ($state.Index-eq $workIndex) 'Repeated busy event restarted working'
 $hasPress=Set-WidgetCharacterInteraction 'press'
 Assert (!$hasPress -and !$state.Timer.IsEnabled -and $state.Pressed) 'Missing press action did not retain pause feedback'
 $null=Set-WidgetCharacterInteraction 'drag';foreach($i in 1..3){Advance-WidgetCharacterAnimation};$dragIndex=$state.Index
 $null=Set-WidgetCharacterInteraction 'drag';$null=Set-WidgetCharacterInteraction 'drag'
 Assert ($state.CurrentAction-eq 'drag' -and $state.Index-eq $dragIndex -and $state.Timer.IsEnabled) 'Mouse moves restarted or paused drag'
 Assert ((Get-WidgetCharacterFrameCount)-eq 12) 'Active frame count was not reported'
 Assert ([object]::ReferenceEquals($script:ui.Girl.Source,$state.Clips.drag.Frames[$dragIndex].Bitmap) -and [object]::ReferenceEquals($script:alphaPixels,$state.Clips.drag.Frames[$dragIndex].Pixels)) 'Displayed image and hit-test alpha diverged'
 $null=Set-WidgetCharacterInteraction 'idle'
 Assert ($state.CurrentAction-eq 'working' -and $state.Index-eq $workIndex) 'Drag release did not restore the saved working frame'
 $null=Set-WidgetCharacterInteraction 'drag';Set-WidgetCharacterWorking $false
 Assert ($state.CurrentAction-eq 'drag') 'Work end interrupted dragging'
 $null=Set-WidgetCharacterInteraction 'idle'
 Assert ($state.CurrentAction-eq 'idle' -and $state.Index-eq 4) 'Work end while dragging did not restore idle position'
 $script:window.Hide();Set-WidgetCharacterWorking $true
 Assert ($state.CurrentAction-eq 'working' -and !$state.Timer.IsEnabled) 'Hidden work continued playing'
 $script:window.Show();Pump 220
 Assert ($state.CurrentAction-eq 'working' -and $state.Timer.IsEnabled -and $state.Index-gt 0) 'Showing did not resume work playback'
 $null=Set-WidgetCharacterMode 'original';$original=$script:ui.Girl.Source;$null=Set-WidgetCharacterInteraction 'drag'
 Assert ([object]::ReferenceEquals($script:ui.Girl.Source,$original)) 'Original mode displayed a pixel action'
 $null=Set-WidgetCharacterMode 'pixel'
 Assert ($state.CurrentAction-eq 'working') 'Pixel mode did not recover current work status'
 Set-WidgetCharacterWorking $false
 Assert ($state.CurrentAction-eq 'idle' -and (Get-WidgetCharacterFrameCount)-eq 9) 'Working completion did not return to nine-frame idle'
 $frequency=[Diagnostics.Stopwatch]::Frequency
 Assert ($null-ne $state.IdleStartedAt) 'Visible idle did not start the doze countdown'
 $state.IdleStartedAt=[Diagnostics.Stopwatch]::GetTimestamp()-44*$frequency
 Set-WidgetCharacterFrameAt 8;Advance-WidgetCharacterAnimation
 Assert ($state.CurrentAction-eq 'idle' -and $state.Index-eq 0) 'Character dozed before the threshold'
 $state.IdleStartedAt=[Diagnostics.Stopwatch]::GetTimestamp()-46*$frequency
 Set-WidgetCharacterFrameAt 7;Advance-WidgetCharacterAnimation
 Assert ($state.CurrentAction-eq 'idle' -and $state.Index-eq 8) 'Doze interrupted the current idle cycle'
 Advance-WidgetCharacterAnimation
 Assert ($state.CurrentAction-eq 'sleep' -and $state.Index-eq 0 -and $state.Timer.IsEnabled) 'Inactivity did not start the doze intro'
 Set-WidgetCharacterFrameAt ($state.Clips.sleep.Frames.Count-1);Advance-WidgetCharacterAnimation
 Assert ($state.Index-eq 2) 'Doze loop replayed the intro'
 Set-WidgetCharacterWorking $true
 Assert ($state.CurrentAction-eq 'working' -and $null-eq $state.IdleStartedAt) 'Work did not wake the character immediately'
 Set-WidgetCharacterFrameAt 3
 $null=Set-WidgetCharacterInteraction 'press'
 Assert (Set-WidgetCharacterInteraction 'idle' -Click $true) 'A click did not start the reaction'
 Assert ($state.CurrentAction-eq 'click' -and $state.Timer.IsEnabled) 'Click reaction did not play'
 Pump 200
 Assert ($state.CurrentAction-eq 'click' -and $state.Index-gt 0) 'Click frames did not advance on the real dispatcher'
 Set-WidgetCharacterFrameAt ($state.Clips.click.Frames.Count-1);Advance-WidgetCharacterAnimation
 Assert ($state.CurrentAction-eq 'working' -and $state.Index-eq 3) 'Click reaction did not restore the working frame'
 Set-WidgetCharacterWorking $false
 $null=Request-WidgetCharacterAction 'sleep'
 $null=Set-WidgetCharacterInteraction 'press'
 Assert ($state.CurrentAction-eq 'idle' -and $null-eq $state.IdleStartedAt) 'A press did not wake the character'
 $null=Set-WidgetCharacterInteraction 'drag'
 $null=Set-WidgetCharacterInteraction 'idle'
 Assert ($state.CurrentAction-eq 'idle' -and $null-ne $state.IdleStartedAt) 'Drag release played a click or failed to restart the countdown'
 $null=Request-WidgetCharacterAction 'sleep';$script:window.Hide()
 Assert ($state.CurrentAction-eq 'idle' -and !$state.Timer.IsEnabled -and $null-eq $state.IdleStartedAt) 'Hidden widget retained its doze state'
 $script:window.Show()
 Assert ($state.Timer.IsEnabled -and $null-ne $state.IdleStartedAt) 'Idle did not restart after showing the widget'

 foreach($draw in @(1,0,240,0,105,1,0)){$script:workDraws.Enqueue($draw)}
 Set-WidgetCharacterWorking $true
 Assert ($state.CurrentAction-eq 'working' -and $state.WorkingClipId-eq 'working-seated-left' -and (Get-WidgetCharacterFrameCount)-eq 6) 'Work did not choose a seated pose with the left tap'
 Assert ($state.Timer.Interval.TotalMilliseconds-eq 650) 'Seated first frame did not include its random hold'
 $left=$state.Clips['working-seated-left']
 foreach($frame in 1..5){
   Advance-WidgetCharacterAnimation
   Assert ($state.Index-eq $frame -and $state.Timer.Interval.TotalMilliseconds-eq $left.Frames[$frame].Duration) 'Random hold affected a non-first frame'
   Assert ([object]::ReferenceEquals($script:ui.Girl.Source,$left.Frames[$frame].Bitmap) -and [object]::ReferenceEquals($script:alphaPixels,$left.Frames[$frame].Pixels)) 'Seated image and hit-test alpha diverged'
 }
 Set-WidgetCharacterWorking $true
 Assert ($state.Index-eq 5 -and $state.WorkingClipId-eq 'working-seated-left' -and $script:workDraws.Count-eq 4) 'Repeated busy event resampled the pose or angle'
 Advance-WidgetCharacterAnimation
 Assert ($state.Index-eq 0 -and $state.WorkingClipId-eq 'working-seated-center' -and $state.Timer.Interval.TotalMilliseconds-eq 515) 'Next seated loop did not choose a different angle and hold'
 Set-WidgetCharacterFrameAt 2
 $null=Set-WidgetCharacterInteraction 'drag'
 $null=Set-WidgetCharacterInteraction 'idle'
 Assert ($state.CurrentAction-eq 'working' -and $state.WorkingClipId-eq 'working-seated-center' -and $state.Index-eq 2) 'Drag changed the seated pose, angle or saved frame'
 $null=Set-WidgetCharacterInteraction 'idle' -Click $true
 Set-WidgetCharacterFrameAt ($state.Clips.click.Frames.Count-1);Advance-WidgetCharacterAnimation
 Assert ($state.CurrentAction-eq 'working' -and $state.WorkingClipId-eq 'working-seated-center' -and $state.Index-eq 2) 'Click changed the seated pose, angle or saved frame'
 $script:window.Hide();$script:window.Show()
 Assert ($state.WorkingClipId-eq 'working-seated-center' -and $state.Index-eq 2 -and $state.Timer.IsEnabled) 'Visibility change resampled the seated pose or angle'
 $null=Set-WidgetCharacterMode 'original';$null=Set-WidgetCharacterMode 'pixel'
 Assert ($state.WorkingClipId-eq 'working-seated-center' -and $state.Index-eq 0 -and $state.Timer.Interval.TotalMilliseconds-eq 515) 'Returning to pixel mode resampled a seated pose'
 Set-WidgetCharacterFrameAt 5;Advance-WidgetCharacterAnimation
 Assert ($state.Index-eq 0 -and $state.WorkingClipId-eq 'working-seated-right' -and $state.Timer.Interval.TotalMilliseconds-eq 410) 'Third seated angle or zero random hold unavailable'
 Assert ($script:workDraws.Count-eq 0) 'Unexpected random draw count'
 Set-WidgetCharacterWorking $false
 Assert ($state.CurrentAction-eq 'idle' -and !$state.WorkingClipId -and $state.WorkingHoldMs-eq 0) 'Work end did not clear the prior pose and angle'
 $script:workDraws.Enqueue(0)
 Set-WidgetCharacterWorking $true
 Assert ($state.WorkingClipId-eq 'working' -and (Get-WidgetCharacterFrameCount)-eq 12 -and $script:workDraws.Count-eq 0) 'New work did not make a fresh pose draw'
 Set-WidgetCharacterWorking $false
 $fullClips=$state.Clips;$state.Clips=$fullClips.Clone()
 foreach($id in @(Get-WidgetSeatedWorkClips $state)){$state.Clips.Remove($id)}
 $script:workDraws.Enqueue(1)
 Set-WidgetCharacterWorking $true
 Assert ($state.WorkingClipId-eq 'working' -and $script:workDraws.Count-eq 1) 'Standing fallback required optional seated assets'
 Set-WidgetCharacterWorking $false
 $script:workDraws.Clear();$state.Clips=$fullClips

 $null=Set-WidgetCharacterMode 'original'
 Assert (!(Set-WidgetCharacterInteraction 'idle' -Click $true)) 'Original mode started the pixel click reaction'
 Assert ([object]::ReferenceEquals($script:ui.Girl.Source,$state.Original.Bitmap)) 'Original bitmap was replaced by a reaction frame'
 Write-Output 'PASS: click playback, idle threshold, doze intro and loop, wake on work and press, drag release, visibility and fallback mode'
 Write-Output 'PASS: working/drag actual assets, loop continuity, press fallback, priority, resume, hidden pause, original mode and alpha synchronization'
 Write-Output 'PASS: standing and seated pose draws, three seated angles, no adjacent repeat, random first-frame holds, transient resume and standing fallback'
}finally{
 if($script:window){Stop-WidgetCharacterAnimation;$script:window.Close()}
 $full=[IO.Path]::GetFullPath($testDir);$prefix=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
 if(!$full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full)-notlike 'gpt-working-animation-*'){throw 'Unsafe test cleanup'}
 Remove-Item -LiteralPath $full -Recurse -Force
}
