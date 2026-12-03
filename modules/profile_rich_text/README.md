# 富文本个人简介

在 `build.sh` 中选择 `account_settings`、`status_settings`、`status_rich_text` 和 `profile_rich_text`。个人简介默认使用纯文本，可以在「编辑个人资料 → 个人简介」中选择 Markdown 或 HTML。

格式保存在 `wxw_account_settings` 的 `bio` 键中。切换新版服务前执行前置迁移 `20260812131426`。纯文本简介可省略 `bio`，写入时须提供含非空字符串 `format` 的对象。可选格式由 Rails 按已启用的模块校验。此前已启用猫耳的实例沿用迁移 `20260812131424` 建立的表和已有数据。自定义构建列表需显式选中依赖模块。

## 客户端接口

实例声明字段为 `configuration.accounts.wxw_note_mime_types`，数组给出可选格式及其顺序。基础模块返回 `["text/plain","text/markdown","text/html"]`，启用 MFM 简介后返回 `["text/plain","text/x.misskeymarkdown","text/markdown","text/html"]`。

| 操作 | 接口与字段 |
| --- | --- |
| 显示简介 | `GET /api/v1/accounts/:id` 的 `note` 是已渲染的 HTML |
| 读取编辑内容 | `GET /api/v1/profile` 返回原文 `note`、当前格式 `content_type`、可选格式 `wxw_note_mime_types` 和 HTML 预览 `formatted_note`。使用 `GET /api/v1/accounts/verify_credentials` 时，从 `source.note`、`source.content_type` 读取原文和格式 |
| 保存简介 | `PATCH /api/v1/profile` 或 `PATCH /api/v1/accounts/update_credentials` 接受 `{"note":"**你好**","content_type":"text/markdown"}`。省略格式会沿用已保存的值，指定不支持的格式会返回 HTTP 422 |

WebSocket 沿用原版账号对象。解码时间线 `update`、`status.update` 或通知 `notification` 的 `payload` 后，按 REST 的方式显示 `account.note`。以下节选了时间线帧中的简介字段。打开编辑器时通过本人接口取原文。

```json
{"stream":["user"],"event":"update","payload":"{\"id\":\"123\",\"account\":{\"id\":\"42\",\"note\":\"<p><strong>你好</strong></p>\"}}"}
```

本站通过 ActivityPub 的 `summary` 发布 HTML 简介。Markdown 简介采用与嘟文相同的转换规则，遇到标题、列表等需要适配 Misskey 的排版时，在 `_misskey_summary` 中附上转换后的 MFM。

## Misskey MFM

同时选择 `profile_misskey_mfm` 和 `status_misskey_mfm` 后，简介选项依次为纯文本、Misskey MFM、Markdown 和 HTML，对应 `text/plain`、`text/x.misskeymarkdown`、`text/markdown`、`text/html`。

MFM 简介在 `_misskey_summary` 中保留作者原文。外站账号在收录或刷新时同步原文，缺少可用原文时使用对方的 HTML 简介。昵称支持 `:cat::cat:` 连写。联邦发送时，已识别的表情与相邻的非空白字符之间补一个零宽空格。昵称首尾和已有分隔符处无需补，两个相邻表情共用一个。编辑器保留输入的昵称。

保存本站昵称时，实际补在表情前后的零宽空格也计入昵称上限。超出时，保存接口会提示联邦昵称的实际长度和上限。
