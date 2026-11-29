function Open-WidgetDashboard {
  if($script:widgetDashboard) {
    $null=$script:widgetDashboard.Window.Activate()
    return
  }
  $window=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $script:appDir 'runtime\dashboard.xaml'),[Text.Encoding]::UTF8))
  $ui=@{}
  foreach($name in @('RefreshDashboard','CodexQuotaCard','CodexQuotaStatus','CodexQuotaRows','AgyQuotaColumn',
    'AgyQuotaCard','AgyQuotaStatus','AgyQuotaRows','ProviderChoice','AgyChoice','RangeChoice','ReportStatus',
    'ActiveTasks','ActiveEmpty','ActiveDetail','ProjectChoice','ProjectRows','ProjectEmpty','ProjectDetailTitle','ProjectTasks','ProjectTasksEmpty',
    'HistoryDetail','AgyAccountingNote','CoverageRows')) {
    $ui[$name]=$window.FindName($name)
  }
  $timer=[Windows.Threading.DispatcherTimer]::new()
  $timer.Interval=[TimeSpan]::FromMilliseconds(200)
  $script:widgetDashboard=@{
    Window=$window; UI=$ui; Timer=$timer; Process=$null; Report=$null; Revision=0
    ReadQuotaAt=0L; RefreshCodexAt=0L; RefreshAgyAt=0L; NextReportAt=0L; Error=$null; Busy=$false
    AgyEnabled=($script:agyIntegrationEnabled-ne $false); Rendering=$false; QuotaCache=@{}
    TimeZone=[TimeZoneInfo]::FindSystemTimeZoneById('China Standard Time')
  }
  $workArea=[Windows.SystemParameters]::WorkArea
  $window.Width=[Math]::Min($window.Width,$workArea.Width)
  $window.Height=[Math]::Min($window.Height,$workArea.Height)
  $window.Add_Closed({
    $dashboard=$script:widgetDashboard
    if(!$dashboard){return}
    $dashboard.Timer.Stop()
    Stop-WidgetDashboardWorker $dashboard
    $script:widgetDashboard=$null
  })
  $window.Add_KeyDown({
    param($sender,$event)
    if($event.Key-eq [Windows.Input.Key]::Escape){$sender.Close();$event.Handled=$true}
  })
  $ui.RefreshDashboard.Add_Click({
    $dashboard=$script:widgetDashboard
    Request-WidgetDashboardQuotas $dashboard -Force
    $dashboard.NextReportAt=0L
    Invoke-WidgetDashboardTick
  })
  $ui.ProviderChoice.Add_SelectionChanged({
    $dashboard=$script:widgetDashboard
    if(!$dashboard.Rendering){Update-WidgetDashboardReport $dashboard}
  })
  $ui.RangeChoice.Add_SelectionChanged({
    $dashboard=$script:widgetDashboard
    $dashboard.Revision++
    $dashboard.Report=$null
    $dashboard.Error=$null
    $dashboard.NextReportAt=0L
    Update-WidgetDashboardReport $dashboard
    Invoke-WidgetDashboardTick
  })
  $ui.ProjectRows.Add_SelectionChanged({
    $dashboard=$script:widgetDashboard
    if(!$dashboard.Rendering){Update-WidgetDashboardProjectTasks $dashboard}
  })
  $ui.ProjectChoice.Add_SelectionChanged({
    $dashboard=$script:widgetDashboard
    if(!$dashboard.Rendering){Update-WidgetDashboardProject $dashboard}
  })
  $ui.ActiveTasks.Add_SelectionChanged({
    $current=$script:widgetDashboard.UI
    Set-WidgetDashboardTaskDetail $current.ActiveDetail $current.ActiveTasks.SelectedItem -IncludeTokens
  })
  $ui.ProjectTasks.Add_SelectionChanged({
    $current=$script:widgetDashboard.UI
    Set-WidgetDashboardTaskDetail $current.HistoryDetail $current.ProjectTasks.SelectedItem
  })
  $timer.Add_Tick({Invoke-WidgetDashboardTick})
  Set-WidgetDashboardAgyVisibility $script:widgetDashboard
  Update-WidgetDashboardReport $script:widgetDashboard
  $window.Show()
  $null=$window.Activate()
  Invoke-WidgetDashboardTick
  $timer.Start()
}

