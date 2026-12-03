# 嘟文外站可见性

启用 `status_settings` 和 `status_remote_visibility` 后，本站作者可以为联邦投递选择更窄的受众。例如，一条嘟文可以在本站公开，在外站只发给被提及的账号。

## 发布与阅读

在「偏好设置 → 发布默认值」选择常用的外站可见性，也可以在发布框的可见性菜单中逐帖选择。默认跟随本站设置，只能选相同或更窄的范围。两者不同时，鼠标悬停在嘟文详情的可见性图标上，可以同时看到本站和外站的范围。

| 外站范围 | 联邦读取与投递 |
| --- | --- |
| 公开 | 外站可以公开读取和分发。 |
| 悄悄公开 | 关注者会收到嘟文，其他人也可通过链接读取。 |
| 仅关注者 | 作者的外站关注者和嘟文中被提及的外站账号可以读取。 |
| 私下提及 | 只发给嘟文中被提及的外站账号。 |

外站按 ActivityPub 标准受众字段 `to` 和 `cc` 接收嘟文。本站网页按本站可见性展示，因此「本站公开、外站私下提及」的嘟文仍可通过本站公开网页阅读。

回复默认继承直接回复的本站原帖所设的外站限制。定时嘟文按排定时的可见性发布。编辑正文时，本站和外站的可见性设置保持原值，服务端会重新处理提及。例如，外站范围为「私下提及」时，新提及的外站账号也可能收到更新。

原帖在本站允许转嘟、在外站限制为仅关注者或私下提及时，其他本站用户的转嘟只在本站展示。作者转嘟自己的外站仅关注者帖时，转嘟可以投递给自己的外站关注者。外站私下提及帖的转嘟只在本站展示。外站读取原帖、发送喜欢、转嘟或参与投票时，本站也按相应的外站权限处理。

停用模块或切回原版前，请核对依赖外站限制的嘟文。停用后按本站可见性处理，原本仅向部分外站账号开放的嘟文可能变为公开。

## 客户端接口

实例声明字段为 `configuration.statuses.wxw_remote_visibility`。嘟文的 `visibility` 决定本站范围，`wxw_remote_visibility` 使用相同的枚举 `public`、`unlisted`、`private`、`direct`。服务端只保存比本站更窄的覆盖值。

| 操作 | 接口与字段 |
| --- | --- |
| 发布或定时发布 | `POST /api/v1/statuses` 在顶层接受 `wxw_remote_visibility`。例如 `{"status":"你好 @alice@social.example","visibility":"public","wxw_remote_visibility":"direct"}` |
| 显示嘟文 | `GET /api/v1/statuses/:id` 和时间线的 Status 在有覆盖时返回 `wxw_remote_visibility`。省略时按 `visibility` 展示。转嘟的原帖从 `reblog` 读取 |
| 编辑或重新起草 | `GET /api/v1/statuses/:id/source` 返回 `wxw_remote_visibility`，跟随本站范围时为 `null`。`PUT /api/v1/statuses/:id` 沿用原有的两项可见性设置，并按新正文处理提及。删除后重新起草可从 `DELETE /api/v1/statuses/:id` 的响应读取覆盖值 |
| 读取发布默认值 | `GET /api/v1/preferences` 返回键 `posting:default:wxw_remote_visibility`。`GET /api/v1/accounts/verify_credentials` 在 `source.wxw_remote_visibility` 返回同一设置 |

创建时省略外站字段，回复会继承被回复原帖的外站限制。若也省略了本站 `visibility`，服务端还会考虑账号的发布默认值，取更窄的范围。显式传 `null` 可选择跟随这次发布的本站可见性。填写具体值时以本次选择为准，选得比本站更宽时仍按本站范围处理。外站范围为 `direct` 时，引用其他外站作者的嘟文需要在正文中明确提及该作者，遗漏时返回 HTTP 422。

WebSocket 使用原版时间线 `update` 和 `status.update` 事件。解码 `payload` 后读取 Status 上相同的两个字段。下面节选的帧表示该帖在本站公开，在外站仅关注者可见。

```json
{"stream":["user"],"event":"update","payload":"{\"id\":\"123\",\"visibility\":\"public\",\"wxw_remote_visibility\":\"private\"}"}
```
