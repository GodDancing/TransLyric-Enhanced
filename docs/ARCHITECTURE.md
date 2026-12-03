# 架构说明

## 总览

TransLyric Enhanced 运行在 Apple Music 进程内，主要流程如下：

1. 从 `MPModelSong`、`MPNowPlayingInfoCenter` 和 MediaRemote 收集标题、歌手、时长等元数据。
2. 通过 iTunes 区域目录和本地化标题候选解析歌曲身份。
3. 并发查询 Apple 官方逐字歌词、网易云音乐和 QQ 音乐，按来源顺序获取 LRC、YRC、QRC、
   官方译文或逐字时间轴。
4. 将 provider 时间轴与 Apple Music 歌词行对齐。
5. 对 TTML 路径直接改写并注入译文；对非流式歌词在文本测量和渲染入口追加译文。
6. 将可复用的歌词、译文和重建 TTML 写入本地缓存。

所有网络请求都在后台队列执行。主线程只负责读取已经可用的结果，避免首次播放时阻塞 Music。

## 上游边界

本项目的 iOS 项目基础来自 `j1ans/TransLyric`。歌词匹配评分和低质量歌词重建参考
`tcrrry/AMPP-Lyrics`，而 AMPP 的歌词能力又来自 `Tcrrry-Lyrics-Plugin` 和 Desktop Lyrics 上游链。
这些 Android 项目没有被链接或加载，本项目也不属于它们的代码 fork。

本地只使用 Apple 原生 TTML、网易云 LRC/YRC 和 QQ LRC/QRC。AMPP 支持的 LRCLIB、AMLL、
Lunabeat、AM-Lyrics 等来源不在当前范围内。来源标签、模块矩阵和许可证边界见
[上游关系与来源边界](UPSTREAM_LINEAGE.md)。

## 歌词匹配链路

```text
Apple Music 元数据
  → TLTrackIdentityResolver / TLAlbumResolver
  → TLTranslator 生成搜索计划
  → 网易云或 QQ 搜索
  → 标题、歌手、时长、版本标签评分
  → 候选排序与受限制的排名回退
  → 请求歌词和官方译文
  → 可用性与覆盖率判断
  → 与 Apple Music 行时间对齐
```

身份解析优先使用 Apple Music ID 和 iTunes 目录。没有直接 ID 时，标题、歌手、专辑和时长共同
参与身份搜索。常规 provider 搜索失败后，本地化目录标题可以触发一次身份桥接重试。

翻译请求的 `auto` 策略先网易云、后 QQ，因为该路径要求候选同时具有可用歌词和官方译文。
TTML 重建的 `auto` 策略按 Apple 歌词质量决定 provider 顺序：Apple 已有行级时间时优先 QQ QRC
以补足词级时间；Apple 完全没有时间轴时优先网易云，因为行级 YRC/LRC 也可能满足重建需求。
`TLLyricsRace` 允许较快的可用 provider 在短暂优先级宽限期后先返回，避免较慢的首选来源拖住
首次播放。

### Apple 官方译文

`TLAppleMusicIdentity` 只接受歌曲目录 ID，拒绝专辑、资料库和不透明标识。`TLAppleLyricsSession`
读取用户在设置页手动填写的开发者 Token、Media-User-Token 和账号地区，不观察或改写 Music 的
网络请求。凭据保存在独立的本地 plist 中，权限为 `0600`，诊断只暴露是否可用和账号地区。

官方响应中的中文译文按 `am:key` 映射到原始段落。`TLTTML` 将译文追加到原行，保留原始文本、
逐词 span 和 `begin`/`end` 时间；没有匹配 ID 或译文时返回空结果，让调用方继续使用 provider
路径。`TLTranslationEvidence` 在时长接近但标题/歌手证据不足时，用原始歌词文本和时间线覆盖率
判断候选是否可信。

## 两条歌词路径

### 流式 TTML

入口是 `MPModelLyrics -setTTML:`，实际顺序如下：