function Close-WidgetDashboard {
  if($script:widgetDashboard){$script:widgetDashboard.Window.Close()}
}

function Set-WidgetDashboardAgyVisibility($Dashboard) {
  $ui=$Dashboard.UI
  $Dashboard.Rendering=$true
  try {
    $ui.AgyQuotaCard.Visibility=if($Dashboard.AgyEnabled){[Windows.Visibility]::Visible}else{[Windows.Visibility]::Collapsed}
    $ui.AgyQuotaColumn.Width=if($Dashboard.AgyEnabled){[Windows.GridLength]::new(1,[Windows.GridUnitType]::Star)}else{[Windows.GridLength]::new(0)}
    $ui.CodexQuotaCard.Margin=if($Dashboard.AgyEnabled){[Windows.Thickness]::new(0,0,10,0)}else{[Windows.Thickness]::new(0)}
    $ui.AgyChoice.Visibility=$ui.AgyQuotaCard.Visibility
    $ui.AgyAccountingNote.Visibility=$ui.AgyQuotaCard.Visibility
    if(!$Dashboard.AgyEnabled -and $ui.ProviderChoice.SelectedItem.Tag-eq 'agy'){$ui.ProviderChoice.SelectedIndex=0}
  } finally {
    $Dashboard.Rendering=$false
  }
}

function Sync-WidgetDashboardAgyIntegration {
  $dashboard=$script:widgetDashboard
  $enabled=$script:agyIntegrationEnabled-ne $false
  if(!$dashboard -or $dashboard.AgyEnabled-eq $enabled){return}
  $dashboard.AgyEnabled=$enabled
  $dashboard.Revision++
  $dashboard.Error=$null
  $dashboard.NextReportAt=0L
  $dashboard.ReadQuotaAt=0L
  if(!$enabled) {
    # Remove AGY records instead of merely hiding them so re-enabling waits for the new query.
    if($dashboard.Report) {
      $dashboard.Report.tasks=@($dashboard.Report.tasks|Where-Object provider -ne 'agy')
      $dashboard.Report.coverage=@($dashboard.Report.coverage|Where-Object provider -ne 'agy')
      foreach($project in $dashboard.Report.projects) {
        if($project.providers){$project.providers.PSObject.Properties.Remove('agy')}
        $project.tasks=@($project.tasks|Where-Object provider -ne 'agy')
      }
    }
    $dashboard.UI.AgyQuotaRows.ItemsSource=$null
    $dashboard.UI.AgyQuotaStatus.Text=''
    $dashboard.QuotaCache.Remove('Agy')
  } else {
    $dashboard.RefreshAgyAt=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()+120000
    try{Request-AgyQuotaRefresh -Force}catch{}
  }
  Set-WidgetDashboardAgyVisibility $dashboard
  Update-WidgetDashboardReport $dashboard
  Invoke-WidgetDashboardTick
}

function Request-WidgetDashboardQuotas($Dashboard,[switch]$Force) {
  $now=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $Dashboard.ReadQuotaAt=0L
  if($Force -or $now-ge $Dashboard.RefreshCodexAt) {
    $Dashboard.RefreshCodexAt=$now+60000
    try { Request-Refresh } catch { $Dashboard.UI.CodexQuotaStatus.Text='额度刷新未启动' }
  }
  if($Dashboard.AgyEnabled -and ($Force -or $now-ge $Dashboard.RefreshAgyAt)) {
    $Dashboard.RefreshAgyAt=$now+120000
    Request-AgyQuotaRefresh -Force:$Force
  }
}

