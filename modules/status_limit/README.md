# 嘟文与投票上限

| 项目 | Mastodon 默认 | 启用后 |
| --- | --- | --- |
| 每条嘟文的字数 | 500 | 20,000 |
| 每个投票的选项数 | 4 | 16 |

嘟文沿用 Mastodon 的计数方式，每条网址计作 23 个字符。投票至少需要 2 个选项，每项最多 50 个字符。

客户端可从 `GET /api/v2/instance` 的 `configuration.statuses.max_characters` 和 `configuration.polls.max_options` 读取本站上限。
