# TransLyric Enhanced 维护指南

本文件面向修改本仓库的维护者和代码代理。项目是运行在 Apple Music 进程内的 roothide
iOS tweak，基础来自 `j1ans/TransLyric`，歌词匹配和 TTML 重建参考 AMPP 歌词链。模块来源和
许可证边界以 [docs/UPSTREAM_LINEAGE.md](docs/UPSTREAM_LINEAGE.md) 与
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 为准。

## 固定身份

| 项目 | 值 |
| --- | --- |
| 项目名 | TransLyric Enhanced |
| 维护者 | GodDancing |
| 版本 | `1.0.5` |
| Debian 包 ID | `com.goddancing.translyric` |
| 设置面板 ID | `com.goddancing.translyricpref` |
| Tweak | `TransLyricEnhanced.dylib` |
| 设置 Bundle | `TransLyricEnhancedPref.bundle` |

修改包身份时，至少同步检查 `control`、`Shared/TLConstants`、
`TransLyricPref/Resources/Info.plist`、`TransLyricPref/Resources/Root.plist`、
PreferenceLoader plist 和两个 `Makefile`。

### 版本号同步清单

每次更新版本号（`X.Y.Z`）时，必须同步检查并更新以下全部位置：

1. `control`：`Version:` 字段
2. `Shared/TLConstants.m`：`TLModuleVersion`（`Tweak.xm` 的启动诊断日志直接引用该常量，不要硬编码）
3. `TransLyricPref/Resources/Info.plist`：`CFBundleShortVersionString` 与 `CFBundleVersion`
4. `README.md`：顶部版本徽章与更新日志
5. `CLAUDE.md`：上方“固定身份”表格中的版本号

更新完成后，执行全局检索确认仓库中无旧版本号残留（例如 `git grep "<旧版本号>"`）。

## 环境与构建

先运行环境检查：

```sh
./setup.sh
```

脚本只检查依赖。公开树不附带 Theos、iOS SDK、Apple 私有框架或签名材料。依赖准备好后构建：

```sh
make \
  THEOS=/path/to/roothide-theos \
  PREFERENCES_FRAMEWORK_DIR=/path/to/frameworks \
  clean package
```

构建目标为 iOS 16.5 SDK、最低部署版本 iOS 14.0、`arm64` 和 `arm64e`。Debian 产物输出到
`packages/`，不得提交。

### 构建方案约束（roothide / rootless）

- 每次在已有版本发布后进行新的代码修改并构建前，**必须先按上方清单递增版本号（如 `1.0.0` → `1.0.1`）再构建**，避免覆盖旧版本的 `.deb` 产物。
- 日常小版本更新与测试**默认只构建 `roothide`**（`THEOS_PACKAGE_SCHEME=roothide`，即 `Makefile` 默认值）。
- **只有用户明确要求时**才构建 `rootless`（`THEOS_PACKAGE_SCHEME=rootless`）。
- `.theos/obj/` 不区分打包方案，在 `roothide` 与 `rootless` 之间切换前后必须执行 `make clean`，避免残留目标文件串链。

## 主机测试

布局状态机测试：

```sh
cc -std=c11 -Wall -Wextra -Werror \
  tests/TLReservePolicyTests.c \
  -o /tmp/translyric-reserve-tests
/tmp/translyric-reserve-tests
```

Swift 动画检查器测试：

```sh
xcrun swiftc \
  -module-cache-path /tmp/translyric-swift-module-cache \
  Shared/TLNativeAnimationInspector.swift \
  tests/TLNativeAnimationInspectorTests.swift \
  -o /tmp/translyric-native-inspector-tests
/tmp/translyric-native-inspector-tests
```

## 架构入口

- `Tweak.xm`：Music hook、元数据采集、TTML 替换、歌词视图、布局状态机和诊断桥接。
- `Shared/TLTranslator`：网易云/QQ 搜索、歌词与译文获取、评分、对齐和缓存。
- `Shared/TLTTMLBuilder`：低质量 TTML 判定与逐字歌词重建。
- `Shared/TLTTML`：使用 libxml2 读取、校验和注入译文。
- `Shared/TLQRC`：QQ QRC 解密与解压。
- `Shared/TLAppleLyricsSession`：手动配置的 Apple 官方歌词凭据；只写本地 `0600` 文件。
- `Shared/TLQQSession`：手动配置的 QQ 音乐登录 Cookie（`uin` / `qm_keyst`）与桌面搜索接口请求构造；只写本地 `0600` 文件。
- `Shared/TLAppleMusicIdentity`：从 Music 模型和播放信息中提取严格校验的歌曲目录 ID。
- `Shared/TLLyricsRace`、`Shared/TLTranslationEvidence`：并发 provider 竞速与译文证据校验。
- `Shared/TLDiagnostics`：诊断面板、匹配轨迹和播放诊断快照。
- `Shared/TLTrackIdentityResolver`、`Shared/TLAlbumResolver`：跨区歌曲身份解析。
- `Shared/TLReservePolicy`、`Shared/TLNativeAnimationInspector.swift`：前奏、间奏、seek 和
  原生动画状态恢复。
- `TransLyricPref`：PreferenceLoader 设置面板。

完整处理链见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)，模块职责见
[docs/MODULES.md](docs/MODULES.md)。

## 修改约束

- 保持现有译文注入、低质量 TTML 重建和布局状态机的保守失败策略；无法可靠处理时保留 Apple
  原歌词。
- 不要为了通过单次测试而放宽歌曲时长、歌手、版本标签或 provider 覆盖率门槛。
- 修改 seek、间奏预留或动画恢复时，同时运行两组主机测试，并在真实 roothide 设备上覆盖自然
  播放、回拖、直接 seek 和连续间奏。
- 修改官方译文、身份解析或 provider 竞速时，同时运行 `tests/TLApple*Tests.m`、
  `tests/TLOfficialTranslationTests.m` 和 `tests/TLLyricsPipelineTests.m`。
- 公开版本号使用 `X.Y.Z`；内部 `diag` 编号和检查点编号只用于诊断记录，不拼进 Debian 版本。
- 不提交 `archive/`、调试样本、未脱敏日志、SDK、私有框架、签名材料、`tools/` 或构建产物。
- 不把 Apple 私有头文件、设备标识、版权歌词样本或凭据加入公开树。

## 发布边界

维护者以私人开发树的 `main` 为唯一开发来源；公开 `main` 是经过精确白名单筛选的独立根历史。
公开文件只能通过维护者侧的发布清单和同步脚本进入公开树。发布时只允许显式推送公开
`main:main`，禁止 `--all`、`--mirror` 和 `--tags`，避免把私人 refs 带到公开仓库。

当前本地准备阶段没有联网发布授权。本文件不提供创建远端仓库、配置 remote 或推送的步骤。