function Get-WidgetDashboardQuotaSnapshot($Dashboard,[string]$Provider,[string]$File) {
  $cached=$Dashboard.QuotaCache[$Provider]
  try {
    $info=[IO.FileInfo]::new($File)
    if(!$info.Exists){$Dashboard.QuotaCache.Remove($Provider);return}
    if($cached -and $info.LastWriteTimeUtc.Ticks-eq $cached.Stamp -and $info.Length-eq $cached.Length){return $cached.Value}
    if($info.Length-le 0 -or $info.Length-gt 65536){return}
    $snapshot=[IO.File]::ReadAllText($File,[Text.Encoding]::UTF8)|ConvertFrom-Json -ErrorAction Stop
    $Dashboard.QuotaCache[$Provider]=@{Value=$snapshot;Stamp=$info.LastWriteTimeUtc.Ticks;Length=$info.Length}
    return $snapshot
  } catch {
    return $cached.Value
  }
}

function Update-WidgetDashboardQuotaCard($Dashboard,[string]$Provider,[string]$File,[long]$Now) {
  $ui=$Dashboard.UI
  $isAgy=$Provider-eq 'Agy'
  $snapshot=Get-WidgetDashboardQuotaSnapshot $Dashboard $Provider $File
  $nowSeconds=[long][Math]::Floor($Now/1000)
  $rows=@(foreach($quota in ($snapshot.windows|Where-Object {$null-ne $_.remaining}|Sort-Object group,minutes)) {
    $label=Get-QuotaWindowLabel $quota '额度'
    if($isAgy) {
      $group=if($quota.group-eq 'thirdParty'){'Claude / GPT'}else{'Gemini'}
      $label="$group · $label"
    }
    $expires=[long]$quota.resetsAt
    $expired=$expires-gt 0 -and $expires-le $nowSeconds
    $remaining=[Math]::Max(0.0,[Math]::Min(100.0,[double]$quota.remaining))
    [pscustomobject]@{
      Label=$label
      Remaining=if($expired){'—'}else{$remaining.ToString('0.#')+'%'}
      Reset=if($expires-gt 0){Format-ResetTime $expires $nowSeconds $Dashboard.TimeZone}else{'重置时间未知'}
    }
  })
  $ui[$Provider+'QuotaRows'].ItemsSource=$rows
  $status=$ui[$Provider+'QuotaStatus']
  $at=if([long]$snapshot.observedAt-gt 0){Format-WidgetDashboardTime $snapshot.observedAt 'HH:mm:ss'}
  $status.Text=if($isAgy -and $script:agyQuotaProcess){'正在刷新…'}
    elseif(!$rows.Count){if($snapshot.error){'暂未读取额度'}else{'暂无额度数据'}}
    elseif($snapshot.error -or $snapshot.queryOk-eq $false -or $Now-[long]$snapshot.observedAt-gt 180000){"上次记录 $at"}
    elseif(!$isAgy -and $snapshot.planLabel){"$($snapshot.planLabel) · $at 更新"}
    else{"$at 更新"}
  $status.ToolTip=if($snapshot.error){$snapshot.error}else{$status.Text}
}

function ConvertTo-WidgetDashboardArgument([string]$Value) {
  return '"'+(($Value-replace '(\\*)"', '$1$1\"')-replace '(\\+)$', '$1$1')+'"'
}

function Start-WidgetDashboardWorker($Dashboard,[long]$Now) {
  $start=[Diagnostics.ProcessStartInfo]::new()
  $start.FileName=$script:config.nodePath
  $start.UseShellExecute=$false
  $start.CreateNoWindow=$true
  $start.RedirectStandardOutput=$true
  $start.RedirectStandardError=$true
  $start.StandardOutputEncoding=[Text.Encoding]::UTF8
  $start.StandardErrorEncoding=[Text.Encoding]::UTF8
  $range=[string]$Dashboard.UI.RangeChoice.SelectedItem.Tag
  $arguments=@((Join-Path $script:appDir 'runtime\dashboard.mjs'),'--data-dir',$script:dataDir,'--range',$range,'--agy-enabled',$Dashboard.AgyEnabled.ToString().ToLowerInvariant())
  if($script:config.codexHome){$arguments+=@('--codex-home',$script:config.codexHome)}
  $start.Arguments=($arguments|ForEach-Object{ConvertTo-WidgetDashboardArgument $_})-join ' '
  $process=[Diagnostics.Process]::new()
  $process.StartInfo=$start
  try {
    if(!$process.Start()){throw 'Dashboard process did not start.'}
    $Dashboard.Process=@{
      Handle=$process; StdOut=$process.StandardOutput.ReadToEndAsync(); StdErr=$process.StandardError.ReadToEndAsync()
      StartedAt=$Now; Revision=$Dashboard.Revision
    }
    $Dashboard.Busy=$true
    $Dashboard.Error=$null
    $Dashboard.NextReportAt=$Now+10000
  } catch {
    try{if(!$process.HasExited){$process.Kill()}}catch{}
    $process.Dispose()
    $Dashboard.Error='无法启动本机统计'
    $Dashboard.NextReportAt=$Now+10000
  }
  Update-WidgetDashboardReportStatus $Dashboard
}

