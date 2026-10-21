# 上游关系与来源边界

TransLyric Enhanced 是 iOS 平台的独立实现，不是 `tcrrry/AMPP-Lyrics` 的代码 fork，也不运行
`TransLyric_Server`。项目以 `j1ans/TransLyric` 为 iOS 基础，在歌词匹配、逐字歌词和低质量 TTML
重建方面参考了 AMPP 的 Android 歌词增强链，并移植了其中边界明确的部分。

这份文档回答三个问题：

1. 各上游仓库分别负责什么。
2. 本地模块与上游是代码移植、适配、功能参考，还是独立实现。
3. 歌词匹配与 TTML 重建在本地如何实际运行。

## 来源标签

| 标签 | 含义 |
| --- | --- |
| 直接移植 | 核心公式、阈值或代码结构基本按上游翻译，改动集中在语言和类型适配。 |
| 适配移植 | 复用上游算法或处理思路，但为 iOS API、数据结构和本地行为增加了实质调整。 |
| 功能参考 | 解决相同问题或采用相近产品设计，没有把上游模块整体搬入本项目。 |
| 本地独立实现 | 主要由本仓库设计并实现，只在上游方案层面获得启发。 |

这些标签是工程来源说明，不替代许可证判断。具体许可证边界见
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。

## 仓库关系

```text
j1ans/TransLyric (MIT)
  └─ iOS 越狱 tweak 基础
       └─ TransLyric Enhanced (本仓库)
            ├─ iOS hook、视图布局、缓存和诊断：本地扩展
            ├─ 匹配评分：适配移植自 AMPP-Lyrics
            ├─ 低质量 TTML 重建：参考 AMPP 歌词插件链，本地实现
            └─ QRC 解码：适配移植自 lx-music-desktop

Zennmn/AM-plus-plus (GPL-3.0)
  └─ Android Apple Music 宿主增强
       └─ tcrrry/AMPP-Lyrics (GPL-3.0)
            └─ 集成 Tcrrry 歌词增强
                 └─ tcrrry/Tcrrry-Lyrics-Plugin (GPL-3.0)
                      └─ 歌词插件与 TTML 转换/注入引擎
                           └─ 源于 tcrrry/desktop-lyrics

lyswhut/lx-music-desktop (Apache-2.0)
  └─ src/renderer/utils/musicSdk/tx/qrcDecode.js
       └─ Shared/TLQRC.c
```

图中的箭头表示“包含、依赖或提供主要设计来源”，不表示所有项目都属于同一条代码 fork 链。
`j1ans/TransLyric` 与 AMPP 面向不同移动平台，使用不同语言和运行时。

## 仓库角色

