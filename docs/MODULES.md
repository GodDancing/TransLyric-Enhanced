# 模块说明

来源标签的定义和完整上游关系见 [上游关系与来源边界](UPSTREAM_LINEAGE.md)。

## `Tweak.xm`

主注入入口。负责 Music 类和方法的 hook、元数据收集、歌词注入、视图层处理、前奏/间奏布局状态机、日志桥接以及原生动画残留状态恢复。官方译文、provider 竞速和播放诊断也在这里接入歌词处理链路。

来源关系：项目骨架来自 `j1ans/TransLyric`；当前 hook、TTML 写入、视图处理和布局状态机为
iOS 本地扩展。AMPP 不提供可直接复用的 iOS 运行时实现。

## `Shared/TLConstants`

统一定义版本号、偏好键、设置 domain、Darwin 通知、日志路径、缓存路径和 Music 偏好快照键。修改包身份或运行路径时应优先改这里。

来源关系：本地独立实现，沿用 TransLyric 项目的 iOS tweak 结构。

## `Shared/TLTranslator`

网易云和 QQ 音乐的搜索、歌词请求、LRC/YRC/QRC 解析、行时间对齐、缓存键生成和翻译结果返回。

来源关系：标题、歌手、时长和版本评分的基础公式及阈值适配移植自 AMPP-Lyrics 的
`DirectLyricsRepository`。候选排名回退也以其为来源，但增加了更严格的时长和歌手保护。搜索
计划、provider 请求、歌词解析、翻译合并、缓存和对齐是本地 Objective-C 实现。

## `Shared/TLLyricsRace`

并行管理 Apple 官方歌词、网易云和 QQ 的请求状态，按用户配置的来源顺序等待短暂宽限期，并
返回首个通过校验的可用结果。较快但非首选的 provider 不会因为其他请求仍在等待而阻塞播放。

来源关系：本地独立实现。

## `Shared/TLTranslationEvidence`

在候选标题、歌手或时长证据不完全一致时，比较 Apple 原始歌词与 provider 歌词的文本和时间线
覆盖率，防止仅凭接近时长接受现场版、错误版本或无关歌曲。

来源关系：本地独立实现。

## `Shared/TLAppleMusicIdentity`

从 Music 模型、URL 和 Now Playing 信息中提取严格的歌曲目录 ID，拒绝专辑 ID、资料库 ID、
厂商 ID 和模糊标识。

来源关系：本地独立实现。

## `Shared/TLAppleLyricsSession`

保存设置页手动填写的 Apple 官方歌词凭据。凭据使用独立本地 plist 和 `0600` 权限，不观察
Music 网络请求，也不会出现在诊断日志中。

来源关系：本地独立实现。

## `Shared/TLDiagnostics`

提供匹配轨迹、TTML 处理状态、当前歌曲元数据和播放诊断快照。诊断按歌曲身份隔离，切歌后不会
把旧请求结果标成当前歌曲。

来源关系：本地独立实现。

## `Shared/TLTTML`

使用 libxml2 解析 TTML，读取歌词行时间、语言和 span 结构，并按普通或 `x-bg` 和声结构注入译文。

来源关系：本地独立实现。它没有复制 AMPP 的 `TtmlInputPolicy`，也不提供相同的输入限制保证。

## `Shared/TLTTMLBuilder`

检测低质量 TTML，从 provider 获取逐字歌词并重建可被 Apple Music 渲染的 TTML。失败时返回原始内容。

来源关系：功能目标与 AMPP 歌词链中的 Desktop Lyrics TTML 转换器相近，但转换、校验、缓存和
Apple TTML 生成是本地 Objective-C 独立实现，不是源码移植。

## `Shared/TLQRC`

解析 QQ QRC 数据，包括自定义 3DES 解密和 zlib 解压。

来源关系：适配移植自 `lyswhut/lx-music-desktop` 的
`src/renderer/utils/musicSdk/tx/qrcDecode.js`（Apache-2.0），不是 AMPP Android 解码类的直接移植。

## `Shared/TLAlbumResolver`

