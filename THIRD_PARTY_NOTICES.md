# 第三方来源与许可证说明

本文件记录当前源码的已知来源、归属和许可证边界，不是法律意见。TransLyric Enhanced 整体按
GPL-3.0 分发，同时保留下列第三方代码和材料的原始许可证声明。

## 来源关系概览

| 项目 | 许可证 | 与本项目的关系 |
| --- | --- | --- |
| [j1ans/TransLyric](https://github.com/j1ans/TransLyric) | MIT | 本仓库的 iOS 二次开发基础。 |
| [tcrrry/AMPP-Lyrics](https://github.com/tcrrry/AMPP-Lyrics) | GPL-3.0 | 匹配评分、provider 匹配和低质量 TTML 重建的主要参考项目。 |
| [Zennmn/AM-plus-plus](https://github.com/Zennmn/AM-plus-plus) | GPL-3.0 | AMPP-Lyrics 的 Android 宿主项目。 |
| [tcrrry/Tcrrry-Lyrics-Plugin](https://github.com/tcrrry/Tcrrry-Lyrics-Plugin) | GPL-3.0 | AMPP 中负责歌词增强、TTML 转换和注入的插件链。 |
| [tcrrry/desktop-lyrics](https://github.com/tcrrry/desktop-lyrics) | 仓库未声明 | Tcrrry 歌词插件的主要来源和产品流程参考。 |
| [lyswhut/lx-music-desktop](https://github.com/lyswhut/lx-music-desktop) | Apache-2.0 | `Shared/TLQRC.c` 所适配的 `qrcDecode.js` 来源。 |

## j1ans/TransLyric

- 来源：https://github.com/j1ans/TransLyric
- 许可证：MIT
- 关系：本仓库基于该项目进行 iOS 二次开发。
- 许可证副本：`licenses/TransLyric-MIT.txt`。
- 范围：MIT 声明适用于该项目原始部分，不自动覆盖后来加入的第三方移植代码。

## tcrrry/AMPP-Lyrics

- 来源：https://github.com/tcrrry/AMPP-Lyrics
- 许可证：GPL-3.0
- 关系：功能设计、provider 匹配流程和跨平台歌词处理思路的参考项目。
- 代码关系：`Shared/TLTranslator.m` 的标题、歌手和时长评分公式及阈值适配移植自
  `DirectLyricsRepository`；候选回退逻辑针对 iOS 做了额外收紧。这里没有整体移植
  `DirectLyricsRepository`。
- 运行关系：本项目不加载 AMPP-Lyrics，也不依赖其 Android 运行时。

AMPP-Lyrics README 明确说明其基于 `Zennmn/AM-plus-plus`，歌词增强由
`Tcrrry-Lyrics-Plugin` 提供，并源于 `Desktop Lyrics`。这解释了 AMPP 歌词能力的上游结构，
但不表示 TransLyric Enhanced 与这些 Android 项目构成同一条代码 fork 链。

## Zennmn/AM-plus-plus

- 来源：https://github.com/Zennmn/AM-plus-plus
- 许可证：GPL-3.0
- 关系：AMPP-Lyrics 的 Android Apple Music 宿主项目，是本项目理解 AMPP 运行时边界的上游背景。
- 代码关系：本仓库没有复制或链接该项目的宿主代码。

## tcrrry/Tcrrry-Lyrics-Plugin

- 来源：https://github.com/tcrrry/Tcrrry-Lyrics-Plugin
- 许可证：GPL-3.0
- 关系：AMPP 中实际提供多来源匹配、逐字歌词、TTML 转换和注入的插件链。
- 代码关系：本项目参考其公开的产品和流程设计，但没有把该插件整体移植到 iOS。

## tcrrry/desktop-lyrics

- 来源：https://github.com/tcrrry/desktop-lyrics
- 许可证：仓库根目录当前未发现 `LICENSE`，GitHub 未识别仓库级许可证。
- 关系：Tcrrry 歌词插件的主要来源，提供 QQ、网易云、LRCLIB、逐字歌词和跨语言匹配等产品思路。
- 当前边界：本仓库只把它作为功能设计和流程参考，没有把其 Android/Kotlin 代码整体移植进来。

仓库没有声明许可证不等于允许任意复制。后续如果直接复用其代码、资源或大段实现，必须先确认
授权和分发条件。

## lyswhut/lx-music-desktop

- 来源：https://github.com/lyswhut/lx-music-desktop
- 许可证：Apache-2.0
- 相关文件：`src/renderer/utils/musicSdk/tx/qrcDecode.js`
- 关系：`Shared/TLQRC.c` 是该 QRC 解码逻辑的 C/Objective-C 适配移植，包含 QQ QRC 的非标准
  3DES 表和 zlib 解压流程。
- 许可证副本：`licenses/Apache-2.0.txt`。
- 注意：该实现不是 AMPP `QqQrcDecoder.java` 的直接移植；QRC 算法本身继续追溯到 QQ 音乐
  原生解码行为。

`Shared/TLQRC.c` 已针对本项目的数据结构、解密入口和错误处理进行了修改。分发时应保留
Apache-2.0 许可证文本、版权和归属信息，并说明这些本地修改。

## 当前许可证结构

当前公开项目同时包含：

- `j1ans/TransLyric` 的 MIT 原始部分。
- 从 GPL-3.0 项目适配的匹配评分实现。
- 从 Apache-2.0 项目适配的 QRC 解码实现。

公开分发采用以下结构：

1. 项目整体使用根目录的 GPL-3.0 `LICENSE`。
2. `j1ans/TransLyric` 的 MIT 许可证和版权声明保留在 `licenses/TransLyric-MIT.txt`。
3. `lyswhut/lx-music-desktop` 的 Apache-2.0 许可证保留在 `licenses/Apache-2.0.txt`。
4. 各模块的来源和修改范围记录在本文件及 `docs/UPSTREAM_LINEAGE.md`。
5. `desktop-lyrics` 当前只作为功能设计参考；若后续复制其代码或资源，需要先确认授权。

修改包名、README、维护者署名或构建配置不会改变原始代码的许可证义务。

## Apple 私有接口

项目使用 Apple Music、MediaPlayer、MediaRemote 和 MusicCoreUI 的私有类、方法与运行时布局。
项目与 Apple 无关联，不包含 Apple 的 SDK 或 Apple Music 应用资源。系统升级可能使 hook 或布局
逻辑失效。

## 第三方服务

项目运行时会请求网易云音乐、QQ 音乐和 iTunes 搜索接口。使用和分发时应遵守对应服务的条款、
访问限制和当地法律。项目不保证这些接口长期可用。
