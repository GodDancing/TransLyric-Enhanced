# 从 Apple Music 网页版获取 Token

TransLyric Enhanced 需要两个 Apple Music 凭据才能请求官方歌词和中文译文：

- 开发者 Token：请求头 `Authorization` 中 `Bearer ` 后面的部分。
- Media-User-Token：请求头 `Media-User-Token` 的完整值。

插件不会读取浏览器数据，也不会自动截取 Apple Music 的网络请求。下面的值需要由你从
自己已登录的 Apple Music 网页会话中手动复制。

> Token 等同于账号访问凭据。不要把真实值写入仓库、Issue、日志、截图或聊天记录。

## 准备工作

- 使用桌面版 Chrome、Edge、Firefox 或 Safari。
- 在 `https://music.apple.com/` 登录你自己的 Apple Music 账号。
- 确认网页版可以打开歌曲并显示歌词。

Safari 需要先在“设置 → 高级”中启用网页开发者功能，然后通过“开发 → 显示网页检查器”
打开开发者工具。Chrome、Edge 和 Firefox 通常可按 `F12`，macOS 也可按
`Command + Option + I`。

## 抓取请求头

1. 打开 Apple Music 网页版并登录。
2. 打开开发者工具的“网络”或 Network 面板。
3. 选择 `Fetch/XHR` 过滤类型；如果没有这个选项，在过滤框中输入
   `amp-api.music.apple.com`。
4. 播放一首歌曲，并打开歌词面板或切换歌词显示。网页应向
   `amp-api.music.apple.com` 发起 API 请求。
5. 在请求列表中选择一个发往 `amp-api.music.apple.com` 的请求，例如歌词、
   `syllable-lyrics` 或歌曲目录请求。不要选择图片、字体或静态资源。
6. 打开该请求的“标头”或 Headers 面板，查看 Request Headers。
7. 找到并复制以下两个值：

```text
Authorization: Bearer <developer-token>
Media-User-Token: <media-user-token>
```

`Authorization` 可以连同 `Bearer ` 一起复制，设置页会自动去掉这个前缀；也可以只复制
`Bearer ` 后面的部分。`Media-User-Token` 只复制冒号后面的值，不要包含字段名。

不要把浏览器中的 `Cookie`、密码、双重验证代码或其他账号请求头填入设置页。

## 确认账号地区

从同一个请求的 URL 中读取两位地区码：

```text
https://amp-api.music.apple.com/v1/catalog/cn/songs/...
                                             ^^
```

上例应填写 `cn`。其他常见值为 `us`、`jp`、`hk` 和 `tw`，实际值必须与网页会话和账号
地区一致。设置页只接受两个小写英文字母。

## 填入设置页

1. 打开“设置 → TransLyric Enhanced”。
2. 进入“Apple Music Token 设置”。
3. 在“开发者 Token”中粘贴 `Authorization` 的 Token 部分。
4. 在“Media-User-Token”中粘贴对应的请求头值。
5. 填写请求 URL 中的两位账号地区码。
6. 点击保存，然后重新播放一首歌曲。

保存后无需保持网页播放。两个 Token 都留空并保存，可以清除本机凭据。

## 验证是否生效

- 插件诊断只显示 Token 是否可用和账号地区，不会显示 Token 内容。
- 选择一首确认有 Apple 官方中文译文的歌曲，检查歌词是否保留原文和逐词时间。
- 若歌词仍没有官方译文，先确认来源顺序中包含 Apple，再检查账号地区和 Token 是否过期。

## 常见问题

### 请求列表里没有 `Media-User-Token`

先确认网页已经登录，再重新播放歌曲或打开歌词。选择发往 `amp-api.music.apple.com`
的真实 API 请求，而不是静态资源请求。

### 设置页提示 Token 格式无效

重新复制完整值，确保没有空格、换行、引号或省略号。`Authorization` 的 `Bearer `
前缀可以保留，但 Token 本身不能包含空白字符。

### 地区码被拒绝

只填写请求 URL 中 `/v1/catalog/` 后面的两位小写地区码，不要填写国家名称、语言代码
或完整的 `https://` 地址。

### Token 过期或官方歌词突然不可用

退出 Apple Music 网页账号后重新登录，按上面的步骤抓取新值并覆盖设置页中的旧值。

### 有 Token 但歌曲没有中文译文

Token 只决定账号是否有权访问 Apple 接口，不保证每首歌曲都有官方中文 TTML。没有官方
译文时，插件会按设置的来源顺序尝试网易云和 QQ。

## 安全要求

- 仅在你自己控制的设备上填写 Token，并遵守 Apple 的服务条款。
- 不要上传包含请求头的 HAR、浏览器配置、开发者工具截图或完整 cURL 命令。
- 不要在公开仓库中创建包含 Token 的 `.env`、plist、脚本或测试样本。
- 如果 Token 曾出现在公开位置，立即退出网页会话并重新登录以生成新凭据。
- 不再使用时，在设置页清空两个 Token 并保存。
