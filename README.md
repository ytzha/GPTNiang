# GPTNiang · GPT 龙娘

GPT 龙娘是一个 Windows 像素桌面挂件。点她能看 Codex 和反重力的剩余额度，打开控制面板能看正在跑的任务和各项目的 Token 用量。任务开始时她会操作工作面板，闲下来久了会到沙发上打盹。

## 像素动作

预览取自挂件实际使用的 192 × 192 像素原帧。

| 待机 | 站姿工作 | 坐姿工作 |
| --- | --- | --- |
| <img src="https://raw.githubusercontent.com/ytzha/GPTNiang/main/docs/animations/idle.gif" width="192" alt="龙娘待机"> | <img src="https://raw.githubusercontent.com/ytzha/GPTNiang/main/docs/animations/working-standing.gif" width="192" alt="龙娘站着操作工作面板"> | <img src="https://raw.githubusercontent.com/ytzha/GPTNiang/main/docs/animations/working-seated.gif" width="192" alt="龙娘坐着操作工作面板"> |
| 空闲时循环播放待机动作。 | 识别到工作任务时，可切到站姿操作面板。 | 工作时也会选用坐姿。坐姿有左、中、右三个点击位置。 |

| 轻点回应 | 拖动 | 沙发打盹 |
| --- | --- | --- |
| <img src="https://raw.githubusercontent.com/ytzha/GPTNiang/main/docs/animations/click.gif" width="192" alt="点一下龙娘后的轻跳"> | <img src="https://raw.githubusercontent.com/ytzha/GPTNiang/main/docs/animations/drag.gif" width="192" alt="拖动中轻轻悬空的龙娘"> | <img src="https://raw.githubusercontent.com/ytzha/GPTNiang/main/docs/animations/sleep.gif" width="192" alt="龙娘在沙发上打盹的呼吸动画"> |
| 轻点时跳一下，再回到待机或工作。 | 拿起时轻轻悬空，放下后恢复原有状态。 | 持续空闲约 45 秒后入睡。点击、拖动或开始工作会把她唤醒。 |

工作状态由本机 Codex 任务和可用的桌面会话状态驱动。预览中的轻点动作会循环展示，挂件里每次轻点只播放一次。 [动作清单](gpt-niang-usage/assets/pixel-dragon/animations.json)

## 额度、控制面板和提醒

### 点一下看额度

点龙娘先看 **Codex** 剩余额度。气泡按已登录账号实际返回的窗口显示剩余百分比和重置时间，常见的是 5 小时和每周额度。悬停可以看更完整的时间和数值，气泡右上角的刷新按钮用来重新查询当前额度。

气泡开启时再次点角色或气泡，会切到反重力额度，再切到语录。关闭「反重力联动」后，Codex 额度直接切到语录。

### 控制面板

从额度气泡右上角的面板按钮，或右键菜单里的「控制面板」打开。

- **账号额度**显示 Codex 和反重力各自的余额及重置时间。
- **当前任务**显示能识别到的运行任务。点进详情可看模型、开始时间、用时、工作目录和有记录的派发来源。
- **项目用量**按今天、近 7 天、近 30 天查看 Token、任务数和用时，可按平台筛选。任务详情可查看已有的输入、缓存、输出和推理 Token。

项目统计基于本机可读的 Codex 日志与反重力路由记录。面板时间和统计日界使用北京时间，桌面额度气泡的重置时刻使用 Windows 本地时间。

### 回答结束和待回答提醒

- **有问题等你回答**会在识别到 Codex 等待用户填写时弹出，默认开启。
- **回答结束提醒**可在右键菜单中开启，默认关闭。

出现提醒后点气泡，可以唤起 Codex 主窗口，最小化时也会尝试恢复。气泡只显示简短的状态提示。

### 反重力联动

用本机已安装并登录的 Antigravity CLI 读取 **Gemini** 和 **Claude / GPT** 两组额度。兼容的本机派发路由标记了 Gemini 或 Claude 任务时，工作面板会显示对应的协作副屏。

关闭右键菜单中的「反重力联动」，会隐藏反重力额度、任务、项目用量和协作副屏。再次开启可以恢复查看本机保留的记录。

## 外观、语录和声音

| 功能 | 在哪里调 |
| --- | --- |
| 人物大小、气泡大小 | 「外观设置」里可分别调整，范围为 60%–250%。 |
| 窗口跟随、桌面位置 | 「显示与位置」可选仅跟随 Codex 窗口或在桌面自由拖动。桌面模式支持置顶，位置可恢复到右下角。 |
| 换一句台词、编辑语录 | 右键菜单打开或编辑。自定义台词保存在本机。 |
| 点击音效、月铃拟声 | 「声音与点击」可调内置点击音效的音量或关闭声音。语录拟声和任务完成拟声有各自的开关。 |

## 安装和更新

需要 Windows、Codex 桌面应用和 Node.js 20 或以上。控制面板在运行环境提供 `node:sqlite` 时可额外读取任务索引。

1. 使用对应版本的 Windows 安装包，或从 GitHub 的「Code → Download ZIP」下载源码。在解压后的源码根目录用 Python 3.9 或以上运行 `python build-windows.py`，即可在 `dist/` 生成安装 ZIP 和 `SHA256SUMS.txt`。
2. 首次安装时，把 ZIP 完整解压到准备长期使用的目录，运行顶层的 `安装GPT娘.cmd`。用同目录的 `打开GPT娘.cmd` 启动，用 `停用GPT娘.cmd` 停用。
3. 已安装的独立版可从右键菜单选择「更新 → 从本地 ZIP 更新…」。把该版本的 ZIP 和 `SHA256SUMS.txt` 放在同一目录，更新器会校验完整性并在挂件空闲时安装，失败会尝试恢复上一版。

如果已有 1.3.30 等独立版之前的安装，首次切换时沿用原安装路径和现有的本地事务升级流程。

安装后也会登记 Codex 的只读 MCP 工具 `get_codex_usage`。它查询已登录 Codex 的套餐和额度时间窗，返回已用、剩余百分比及可用的北京时间重置时刻。 [更新记录](更新记录.md)

## 开发

在 `gpt-niang-usage/` 目录运行 Node.js 测试或 Windows WPF 测试。

```powershell
node --test tests/*.test.mjs
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File tests/run-windows-tests.ps1
```

安装器、窗口跟随、额度查询和控制面板的文件入口见技术说明。 [Windows 插件说明](gpt-niang-usage/README.md)

## 致谢与许可

本项目从 T7moris 与贡献者维护的 GPT-Niang Windows 版本发展而来，现在以 GPTNiang 独立维护。角色参考来自 ZipZipPipe。代码和文档采用 MIT 许可，角色图与语录遵循各自的来源及许可说明。 [上游项目](https://github.com/T7moris/GPT-Niang) · [代码许可](LICENSE) · [像素素材来源](gpt-niang-usage/assets/pixel-dragon/SOURCE.md) · [角色与图片素材声明](gpt-niang-usage/assets/CHARACTER-NOTICE.txt) · [语录许可](gpt-niang-usage/assets/quotes-LICENSE.txt)