| 仓库 | 平台 | 许可证 | 与本项目的关系 |
| --- | --- | --- | --- |
| [j1ans/TransLyric](https://github.com/j1ans/TransLyric) | iOS | MIT | 本仓库的二次开发基础；保留其 MIT 许可证和版权声明。 |
| [tcrrry/AMPP-Lyrics](https://github.com/tcrrry/AMPP-Lyrics) | Android | GPL-3.0 | 歌词匹配评分、provider 匹配流程和 TTML 重建方案的主要参考项目。 |
| [Zennmn/AM-plus-plus](https://github.com/Zennmn/AM-plus-plus) | Android | GPL-3.0 | AMPP-Lyrics 的宿主项目；解释 AMPP 的运行环境，不是本项目的直接依赖。 |
| [tcrrry/Tcrrry-Lyrics-Plugin](https://github.com/tcrrry/Tcrrry-Lyrics-Plugin) | Android | GPL-3.0 | AMPP 中实际提供歌词增强、TTML 转换和注入能力的插件链。 |
| [tcrrry/desktop-lyrics](https://github.com/tcrrry/desktop-lyrics) | Android | 仓库未声明 | Tcrrry 歌词插件的主要来源，提供多来源匹配和逐字歌词产品思路。 |
| [lyswhut/lx-music-desktop](https://github.com/lyswhut/lx-music-desktop) | Electron | Apache-2.0 | `Shared/TLQRC.c` 所适配的 `qrcDecode.js` 来源。 |

`desktop-lyrics` 仓库根目录当前未发现 `LICENSE`，GitHub 也没有识别出仓库级许可证。不能仅因为
AMPP 或 Tcrrry-Lyrics-Plugin 使用 GPL-3.0，就推定 `desktop-lyrics` 的所有代码同样是 GPL-3.0。
在复制其代码前需要继续核实授权；本仓库当前只把它作为产品流程和功能设计来源。

## 模块来源矩阵

| 本地模块 | 本地职责 | 来源关系 | 说明 |
| --- | --- | --- | --- |
| `Tweak.xm` | iOS hook、元数据采集、TTML 注入入口、歌词视图和布局状态机 | 项目骨架来自 TransLyric，当前实现为本地扩展 | AMPP 不提供 iOS hook 代码。 |
| `Shared/TLTranslator` 的评分函数 | 标题、歌手、时长和版本标签评分 | 适配移植 | `TLRankScore`、`TLDurationScore`、`TLPlatformMatchScore` 的基础公式和阈值对应 AMPP `DirectLyricsRepository`。 |
| `Shared/TLTranslator` 的候选回退 | provider 排名回退和弱匹配保护 | 适配移植并收紧 | 比 AMPP 当前逻辑增加更严格的 2 秒时长门槛和歌手强匹配要求。 |
| `Shared/TLTranslator` 的网络与解析 | 网易云/QQ 搜索、歌词请求、LRC/YRC/QRC 解析、对齐和缓存 | 功能参考，本地 Objective-C 实现 | 没有整体移植 AMPP 的 repository 或 Android 网络层。 |
| `Shared/TLTTMLBuilder` | 检测低质量 TTML，获取逐字歌词并重建 Apple TTML | 功能参考，本地独立实现 | 目标与 AMPP 链中的 Desktop Lyrics TTML 转换器相近，但不是该转换器的源码移植。 |
| `Shared/TLTTML` | 使用 libxml2 读取、改写和注入 TTML | 本地独立实现 | 包括行时间、语言、普通译文和 `x-bg` 和声注入。 |
| `Shared/TLQRC` | QQ QRC 自定义 3DES 解密和 zlib 解压 | 适配移植 | 来源是 `lx-music-desktop` 的 `qrcDecode.js`，不是 AMPP 的 Android 解码类。 |
| `Shared/TLTrackIdentityResolver` | 通过 Apple Music ID 或 iTunes 搜索解析跨区歌曲身份 | 本地独立实现 | 为 iOS 元数据和 iTunes 目录增加身份桥接。 |
| `Shared/TLAlbumResolver` | 预解析并复用专辑内歌曲的 provider 身份 | 本地独立实现 | 为 iOS 首次播放和 TTML 重建降低同步搜索成本。 |
| `Shared/TLReservePolicy` | 前奏、间奏、seek 和动画恢复判定 | 本地独立实现 | 纯 C 状态机，可脱离 iOS 运行时测试。 |
| `Shared/TLLogStore` | 内存环形日志和设置页诊断快照 | 本地独立实现 | 不对应 AMPP 模块。 |
| `TransLyricPref` | PreferenceLoader 设置面板 | 目录名沿用 TransLyric，当前实现为本地扩展 | 包名、bundle 名和设置项均已按新包身份调整。 |

## 本地歌词匹配链路

```text
Apple Music 元数据
  → TLTrackIdentityResolver / TLAlbumResolver
  → TLTranslator 生成搜索计划
  → 网易云或 QQ 搜索
  → 标题、歌手、时长、版本标签评分
  → 候选排序与严格回退
  → 请求候选歌词和官方译文
  → 可用性与覆盖率判断
  → 与 Apple Music 行时间对齐
```

关键步骤：

1. 从 `MPModelSong`、`MPNowPlayingInfoCenter` 和 MediaRemote 读取标题、歌手、专辑、时长和
   Apple Music ID。
2. `TLTrackIdentityResolver` 在可用时通过 Apple Music ID 获取目录标题；没有 ID 时通过标题、
   歌手、专辑和时长搜索 iTunes 目录。
3. `TLAlbumResolver` 优先复用已经解析完成的专辑内歌曲身份，减少首次播放时的同步网络等待。
4. `TLTranslator` 生成“标题 + 歌手”“歌手 + 标题”和无歌手查询等计划，并针对短标题扩大结果数。
5. 候选先检查版本标签，再计算标题、歌手和时长分数。严格匹配失败时只允许受限制的 provider
   排名回退。
6. 每个 provider 最多尝试有限个高分候选，并要求歌词可用且存在译文；必要时使用 provider
   规范标题重新搜索同一录音的其他发行 ID。
7. 常规搜索失败后，如果 iTunes 目录给出了不同的本地化标题或歌手，再以该身份执行一次桥接搜索。
8. 最终把 provider 行时间与 Apple Music TTML 行时间对齐。无可靠对应时保留原文，不伪造译文。

翻译请求的 `auto` 策略按网易云、QQ 的顺序尝试，因为这一路径需要官方译文。TTML 重建的
`auto` 策略不同：Apple 已有行时间但缺少逐字时间时优先 QQ QRC；Apple 完全没有时间轴时优先
网易云，因为行级 YRC/LRC 也可能足以建立基础时间轴。

## TTML 获取与重建链路

```text
Apple Music setTTML:
  → TLTTMLBuilder 判断是否为低质量 TTML
  → TLTrackIdentityResolver / TLAlbumResolver
  → 网易云 YRC 或 QQ QRC/LRC
  → TLQRC 解密 QQ QRC
  → 解析并规范化逐行、逐字时间
  → 覆盖率、首尾时间和输出结构校验
  → TLTTMLBuilder 重建 Apple Music TTML
  → TLTTML 注入译文或和声
  → MPModelLyrics -setTTML:
  → 任一步失败时保留原 TTML
```

低质量判定是保守的：没有逐字时间、没有时间轴或存在无时间段落时才进入重建；已经有逐字时间的
Apple TTML 不替换。重建前还会拒绝缺少时长、歌词行过少、provider 只提供行级歌词而 Apple
已经有行级时间、provider 明显截断或覆盖率不足的结果。重建后的 TTML 必须能再次解析，并保留
预期的行级和词级结构，才允许写回 `MPModelLyrics -setTTML:`。

本地 TTML 路径使用 libxml2 和本仓库自己的结构校验，并未逐项复制 AMPP 的
`TtmlInputPolicy`。因此不能把 AMPP 的输入大小、行数或词数限制视为本项目的现有保证。

## 与 AMPP 的功能范围差异

| 能力 | AMPP 歌词链 | TransLyric Enhanced |
| --- | --- | --- |
| 宿主 | Android AM++ / Apple Music | iOS Apple Music 进程 |
| 歌词来源 | QQ、网易云、LRCLIB 等 | 网易云、QQ |
| 原生歌词 | Android 宿主歌词通道 | Apple TTML 与非流式歌词视图 |
| TTML/逐字处理 | 插件化转换与注入引擎 | Objective-C 本地重建和 libxml2 注入 |
| 跨区身份 | 多来源匹配流程 | Apple Music ID + iTunes 目录桥接 |
| 运行时依赖 | AM++、Tcrrry 插件 | 无 AMPP 运行时依赖 |

因此，“参考 AMPP”在本项目中是一个有限表述：它主要指匹配评分、provider 匹配策略和低质量
歌词重建思路。iOS hook、TTML 写入、布局状态机、缓存和设置面板均需在本仓库独立维护。
