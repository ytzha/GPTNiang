$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$app=Split-Path $PSScriptRoot -Parent
$temp=Join-Path ([IO.Path]::GetTempPath()) ('gpt-dashboard-'+[Guid]::NewGuid().ToString('N'))
$runtime=Join-Path $temp 'runtime'
$null=New-Item -ItemType Directory -Path $runtime
Copy-Item -LiteralPath (Join-Path $app 'runtime\dashboard.xaml') -Destination $runtime

function Assert($Condition,[string]$Message){if(!$Condition){throw $Message}}

function Pump-Until([scriptblock]$Condition,[int]$TimeoutMs=5000) {
  $clock=[Diagnostics.Stopwatch]::StartNew()
  while(!(&$Condition)) {
    if($clock.ElapsedMilliseconds-gt $TimeoutMs){throw 'Timed out waiting for the dashboard.'}
    $frame=[Windows.Threading.DispatcherFrame]::new()
    $timer=[Windows.Threading.DispatcherTimer]::new()
    $timer.Interval=[TimeSpan]::FromMilliseconds(35)
    $timer.Tag=$frame
    $timer.Add_Tick({param($sender,$event)$sender.Stop();$sender.Tag.Continue=$false})
    $timer.Start()
    [Windows.Threading.Dispatcher]::PushFrame($frame)
  }
}
function Request-Refresh {$script:codexQuotaRequests++}
function Request-AgyQuotaRefresh([switch]$Force){$script:agyQuotaRequests++}
function Get-QuotaWindowLabel($Window,[string]$Fallback){return [string]$Window.minutes}
function Format-ResetTime([long]$Timestamp,[long]$Now){return 'reset'}

