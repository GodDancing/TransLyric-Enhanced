# TransLyric Enhanced

![platform](https://img.shields.io/badge/platform-iOS%2016.5-2f6f9f)
![arch](https://img.shields.io/badge/arch-arm64%20%7C%20arm64e-2f6f9f)
![jailbreak](https://img.shields.io/badge/jailbreak-roothide-4f7f5f)
![version](https://img.shields.io/badge/version-0.9.3-7a5c9e)
![license](https://img.shields.io/badge/license-GPL--3.0-2f6f9f)

TransLyric Enhanced 是面向 Apple Music 的越狱歌词增强插件，由 **GodDancing** 维护。项目基于
[j1ans/TransLyric](https://github.com/j1ans/TransLyric) 二次开发，并在歌词匹配和低质量 TTML
重建方面参考 [tcrrry/AMPP-Lyrics](https://github.com/tcrrry/AMPP-Lyrics) 及其
Tcrrry-Lyrics-Plugin、Desktop Lyrics 上游链。歌曲匹配评分的基础公式和阈值适配移植自 AMPP
的 `DirectLyricsRepository`；QQ QRC 解码适配自 `lx-music-desktop` 的 `qrcDecode.js`。

本项目是 iOS 侧的独立实现，不是 AMPP-Lyrics 的 fork，也不加载 AMPP 或 Tcrrry 插件的运行时。
完整仓库关系、模块来源和许可证边界见
[上游关系与来源边界](docs/UPSTREAM_LINEAGE.md)。

插件优先使用 Apple Music 官方 TTML 中的中文译文，并在没有官方译文时直接请求网易云音乐和
QQ 音乐补充中文译文；歌词质量较低时会并发查找可用的逐字时间轴。它不依赖上游的
`TransLyric_Server`。

## 功能

- 从网易云音乐、QQ 音乐获取歌词与译文，支持自动、网易云、QQ 三种来源策略。
- 解析 Apple Music 官方 TTML 中文译文，按 `am:key` 注入并保留原文、逐词时间和双语结构。
- 并发查询 Apple 官方逐字歌词、网易云和 QQ，按可配置来源顺序选择首个可用结果。
- 支持在设置页手动填写 Apple Music 开发者 Token 和 Media-User-Token；凭据仅保存在本机，
  获取方法见 [Apple Music 网页版 Token 教程](docs/APPLE_MUSIC_WEB_TOKEN.md)。
- 通过 iTunes 区域目录辅助识别本地化标题、罗马字标题和跨区歌曲身份。
- 同时处理流式 TTML 与非流式歌词文本，按行匹配并注入译文。
- 后台监听 `AVQueuePlayer` 与 `MPAVItem`，通过 `MPStoreLyricsRequestOperation` 静默预拉取当前曲目与队列下一首（`items[0..1]`）的原生 TTML、译文与逐字歌词缓存，减少首次打开歌词与自动切歌时的等待。
- 支持普通样式与 Apple Music `x-bg` 和声样式。
- 当 Apple 歌词没有逐字时间轴时，可尝试用 YRC/QRC 重建 TTML；失败时保留原始歌词。
- 处理前奏、间奏、回拖重播、点击跳转和 seek 后的歌词预留与原生布局交接。
- 提供按歌曲管理的译文缓存（支持搜索、单独指定单曲翻译来源及清除单曲缓存）、日志开关控制以及当前匹配信息诊断。

## 兼容范围

| 项目 | 当前值 |
| --- | --- |
| 开发与真机验证 | iOS 16.5，roothide |
| 最低部署版本 | iOS 14.0 |
| 架构 | `arm64`、`arm64e` |
| 注入目标 | Apple Music (`com.apple.Music`) |
| 当前版本 | `0.9.3` |
| 维护者 | GodDancing |

当前构建面向 roothide，不保证在 rootless、palera1n rootful 或其他布局上直接运行。设置入口位于“设置 → TransLyric Enhanced”。

## 包标识

| 标识 | 值 |
| --- | --- |
| Debian 包 ID | `com.goddancing.translyric` |
| 设置面板 ID | `com.goddancing.translyricpref` |
| Tweak | `TransLyricEnhanced.dylib` |
| 设置 Bundle | `TransLyricEnhancedPref.bundle` |
| 日志、通知、缓存前缀 | `com.goddancing.translyric` |

## 构建

公开仓库不包含 Theos、iOS SDK、Apple 私有框架或本地歌词样本。构建前需要自行准备：

- macOS 与 Xcode Command Line Tools
- 支持 roothide 打包的 Theos
- `iPhoneOS16.5.sdk`
- `Preferences.framework` 链接桩
- `ldid` 与 `dpkg`

可先运行 `./setup.sh` 检查当前环境；脚本只报告缺失项，不下载或安装依赖。

通过 `THEOS` 指定 Theos 目录，通过 `PREFERENCES_FRAMEWORK_DIR` 指定包含
`Preferences.framework/Preferences.tbd` 的目录：

```sh
make \
  THEOS=/path/to/roothide-theos \
  PREFERENCES_FRAMEWORK_DIR=/path/to/frameworks \
  clean package
```

产物位于 `packages/com.goddancing.translyric_0.9.3-*_iphoneos-arm64e.deb`。

## 安装

1. 安装生成的 `com.goddancing.translyric_*.deb`。
2. 执行 respring 或重启用户空间。
3. 彻底结束 Music 进程后重新打开。`%ctor` 只在 Music 启动时执行。
4. 进入“设置 → TransLyric Enhanced”，打开总开关并按需选择翻译来源。
5. 如需 Apple 官方译文，按 [Apple Music 网页版 Token 教程](docs/APPLE_MUSIC_WEB_TOKEN.md)
   获取并填入开发者 Token、Media-User-Token 和账号地区。

首次安装默认关闭。

## 真机验证

建议至少检查以下场景：

1. 首次播放一首非中文歌曲，首句译文能正常出现。
2. 有前奏的歌曲首句没有高度塌缩或错位。
3. 间奏结束后，下一句没有多余空白，也没有上下弹跳。
4. 回拖到间奏前一句后，歌词能继续推进，不冻结。
5. 连续播放间奏后的两句，第二句没有额外间隔。
6. 和声样式开启后，原文和译文仍可区分且布局正常。
7. 设置页能显示缓存大小、复制路径并清除缓存。
8. “复制当前播放诊断”能取得最新日志。
9. 配置 Apple 凭据后，官方双语 TTML 保留原文、逐词时间和中文译文。

## 已知限制

- 歌曲匹配依赖标题、歌手和时长，Apple Music 的 Store ID 在部分系统路径中不可用。
- 本地化标题、翻唱、现场版和同名歌曲仍可能匹配错误。
- 队列后台预加载目前仅覆盖当前播放曲目与紧邻的下一首（`items[0..1]`），避免队列较长或快速切歌时触发过多后台请求。
- Apple Music 渲染器会忽略部分 TTML 字号和颜色设置，和声样式是当前可用的视觉区分方案。
- Apple 官方译文需要有效的开发者 Token 和 Media-User-Token；Token 过期后需在设置页重新填写。
- 目前只在 iOS 16.5 真机做过完整验证，其他系统版本需要单独测试。

## 文档

- [开发环境检查](setup.sh)
- [贡献指南](CONTRIBUTING.md)
- [维护者技术指南](CLAUDE.md)
- [Apple Music 网页版 Token 获取教程](docs/APPLE_MUSIC_WEB_TOKEN.md)
- [上游关系与来源边界](docs/UPSTREAM_LINEAGE.md)
- [架构与歌词处理链路](docs/ARCHITECTURE.md)
- [模块说明](docs/MODULES.md)
- [第三方来源与许可证说明](THIRD_PARTY_NOTICES.md)

## 许可证

本项目整体按 GNU General Public License v3.0 分发，完整文本见 [LICENSE](LICENSE)。

项目保留 `j1ans/TransLyric` 的 MIT 许可证文本，并包含适配自 GPL-3.0 项目和 Apache-2.0
项目的代码。第三方归属、原始许可证和修改范围见
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。其中 MIT 文本位于
[licenses/TransLyric-MIT.txt](licenses/TransLyric-MIT.txt)，Apache-2.0 文本位于
[licenses/Apache-2.0.txt](licenses/Apache-2.0.txt)。
