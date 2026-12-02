# 猫耳头像框

在 `build.sh` 中选择 `account_settings` 和 `misskey_cat_ears`，按项目升级流程在切换服务前执行 `bin/rails db:migrate`。已执行过账号扩展表迁移的实例可以直接使用已有设置。

在「编辑个人资料」的「高级设置」中，机器人标记上方的「喵！！！！！！！！！！！！」开关默认关闭。开启后，网页版会在头像上显示猫耳。

本站通过 ActivityPub 账号资料和资料更新发布 Misskey 的 `isCat` 开关。外站账号在首次收录或资料刷新时同步，已有账号随下次刷新生效。

迁移 `20260812131424` 创建账号扩展表 `wxw_account_settings`。开启猫耳时在该账号的 `settings` 中写入 `{"is_cat":true}`。关闭时移除这个键，最后一个设置移除时才删除记录。停用模块时保留这张表，重新启用后原有设置继续生效。

## 客户端接口

实例声明字段为 `configuration.accounts.wxw_is_cat`。账号对象上的字段是布尔值 `is_cat`，为 `true` 时显示猫耳，缺省时按关闭处理。

| 操作 | 接口与字段 |
| --- | --- |
| 显示头像 | `GET /api/v1/accounts/:id` 返回 Account，读取顶层 `is_cat` |
| 编辑本人开关 | `GET /api/v1/profile` 或 `GET /api/v1/accounts/verify_credentials` 读取 `is_cat`。向 `PATCH /api/v1/profile` 或 `PATCH /api/v1/accounts/update_credentials` 提交 `{"is_cat":true}` 开启，传 `false` 关闭 |

WebSocket 沿用原版事件。解码 `update`、`status.update` 或 `notification` 的 `payload` 后，从对应的 `account.is_cat` 读取。转嘟的原作者在 `reblog.account` 中。下面的时间线帧节选了头像所需的标记。

```json
{"stream":["user"],"event":"update","payload":"{\"id\":\"123\",\"account\":{\"id\":\"42\",\"is_cat\":true}}"}
```
