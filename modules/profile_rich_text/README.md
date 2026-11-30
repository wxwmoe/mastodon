# 富文本个人简介

在 `build.sh` 中选择 `account_settings`、`status_settings`、`status_rich_text` 和 `profile_rich_text`。个人简介默认使用纯文本，可以在「编辑个人资料 → 个人简介」中选择 Markdown 或 HTML。

`GET /api/v1/profile` 的 `wxw_bio_formats` 列出本站可用的简介格式。通过 `PATCH /api/v1/profile` 或 `PATCH /api/v1/accounts/update_credentials` 更新时，`note` 使用原文，`wxw_bio_format` 指定格式。省略格式会沿用当前设置。编辑接口和本人账号的 `source` 返回原文及格式，公开账号接口的 `note` 和联邦资料的 `summary` 返回 HTML。

格式保存在 `wxw_account_settings` 的 `bio` 键中。切换新版服务前执行前置迁移 `20260812131426`。纯文本简介可省略 `bio`，写入时须提供含非空字符串 `format` 的对象。可选格式由 Rails 按已启用的模块校验。此前已启用猫耳的实例沿用迁移 `20260812131424` 建立的表和已有数据。自定义构建列表需显式选中依赖模块。

## Misskey MFM

同时选择 `profile_misskey_mfm` 和 `status_misskey_mfm` 后，简介选项依次为纯文本、Misskey MFM、Markdown 和 HTML，对应 `plain`、`mfm`、`markdown`、`html`。

本站通过 ActivityPub 的 `summary` 发布兼容 HTML，通过 `_misskey_summary` 发布 MFM 简介原文。外站账号在收录或刷新时同步原文，缺少可用原文时使用对方的 HTML 简介。昵称支持 `:cat::cat:` 连写，联邦发送时会在已识别的表情两边加入零宽空格，编辑器保留输入的昵称。