function Stop-WidgetDashboardWorker($Dashboard) {
  $worker=$Dashboard.Process
  $Dashboard.Process=$null
  $Dashboard.Busy=$false
  if(!$worker){return}
  try{if(!$worker.Handle.HasExited){$worker.Handle.Kill()}}catch{}
  $worker.Handle.Dispose()
}

function Complete-WidgetDashboardWorker($Dashboard,[long]$Now) {
  $worker=$Dashboard.Process
  if(!$worker){return}
  $ready=$worker.Handle.HasExited -and $worker.StdOut.IsCompleted -and $worker.StdErr.IsCompleted
  if(!$ready -and $Now-$worker.StartedAt-lt 45000){return}
  try {
    if($worker.Revision-ne $Dashboard.Revision){return}
    if(!$ready){throw 'Dashboard report timed out.'}
    if($worker.Handle.ExitCode-ne 0 -or $worker.StdOut.IsFaulted -or $worker.StdOut.IsCanceled){throw 'Dashboard report failed.'}
    $report=$worker.StdOut.Result|ConvertFrom-Json -ErrorAction Stop
    if(!$report -or $null-eq $report.PSObject.Properties['generatedAt'] -or
      $null-eq $report.PSObject.Properties['projects'] -or $null-eq $report.PSObject.Properties['tasks']){
      throw 'Dashboard report is incomplete.'
    }
    $Dashboard.Report=$report
    $Dashboard.Error=$null
    Update-WidgetDashboardReport $Dashboard
  } catch {
    $Dashboard.Error='本机统计读取失败'
  } finally {
    Stop-WidgetDashboardWorker $Dashboard
    Update-WidgetDashboardReportStatus $Dashboard
  }
}

function Invoke-WidgetDashboardTick {
  $dashboard=$script:widgetDashboard
  if(!$dashboard){return}
  $now=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  if($now-ge $dashboard.RefreshCodexAt -or ($dashboard.AgyEnabled -and $now-ge $dashboard.RefreshAgyAt)){Request-WidgetDashboardQuotas $dashboard}
  if($now-ge $dashboard.ReadQuotaAt) {
    $dashboard.ReadQuotaAt=$now+1000
    Update-WidgetDashboardQuotaCard $dashboard 'Codex' (Join-Path $script:dataDir 'status.json') $now
    if($dashboard.AgyEnabled){Update-WidgetDashboardQuotaCard $dashboard 'Agy' $script:agyQuotaPath $now}
  }
  Complete-WidgetDashboardWorker $dashboard $now
  if(!$dashboard.Process -and $now-ge $dashboard.NextReportAt){Start-WidgetDashboardWorker $dashboard $now}
}

function Format-WidgetDashboardToken($Value) {
  if($null-eq $Value){return '—'}
  return ([long]$Value).ToString('N0')
}

function Format-WidgetDashboardTime([long]$Timestamp,[string]$Format) {
  $time=[DateTimeOffset]::FromUnixTimeMilliseconds($Timestamp)
  [TimeZoneInfo]::ConvertTime($time,$script:widgetDashboard.TimeZone).ToString($Format)
}

function Format-WidgetDashboardDuration($Value) {
  if($null-eq $Value){return '—'}
  $time=[TimeSpan]::FromMilliseconds([Math]::Max(0,[double]$Value))
  if($time.TotalHours-ge 1){return ('{0} 小时 {1:D2} 分'-f [Math]::Floor($time.TotalHours),$time.Minutes)}
  if($time.TotalMinutes-ge 1){return ('{0} 分 {1:D2} 秒'-f $time.Minutes,$time.Seconds)}
  return "$($time.Seconds) 秒"
}

