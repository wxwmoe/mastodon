# 个人资料与置顶嘟文上限

| 项目 | Mastodon 默认 | 启用后 | 实例配置字段 |
| --- | --- | --- | --- |
| 昵称 | 40 个字符 | 100 个字符 | `max_display_name_length` |
| 个人简介 | 500 个字符 | 1,500 个字符 | `max_note_length` |
| 附加资料 | 4 项 | 20 项 | `max_profile_fields` |
| 置顶嘟文 | 5 条 | 10 条 | `max_pinned_statuses` |

客户端可从 `GET /api/v2/instance` 的 `configuration.accounts` 读取这些上限。简介沿用 Mastodon 的字数算法，网址计作 23 个字符。置顶条数限制适用于本站账号，其他实例按各自的规则接收个人资料和置顶活动。

启用 [Misskey MFM 简介](../profile_rich_text/README.md#misskey-mfm) 后，保存昵称还会校验联邦发送时的实际长度。已识别的自定义表情紧邻其他字符时，中间的零宽空格计入 100 个字符；两个表情相邻时共用一个分隔符。网页计数器显示输入的原文，超限时保存接口返回 HTTP 422，提示实际长度及上限。
