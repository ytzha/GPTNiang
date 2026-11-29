param([string]$TestRoot=$PSScriptRoot)
$ErrorActionPreference='Stop'
$sourceApp=Split-Path $TestRoot -Parent
$fixtureRoot=Join-Path $TestRoot ('character-startup-fixture-'+[Guid]::NewGuid().ToString('N'))
$fixtureApp=Join-Path $fixtureRoot 'app';$fixtureData=Join-Path $fixtureRoot 'data'
try{
  $null=[IO.Directory]::CreateDirectory($fixtureApp);$null=[IO.Directory]::CreateDirectory($fixtureData)
  foreach($directory in @('assets','runtime')){Copy-Item -LiteralPath (Join-Path $sourceApp $directory) -Destination $fixtureApp -Recurse}
  foreach($file in @('widget.ps1','widget.xaml')){Copy-Item -LiteralPath (Join-Path $sourceApp $file) -Destination $fixtureApp}
  $config=@{dataDir=$fixtureData;appDir=$fixtureApp}|ConvertTo-Json
  [IO.File]::WriteAllText((Join-Path $fixtureApp 'installation.json'),$config,[Text.UTF8Encoding]::new($false))
  $wrapper=Join-Path $fixtureRoot 'check-startup.ps1'
  # The real start-widget.ps1 entry point reads UTF8 explicitly; use the same contract.
  [IO.File]::WriteAllText($wrapper,@'
param([string]$AppDir)
$ErrorActionPreference='Stop'
$source=[IO.File]::ReadAllText((Join-Path $AppDir 'widget.ps1'),[Text.Encoding]::UTF8)
& ([ScriptBlock]::Create($source)) -AppDir $AppDir -CheckOnly
'@,[Text.UTF8Encoding]::new($false))
  $powerShell=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $customId='custom-'+('c'*32)
  $customDirectory=Join-Path $fixtureData 'characters';$null=[IO.Directory]::CreateDirectory($customDirectory)
  [IO.File]::WriteAllText((Join-Path $customDirectory ($customId+'.png')),'corrupt PNG')
  $catalog=@{version=1;characters=@(@{id=$customId;name='Broken startup fixture';file=$customId+'.png'})}|ConvertTo-Json -Depth 5
  [IO.File]::WriteAllText((Join-Path $fixtureData 'characters.json'),$catalog,[Text.UTF8Encoding]::new($false))
  $settings=Join-Path $fixtureData 'settings.json'
  $cases=@(@{name='no settings';id=$null;follow=$true;volume=0.9})
  foreach($follow in @($true,$false)){
    $mode=if($follow){'follow host'}else{'desktop'}
    $volume=if($follow){0.35}else{0.9}
    $cases+=@(
      @{name=('saved original portrait / '+$mode);id='gpt-dragon';follow=$follow;volume=$volume},
      @{name=('missing ID / '+$mode);id='missing-id';follow=$follow;volume=$volume},
      @{name=('corrupt selected PNG / '+$mode);id=$customId;follow=$follow;volume=$volume}
    )
  }
  foreach($bubbleValue in @(1.0,2.5,0.2,'invalid')){
    $cases+=@{name=('independent bubble '+$bubbleValue);id='gpt-dragon';follow=$true;volume=0.37;bubble=$bubbleValue}
  }
  $cases+=@{name='obsolete quote and color settings';id='gpt-dragon';follow=$true;volume=0.37;legacy=$true}
  foreach($completionValue in @($true,$false,'false')){
    $cases+=@{name=('reply reminder '+$completionValue);id='gpt-dragon';follow=$true;volume=0.37;completion=$completionValue}
  }
  foreach($case in $cases){
    if($null-ne $case.id){[IO.File]::WriteAllText($settings,(@{characterId=$case.id;characterMode='original';scale=0.6;followHost=$case.follow;soundVolume=$case.volume;layoutVersion=2;right=781.6;left=54.4;bottom=87.2}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))}
    elseif([IO.File]::Exists($settings)){[IO.File]::Delete($settings)}
    if($case.ContainsKey('bubble')){
      $saved=Get-Content -LiteralPath $settings -Raw -Encoding UTF8|ConvertFrom-Json
      $saved|Add-Member -NotePropertyName bubbleScale -NotePropertyValue $case.bubble
      [IO.File]::WriteAllText($settings,($saved|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
    }
    if($case.legacy){
      $saved=Get-Content -LiteralPath $settings -Raw -Encoding UTF8|ConvertFrom-Json
      foreach($entry in @{autoQuoteEnabled=$true;autoQuoteIntervalSeconds=60;colorMode='rainbow';colorChance=20}.GetEnumerator()){
        $saved|Add-Member -NotePropertyName $entry.Key -NotePropertyValue $entry.Value
      }
      [IO.File]::WriteAllText($settings,($saved|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
    }
    if($case.ContainsKey('completion')){
      $saved=Get-Content -LiteralPath $settings -Raw -Encoding UTF8|ConvertFrom-Json
      $saved|Add-Member -NotePropertyName taskCompletionBubble -NotePropertyValue $case.completion
      [IO.File]::WriteAllText($settings,($saved|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
    }
    $settingsBefore=if([IO.File]::Exists($settings)){[IO.File]::ReadAllText($settings)}else{$null}
    $output=& $powerShell -NoProfile -STA -ExecutionPolicy Bypass -File $wrapper -AppDir $fixtureApp
    if($LASTEXITCODE-ne 0){throw ($case.name+' startup failed: '+($output|Out-String))}
    $result=($output|Out-String)|ConvertFrom-Json
    if(!$result.ok -or !$result.imageLoaded -or $result.characterId-ne 'gpt-dragon' -or $result.characterMode-ne 'pixel' -or $result.characterName-ne '像素龙娘'){throw ($case.name+' startup returned an unexpected character: '+($output|Out-String))}
    if($null-eq $result.soundVolume -or [Math]::Abs([double]$result.soundVolume-[double]$case.volume)-gt 0.000000000001){throw ($case.name+' startup did not restore fractional sound volume '+$case.volume+': '+($output|Out-String))}
    if($null-ne $case.id){
      foreach($coordinate in @(@{name='right';value=781.6},@{name='left';value=54.4},@{name='bottom';value=87.2})){
        if([Math]::Abs([double]$result.placement.($coordinate.name)-$coordinate.value)-gt 0.0000001){throw ($case.name+' rounded a saved placement coordinate: '+$coordinate.name)}
      }
    }
    $expectedSize=if($null-eq $case.id){1.0}else{0.6}
    $expectedBubble=if($case.ContainsKey('bubble') -and $case.bubble-is [double] -and $case.bubble-ge 0.6 -and $case.bubble-le 2.5){$case.bubble}else{$expectedSize}
    if($result.sizing.character-ne $expectedSize -or $result.sizing.bubble-ne $expectedBubble){throw 'Legacy combined size was not preserved by migration'}
    if($result.PSObject.Properties['autoQuotes']){throw 'Startup exposes obsolete automatic quote state'}
    $completionExpected=$case.ContainsKey('completion') -and $case.completion-is [bool] -and $case.completion
    if($result.completion.enabled-ne $completionExpected -or $result.completion.monitorPid-ne 0){throw 'CheckOnly did not restore strict reminder preference without starting a process'}
    if($result.dataDir-ne $fixtureData){throw 'Startup escaped the isolated fixture data directory'}
    $settingsAfter=if([IO.File]::Exists($settings)){[IO.File]::ReadAllText($settings)}else{$null}
    if($settingsAfter-cne $settingsBefore){throw 'CheckOnly unexpectedly persisted startup fallback'}
    Write-Output ('PASS: complete isolated CheckOnly startup - '+$case.name+' -> '+$result.characterId+', sound volume '+$result.soundVolume)
  }
  if([IO.File]::ReadAllText((Join-Path $customDirectory ($customId+'.png')))-cne 'corrupt PNG'){throw 'Startup modified a previously imported image'}
  $idleManifest=Join-Path $fixtureApp 'assets\pixel-dragon\idle.json'
  [IO.File]::WriteAllText($idleManifest,'corrupt idle manifest')
  $output=& $powerShell -NoProfile -STA -ExecutionPolicy Bypass -File $wrapper -AppDir $fixtureApp
  $result=($output|Out-String)|ConvertFrom-Json
  if($LASTEXITCODE-ne 0 -or !$result.ok -or !$result.imageLoaded -or $result.characterMode-ne 'original'){
    throw ('Unavailable animation should display a bundled pixel frame: '+($output|Out-String))
  }
  Write-Output 'PASS: required idle manifest failure displays the bundled pixel still'

}finally{
  $resolved=[IO.Path]::GetFullPath($fixtureRoot)
  $allowed=[IO.Path]::GetFullPath($TestRoot).TrimEnd([char[]]@('\','/'))+[IO.Path]::DirectorySeparatorChar
  if(!$resolved.StartsWith($allowed,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe startup fixture cleanup path'}
  if([IO.Directory]::Exists($resolved)){Remove-Item -LiteralPath $resolved -Recurse -Force}
}