function Get-WidgetDashboardProviderName([string]$Provider) {
  if($Provider-eq 'agy'){return '反重力'}
  return 'Codex'
}

function Get-WidgetDashboardTaskRow($Task) {
  $status=switch([string]$Task.status){'running'{'运行中'} 'waiting'{'等待输入'} 'completed'{'已完成'} 'interrupted'{'已中断'} default{'状态未知'}}
  [pscustomobject]@{
    Key=[string]($Task.id)
    WorkingDirectory=[string]($Task.cwd)
    ParentId=[string]($Task.parentId)
    ParentTitle=[string]($Task.parentTitle)
    Project=[string]$Task.project
    Title=if($Task.title){[string]$Task.title}else{'未命名任务'}
    ProviderLabel=Get-WidgetDashboardProviderName $Task.provider
    Status=$status
    Model=if($Task.model){[string]$Task.model}else{'—'}
    Started=if([long]$Task.startedAt-gt 0){Format-WidgetDashboardTime $Task.startedAt 'MM-dd HH:mm'}else{'—'}
    Duration=Format-WidgetDashboardDuration $Task.elapsedMs
    Input=Format-WidgetDashboardToken $Task.tokens.input
    CacheRead=Format-WidgetDashboardToken $Task.tokens.cacheRead
    Output=Format-WidgetDashboardToken $Task.tokens.output
    Reasoning=Format-WidgetDashboardToken $Task.tokens.reasoning
  }
}

function Set-WidgetDashboardTaskDetail($Detail,$Row,[switch]$IncludeTokens) {
  if(!$Row){$Detail.Text='';$Detail.ToolTip=$null;return}
  $directory=if($Row.WorkingDirectory){$Row.WorkingDirectory}else{'未知'}
  $lines=@('工作目录  '+$directory)
  if($Row.ParentTitle){$lines+=('派发来源  '+$Row.ParentTitle)}
  elseif($Row.ParentId){$lines+=('派发来源  '+$Row.ParentId)}
  if($IncludeTokens){$lines+=("Token  输入 $($Row.Input) · 缓存读取 $($Row.CacheRead) · 输出 $($Row.Output) · 推理 $($Row.Reasoning)")}
  $Detail.Text=$lines-join "`n"
  $Detail.ToolTip=if($Row.ParentId -and $Row.ParentTitle){'父会话 ID  '+$Row.ParentId}else{$null}
}

function Set-WidgetDashboardTaskRows($Grid,$Rows,$Detail,[switch]$IncludeTokens) {
  $key=$Grid.SelectedItem.Key
  $Grid.ItemsSource=$Rows
  if($key){$Grid.SelectedItem=$Rows|Where-Object Key -eq $key|Select-Object -First 1}
  Set-WidgetDashboardTaskDetail $Detail $Grid.SelectedItem -IncludeTokens:$IncludeTokens
}

function Update-WidgetDashboardProjectTasks($Dashboard) {
  $ui=$Dashboard.UI
  $selected=$ui.ProjectRows.SelectedItem
  $rows=@(if($selected){
    foreach($task in $selected.Tasks){
      if($task.provider-eq $selected.Provider){Get-WidgetDashboardTaskRow $task}
    }
  })
  $ui.ProjectDetailTitle.Text=if($selected){$selected.Name+' · '+$selected.ProviderLabel+' 任务明细'}else{'项目任务明细'}
  Set-WidgetDashboardTaskRows $ui.ProjectTasks $rows $ui.HistoryDetail
  $ui.ProjectTasksEmpty.Visibility=if($rows.Count){[Windows.Visibility]::Collapsed}else{[Windows.Visibility]::Visible}
}

