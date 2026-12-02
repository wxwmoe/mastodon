# 实例主要语言

在 Web 服务的 `.env.production` 中按展示顺序填写站点及管理团队使用的语言。使用 ISO 639-1 两字母代码，以逗号分隔。

```dotenv
WXW_INSTANCE_LANGUAGES=zh,ja,en
```

Web 服务载入新环境配置、实例信息缓存更新后，`GET /api/v1/instance` 和 `GET /api/v2/instance` 的顶层 `languages` 都会返回 `["zh", "ja", "en"]`。

重复项保留第一次出现的位置，无法识别的项会被忽略。未配置或没有有效项时，返回 Mastodon 的默认语言。
