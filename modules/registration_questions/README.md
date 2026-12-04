# 注册申请审核理由

网页注册需要人工审核时，申请人需分别填写三道注册审核问题，每题最多 420 字。免审邀请可以直接在网页注册。
站名和题目可在[语言配置](overlay/config/locales/wxw_registration_questions.yml)中修改。

提交后，管理员会在原有审核页看到一条按题号排列的注册理由。服务端按合并后的全文校验 2000 字上限，编号和换行都计入长度。
同时启用 [registration_reason_dedup](../registration_reason_dedup/module.conf) 时，重复的待审理由会在三道题下方显示提示。表单保留各题答案，可修改后重新提交。

客户端可打开本站注册页。直接调用 `POST /api/v1/accounts` 注册或向网页仅提交一段注册理由时，服务端返回 HTTP 403，提示用户前往网页填写。API 的 JSON 响应使用标准 `error` 字段。
