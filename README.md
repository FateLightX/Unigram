# Unigram Portable

这个仓库不保存 Unigram 源码，只保存自动化工作流。工作流每天检查
[TelegramMessenger/Unigram](https://github.com/TelegramMessenger/Unigram) 的默认分支，在上游出现新提交时构建
WinUI 3 免安装、自包含的 x64 版本，并发布到 GitHub Releases。

## 触发方式

- 定时任务：每天 `09:15`（Asia/Shanghai，`01:15 UTC`）。
- 手动触发：Actions 页面运行 `Build Unigram Portable`，可选择 `force` 重新构建当前提交并覆盖已有 Release。

工作流以 `Telegram.Msix/Package.appxmanifest` 的上游版本号（四段式）作为版本，发布 Tag 为
`portable-auto-<upstream-version>`。如果该 Tag 对应的 Release 已经存在，则跳过构建；
同一上游版本有更新提交时使用 `force=true` 重新构建并覆盖该版本 Release。

## 必需的 Secrets

在仓库 `Settings -> Secrets and variables -> Actions` 中添加：

| Secret | 是否必需 | 说明 |
| --- | --- | --- |
| `TELEGRAM_API_ID` | 是 | 在 <https://my.telegram.org/apps> 注册应用获得的数字 API ID |
| `TELEGRAM_API_HASH` | 是 | 对应应用的 API Hash |
| `TELEGRAM_APP_CHANNEL` | 否 | 可选的 Telegram 频道用户名，不带 `@` |

未配置 `TELEGRAM_API_ID` 和 `TELEGRAM_API_HASH` 时，工作流会在开始编译前明确失败。它们只用于写入构建目录中的
`Telegram/Constants.Secret.cs`，不会保存到本仓库。

配置完成后，可以在 Actions 页面手动运行一次 `Build Unigram Portable` 生成首个 Release；后续由每日定时任务检查上游更新。

## 工作流程

1. `check` 任务读取上游最新提交的 `Telegram.Msix/Package.appxmanifest` 版本号，并检查本仓库是否已有 `portable-auto-<upstream-version>` Release。
2. `build` 任务只在有新提交时运行，使用 GitHub 托管的 `windows-2025` Runner 拉取该精确提交及子模块。
3. 构建前恢复 `vcpkg`、TDLib、定制 WinUI XAML 和 NuGet 缓存；构建完成后立即保存缓存，减少后续运行时间。
4. 编译本地启动器 `Telegram.exe`，并通过上游脚本构建未打包的 WinUI 3 版本：
   - 在构建前修改托管层和原生层的数据根目录，并执行严格校验；上游文件结构变化时直接失败
   - `Bootstrap.ps1 -Arch x64 -Target windows`
   - `Build.WinUI.ps1 -Platform x64 -Configuration Release -Unpackaged`
5. 将启动器、`app\` 程序目录和更新脚本打包为 `Unigram-Portable-x64.zip`，同时生成 `.sha256` 和 `version.json`。
6. `release` 任务使用独立的 `contents: write` 权限创建或更新 GitHub Release；执行上游构建代码的 `build`
   任务没有任何仓库写权限。

## 产物说明

- 文件名：`Unigram-Portable-x64.zip`
- 目录结构：根目录启动器 `Telegram.exe`、程序本体 `app\Telegram.exe`、用户数据 `Data\`
- 解压后直接运行根目录的 `Telegram.exe`，它会先检查更新再启动应用
- 最多每 6 小时检查一次最新 `portable-auto-*` Release；发现新版本后下载 ZIP、校验 SHA256，并只替换 `app\`
- 更新时保留 `Data\` 和 `app\Telegram.exe.WebView2`，失败会自动回滚旧 `app\`
- 更新日志位于 `Data\update.log`，检查状态位于 `Data\update-state.json`
- 自带 Windows App SDK 和 VC++ Runtime，不需要安装 MSIX
- 这是文件夹形式，不是单文件 EXE
- 数据保存在根目录的 `Data\LocalState`、`Data\LocalCache` 和 `Data\TempState`
- 必须从有写权限的目录运行；应用偏好仍保存在用户注册表
- 每次编译前和编译后都会核查本地数据路径补丁，补丁失效时构建直接失败
- 目前只构建 x64；上游文档和 Runner 都只将 x64 作为当前验证路径

旧版 `portable-local-*` 没有内置更新器，需要手动下载一次新版 `portable-auto-*` 压缩包，并把原 `Data\` 放到新版根目录。

## 构建时间与缓存

首次构建需要从源码编译定制 `Microsoft.ui.xaml.dll`、TDLib 和应用本体，耗时可能很长；标准
GitHub-hosted Windows Runner 的单任务上限为 6 小时，本工作流设置为 350 分钟。定制 WinUI、TDLib 和 vcpkg
产物在 `Bootstrap.ps1` 成功后就保存缓存，即使后续应用编译失败，重跑也不需要从零重编这些依赖。

该仓库的 Release 产物来自上游源码，遵循上游的 GPL-3.0 许可证；每个 Release 的说明中都附带对应上游提交的源码链接。
