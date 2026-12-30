# Spotify 桌面栏

在 Windows 主任务栏上查看正在播放的 Spotify 歌曲和逐行歌词，点击封面右侧的三个按钮即可切换上一首、播放或暂停、切换下一首。Spotify 最小化或收起到系统托盘后，桌面栏仍可使用。

## 开始使用

1. 下载 [SpotifyBar.exe](https://github.com/fatguy0928/spotify-lyrics-taskbar/releases/latest/download/SpotifyBar.exe)。版本记录见[发行页](https://github.com/fatguy0928/spotify-lyrics-taskbar/releases)。
2. 双击运行一次。程序会为当前 Windows 用户启用自动跟随。以后打开 Spotify 桌面客户端时，控制条会自动出现；完全退出 Spotify 后，控制条随之关闭。
3. 在 Spotify 播放一首歌。桌面栏会读取 Windows 媒体会话中的封面、歌名和进度，鼠标停在文字上可查看完整信息。

运行环境为 Windows 10 1809 或更高版本、Windows PowerShell 5.1、.NET Framework 4.8 和 Spotify 桌面客户端。详细面板使用 [Microsoft Edge WebView2 运行时](https://developer.microsoft.com/microsoft-edge/webview2/)。

## 右键打开详细面板

右键单击桌面栏即可打开面板。点击空白处或按 Esc 收起。需要持续查看歌词时，点击右上角的图钉固定面板。

- **同步歌词**随播放进度高亮当前行。歌词出现得太早时点「＋」延后，太晚时点「－」提前，每次调整 0.5 秒。点击「重置」恢复原时间轴。Spotify 允许调整进度时，可拖动进度条或点击歌词跳转。
- **歌词来源**列出当前歌曲在各渠道的匹配结果。点击可用版本，即可切换并记住这首歌的选择。点「恢复自动匹配」可重新按优先级选词。
- **桌面栏设置**可切换深浅色、显示位置、专辑封面，以及第二行显示的同步歌词、歌手或播放进度。

## 给歌词留出更多空间

右键打开「桌面栏设置 → 桌面栏宽度」，选择预设或拖动滑块，面板和任务栏会同步预览。可在 220–640 之间调整，点击加减按钮每次调整 10，键盘方向键每次调整 1。宽度以 Windows 逻辑像素计，默认 301。修改会自动保存，点「恢复默认」即可还原。

加宽只扩展歌名和歌词区域，封面、按钮和高度保持不变。选择「优先靠右」时，桌面栏向左伸展。空位不够时会暂时缩短，面板提示实际宽度，空间恢复后会自动加宽。想始终按设定宽度显示，可选择「任务栏上方」。

<img src="docs/width-preview.png" alt="桌面栏宽度调节子页，使用示例歌曲预览" width="360">

## 找不到歌词或版本不对

1. 打开「歌词来源 → 来源优先级」。默认按网易云音乐、QQ 音乐、酷狗音乐、LRCLIB 的顺序选择匹配的同步歌词。用上下箭头调整顺序，开关可单独停用某个来源。
2. 如果歌名包含附加说明，点击「手动搜歌词」，尝试只输入歌名和歌手。对照歌手和时长选择专辑版或现场版。搜索结果可能缺少可用的时间轴。
3. 有本地歌词时，点击「导入本地 LRC」，选择带有 `[分:秒]` 时间标签、大小不超过 1 MB 的文件。已导入的版本可离线使用。

在线查询默认开启。启用的渠道会收到歌名、歌手或时长，LRCLIB 精确匹配时还会收到专辑名。手动搜索会将输入的关键词发送至已启用的渠道。关闭所有来源即可停用在线查询。各渠道的可用性和曲库覆盖范围可能随服务变化。

## 显示位置和全屏

在「桌面栏设置 → 显示位置」中选择「任务栏空位」「优先靠右」或「任务栏上方」。任务栏空间不足或资源管理器长时间未返回布局时，控制条会显示在任务栏旁边。全屏应用盖住任务栏时，桌面栏会收起。退出全屏后，程序会等任务栏连续可见约 200 毫秒再恢复，减少快速切换时的闪现。

## 隐藏、停用和更新

| 想做什么 | 操作 |
| --- | --- |
| 本次收起控制条，下次启动 Spotify 时恢复 | 右键打开「桌面栏设置 → 本次隐藏桌面栏」 |
| 彻底停用自动跟随 | 右键打开「桌面栏设置 → 关闭自动跟随并退出」 |
| 再次启用，或恢复本次隐藏的控制条 | 双击 `SpotifyBar.exe` |
| 更新版本 | 下载并运行新版 `SpotifyBar.exe`，启动器会接替旧版本并沿用已有设置 |

设置保存在 `%LOCALAPPDATA%\SpotifyBar\preferences.json`，已导入的歌词、手动选择的版本和时间偏移保存在同目录的 `lyrics` 子目录。自动跟随通过当前用户的 Windows 登录启动项 `SpotifyBar` 运行，停用跟随时会移除这项注册。

## 从源码构建

在 Windows 上打开仓库根目录。首次构建会从 NuGet 下载微软 WebView2 SDK 1.0.2903.40，校验 SHA-256 后缓存在 `build` 目录。测试脚本会先构建程序，单独打包时只需运行第二条命令。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\test.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1
```

构建产物为 `build\SpotifyBar.exe`。启动器将界面和运行脚本嵌入同一个可执行文件，发布时分发这个文件即可。

| 要维护的部分 | 源文件 |
| --- | --- |
| 单文件启动器、版本号、自动跟随和更新 | `launcher/Launcher.cs` |
| 任务栏样式、按钮和刷新逻辑 | `src/Bar.xaml`、`src/SpotifyBar.ps1` |
| 右键面板、窗口行为和歌词来源设置 | `src/Panel.html`、`src/PanelHost.cs`、`src/Panel.ps1` |
| Windows 媒体会话、封面及播放命令 | `src/Media.ps1` |
| 任务栏空位、首次显示和全屏判断 | `src/Placement.ps1` |
| 在线歌词匹配、LRC 解析和时间定位 | `src/Lyrics.cs` |
| 构建及回归测试 | `scripts/`、`tests/` |
