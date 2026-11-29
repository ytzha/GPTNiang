# Preloaded, volume-scaled PCM; native playback stays on one audio worker.
if ($null -eq (Get-Variable -Name gptNiangAudio -Scope Script -ErrorAction SilentlyContinue)) {
    $script:gptNiangAudio = $null
}

function Get-WidgetAudioEnabled {
    $setting = Get-Variable -Name soundOn -Scope Script -ErrorAction SilentlyContinue
    if ($null -eq $setting) { return $true }
    return ($setting.Value -ne $false)
}

function Get-WidgetAudioVolume {
    $setting = Get-Variable -Name soundVolume -Scope Script -ErrorAction SilentlyContinue
    $value = 0.9
    if ($null -ne $setting) {
        try { $value = [double]$setting.Value } catch { $value = 0.9 }
    }
    if ([double]::IsNaN($value) -or [double]::IsInfinity($value)) { $value = 0.9 }
    return [Math]::Min(1.0, [Math]::Max(0.0, $value))
}

if(!('GptNiangPcm' -as [type])){
    Add-Type -TypeDefinition @'
using System;
public static class GptNiangPcm {
 public static byte[] Scale(byte[] source,int offset,int length,double volume){
  var output=(byte[])source.Clone();
  for(int i=offset;i<offset+length;i+=2){
   int value=(short)(source[i]|(source[i+1]<<8));
   int scaled=(int)Math.Round(value*volume,MidpointRounding.AwayFromZero);
   short sample=(short)Math.Max(-32768,Math.Min(32767,scaled));
   output[i]=(byte)(sample&255);output[i+1]=(byte)((sample>>8)&255);
  }
  return output;
 }
}
'@
}
if(!('GptClickAudioQueue' -as [type])){
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Threading;
public sealed class GptClickAudioQueue : IDisposable {
 [DllImport("winmm.dll", EntryPoint="PlaySoundW")]
 [return: MarshalAs(UnmanagedType.Bool)]
 private static extern bool PlaySound(IntPtr sound, IntPtr module, uint flags);
 // One pending command: a blocked driver must not accumulate stale clicks.
 private readonly BlockingCollection<byte[]> queue=new BlockingCollection<byte[]>(1);
 private readonly Thread worker;
 private readonly Func<IntPtr,uint,bool> play;
 private static readonly object gate=new object();
 private static GptClickAudioQueue owner;
 private GCHandle current;
 private bool closed;
 private volatile string error;
 public string Error { get { return error; } }
 public bool IsRunning { get { return worker.IsAlive; } }
 public GptClickAudioQueue() : this((sound,flags)=>PlaySound(sound,IntPtr.Zero,flags)) {}
 public GptClickAudioQueue(Func<IntPtr,uint,bool> playback){
  play=playback;
  worker=new Thread(Loop);worker.IsBackground=true;worker.Name="gpt-click-audio";worker.Start();
 }
 private static void Reset(){
  if(owner==null)return;
  // Keep asynchronous PCM memory pinned until native playback really stops.
  if(!owner.play(IntPtr.Zero,0))throw new InvalidOperationException("Audio stop failed");
  if(owner.current.IsAllocated)owner.current.Free();
  owner=null;
 }
 private void Run(byte[] wave){
  lock(gate){
   for(int attempt=0;attempt<2;attempt++){
    try{
     Reset();
     if(wave==null){error=null;return;}
     current=GCHandle.Alloc(wave,GCHandleType.Pinned);owner=this;
     // SoundPlayer discards this BOOL; inspect it and reset/retry once instead.
     if(play(current.AddrOfPinnedObject(),0x0007)){error=null;return;}
     error="Audio playback failed";
    }catch(Exception ex){error=ex.Message;}
   }
  }
 }
 private void Loop(){
  try{foreach(byte[] wave in queue.GetConsumingEnumerable()){
   if(queue.IsAddingCompleted)break;
   Run(wave);
  }}finally{
   lock(gate){if(owner==this){try{Reset();}catch(Exception ex){error=ex.Message;}}}
   lock(queue){closed=true;queue.Dispose();}
  }
 }
 public void Play(byte[] wave){
  lock(queue){
   if(closed)return;
   if(!queue.TryAdd(wave)){byte[] stale;queue.TryTake(out stale);queue.TryAdd(wave);}
  }
 }
 public void Stop(){Play(null);}
 public void Dispose(){lock(queue){if(!closed){closed=true;queue.CompleteAdding();}}}
 public void Wait(int milliseconds){worker.Join(milliseconds);}
}
'@
}
function Read-WidgetPcmWave([string]$Path,[double]$MaxSeconds=5) {
    if([double]::IsNaN($MaxSeconds) -or [double]::IsInfinity($MaxSeconds) -or $MaxSeconds -le 0 -or $MaxSeconds -gt 120){throw 'Invalid WAV duration limit.'}
    $file=[IO.File]::OpenRead($Path)
    try{
        if($file.Length -gt 10MB){throw '音效文件超过10MiB。'}
        $bytes=[byte[]]::new([int]$file.Length);$read=0
        while($read -lt $bytes.Length){$n=$file.Read($bytes,$read,$bytes.Length-$read);if(!$n){throw 'WAV文件不完整。'};$read+=$n}
        if($file.Length -ne $bytes.Length){throw '音效读取期间发生变化，请重试。'}
    }finally{$file.Dispose()}
    if($bytes.Length -lt 12 -or [Text.Encoding]::ASCII.GetString($bytes,0,4) -ne 'RIFF' -or [Text.Encoding]::ASCII.GetString($bytes,8,4) -ne 'WAVE' -or [long][BitConverter]::ToUInt32($bytes,4)+8 -ne $bytes.Length){throw 'WAV文件损坏或不完整。'}
    $formatSeen=$false;$dataSeen=$false;$offset=12;$dataOffset=0;$dataLength=0;$rate=0;$align=0
    while($offset -lt $bytes.Length){
        if($offset+8 -gt $bytes.Length){throw 'WAV文件不完整。'}
        $tag=[Text.Encoding]::ASCII.GetString($bytes,$offset,4);$size=[long][BitConverter]::ToUInt32($bytes,$offset+4);$body=$offset+8
        if($size+($size%2) -gt $bytes.Length-$body){throw 'WAV数据块不完整。'}
        if($tag -eq 'fmt '){
            if($formatSeen -or $size -lt 16){throw 'WAV格式块无效。'};$formatSeen=$true
            $channels=[BitConverter]::ToUInt16($bytes,$body+2);$rate=[BitConverter]::ToUInt32($bytes,$body+4);$align=[BitConverter]::ToUInt16($bytes,$body+12)
            if([BitConverter]::ToUInt16($bytes,$body) -ne 1 -or [BitConverter]::ToUInt16($bytes,$body+14) -ne 16 -or $channels -notin @(1,2) -or $rate -lt 8000 -or $rate -gt 192000 -or $align -ne $channels*2 -or [BitConverter]::ToUInt32($bytes,$body+8) -ne [long]$rate*$align){throw '缓存不是有效的16位PCM WAV。'}
        }elseif($tag -eq 'data'){
            if($dataSeen){throw 'WAV文件有重复音频块。'};$dataSeen=$true;$dataOffset=$body;$dataLength=[int]$size
        }
        $offset=$body+$size+($size%2)
    }
    if(!$formatSeen -or !$dataSeen -or $dataLength -le 0 -or $dataLength%$align -ne 0){throw 'WAV音频数据无效。'}
    if([long]$dataLength -gt [long]$rate*$align*$MaxSeconds){throw '音频时长超过允许范围。'}
    return @{Bytes=$bytes;Offset=$dataOffset;Length=$dataLength;Duration=([double]$dataLength/$align/$rate)}
}
function Get-WidgetWaveSeconds([string]$Path,[double]$MaxSeconds=5){return (Read-WidgetPcmWave $Path $MaxSeconds).Duration}
function New-WidgetAudioClip([string]$Path,[double]$Volume,[double]$MaxSeconds=5) {
    $wave=Read-WidgetPcmWave $Path $MaxSeconds
    return ,([GptNiangPcm]::Scale($wave.Bytes,$wave.Offset,$wave.Length,$Volume))
}
function New-WidgetScaledSoundPlayer([string]$Path,[double]$Volume,[double]$MaxSeconds=5) {
    $wave=Read-WidgetPcmWave $Path $MaxSeconds
    $scaled=[GptNiangPcm]::Scale($wave.Bytes,$wave.Offset,$wave.Length,$Volume)
    $stream=[IO.MemoryStream]::new($scaled)
    try{
        $player=[System.Media.SoundPlayer]::new($stream);$player.Load()
        return [pscustomobject]@{Player=$player;Stream=$stream}
    }catch{$stream.Dispose();throw}
}
function Close-WidgetSoundPlayer($Player,$Stream) {
    if($null -ne $Player){try{$Player.Stop()}catch{};try{$Player.Dispose()}catch{}}
    if($null -ne $Stream){try{$Stream.Dispose()}catch{}}
}
function Close-WidgetAudioState($Audio) {
    if(!$Audio){return}
    $Audio.Timer.Stop()
    if($Audio.Queue){try{$Audio.Queue.Dispose();$Audio.Queue.Wait(500)}catch{}}
    $Audio.Press=$null;$Audio.Release=$null
}
function New-WidgetAudioState([string]$AppDir) {
    $timer=[Windows.Threading.DispatcherTimer]::new()
    $audio=@{Press=$null;Release=$null
        PressPath=(Join-Path $AppDir 'assets/press.wav')
        ReleasePath=(Join-Path $AppDir 'assets/release.wav')
        Volume=(Get-WidgetAudioVolume);Timer=$timer;Clock=[Diagnostics.Stopwatch]::new()
        Queue=[GptClickAudioQueue]::new()
        Duration=0.0;Pressing=$false;PressEnded=$true;PendingRelease=$false;ReleasePlayed=$true}
    try{
        $audio.Press=New-WidgetAudioClip $audio.PressPath $audio.Volume
        $audio.Release=New-WidgetAudioClip $audio.ReleasePath $audio.Volume
        $audio.Duration=Get-WidgetWaveSeconds $audio.PressPath
        $timer.Add_Tick({
            param($sender,$event)
            $audio=$script:gptNiangAudio
            if(!$audio -or ![object]::ReferenceEquals($sender,$audio.Timer)){return}
            $audio.Timer.Stop()
            if(!$audio.PendingRelease -or $audio.Pressing){return}
            $remaining=$audio.Duration+0.06-$audio.Clock.Elapsed.TotalSeconds
            if($remaining-gt 0.002){$audio.Timer.Interval=[TimeSpan]::FromSeconds($remaining);$audio.Timer.Start();return}
            $audio.PressEnded=$true;Invoke-WidgetReleaseNow
        })
        return $audio
    }catch{Close-WidgetAudioState $audio;throw}
}
function Set-WidgetAudioVolume {
    $value=Get-WidgetAudioVolume;$audio=$script:gptNiangAudio
    if(!$audio -or [Math]::Abs($audio.Volume-$value)-lt 0.000001){return}
    try{
        $press=New-WidgetAudioClip $audio.PressPath $value
        $release=New-WidgetAudioClip $audio.ReleasePath $value
        $audio.Press=$press
        $audio.Release=$release
        $audio.Volume=$value
        $audio.Queue.Stop()
    }catch{
        $script:soundVolume=$audio.Volume
    }
}
function Invoke-WidgetReleaseNow {
    $audio=$script:gptNiangAudio
    if(!$audio -or !$audio.PendingRelease -or $audio.ReleasePlayed){return}
    $audio.Timer.Stop();$audio.PendingRelease=$false;$audio.ReleasePlayed=$true
    if(!(Get-WidgetAudioEnabled) -or (Get-WidgetAudioVolume)-le 0){return}
    Set-WidgetAudioVolume
    # Native stop/play and recovery stay on the audio worker, away from dragging.
    if($audio.Queue){try{$audio.Queue.Play($audio.Release)}catch{}}
}
function Stop-WidgetAudio {
    $audio=$script:gptNiangAudio
    if(!$audio){return}
    $audio.Timer.Stop();$audio.PendingRelease=$false;$audio.ReleasePlayed=$true;$audio.Pressing=$false;$audio.PressEnded=$true;$audio.Clock.Reset()
    if($audio.Queue){try{$audio.Queue.Stop()}catch{}}
}
function Initialize-WidgetAudio {
    param([Parameter(Mandatory=$true)][string]$AppDir)
    Close-WidgetAudio
    try{
        Add-Type -AssemblyName PresentationCore,WindowsBase,System
        $script:gptNiangAudio=New-WidgetAudioState $AppDir
    }catch{$script:gptNiangAudio=$null}
}
function Close-WidgetAudio {
    if(!$script:gptNiangAudio){return}
    Stop-WidgetAudio;Close-WidgetAudioState $script:gptNiangAudio;$script:gptNiangAudio=$null
}
function Play-WidgetPressSound {
    if((Get-Command Test-QuoteVoiceBusy -ErrorAction SilentlyContinue) -and (Test-QuoteVoiceBusy)){return}
    if((Get-Command Test-CompletionVoiceBusy -ErrorAction SilentlyContinue) -and (Test-CompletionVoiceBusy)){return}
    $audio=$script:gptNiangAudio
    if(!$audio){return}
    $audio.Timer.Stop();$audio.PendingRelease=$false;$audio.PressEnded=$true;$audio.Clock.Reset()
    if(!(Get-WidgetAudioEnabled) -or (Get-WidgetAudioVolume)-le 0){$audio.Pressing=$false;return}
    $audio.Pressing=$true;$audio.PressEnded=$false;$audio.ReleasePlayed=$false;$audio.Clock.Restart()
    Set-WidgetAudioVolume
    # Keep the original stop-then-play sequence without waiting on the UI thread.
    try{$audio.Queue.Play($audio.Press)}catch{$audio.PressEnded=$true}
}
function Play-WidgetReleaseSound {
    if((Get-Command Test-QuoteVoiceBusy -ErrorAction SilentlyContinue) -and (Test-QuoteVoiceBusy)){return}
    if((Get-Command Test-CompletionVoiceBusy -ErrorAction SilentlyContinue) -and (Test-CompletionVoiceBusy)){return}
    $audio=$script:gptNiangAudio
    if(!$audio -or !$audio.Pressing){return}
    $audio.Pressing=$false
    if(!(Get-WidgetAudioEnabled) -or (Get-WidgetAudioVolume)-le 0){Stop-WidgetAudio;return}
    $audio.PendingRelease=$true
    if($audio.PressEnded){Invoke-WidgetReleaseNow;return}
    $remaining=$audio.Duration+0.06-$audio.Clock.Elapsed.TotalSeconds
    if($remaining-le 0.002){$audio.PressEnded=$true;Invoke-WidgetReleaseNow;return}
    $audio.Timer.Interval=[TimeSpan]::FromSeconds($remaining);$audio.Timer.Start()
}
function Get-WidgetAudioStatus {
    $audio=$script:gptNiangAudio
    return @{
        enabled=(Get-WidgetAudioEnabled)
        volume=(Get-WidgetAudioVolume)
        ready=[bool]$audio
        backend=if($audio){'winmm.PlaySound'}else{$null}
        error=if($audio){$audio.Queue.Error}else{$null}
    }
}
