# 从 QQ 音乐网页版获取 Token

TransLyric Enhanced 默认使用 QQ 音乐免登录接口搜索歌词与译文；如果你希望启用已登录
`u.y.qq.com` 搜索接口以提高部分曲目的检索稳定性，需要两个 QQ 音乐 Cookie 字段：

- `uin`：请求头 `Cookie` 中的 `uin` 字段值（QQ 号或带 `o` 前缀的格式均可）。
- `qm_keyst`：请求头 `Cookie` 中的 `qm_keyst` 字段值。

插件不会读取浏览器数据，也不会自动截取其他应用的网络请求。下面的值需要由你从自己已登录的
QQ 音乐网页会话中手动复制，并仅保存在本机。

> `uin` 与 `qm_keyst` 等同于当前网页会话的访问凭据。不要把真实值写入仓库、Issue、
> 日志、截图或聊天记录。

## 准备工作

- 使用桌面版 Chrome、Edge、Firefox 或 Safari。
- 在 `https://y.qq.com/` 登录你自己的 QQ 音乐账号（QQ 扫码或微信登录均可）。
- 确认网页版可以正常搜索并播放歌曲。

Safari 需要先在“设置 → 高级”中启用网页开发者功能，然后通过“开发 → 显示网页检查器”
打开开发者工具。Chrome、Edge 和 Firefox 通常可按 `F12`，macOS 也可按
`Command + Option + I`。

## 抓取 Cookie 字段

1. 打开 QQ 音乐网页版（`https://y.qq.com/`）并确认已登录。
2. 打开开发者工具的“网络”或 Network 面板。
3. 选择 `Fetch/XHR` 过滤类型；如果没有这个选项，在过滤框中输入 `u.y.qq.com`。
4. 在网页中搜索一首歌曲或点击任意歌单，触发发往 `u.y.qq.com` 的 API 请求（例如
   `cgi-bin/musicu.fcg`）。不要选择图片、字体或静态资源。
5. 点击该请求，打开“标头”或 Headers 面板，查看 **Request Headers** 中的 `Cookie`
   （或切到“Cookie / Cookies”子标签页逐项查看）。
6. 在众多 Cookie 字段中，仅找到并复制以下两项的值：

```text
uin=<你的 uin 值>
qm_keyst=<你的 qm_keyst 值>
```

你可以直接复制值本身，也可以连同 `uin=` / `qm_keyst=` 前缀一起粘贴，设置页会自动去掉
前缀和末尾分号（`;`）。

不要把整段 `Cookie`、密码、其他无关字段（如 `p_skey`、`skey` 等）填入设置页。

## 填入设置页

1. 打开“设置 → TransLyric Enhanced”。
2. 进入“QQ Music Token 设置”。
3. 按需开启“已登录（使用下方 Token）”开关。
4. 在第一栏粘贴 `uin` 的值。
5. 在第二栏粘贴 `qm_keyst` 的值。
6. 点击页底的接口测试按钮，确认免登录接口（`c.y.qq.com`）与已登录接口（`u.y.qq.com`）
   均返回“有效”。
7. 点击右上角“存储 / Save”保存。

保存后无需保持网页打开。关闭开关或清空两个字段并保存，即可停用已登录接口或清除本机凭据。

## 验证是否生效

- 在“QQ Music Token 设置”页点击接口测试按钮：若提示“有效（返回 N 条）”，说明 `uin`
  与 `qm_keyst` 可正常用于 `DoSearchForQQMusicDesktop`。
- 若提示 `req.code=2001`（Token 无效或已过期），说明当前网页会话凭据已失效，需要重新登录
  抓取。

## 常见问题

### 请求列表里找不到 `qm_keyst`

先确认网页版右上角已显示登录头像，然后刷新页面并重新发起一次搜索或播放操作；或者直接打开
开发者工具的 **Application → Cookies → `https://y.qq.com`**（Safari 为“存储 → Cookie”）
中查找名为 `uin` 和 `qm_keyst` 的条目。

### 设置页提示无法保存

重新复制完整值，确保 `uin` 和 `qm_keyst` 中间不包含空格或换行符；开启“已登录”开关时必须
同时填写这两个字段。

### 用一段时间后提示 `req.code=2001`

QQ 音乐网页版登录态会定期过期，或在你在网页端退出登录后失效。重新登录 `https://y.qq.com/`
并按上述步骤抓取新的 `uin` 与 `qm_keyst` 覆盖保存即可。

## 安全要求

- 仅在你自己控制的设备上填写凭据，并遵守 QQ 音乐的服务条款。
- 不要上传包含 `Cookie` 请求头的 HAR、浏览器配置、开发者工具截图或完整 cURL 命令。
- 不要在公开仓库中创建包含 `uin` / `qm_keyst` 的 `.env`、plist、脚本或测试样本。
- 如果凭据曾出现在公开位置，立即在 QQ 音乐网页版退出登录以使旧会话失效。
- 不再使用时，在设置页清空两个字段并保存。
