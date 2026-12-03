# MFM 嘟文

在 `build.sh` 中选择 `status_settings`、`status_rich_text` 和 `status_misskey_mfm`，构建镜像。升级已有实例时先按总 README 的数据库前置迁移步骤执行 `db:migrate`，再启动 Web 和后台服务。个人资料可另外启用 [profile_misskey_mfm](../profile_rich_text/README.md#misskey-mfm)。

在「偏好设置 → 发布默认值」中可以分别选择网页编辑器和客户端的发布格式。客户端默认使用纯文本。通过 API 新建嘟文时，省略 `content_type` 会采用「客户端发布格式」，编辑时省略则沿用原嘟文格式。发布或编辑 Misskey MFM 嘟文可显式传入 `content_type=text/x.misskeymarkdown`。

在「设置 → 外观 → MFM 动画」中可选择「跟随系统」「始终播放」或「关闭」。默认跟随系统的减少动态效果偏好。代码块按文字展示，包括标为 AiScript 的代码。

居中、字号、文字色、背景色、边框、引用、代码块和注音会随正文输出为标准 HTML。客户端可按自身的富文本支持显示这些格式。`?[文字](网址)` 保留可点击的链接，预览卡取第一条允许生成预览的链接。

原生 MFM 的 ActivityPub Note 提供 HTML 正文和带类型的 `source`。本站发布或编辑时，正文里成功解析的 @提及会在源码和编辑历史中写成正式账号。入站优先原样保存 MFM 类型的 `source.content`，其次使用 `_misskey_content`。两者都不可用时保存普通 HTML。远端 MFM 和本地 MFM 使用同一套正文与编辑历史。只停用 MFM 模块时，已保存的 MFM 以纯文本显示，重新启用即可恢复样式。

对外发送的 HTML 会在已识别的自定义表情与紧邻文字之间补一个零宽空格。例如 `:cat::cat:` 只在两个表情之间补一个，首尾、已有空白和换行处无需补。昵称和 MFM 简介沿用同一规则，MFM 原文保留作者输入。
