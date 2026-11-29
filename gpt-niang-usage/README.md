# GPT 龙娘 Windows 插件

这里是独立维护的 Windows 挂件与 Codex 插件。安装包及使用说明见[项目主页](../README.md)。

- `Install.ps1`：检查依赖并安装；`-CheckOnly` 只检查，不修改系统。
- `widget.ps1` / `widget.xaml`：Windows WPF 挂件与界面。
- `runtime/mcp.mjs`：Windows 插件的只读额度查询工具。
- `runtime/plan.mjs` / `runtime/detect-plan.mjs`：自动识别套餐并检测实际额度窗口；根目录「检测套餐.cmd」可直接运行。
- `runtime/watch.mjs` / `runtime/worker-state.mjs`：额度刷新与单实例 worker。
- `runtime/thread-speed.mjs`：控制面板用来识别本机任务记录的共享模块。
- `runtime/supervisor.ps1`：识别主窗口并自动恢复角色。
- `runtime/host-layer.ps1`：主窗口归属与遮挡顺序。
- `assets/quotes.json`：内置中文语录。
- `tests/`：额度解析、刷新队列、Windows 安装与生命周期，以及本地线程计数测试。

`installation.json` 在本机安装时生成，不包含在仓库中。Windows 默认个人数据位于 `%LOCALAPPDATA%\GPTNiangUsage\state`，停用后保留。像素动作来自 [像素龙娘素材说明](assets/pixel-dragon/SOURCE.md)。

Windows 额度气泡和设置菜单均可打开「控制面板」。面板显示账号余额、当前任务及按项目汇总的 Token、任务数与用时，支持今天、近 7 天和近 30 天。关闭「反重力联动」时只显示 Codex。重新开启后可查看反重力路由派发的既有历史。项目用量来自保留下来的本机记录，订阅剩余百分比来自账号接口。

Windows 额度气泡在原有尺寸内显示剩余百分比、进度条和重置时间。展开动画结束后，前 2 秒显示距离重置多久，后 3 秒显示固定日期和重置时刻，然后自动收起；切换额度来源或使用气泡内的刷新按钮时重新计时。菜单刷新时气泡保持当前开合状态。重置时刻、今日／明日及更新时间均按当前 Windows 机器的本地时间显示；悬停气泡可查看完整日期、时区偏移与倒计时。缺少重置时间时会明确提示，过期的额度等待刷新。

点一下龙娘，气泡先显示 Codex 额度。联动开启且气泡还开着时，再点龙娘或气泡切到反重力，再点一次进入平时的聊天。气泡右上角的 ↻ 刷新当前显示的额度。反重力通过本机 CLI 读取已登录账号的额度，气泡分别显示 Gemini 和 Claude／GPT 共享组的五小时剩余，悬停可查看每周额度。CLI 未提供有效重置时间时，气泡会标明。查询时会显示读取状态，刷新失败时会标出上次成功读取的额度。

菜单中的「反重力联动」默认开启。开启时，Codex 按任务需要决定是否通过本机路由派发新任务给反重力。关闭后，新任务由 Codex 处理，已派发的任务继续运行。关闭期间，额度气泡从 Codex 直接切到聊天，协作副屏隐藏。通过 AGY 工作路由使用 Gemini 或 Claude 时，像素龙娘的工作面板左上角会叠加对应模型的独立透明副屏。

## 许可

代码与一般文档采用 [MIT License](LICENSE)，允许修改、分发及商用，须保留版权声明与许可文本。龙娘图片与派生角色图标不属于 MIT 授权范围，仅用于本项目及其非商业副本的挂件和项目说明展示，商业用途需另行取得相关权利人许可。详见 [角色与图片素材声明](assets/CHARACTER-NOTICE.txt)；上游语录继续按 [语录许可](assets/quotes-LICENSE.txt) 使用。
