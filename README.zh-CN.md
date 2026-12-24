# Apple Music Lyrics

[English](README.md) | [简体中文](README.zh-CN.md)

一款非官方的 macOS 菜单栏应用，用于显示 Music.app 当前歌曲的同步歌词。
应用优先读取 Apple Music 已有的本地缓存；可选的 LRCLIB 备用查询默认关闭。

这是 [Takpap/apple-music-lyrics](https://github.com/Takpap/apple-music-lyrics) 的独立分支。
此分支新增了 Rust 歌词后端、本地 LRC 支持、可选的 LRCLIB 查询和沉浸式歌词控件。
原始应用归功于上游项目。

## 上游演示

https://github.com/user-attachments/assets/0540ded7-f40e-46ad-a44f-2382c24b169a

> [!IMPORTANT]
> 本项目依赖 Music.app 的私有缓存格式，macOS 更新后可能失效。如果不替换
> 数据来源，它不适合直接提交到 Mac App Store。

## 功能

- 原生 AppKit 菜单栏应用，不显示 Dock 图标
- 使用 Apple Music TTML 实现词级卡拉 OK 高亮
- 可选 Core Animation 状态栏逐字高亮动画
- 可调整状态栏宽度，并选择暂停时是否继续显示歌词
- 长歌词在状态项内部滚动，不会持续挤占其他菜单栏图标
- 始终置顶的浮动歌词面板，支持歌词换行动画
- 浮窗支持沉浸和紧凑桌面两种显示模式
- 悬停控制条支持锁定、鼠标穿透，以及按住 `Option` 临时交互
- 点击相邻歌词可跳转播放，并可按数据可用性显示翻译和音译
- 可手动滚动浏览歌词，停止后按行吸附，并自动恢复播放跟随
- 按显示器记忆窗口位置，可配置空间策略，并适配 macOS 26 Liquid Glass
- 全局快捷键：`Control-Option-L` 显示/隐藏，`Control-Option-K` 锁定/解锁
- 全屏播放器支持音量、静音和 AirPlay 控制
- macOS 13 及更高版本支持登录时打开
- 将当前歌词导出为 LRC（逐行/逐字）、SRT 或纯文本，可选包含翻译和音译
- 每日自动检查此分支的 GitHub Releases，也可从菜单手动检查。发布新的正式版本后可选择「查看发布页面」，应用不会自动下载安装
- 切换歌曲后自动重新扫描歌词缓存
- 无第三方 Swift 包、无数据分析、不会提取账户令牌；Rust 后端使用 quick-xml 和 rusqlite。可选 LRCLIB 缺失歌词查询默认关闭

Apple Music 提供带时间信息的 `<span>` 元素，一个 span 可能包含一个或多个
字符。当 span 包含多个字符时，应用会在其时间范围内插值显示高亮进度；Apple
不一定为每个字符单独提供时间戳。

## 工作原理

```text
Music.app --AppleScript--> 歌曲信息和播放位置
    |
    +--本地 CFNetwork 缓存--> Apple Catalog JSON + 词级 TTML
                                      |
                                      v
                              状态栏和浮动歌词
```

应用会读取以下缓存位置：

```text
~/Library/Caches/com.apple.Music/Cache.db
~/Library/Caches/com.apple.Music/fsCachedData/
```

缓存响应通过歌曲名、歌手、专辑和时长进行匹配。缓存数据库始终以只读方式打开。
如果数据库结构无法识别，应用会降级扫描最近的缓存文件。

## 兼容性

- macOS 12 或更高版本
- Music.app
- Music.app 已缓存歌词响应的 Apple Music Catalog 歌曲

本地音乐文件可使用同目录、同名的带时间戳 `.lrc` 文件，例如 `song.mp3` 旁边的
`song.lrc`。优先使用 `~/Library/Application Support/AppleMusicLyrics/Lyrics/`
中的 `<歌手> - <歌名>.lrc`。匹配的 Apple 缓存歌词可补充缺失的翻译和音译，
同时保留本地歌词原文和时间戳。编辑与音乐文件同目录的歌词后，可点击「刷新」。

从源码构建需要 Xcode 26 或更高版本（macOS 26 SDK），以及带 Cargo 的稳定版 Rust 工具链。

## 构建和运行

直接运行 Swift Package：

```bash
./scripts/run.sh
```

创建本地签名的应用包：

```bash
./scripts/package-app.sh
open "dist/Apple Music Lyrics.app"
```

将生成的应用安装到当前电脑：

```bash
ditto "dist/Apple Music Lyrics.app" "/Applications/Apple Music Lyrics.app"
```

### 无法打开下载的应用

发布版本使用 ad-hoc 签名且尚未经过 Apple 公证，因此从浏览器下载后，macOS
可能提示应用“无法验证”或“已损坏”。请先确认应用来自
[此分支的 GitHub Releases](https://github.com/tverma101/apple-music-lyrics/releases)。
发布位置和附带的校验和不能独立证明发布者身份，建议审查源码后本地构建。
如果您已独立确认该下载文件可信并选择继续，macOS 提供以下手动选项：

1. 尝试打开一次 `Apple Music Lyrics.app`，并关闭系统弹出的警告。
2. 打开“**系统设置 > 隐私与安全性**”。
3. 向下滚动到“安全性”，找到 `Apple Music Lyrics.app` 已被阻止的提示。
4. 点击“**仍要打开**”，然后在确认窗口中选择“打开”。macOS 可能要求使用
   Touch ID 或输入管理员密码。

![在隐私与安全性中允许打开 Apple Music Lyrics](static/gatekeeper-open-anyway.png)

完成后应用应能正常启动。重新下载或更新应用后，可能需要再次执行上述操作。

如果没有出现“仍要打开”，或应用仍然无法启动，请从源码本地构建，而不要禁用
macOS 安全检查。同一 GitHub Release 提供的 SHA-256 校验和可检测下载损坏或不一致，
但不能独立验证发布者身份。此分支尚未固定发布者签名身份或更新签名公钥，因此应用
仅检查新版本并打开 GitHub 发布页面供审查，不会自动下载或安装更新。如果需要验证
发布者身份，建议审查并从源码本地构建。Developer ID 签名、Apple 公证和可验证的
更新签名是不同的安全措施；请勿对不信任的应用绕过 macOS 安全检查。

## 自动发布

此分支的维护者可以发布独立版本。推送符合语义化版本格式的 Tag 后，
GitHub Actions 会自动执行发布工作流：

```bash
git tag -a v1.0.0 -m "Release v1.0.0"
git push origin v1.0.0
```

工作流会运行测试，构建同时支持 `arm64` 和 `x86_64` 的 Universal 应用，并将
以下文件上传到 GitHub Release：

- `Apple-Music-Lyrics-<version>-macos-universal.zip`
- `Apple-Music-Lyrics-<version>-macos-universal.dmg`
- `SHA256SUMS.txt`

除非向打包脚本提供 `CODESIGN_IDENTITY`，发布版本默认使用 ad-hoc 签名。
ad-hoc 签名不能替代 Developer ID 签名和 Apple 公证，因此下载的应用仍可能显示
Gatekeeper 警告。

## 权限

首次启动时，请在以下位置允许 Apple Music Lyrics 控制 **Music**：

```text
系统设置 > 隐私与安全性 > 自动化
```

应用通过 macOS 的进程 API 判断 Music.app 是否正在运行，不需要控制
**System Events**。应用也不需要“完全磁盘访问”权限，不会读取 Apple 账户凭据。

### 播放歌曲时显示 Error

首次读取当前歌曲时，macOS 会询问是否允许 Apple Music Lyrics 控制 Music，
请选择“允许”。如果没有出现授权提示，或播放歌曲后仍显示 Error，请检查：

```text
系统设置 > 隐私与安全性 > 自动化 > Apple Music Lyrics > Music
```

如果“自动化”列表中没有 Apple Music Lyrics，请退出应用，在终端执行以下命令，
然后在重新出现的系统授权窗口中选择“允许”：

```bash
tccutil reset AppleEvents local.applemusiclyrics
open "/Applications/Apple Music Lyrics.app"
```

使用 ad-hoc 签名的应用在重新安装或升级后，可能需要重新授权。

## 菜单操作

| 操作 | 说明 |
| --- | --- |
| Show / Hide Floating Lyrics | 显示或隐藏浮动歌词面板（全局 `Control-Option-L`） |
| Lock / Unlock Floating Lyrics | 禁止移动和缩放浮窗（全局 `Control-Option-K`） |
| Click Through Floating Lyrics | 让鼠标操作穿透到下层应用；按住 `Option` 可临时操作浮窗 |
| Refresh Lyrics | 重新扫描 Music.app 的本地歌词缓存 |
| 导出歌词 | 将当前歌词保存为 LRC（逐行/逐字）、SRT 或 TXT，或拷贝到剪贴板；可选包含翻译和音译 |
| Diagnostic Log | 查看、复制诊断日志，或在 Finder 中显示日志文件 |
| Quit Apple Music Lyrics | 退出应用 |

浮动面板的位置、尺寸和显示状态会在下次启动时恢复。

## 诊断日志

应用会在本地记录歌词缓存读取和解析过程：

```text
~/Library/Logs/Apple Music Lyrics/diagnostic.log
```

当日志达到 512 KB 时，旧内容会轮转到 `diagnostic.previous.log`。日志包含应用与
macOS 版本、缓存候选数量、解析结果、当前歌曲名和歌手等排查信息，但不会记录
歌词正文。用户可以从菜单中的 **Diagnostic Log** 查看日志并截图、复制日志，
或在 Finder 中找到文件后发送。分享前可以先查看内容并删除不希望公开的信息。

## 测试

运行确定性的解析器和数据源测试：

```bash
cargo test --locked --manifest-path Backend/Cargo.toml --target-dir .build/rust
./scripts/build-backend.sh
swift test
```

可选的集成测试会使用 Music.app 当前歌曲检查真实的本地缓存。请先播放一首已经
在 Music.app 中显示过歌词的 Catalog 歌曲，然后执行：

```bash
APPLE_MUSIC_CACHE_INTEGRATION=1 \
  swift test --filter AppleMusicCacheIntegrationTests
```

测试数据中不包含受版权保护的真实歌词。

## 项目结构

```text
Sources/AppleMusicLyrics/
  AppMain.swift                         应用入口
  AppDelegate.swift                     轮询和应用状态管理
  NowPlayingService.swift               Music.app AppleScript 集成
  AppleMusicCacheLyricsProvider.swift   缓存索引和歌曲匹配
  AppleTTMLParser.swift                 TTML 行级和词级时间解析
  KaraokeRenderer.swift                 浮动面板高亮渲染
  MenuBarController.swift               状态项和流畅歌词渲染
  FloatingLyricsWindow.swift            浮动歌词面板
  LyricsService.swift                   歌词来源选择和翻译
  Models.swift                          公共数据模型
  AppPreferences.swift                  UserDefaults 设置
  DiagnosticLogger.swift               有大小上限的本地诊断日志
  AppleScriptRunner.swift               AppleScript 执行工具

Tests/AppleMusicLyricsTests/             单元测试和可选集成测试
Resources/AppIcon.png                    应用图标源文件
Resources/AppIcon.icns                   macOS 应用包图标
scripts/run.sh                           Release 构建和直接运行
scripts/package-app.sh                   本地应用包打包
scripts/create-release-artifacts.sh      Universal ZIP 和 DMG 生成
.github/workflows/release.yml            Tag 触发的 GitHub Release 工作流
```

## 已知限制

- Apple 没有通过受支持的公开 MusicKit API 提供歌词正文。
- 私有缓存数据库结构和 JSON 字段可能随时变化。
- Music.app 下载对应响应后，歌词才能显示。
- 缓存缺失时，本应用不会主动下载，只会重新扫描本地缓存。
- 状态栏项目无法使用 MacBook 刘海左侧的应用菜单区域。
- 应用使用本地 ad-hoc 签名，没有经过 Apple 公证。

## 参与贡献

欢迎提交问题和 Pull Request。开发和测试要求请参阅
[CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可证和免责声明

源代码基于 [MIT License](LICENSE) 发布。

歌词和相关元数据的权利归各自权利人所有，不包含在本仓库的开源许可范围内。
本项目与 Apple Inc. 没有隶属、认可或赞助关系。Apple Music 是 Apple Inc. 的
商标。