通过 iTunes 区域目录查询本地化标题和歌曲身份，为跨区匹配提供候选。

来源关系：本地独立实现，用于降低 iOS 首次播放和 TTML 重建时的重复搜索。

## `Shared/TLTrackIdentityResolver`

维护标题、歌手、时长和候选身份的归一化与评分逻辑，减少同名歌曲和本地化标题误匹配。

来源关系：本地独立实现，以 Apple Music ID、iTunes 目录和本地化标题作为身份桥接。

## `Shared/TLReservePolicy`

定义前奏、间奏、seek 和动画恢复状态机的纯 C 判定逻辑。该模块可脱离 iOS 运行时进行主机测试。

来源关系：本地独立实现。

## `Shared/TLNativeAnimationInspector.swift`

通过 Swift `Mirror` 只读检查原生动画数组，并在严格条件下清理全部 inactive 的残留引用。该模块不直接解码 Swift 数组内存，也不停止或结束活动动画。

来源关系：本地独立实现，针对 iOS 原生歌词动画问题。

## `Shared/TLSongCacheManager`

扫描并按歌曲去重聚合译文、匹配记录与重建 TTML 缓存，管理单曲独立的翻译来源覆盖列表，并通过 Darwin 通知触发 Music 内存缓存清理。

来源关系：本地独立实现。

## `Shared/TLLogStore`

线程安全的内存环形日志。受 `DebugLogging` 总开关控制，设置面板请求时生成快照。

来源关系：本地独立实现。

## `TransLyricPref`

PreferenceLoader 设置面板。源码目录沿用上游名称，构建产物为 `TransLyricEnhancedPref.bundle`。提供总开关、provider 来源顺序、Apple 凭据、和声样式、按歌曲管理/搜索缓存与单曲翻译来源设置、日志开关及匹配信息/预加载日志工具。

来源关系：目录名来自 `j1ans/TransLyric`；当前 bundle 身份、设置项、缓存和诊断实现为本地扩展。

## `tests`

- `TLReservePolicyTests.c`：布局与恢复状态机测试。
- `TLNativeAnimationInspectorTests.swift`：Swift 反射、对象身份和动画数组清理测试。
- `TLAppleLyricsSessionTests.m`：本地凭据持久化、权限、诊断脱敏和网络 hook 缺失测试。
- `TLAppleMusicIdentityTests.m`：歌曲目录 ID 提取、歧义拒绝和目录身份测试。
- `TLOfficialTranslationTests.m`：官方双语 TTML 的原文、逐词时间和译文保留测试。
- `TLLyricsPipelineTests.m`：provider 竞速、缓存、证据校验、诊断隔离和翻译匹配测试。

## 上游能力对照

| 本地模块 | AMPP 链中的对应能力 | 本项目是否直接使用其代码 |
| --- | --- | --- |
| `TLTranslator` 评分 | `DirectLyricsRepository` | 部分适配移植。 |
| `TLTranslator` 搜索与解析 | Tcrrry-Lyrics-Plugin / Desktop Lyrics | 否，功能参考和本地实现。 |
| `TLTTMLBuilder` | Desktop Lyrics TTML 转换器 | 否，本地独立实现。 |
| `TLTTML` | TTML 注入路径 | 否，本地 libxml2 实现。 |
| `TLQRC` | QQ QRC 解码能力 | 来源为 `lx-music-desktop`，不是 AMPP 解码类。 |

## 修改标识时的检查点

需要同步修改：

1. `control` 中的 `Package`、`Name`、`Maintainer`、`Author` 和 `Conflicts`。
2. `Shared/TLConstants.m` 中的 domain、通知、日志、缓存和偏好快照键。
3. `TransLyricPref/Resources/Info.plist` 的 bundle ID 和 `CFBundleExecutable`。
4. `TransLyricPref/Resources/Root.plist` 的全部 `defaults` domain。
5. PreferenceLoader plist 的 `bundle` 和显示名称。
6. `Makefile` 的 tweak 名称和 filter plist 文件名。
7. `TransLyricPref/Makefile` 的 `BUNDLE_NAME` 与对应目标变量前缀。
8. README 和发布说明。
