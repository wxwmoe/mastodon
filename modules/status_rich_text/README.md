# 富文本嘟文

构建时选择 `status_settings` 和 `status_rich_text`，切换服务前执行数据库前置迁移。网页编辑器可选择纯文本、Markdown 或 HTML。另启用 MFM 模块后，Misskey MFM 会出现在纯文本之后。[Misskey MFM 嘟文](../status_misskey_mfm/README.md)

在「偏好设置 → 发布默认值」中，「发布格式」用于网页编辑器，「客户端发布格式」用于通过 API 新建且没有指定格式的嘟文。两项默认都是纯文本。

Markdown 由 Commonmarker 渲染，HTML 按实例允许的标签、属性和样式清理。正文可使用 Mastodon 的提及和话题标签，代码块中的 `@账号` 和 `#话题` 保留为文字。启用代码高亮模块后，标明语言的代码块会在网页上着色。[代码高亮模块](../status_highlight/README.md)

## 客户端接口

| 操作 | 接口与字段 |
| --- | --- |
| 获取本站支持的格式 | 读取 `GET /api/v2/instance` 的 `configuration.statuses.supported_mime_types`。基础格式为 `text/plain`、`text/markdown` 和 `text/html`。 |
| 发布或编辑 | `POST /api/v1/statuses` 和 `PUT /api/v1/statuses/:id` 的 `status` 填原文，`content_type` 填对应的 MIME 类型。编辑时省略格式会沿用原嘟文的格式。 |
| 显示或重新编辑 | Status 的 `content` 是可直接展示的 HTML。编辑已有嘟文时，从 `GET /api/v1/statuses/:id/source` 读取 `text` 原文和 `content_type`。 |

本站向联邦发送渲染后的 HTML。Markdown 嘟文还会在 ActivityPub 的 `source` 中附上原文和格式，遇到需要为 Misskey 适配的排版时，通过 `_misskey_content` 附上转换后的 MFM。

收到外站嘟文时，如果对方附了有效的 `text/markdown` 原文，本站会保存原文并渲染。只有 HTML 时使用对方提供的正文。

切回原版镜像后，本地富文本嘟文会按源码显示。切换期间若编辑旧嘟文，原版会按自己的规则保存正文，重新启用模块时应核对正文与原格式。