function Update-WidgetDashboardProject($Dashboard) {
  $ui=$Dashboard.UI
  $selected=$ui.ProjectRows.SelectedItem
  $project=$ui.ProjectChoice.SelectedItem
  $rows=@(if($project) {
    foreach($provider in $Dashboard.Providers) {
      $stats=$project.Data.providers.$provider
      if(!$stats){continue}
      [pscustomobject]@{
        Name=$project.Name; Provider=$provider; ProviderLabel=Get-WidgetDashboardProviderName $provider
        TaskCount=Format-WidgetDashboardToken $stats.taskCount
        Duration=Format-WidgetDashboardDuration $stats.durationMs
        Input=Format-WidgetDashboardToken $stats.tokens.input
        CacheRead=Format-WidgetDashboardToken $stats.tokens.cacheRead
        Output=Format-WidgetDashboardToken $stats.tokens.output
        Reasoning=Format-WidgetDashboardToken $stats.tokens.reasoning
        Coverage=if($stats.incomplete){'部分记录'}else{'已记录'}
        Tasks=@($project.Data.tasks)
      }
    }
  })
  $Dashboard.Rendering=$true
  try {
    $ui.ProjectRows.ItemsSource=$rows
    $index=0
    for($i=0;$i-lt $rows.Count;$i++) {
      if($rows[$i].Provider-eq $selected.Provider){$index=$i;break}
    }
    $ui.ProjectRows.SelectedIndex=if($rows.Count){$index}else{-1}
  } finally {
    $Dashboard.Rendering=$false
  }
  $ui.ProjectEmpty.Visibility=if($rows.Count){[Windows.Visibility]::Collapsed}else{[Windows.Visibility]::Visible}
  Update-WidgetDashboardProjectTasks $Dashboard
}

function Update-WidgetDashboardReportStatus($Dashboard) {
  $status=$Dashboard.UI.ReportStatus
  $status.Text=if($Dashboard.Error) {
    if($Dashboard.Report){$Dashboard.Error+' · 显示上次统计'}else{$Dashboard.Error}
  } elseif(!$Dashboard.Report) {
    '正在读取本机任务…'
  } else {
    $at=Format-WidgetDashboardTime $Dashboard.Report.generatedAt 'HH:mm:ss'
    "$at 更新 · 本机记录"
  }
  $status.ToolTip=$status.Text
  $Dashboard.UI.RefreshDashboard.IsEnabled=(!$Dashboard.Busy)
}

function Update-WidgetDashboardReport($Dashboard) {
  $ui=$Dashboard.UI
  $report=$Dashboard.Report
  $filter=[string]$ui.ProviderChoice.SelectedItem.Tag
  $providers=@(if($filter-ne 'agy'){'codex'};if($Dashboard.AgyEnabled -and $filter-ne 'codex'){'agy'})
  $Dashboard.Providers=$providers
  $selected=$ui.ProjectChoice.SelectedItem
  $active=@(foreach($task in $report.tasks) {
    if($task.provider-in $providers){Get-WidgetDashboardTaskRow $task}
  })
  $projects=@(foreach($project in $report.projects) {
    foreach($provider in $providers) {
      if($project.providers.$provider){
        [pscustomobject]@{Key=[string]$project.id; Name=[string]$project.name; Data=$project}
        break
      }
    }
  })
  $ui.CoverageRows.ItemsSource=@(foreach($item in $report.coverage) {
    if($item.provider-in $providers -and $item.message){(Get-WidgetDashboardProviderName $item.provider)+' · '+[string]$item.message}
  })
  Set-WidgetDashboardTaskRows $ui.ActiveTasks $active $ui.ActiveDetail -IncludeTokens
  $ui.ActiveEmpty.Visibility=if($active.Count){[Windows.Visibility]::Collapsed}else{[Windows.Visibility]::Visible}
  $Dashboard.Rendering=$true
  try {
    $ui.ProjectChoice.ItemsSource=$projects
    $ui.ProjectChoice.IsEnabled=$projects.Count-gt 0
    $index=0
    for($i=0;$i-lt $projects.Count;$i++) {
      if($projects[$i].Key-eq $selected.Key -and $projects[$i].Name-eq $selected.Name){$index=$i;break}
    }
    $ui.ProjectChoice.SelectedIndex=if($projects.Count){$index}else{-1}
  } finally {
    $Dashboard.Rendering=$false
  }
  Update-WidgetDashboardProject $Dashboard
  Update-WidgetDashboardReportStatus $Dashboard
}