1. `TLTTMLBuilder` 判断 TTML 是否缺少词级时间或完整时间轴。
2. 低质量且功能开启时，并发通过身份解析和 provider 匹配获取 Apple 官方逐字歌词、YRC 或 QRC。
3. QQ QRC 由 `TLQRC` 解密和解压，随后转换为本地逐行、逐词结构。
4. 只有 provider 覆盖率、首尾时间和重建输出通过校验时才替换原 TTML。
5. `TLTTML` 读取最终 TTML 的行时间和语言，注入普通译文或 `x-bg` 和声。
6. 任一步失败时调用原始 `setTTML:`，保留 Apple 原歌词。

### 后台队列 TTML 与翻译预加载

`Tweak.xm` 在后台监控 `AVQueuePlayer` 与 `MPAVItem` 的绑定关系，仅读取音乐播放器的 `items[0]`（当前曲目）和 `items[1]`（下一首），并按以下路径静默预热缓存：

1. 直接从 `MPAVItem` 及其模型对象提取独立元数据（歌名、歌手、专辑、时长与 `adamID`），不读取全局 Now Playing，防止与当前正在播放曲目串台。
2. 对带有效 `adamID` 的曲目，通过 `MediaPlayer.framework` 的 `MPStoreLyricsRequestOperation` 在后台队列直接取回原生 TTML（绕开 `MPModelLyrics -setTTML:`），并校验时间戳与歌曲时长一致。
3. 预加载阶段将原版 TTML 注册到 `TLTranslator` 的参考歌词，触发译文后台预拉取，并在需要时调用 `TLTTMLBuilder +prefetchReplacementForTTML:...` 仅写入构建缓存，不修改正在播放曲目的诊断状态。
4. 对无 `adamID` 的本地导入曲目，直接以曲目元数据触发 `TLTranslator` 预取。

### 非流式歌词

部分歌曲使用 `MusicCoreUI.Lyrics` 和 `MusicTextContentView`，没有可直接改写的 TTML。插件在文本测量与渲染阶段按行查找译文，并处理 Apple Music 将多句歌词合并成一个 label 的情况。

## 布局状态机

歌词页涉及三类预留：

- 前奏后的第一句和声行高度。
- 间奏后的目标歌词行高度。
- seek、回拖重播和点击跳转后的状态重建。

间奏路径优先请求 Music 自己重新测量和排版，避免直接写 `frame`、`contentSize` 或 `contentOffset`。当原生动画状态因残留 inactive animator 而无法结束时，只在严格条件下清理已确认无活动动画的数组，并恢复 `isAnimating`。这条逻辑用于修复 seek 到间奏前一句后的冻结，不能无条件结束正在运行的动画。

## 缓存与诊断

- 缓存根目录：roothide `jbroot()` 下的 `/var/mobile/Library/Caches/com.goddancing.translyric/`。
- 译文缓存：`translations/<sha1>.json`。
- 重建 TTML：`translations/ttml/<sha1>.ttml`。
- 预加载日志：缓存根目录下的 `preload.log`，上限 1 MB，超出后保留最后 512 KB。
- 内存日志通过 Darwin 通知桥接到设置面板，也会镜像到 Music 的偏好快照。
- 匹配诊断按歌曲元数据隔离，避免切歌后旧请求覆盖当前播放信息。

缓存内容都可以重新生成，清除缓存不会影响插件设置。

## 线程模型

- 主线程：Music hook、视图状态、布局交接。
- 翻译队列：搜索、网络请求、解析、对齐和缓存读写。
- 队列预加载与 TTML 拉取队列：防抖检查 `AVQueuePlayer` 前两项，并限制 `MPStoreLyricsRequestOperation` 并发数为 2。
- provider 竞速队列：Apple、网易云和 QQ 并行请求，由 `TLLyricsRace` 汇总首个可用结果。
- 专辑解析队列：iTunes 区域目录查询。
- 日志队列：串行写入 `preload.log`。

## 兼容约束

- 当前只支持 roothide 路径解析。
- 依赖私有 Apple Music 类和 Swift 运行时布局；系统升级后需要重新验证。
- 不保证 rootless 或 rootful 越狱可直接使用。