$mock=@'
import {parseArgs} from 'node:util';
const {values:v}=parseArgs({options:{
  'data-dir':{type:'string'},'range':{type:'string'},'agy-enabled':{type:'string'}
}});
const now=Date.now();
function task(provider,status){
  return {id:provider,provider,project:'工程',title:v.range+' '+provider,model:'model',status,startedAt:now,elapsedMs:65000,cwd:'C:/project',
    parentId:provider==='agy'?'codex-parent':null,parentTitle:provider==='agy'?'主任务':null,tokens:{input:1234,cacheRead:23,output:7}};
}
const tasks=v['agy-enabled']==='true'?[task('codex','running'),task('agy','waiting')]:[task('codex','running')];
const project={id:'1',name:'工程',providers:{},tasks};
for(const record of tasks)project.providers[record.provider]={taskCount:1,durationMs:record.elapsedMs,tokens:record.tokens,incomplete:false};
setTimeout(()=>process.stdout.write(JSON.stringify({
  generatedAt:now,coverage:tasks.map(x=>({provider:x.provider,message:'仅本机'})),tasks,projects:[project]
})),500);
'@
[IO.File]::WriteAllText((Join-Path $runtime 'dashboard.mjs'),$mock,[Text.UTF8Encoding]::new($false))
$now=[DateTimeOffset]::UtcNow
$quota=@{queryOk=$true;observedAt=$now.ToUnixTimeMilliseconds();windows=@(
  @{kind='timed';group='gemini';minutes=300;remaining=37;resetsAt=$now.AddMinutes(40).ToUnixTimeSeconds()},
  @{kind='timed';group='thirdParty';minutes=10080;remaining=65.4;resetsAt=$now.AddDays(3).ToUnixTimeSeconds()}
)}
$script:appDir=$temp
$script:dataDir=$temp
$script:agyQuotaPath=Join-Path $temp 'agy-quota.json'
foreach($name in @('status.json','agy-quota.json')) {
  [IO.File]::WriteAllText((Join-Path $temp $name),($quota|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
}
$script:config=@{nodePath=(Get-Command node.exe -ErrorAction Stop).Source}
$script:agyIntegrationEnabled=$true
$script:codexQuotaRequests=0
$script:agyQuotaRequests=0
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $app 'runtime\dashboard.ps1'),[Text.Encoding]::UTF8)))
try {
  Open-WidgetDashboard
  $dashboard=$script:widgetDashboard
  $dashboard.Window.Left=-10000
  $dashboard.Window.Top=-10000
  $ui=$dashboard.UI
  Assert ($script:codexQuotaRequests-eq 1 -and $script:agyQuotaRequests-eq 1) 'Opening did not use both existing quota refresh paths.'
  Assert ($ui.AgyQuotaRows.ItemsSource.Count-eq 2) 'Antigravity quota card omitted available windows.'
  Assert ($ui.AgyQuotaRows.ItemsSource[1].Remaining-eq '65.4%') 'Quota card did not show actual remaining percentage.'
  Pump-Until {$null-ne $dashboard.Report}
  Assert ($ui.ActiveTasks.ItemsSource.Count-eq 2 -and $ui.ProjectRows.ItemsSource.Count-eq 2) 'Live and project tables were not populated.'
  Assert ($ui.ProjectChoice.Items.Count-eq 1 -and $ui.ProjectChoice.SelectedItem.Name-eq '工程') 'Both providers should share one selectable project with separate usage rows.'
  $ui.ActiveTasks.SelectedIndex=1
  Assert ($ui.ActiveDetail.Text.Contains('C:/project') -and $ui.ActiveDetail.Text.Contains('主任务') -and $ui.ActiveDetail.Text.Contains('1,234')) 'Selected task is missing its directory, parent or token details.'
  Assert ($ui.ActiveTasks.ItemsSource[0].Title -eq 'today codex' -and $ui.ProjectRows.ItemsSource[0].Reasoning-eq '—') 'The report should default to today and keep unreported tokens blank.'
  Assert ($ui.ProjectTasks.ItemsSource.Count-eq 1) 'Selecting a project did not populate its detail.'
  $ui.ProviderChoice.SelectedIndex=2
  Assert ($ui.ProjectRows.ItemsSource[0].Provider-eq 'agy') 'Switching provider did not filter project rows.'
  $ui.RangeChoice.SelectedIndex=1
  $staleWorker=$dashboard.Process
  $script:agyIntegrationEnabled=$false
  Sync-WidgetDashboardAgyIntegration
  Assert ($ui.AgyQuotaCard.Visibility-eq [Windows.Visibility]::Collapsed -and $ui.AgyChoice.Visibility-eq [Windows.Visibility]::Collapsed) 'Disabling integration left Antigravity UI visible.'
  Assert ($ui.AgyAccountingNote.Visibility-eq [Windows.Visibility]::Collapsed -and !$ui.ActiveDetail.Text.Contains('主任务')) 'Disabling integration left Antigravity detail visible.'
  Assert ($ui.ProviderChoice.SelectedIndex-eq 0) 'Hiding Antigravity did not reset the selected provider.'
  Assert ($script:agyQuotaRequests-eq 1) 'Disabled integration refreshed Antigravity quota.'
  Assert ($null-ne $staleWorker -and $dashboard.Process.Handle.Id-eq $staleWorker.Handle.Id) 'Starting a new report overlapped an in-flight worker.'
  Pump-Until {$dashboard.Report -and !$dashboard.Busy}
  Assert ($ui.ActiveTasks.ItemsSource.Count-eq 1 -and $ui.ActiveTasks.ItemsSource[0].Title-eq '7d codex') 'A stale or disabled report was applied.'
  Assert ($ui.CoverageRows.ItemsSource.Count-eq 1) 'Disabled provider leaked into coverage.'
  $script:agyIntegrationEnabled=$true
  Sync-WidgetDashboardAgyIntegration
  Assert ($ui.AgyQuotaCard.Visibility-eq [Windows.Visibility]::Visible -and $script:agyQuotaRequests-eq 2) 'Re-enabling integration did not restore the card and refresh.'
  Assert ($ui.ActiveTasks.ItemsSource.Count-eq 1) 'Re-enabling displayed an old Antigravity task report.'
  Pump-Until {$ui.ActiveTasks.ItemsSource.Count-eq 2}
  $ui.RangeChoice.SelectedIndex=2
  Assert ($dashboard.Process -and $dashboard.Timer.IsEnabled) 'Changing the date range did not start an async refresh.'
  Close-WidgetDashboard
  Assert (!$script:widgetDashboard -and !$dashboard.Timer.IsEnabled -and !$dashboard.Process) 'Closing did not stop dashboard polling and its report process.'
  'dashboard WPF tests passed'
} finally {
  Close-WidgetDashboard
  Remove-Item -LiteralPath (Join-Path $runtime 'dashboard.xaml'),(Join-Path $runtime 'dashboard.mjs'),(Join-Path $temp 'status.json'),$script:agyQuotaPath -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $runtime,$temp -Force -ErrorAction SilentlyContinue
}
