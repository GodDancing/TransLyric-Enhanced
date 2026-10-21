# 贡献指南

TransLyric Enhanced 是面向 roothide iOS 16.5 的 Apple Music 歌词增强 tweak。提交修改前，请先
确认问题属于当前支持范围，并阅读 [架构说明](docs/ARCHITECTURE.md)、[模块说明](docs/MODULES.md)
和 [上游关系与来源边界](docs/UPSTREAM_LINEAGE.md)。

## 开发环境

运行：

```sh
./setup.sh
```

脚本只检查 macOS、Xcode Command Line Tools、Theos、iOS 16.5 SDK、Preferences framework
link stub、`ldid`、`dpkg` 和 `dpkg-deb`。它不会下载依赖、安装软件或修改系统。公开仓库不包含
Theos、SDK、Apple 私有框架、签名材料或本地调试样本。

环境变量和完整构建命令见 [README.md](README.md) 与 [CLAUDE.md](CLAUDE.md)。

## 开发流程

维护者以私人开发仓库的 `main` 为唯一开发来源。公开 `main` 是独立根历史，只接收发布清单中的
精确文件，不接受私人历史合并或 cherry-pick。

公开文件发生变化时，维护者需要：

1. 在私人 `main` 完成开发、测试和提交。
2. 检查精确白名单是否只包含可公开文件。
3. 运行维护者侧的同步脚本 dry-run，再单独审查公开树。
4. 在公开树重新扫描、测试和构建。
5. 分别维护私人提交和公开快照提交。

发布同步工具不包含在公开快照中。当前本地准备阶段没有联网发布授权，因此本文不提供创建远端
仓库、配置 remote 或推送的命令。

## 测试与构建

提交前至少运行主机测试：

```sh
cc -std=c11 -Wall -Wextra -Werror \
  tests/TLReservePolicyTests.c \
  -o /tmp/translyric-reserve-tests
/tmp/translyric-reserve-tests
```

```sh
xcrun swiftc \
  -module-cache-path /tmp/translyric-swift-module-cache \
  Shared/TLNativeAnimationInspector.swift \
  tests/TLNativeAnimationInspectorTests.swift \
  -o /tmp/translyric-native-inspector-tests
/tmp/translyric-native-inspector-tests
```

涉及 hook、TTML、翻译匹配或布局状态机的修改还必须构建 deb，并在真实 roothide 设备上验证。
至少覆盖自然播放、前奏、间奏、连续两句、回拖、直接 seek 和设置页操作。通过编译不代表真机
行为已经修复。

## 提交边界

不得提交：

- `archive/`、旧教程、`README-DEBUG.md` 或本地问题样本。
- 未脱敏日志、设备标识、账号信息、凭据、版权歌词样本或用户播放记录。
- Theos、iOS SDK、Apple 私有框架、`tools/`、签名证书、描述文件或密钥。
- `packages/`、`.theos/`、`build/`、`obj/`、deb、dylib 或其他构建产物。
- 未经确认授权的第三方代码、资源或大段实现。

发现敏感信息时不要粘贴到公开 issue。请先删除敏感内容，只提供最小复现信息和脱敏后的错误
摘要。

## 许可证与来源

项目整体按 GPL-3.0 分发，同时保留 `j1ans/TransLyric` 的 MIT 声明和
`lyswhut/lx-music-desktop` QRC 解码适配部分的 Apache-2.0 声明。新增或修改第三方来源时，必须
同步更新 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 和
[docs/UPSTREAM_LINEAGE.md](docs/UPSTREAM_LINEAGE.md)，并保留原始版权和许可证文本。
