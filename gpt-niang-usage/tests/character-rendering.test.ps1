param([string]$PreviewDirectory,[string]$TestRoot=$PSScriptRoot)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$appDir=Split-Path $TestRoot -Parent
. (Join-Path $appDir 'runtime\character-animation.ps1')
$xaml=[IO.File]::ReadAllText((Join-Path $appDir 'widget.xaml'),[Text.Encoding]::UTF8)
$frame=Read-WidgetPixelCharacterFrame (Join-Path $appDir 'assets\pixel-dragon\idle-01.png')

function Render-CharacterScene($Frame,[double]$Scale,[double]$DpiScale){
  $script:window=[Windows.Markup.XamlReader]::Parse($xaml)
  try{
    $script:ui=@{Girl=$script:window.FindName('Girl')}
    $script:characterAnimation=@{Timer=[Windows.Threading.DispatcherTimer]::new();Original=$Frame}
    Set-WidgetCharacterMode 'original'
    $girl=$script:ui.Girl
    if($girl.Width-ne 192 -or $girl.Height-ne 192 -or
        [Windows.Media.RenderOptions]::GetBitmapScalingMode($girl)-ne [Windows.Media.BitmapScalingMode]::NearestNeighbor){
      throw 'The bundled frame lost its pixel size or nearest-neighbor sampling'
    }
    foreach($name in @('Bubble','Tail','TailNear','MenuButton')){
      $script:window.FindName($name).Visibility=[Windows.Visibility]::Hidden
    }
    $dipSize=378*$Scale
    $pixelSize=[int][Math]::Ceiling($dipSize*$DpiScale)
    $viewport=$script:window.Content
    $viewport.Measure([Windows.Size]::new($dipSize,$dipSize))
    $viewport.Arrange([Windows.Rect]::new(0,0,$dipSize,$dipSize))
    $viewport.UpdateLayout()
    $render=[Windows.Media.Imaging.RenderTargetBitmap]::new($pixelSize,$pixelSize,96*$DpiScale,96*$DpiScale,[Windows.Media.PixelFormats]::Pbgra32)
    $render.Render($viewport);$render.Freeze()
    return $render
  }finally{$script:window.Close()}
}

function Get-AlphaBounds($Pixels,[int]$Width){
  $left=$Width;$top=[int]::MaxValue;$right=-1;$bottom=-1
  for($i=3;$i-lt $Pixels.Length;$i+=4){
    if($Pixels[$i]-lt 200){continue}
    $pixel=[int](($i-3)/4)
    $x=$pixel%$Width;$y=[int][Math]::Floor($pixel/$Width)
    $left=[Math]::Min($left,$x);$top=[Math]::Min($top,$y)
    $right=[Math]::Max($right,$x);$bottom=[Math]::Max($bottom,$y)
  }
  if($right-lt 0){throw 'Pixel dragon did not render'}
  return @{Width=$right-$left+1;Height=$bottom-$top+1}
}

$sourceBounds=Get-AlphaBounds $frame.Pixels $frame.Bitmap.PixelWidth
foreach($scale in @(0.6,0.8,1.4)){
  foreach($dpi in @(1,1.25,1.5,2)){
    $image=Render-CharacterScene $frame $scale $dpi
    $pixels=New-Object byte[] ($image.PixelWidth*$image.PixelHeight*4)
    $image.CopyPixels($pixels,$image.PixelWidth*4,0)
    $bounds=Get-AlphaBounds $pixels $image.PixelWidth
    $factor=$scale*$dpi
    if($pixels[3]-ne 0 -or [Math]::Abs($bounds.Width-$sourceBounds.Width*$factor)-gt 3 -or
        [Math]::Abs($bounds.Height-$sourceBounds.Height*$factor)-gt 3){
      throw ('Pixel dragon margin or scale changed at scale {0}, DPI {1}' -f $scale,$dpi)
    }
  }
}
Write-Output 'PASS: 12 WPF renders preserve the bundled pixel frame, scale and transparent margin'

if($PreviewDirectory){
  $null=New-Item -ItemType Directory -Path $PreviewDirectory -Force
  $preview=Render-CharacterScene $frame 0.6 1
  $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
  $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($preview))
  $stream=[IO.File]::Create((Join-Path $PreviewDirectory 'pixel-dragon-60.png'))
  try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
