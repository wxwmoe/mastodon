# 猫耳头像框

在 `build.sh` 中选择 `account_settings` 和 `misskey_cat_ears`，按项目升级流程在切换服务前执行 `bin/rails db:migrate`。已执行过账号扩展表迁移的实例可以直接使用已有设置。

在「编辑个人资料」的「高级设置」中，机器人标记上方的「喵！！！！！！！！！！！！」开关默认关闭。开启后，网页版会在头像上显示猫耳。

本站通过 ActivityPub 账号资料和资料更新发布 Misskey 的 `isCat` 开关。外站账号在首次收录或资料刷新时同步，已有账号随下次刷新生效。公开账号 API 以 `is_cat` 返回该设置，客户端也可通过 `PATCH /api/v1/accounts/update_credentials` 修改自己的开关。

迁移 `20260812131424` 创建账号扩展表 `wxw_account_settings`。开启猫耳时在该账号的 `settings` 中写入 `{"is_cat":true}`。关闭时移除这个键，最后一个设置移除时才删除记录。停用模块时保留这张表，重新启用后原有设置继续生效。
