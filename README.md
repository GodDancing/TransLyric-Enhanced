<p align="center">
  <img src="icon_hd.png" alt="TransLyric Enhanced Icon" width="96" />
</p>

<h1 align="center">TransLyric Enhanced</h1>

<p align="center">
  <img src="banner.png" alt="TransLyric Enhanced Banner" width="100%" />
</p>

![platform](https://img.shields.io/badge/platform-iOS%2016.5-2f6f9f)
![arch](https://img.shields.io/badge/arch-arm64%20%7C%20arm64e-2f6f9f)
![jailbreak](https://img.shields.io/badge/jailbreak-roothide%20%7C%20rootless-4f7f5f)
![version](https://img.shields.io/badge/version-1.0.5-7a5c9e)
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

## 1.0.5 更新摘要

- **新增单曲手动搜词与译文替换**：在「管理缓存歌曲」单曲详情页右上角新增「搜索」入口，顶部固定对照当前 Apple Music 曲目（实时拉取封面与元数据，零磁盘缓存），支持按网易云 / QQ 音乐检索、查看匹配率、按需预览并直接替换译文（不影响已有逐字 TTML 与来源覆盖）。
- **新增「单独设置 TTML 来源」**：单曲详情页支持独立指定逐字 TTML 来源（跟随全局 / 网易云 / QQ / Apple 官方 / 关闭并回退 Apple Music 默认），与译文来源解耦。
- **QQ 音乐全面迁移至 `u.y.qq.com` 新接口 & 优先级修复**：废弃已失效的旧 `c.y.qq.com` 搜索与翻译接口，已配置 Cookie 时优先走登录态、未登录自动匿名请求并单次取回原文与译文；同步修复专辑查找忽略翻译源优先级及调整排序后未及时清内存缓存的问题。
- **缓存管理与设置页体验优化**：缓存列表新增红色「无译文」标签与超长标题/详情平滑滚动显示；详情页将来源分别归属展示到「译文」与「逐词」行；设置主页将「翻译缓存」上移至「基本设置」与「歌词质量」之间，并将后台预加载合并进「基本设置」。
- **长歌手名匹配优化**：智能去除歌手名括号附注（保留开头括号艺名）并拆分多歌手协作串，提升含声优/组合名单曲目的网易云与 QQ 音乐搜索命中率。

## 1.0.4 更新摘要

- **修复快速切歌偶发不显示翻译 / 落入大字模式**。
- **无翻译曲目优化加载速度（7 天 TTL）**：确认无可用中文译文的歌曲 7 天内不再次尝试加载，优化加载速度。
- **并发搜寻 & 新增「快速搜寻」开关**：QQ 与网易并发搜寻（`5.0s` 上限）。开启「快速搜寻」后以最快返回结果为准。
- **新增 QQ Music Token 设置 & 双平台接口测试**：新增「QQ Music Token 设置」，支持切换至已登录接口并配置 `uin` / `qm_keyst`；同时新增接口有效性测试按钮。
- **修复 AMLyrics 冷启动元数据污染**：修复与 [AMLyrics](https://github.com/Lessica/AMLyrics) 同时使用时 artist 显示错误，自动清理历史已污染缓存条目。

## 1.0.3 更新摘要

- **兼容 [AMLyrics](https://github.com/Lessica/AMLyrics)**：当与 [AMLyrics](https://github.com/Lessica/AMLyrics) 同时启用时，优先从 `MPAVItem` / `MPModelSong` 恢复真实曲目元数据并解析 `AMLyrics` 改写的 `<歌名> — <歌手>` 格式，避免每句歌词更新 `title` 后触发重复上游请求、异常匹配或界面卡顿。
- **修复缓存列表“正在播放”识别**：通过 Music 进程发布的未污染曲目快照（按 `appleMusicID` / 专辑与时长交叉校验）及 `AMLyrics` 歌手格式解析，在启用 `AMLyrics` 时仍可准确置顶并标记当前正在播放的缓存歌曲。

## 1.0.2 更新摘要

- **跨区身份解析提速**：`TLTrackIdentityResolver` 复用共享 `NSURLSession` 长连接、并发查询多区目录并合并同一 `appleMusicID` 的并发请求，降低冷启动首首歌的 2s 超时率并提升跨区曲目原名命中稳定性。
- **消除单曲专辑名双计分**：`TLIdentitySearch` 在专辑名仅为 `<歌名> - Single/EP` 包装时不再重复计分，防止不同歌手的同名翻唱单曲绕过歌手匹配。
- **全局文字脚本一致性校验**：在 `TLTTMLBuilder` 与 `TLTranslator` 中统一对比 Apple 原歌词与候选歌词的文字脚本分布，通用拦截跨语种翻唱替换原文（如日/韩/中文原曲被英文翻唱劫持），同时保留混语种原曲。

## 1.0.1 更新摘要

- **修复幽灵缓存条目**：跨区身份解析命中或未命中时统一按原始曲目身份记录诊断回执，不再为日文别名额外落盘 `matches/*.json`；缓存列表不再把仅含诊断回执的记录当成独立的“全都未获取”缓存歌曲显示。

## 1.0.0 更新摘要

- **队列后台预加载**：后台监听 `AVQueuePlayer` 与 `MPAVItem`，通过 `MPStoreLyricsRequestOperation` 静默预拉取当前曲目与队列下一首的原生 TTML、译文及逐字歌词缓存，减少首次打开歌词与自动切歌时的等待。
- **无逐字歌词样式**：支持将无逐字歌词伪装为 Word 逐字并注入 `x-bg` 小字译文，提供「逐行亮起（默认）」「逐字亮起」和「关闭」三种模式。
- **无逐字快速回退与持久化标记**：将无逐字歌曲的同步等待上限缩短至 `2.0s`；确认各源均无可用逐字 TTML 后持久化写入标记，后续播放直接跳过网络拉取。
- **缓存歌曲管理优化**：列表置顶当前正在播放的歌曲、精简外层预览并以红色标出「无逐字」；详情页拆分为独立的「歌曲信息」与「缓存信息」（原文 / 译文 / 逐词 / 大小 / 来源）。
- **设置项持久化修复**：在 roothide 下将开关状态与来源排序直接与 `jbroot` 偏好 plist 同步读写，确保开关可正常关闭并立即生效。
- **匹配与目录增强**：补充中国区目录检索与非日区目录标题桥接，优先采纳播放器真实时长，并对 2~5 秒时长差引入歌词与时间轴证据校验。
- **支持按需构建 Rootless**：默认保持 `roothide` 构建，支持通过 `THEOS_PACKAGE_SCHEME=rootless` 按需编译 `rootless` 安装包。

## 功能

- 从网易云音乐、QQ 音乐获取歌词与译文，支持可配置来源排序与单曲独立来源覆盖。
- 解析 Apple Music 官方 TTML 中文译文，按 `am:key` 注入并保留原文、逐词时间和双语结构。
- 并发查询 Apple 官方逐字歌词、网易云和 QQ，按来源顺序选择首个可用结果。
- 支持在设置页手动填写 Apple Music 开发者 Token 和 Media-User-Token；凭据仅保存在本机，
  获取方法见 [Apple Music 网页版 Token 教程](docs/APPLE_MUSIC_WEB_TOKEN.md)。
- 通过 iTunes 区域目录（含中国区与跨区桥接）辅助识别本地化标题、罗马字标题和跨区歌曲身份。
- 同时处理流式 TTML 与非流式歌词文本，按行匹配并注入译文。
- 后台监听 `AVQueuePlayer` 与 `MPAVItem`，通过 `MPStoreLyricsRequestOperation` 静默预拉取当前曲目与队列下一首的原生 TTML、译文与逐字歌词缓存。
- 支持普通样式、`x-bg` 和声样式，以及针对无逐字歌词的伪逐字注入（「逐行亮起」/「逐字亮起」）。
- 当 Apple 歌词没有逐字时间轴时，可尝试用 YRC/QRC 重建 TTML；超时或无可用逐字时保留原始歌词并记录「无逐字」状态以加速后续播放。
- 处理前奏、间奏、回拖重播、点击跳转和 seek 后的歌词预留与原生布局交接。
- 提供按歌曲管理的译文缓存（置顶正在播放歌曲、按歌名/歌手/来源/无逐字状态搜索、单独指定单曲来源、分项查看缓存状态及清除单曲缓存）、日志开关控制以及当前匹配信息诊断。

## 兼容范围

| 项目 | 当前值 |
| --- | --- |
| 开发与真机验证 | iOS 16.5，roothide |
| 最低部署版本 | iOS 14.0 |
| 架构 | `arm64`、`arm64e` |
| 越狱方案 | `roothide`（默认），支持按需构建 `rootless` |
| 注入目标 | Apple Music (`com.apple.Music`) |
| 当前版本 | `1.0.5` |
| 维护者 | GodDancing |

设置入口位于“设置 → TransLyric Enhanced”。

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
- 支持 roothide / rootless 打包的 Theos
- `iPhoneOS16.5.sdk`
- `Preferences.framework` 链接桩
- `ldid` 与 `dpkg`

可先运行 `./setup.sh` 检查当前环境；脚本只报告缺失项，不下载或安装依赖。

通过 `THEOS` 指定 Theos 目录，通过 `PREFERENCES_FRAMEWORK_DIR` 指定包含
`Preferences.framework/Preferences.tbd` 的目录：

**roothide（默认）：**

```sh
make \
  THEOS=/path/to/roothide-theos \
  PREFERENCES_FRAMEWORK_DIR=/path/to/frameworks \
  FINALPACKAGE=1 clean package
```

**rootless（按需构建）：**

```sh
make \
  THEOS=/path/to/roothide-theos \
  PREFERENCES_FRAMEWORK_DIR=/path/to/frameworks \
  THEOS_PACKAGE_SCHEME=rootless \
  FINALPACKAGE=1 clean package
```

产物位于 `packages/` 目录（如 `com.goddancing.translyric_1.0.5_iphoneos-arm64e.deb` 与 `com.goddancing.translyric_1.0.5_iphoneos-arm64.deb`）。

## 安装

1. 根据越狱环境安装对应的 `.deb` 安装包（roothide 为 `iphoneos-arm64e`，rootless 为 `iphoneos-arm64`）。
2. 执行 respring 或重启用户空间。
3. 彻底结束 Music 进程后重新打开。`%ctor` 只在 Music 启动时执行。
4. 进入“设置 → TransLyric Enhanced”，打开总开关并按需选择翻译来源与无逐字歌词样式。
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
6. 和声样式及无逐字歌词样式（「逐行亮起」/「逐字亮起」）下，原文和译文布局正常且区分清晰。
7. 设置页开关可正常开启/关闭；“管理缓存歌曲”能置顶正在播放曲目、标出红色「无逐字」标签并清除单曲缓存。
8. “查看当前匹配信息”或“复制当前播放诊断”能取得最新状态。
9. 配置 Apple 凭据后，官方双语 TTML 保留原文、逐词时间和中文译文。

## 已知限制

- 歌曲匹配依赖标题、歌手和时长，Apple Music 的 Store ID 在部分系统路径中不可用。
- 本地化标题、翻唱、现场版和同名歌曲仍可能匹配错误。
- 队列后台预加载目前仅覆盖当前播放曲目与紧邻的下一首，连续极快切歌时仍可能因元数据更新滞后或请求积压超时而回退原歌词。
- Apple Music 渲染器会忽略部分 TTML 字号和颜色设置，和声样式是当前可用的视觉区分方案。
- Apple 官方译文需要有效的开发者 Token 和 Media-User-Token；Token 过期后需在设置页重新填写。
- 目前只在 iOS 16.5 真机做过完整验证，其他系统版本与 rootless 环境需按需实测。

## 文档

- [开发环境检查](setup.sh)
- [贡献指南](CONTRIBUTING.md)
- [维护者技术指南](CLAUDE.md)
- [Apple Music 网页版 Token 获取教程](docs/APPLE_MUSIC_WEB_TOKEN.md)
- [QQ 音乐网页版 Token 获取教程](docs/QQ_MUSIC_TOKEN.md)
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
