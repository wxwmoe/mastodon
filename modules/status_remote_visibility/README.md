# 嘟文外站可见性

启用 `status_settings` 和 `status_remote_visibility` 后，本站作者可以为联邦投递选择更窄的受众。例如，一条嘟文可以在本站公开，在外站只发给被提及的账号。

## 客户端接口

实例声明字段为 `configuration.statuses.wxw_remote_visibility`。嘟文的 `visibility` 决定本站范围，`wxw_remote_visibility` 使用相同的枚举 `public`、`unlisted`、`private`、`direct`。服务端只保存比本站更窄的覆盖值。

| 操作 | 接口与字段 |
| --- | --- |
| 发布或定时发布 | `POST /api/v1/statuses` 在顶层接受 `wxw_remote_visibility`。例如 `{"status":"你好 @alice@social.example","visibility":"public","wxw_remote_visibility":"direct"}` |
| 显示嘟文 | `GET /api/v1/statuses/:id` 和时间线的 Status 在有覆盖时返回 `wxw_remote_visibility`。省略时按 `visibility` 展示。转嘟的原帖从 `reblog` 读取 |
| 编辑或重新起草 | `GET /api/v1/statuses/:id/source` 返回 `wxw_remote_visibility`，跟随本站范围时为 `null`。`PUT /api/v1/statuses/:id` 编辑正文时保留原受众。删除后重新起草可从 `DELETE /api/v1/statuses/:id` 的响应读取覆盖值 |
| 读取发布默认值 | `GET /api/v1/preferences` 返回键 `posting:default:wxw_remote_visibility`。`GET /api/v1/accounts/verify_credentials` 在 `source.wxw_remote_visibility` 返回同一设置 |

创建时省略外站字段，回复会继承被回复原帖的外站限制。若也省略了本站 `visibility`，服务端还会考虑账号的发布默认值，取更窄的范围。显式传 `null` 可选择跟随这次发布的本站可见性。填写具体值时以本次选择为准，选得比本站更宽时仍按本站范围处理。外站范围为 `direct` 时，引用其他外站作者的嘟文需要在正文中明确提及该作者，遗漏时返回 HTTP 422。

WebSocket 使用原版时间线 `update` 和 `status.update` 事件。解码 `payload` 后读取 Status 上相同的两个字段。下面节选的帧表示该帖在本站公开，在外站仅关注者可见。

```json
{"stream":["user"],"event":"update","payload":"{\"id\":\"123\",\"visibility\":\"public\",\"wxw_remote_visibility\":\"private\"}"}
```
