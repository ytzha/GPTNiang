# GPT 龙娘

Windows 像素龙娘挂件。从 GPT-Niang 的 Windows 版本发展而来，独立维护。

- 点龙娘查看 Codex 和反重力额度。气泡或右键菜单可打开控制面板，查看当前任务以及按项目统计的 Token、任务数和用时。
- 像素龙娘会随任务切换动作，也会回应点击、拖动和闲置。右键菜单可调整人物和气泡大小、音量及窗口跟随。
- 完成提醒和待回答提醒可带你回到 Codex。语录可从右键菜单打开和编辑。

## Windows 安装和更新

首次安装时，解压整个 Windows ZIP，运行顶层的 `安装GPT娘.cmd`。需要 Node.js 20 或以上和 Codex 桌面应用。

已安装的 1.3.30 使用原有安装路径及设置。首次切换到独立版应走现有安装的本地事务升级流程。切换后，从右键菜单选择「更新 → 从本地 ZIP 更新…」，并把同一次发布的 `SHA256SUMS.txt` 与 ZIP 放在同一目录。

## 开发

在 `gpt-niang-usage/` 目录运行 `node --test tests/*.test.mjs`。Windows WPF 测试可运行 `powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File tests/run-windows-tests.ps1`。

从本仓库根目录运行 `python build-windows.py`，在 `dist/` 生成 Windows ZIP 和校验清单。

## 致谢与许可

保留 GPT-Niang 作者 T7moris 和原项目贡献者的工作。代码保留原 MIT 版权声明，角色素材和语录沿用各自的来源说明和许可。 [代码许可](LICENSE) · [像素龙娘素材来源](gpt-niang-usage/assets/pixel-dragon/SOURCE.md) · [角色与图片素材声明](gpt-niang-usage/assets/CHARACTER-NOTICE.txt) · [语录许可](gpt-niang-usage/assets/quotes-LICENSE.txt)
