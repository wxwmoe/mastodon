# mastodon

Mastodon patches used on wxw.moe.

## 特性

- 模块化构建，按需启用功能模块
- 停用前核对模块说明中的回退要求；`wxw_*` 扩展表可保留，无需回滚迁移

## 模块说明

| 模块 | 作用 | 依赖 |
| --- | --- | --- |
| [replace_icons](modules/replace_icons/module.conf) | 替换站点图标 | — |
| [instance_languages](modules/instance_languages/module.conf) | 声明站点语言 | [模块说明](modules/instance_languages/README.md) |
| [status_limit](modules/status_limit/module.conf) | 嘟文内容上限 | [模块说明](modules/status_limit/README.md) |
| [status_text_entities](modules/status_text_entities/module.conf) | 优化纯文本解析 | [模块说明](modules/status_text_entities/README.md) |
| [status_reply_autosuggest](modules/status_reply_autosuggest/module.conf) | 空格结束输入联想 | [模块说明](modules/status_reply_autosuggest/README.md) |
| [profile_limits](modules/profile_limits/module.conf) | 用户资料上限 | [模块说明](modules/profile_limits/README.md) |
| [media_limits](modules/media_limits/module.conf) | 媒体资源上限 | [模块说明](modules/media_limits/README.md) |
| [media_cache_storage](modules/media_cache_storage/module.conf) | 联邦缓存独立存储 | 数据库前置迁移；[模块说明](modules/media_cache_storage/README.md) |
| [install_themes](modules/install_themes/module.conf) | 安装站点主题 | [Mastodon Bird UI][4]、[Tangerine Neue][5]；[模块说明](modules/install_themes/README.md) |
| [account_settings](modules/account_settings/module.conf) | 账号扩展设置 | 数据库前置迁移；[模块说明](modules/account_settings/README.md) |
| [misskey_cat_ears](modules/misskey_cat_ears/module.conf) | Misskey 猫耳头像框 | `account_settings`；[模块说明](modules/misskey_cat_ears/README.md) |
| [custom_emoji_preview](modules/custom_emoji_preview/module.conf) | 放大预览自定义表情 | [模块说明](modules/custom_emoji_preview/README.md) |
| [custom_emoji_packs](modules/custom_emoji_packs/module.conf) | 表情包选单、表情收藏 | 数据库前置、后置迁移；[模块说明](modules/custom_emoji_packs/README.md) |
| [status_settings](modules/status_settings/module.conf) | 嘟文扩展设置 | 数据库前置迁移；[模块说明](modules/status_settings/README.md) |
| [status_highlight](modules/status_highlight/module.conf) | 嘟文代码高亮 | [Shiki][7]；[模块说明](modules/status_highlight/README.md) |
| [status_emoji_reactions](modules/status_emoji_reactions/module.conf) | 嘟文表情回应 | `custom_emoji_packs`；数据库前置、后置迁移；[模块说明](modules/status_emoji_reactions/README.md) |
| [status_rich_text](modules/status_rich_text/module.conf) | 富文本嘟文 | `status_settings`；[Commonmarker][8]；数据库前置迁移；[模块说明](modules/status_rich_text/README.md) |
| [profile_rich_text](modules/profile_rich_text/module.conf) | 富文本用户简介 | `account_settings`、`status_rich_text`；数据库前置迁移；[模块说明](modules/profile_rich_text/README.md) |
| [status_misskey_mfm](modules/status_misskey_mfm/module.conf) | Misskey MFM 嘟文 | `status_rich_text`；[模块说明](modules/status_misskey_mfm/README.md) |
| [profile_misskey_mfm](modules/profile_misskey_mfm/module.conf) | Misskey MFM 简介 | `profile_rich_text`、`status_misskey_mfm`；[模块说明](modules/profile_rich_text/README.md#misskey-mfm) |
| [status_remote_visibility](modules/status_remote_visibility/module.conf) | 嘟文外站可见范围 | `status_settings`；数据库前置迁移；[模块说明](modules/status_remote_visibility/README.md) |
| [streaming_media_hosts](modules/streaming_media_hosts/module.conf) | 替换镜像站推送地址 | [模块说明](modules/streaming_media_hosts/README.md) |
| [registration_questions](modules/registration_questions/module.conf) | 网页注册审核理由 | [模块说明](modules/registration_questions/README.md) |
| [registration_reason_dedup](modules/registration_reason_dedup/module.conf) | 拒绝重复注册审核理由 | — |
| [navigation_entry](modules/navigation_entry/module.conf) | 替换当前热门为本地时间线 | — |
| [rate_limit_tiers](modules/rate_limit_tiers/module.conf) | 按账号年限放宽请求限额 | [模块说明](modules/rate_limit_tiers/README.md) |
| [chinese_search](modules/chinese_search/module.conf) | 全文搜索中文分词和繁简转换 | Elasticsearch [IK][10]、[STConvert][11]；[模块说明](modules/chinese_search/README.md) |

### 模块选择

编辑 `build.sh` 的 `WXW.MOE_MASTODON_PATCHES` 列表：

```
status_settings                               # 嘟文扩展设置
#status_highlight                             # 嘟文代码高亮
status_emoji_reactions                        # 嘟文表情回应
```

**禁用前置模块时应同时禁用依赖它的模块**

模块禁用不会删除扩展数据，相关影响见[切回原版镜像](#切回原版镜像)

## 使用

### 构建

Debian 13 示例：

```bash
apt update
apt install -y git curl ca-certificates python3 util-linux patch docker.io docker-cli docker-buildx docker-compose
systemctl enable --now docker
```

拉取本仓库并构建：

```bash
git clone https://github.com/wxwmoe/mastodon.git
cd mastodon && bash build.sh
```

| 命令 | 行为 |
| --- | --- |
| `bash build.sh` | 生成源码并构建镜像 |
| `bash build.sh --check` | 不构建镜像，用于源码审查 |
| `bash build.sh --no-cache` | 禁用编译缓存的完整构建 |

构建镜像标签随 `MASTODON_VERSION` 变化，同时生成 `latest` 标签：

| 用途 | 镜像标签 |
| --- | --- |
| Web / Sidekiq | `wxwmoe/mastodon:latest`, `wxwmoe/mastodon:v${MASTODON_VERSION}` |
| Streaming | `wxwmoe/mastodon-streaming:latest`, `wxwmoe/mastodon-streaming:v${MASTODON_VERSION}` |

后续更新或调整模块：

**跨上游版本的升级还需核对目标版本的迁移要求**

更新本仓库、核对版本与模块选择，重新构建，再按需执行[迁移与切换](#迁移与切换)流程

### 运行配置

修改 Docker Compose 配置：

```yaml
services:
  web:
    image: wxwmoe/mastodon
    pull_policy: never

  sidekiq:
    image: wxwmoe/mastodon
    pull_policy: never

  streaming:
    image: wxwmoe/mastodon-streaming
    pull_policy: never
```

各模块的额外配置见[模块说明](#模块说明)表中的说明链接。

### 迁移与切换

在生产环境 Docker Compose 目录执行

> 操作前备份数据库、媒体及环境配置；构建脚本不执行迁移

#### 前置迁移（按需执行）

启用相关模块时，在切换服务前执行：

```bash
docker compose run --rm -e SKIP_POST_DEPLOYMENT_MIGRATIONS=true web bundle exec rails db:migrate
```

随后切换服务到新镜像：

```bash
docker compose up -d
```

#### 后置迁移（按需执行）

在服务切换并确认相关功能正常后执行：

```bash
docker compose run --rm web bundle exec rails db:migrate
```

完整示例

```bash
docker compose run --rm -e SKIP_POST_DEPLOYMENT_MIGRATIONS=true web bundle exec rails db:migrate
docker compose up -d
docker compose run --rm web bundle exec rails db:migrate    # ← 执行后置迁移
```

#### 切换清理（按需执行）

前置迁移成功后切换服务，随后执行清理：

```bash
docker compose run --rm web bin/tootctl cache clear
```

> 变更模块或切换官方/定制镜像时，建议清除应用缓存

Docker 重建不会清除共享 Redis 缓存，普通更新无需每次清理

### 切回原版镜像

支持切回**相同上游版本**，不等同于数据库降级

> 原版不读取 `wxw_*` 扩展表，闲置表不影响运行，无需删除或回滚迁移

替换 Docker Compose 镜像并移除 `pull_policy: never`：

| 服务 | 原版镜像仓库 |
| --- | --- |
| `web`、`sidekiq` | `ghcr.io/mastodon/mastodon` |
| `streaming` | `ghcr.io/mastodon/mastodon-streaming` |

> 注意核对使用版本并指定上游镜像的版本标签

```bash
docker compose pull web streaming
docker compose up -d
```

缓存清理见[切换清理](#切换清理按需执行)

| 功能 | 切回原版后的影响 |
| --- | --- |
| 富文本与高亮 | 本地富文本嘟文按源码显示；官方镜像编辑不更新扩展格式标记，新编辑历史缺少格式，重新启用时可能解析错误，需核对正文与格式 |
| 外站可见性 | **外站限制失效，仅按嘟文的本站可见性处理**；读取、转发、引用及投递范围可能扩大，切换前核对嘟文可见性 |
| 表情包与收藏 | 表情保留；表情包分组、排序、收藏和预览停用 |
| 外站独立缓存 | 原版不读取 cache 位置记录，停用前需按[模块说明](modules/media_cache_storage/README.md)完成回退 |
| 字数、投票与媒体 | 恢复官方限制；超限内容的展示、编辑可能受限 |
| 定时发布 | 超限等校验失败可能导致定时稿丢失，切换前检查、转换或导出待发布任务 |
| 超限附件编辑 | 在原版网页编辑超过 4 个附件的嘟文，会将附件顺序写为前 4 个，编辑后附件保留但重新启用模块不会恢复展示 |
| 主题与外观 | 不可用的主题会回退至有效站点主题或原版默认主题 |
| 请求控制与媒体地址 | 恢复原版限速、注册校验；停止替换 Streaming 媒体地址 |
| 中文搜索 | 已有索引不随镜像切换；恢复原版分词需重建索引，再按需移除插件 |

关闭对应模块时，也需核对上述影响

### 目录结构

| 路径 | 内容 |
| --- | --- |
| [build.sh](build.sh) | 镜像构建入口 |
| [loader/](loader/) | 模块选择校验、上游指纹、接入补丁及源码装配 |
| [modules/](modules/) | 模块声明、独立实现、测试、素材和使用说明 |
| `src/` | 生成的最终源码，不纳入版本控制 |

### 能力声明

`GET /api/v2/instance` 会在 `configuration` 列出当前实例启用的模块

| 模块 | 字段 | 启用时的值 |
| --- | --- | --- |
| [misskey_cat_ears](modules/misskey_cat_ears/README.md#客户端接口) | `accounts.wxw_is_cat` | `true`，支持猫耳账号标记 |
| [custom_emoji_packs](modules/custom_emoji_packs/README.md#客户端接口) | `accounts.wxw_emoji_packs` | `true`，登录后可通过 `/api/v1/custom_emojis` 读取个人表情包分组和顺序 |
| [profile_rich_text](modules/profile_rich_text/README.md#客户端接口) | `accounts.wxw_note_mime_types` | `text/plain`、`text/x.misskeymarkdown`、`text/markdown`、`text/html`，简介可用格式 |
| [status_emoji_reactions](modules/status_emoji_reactions/README.md#客户端接口) | `statuses.wxw_reaction` | `true`，支持嘟文表情回应 |
| [status_remote_visibility](modules/status_remote_visibility/README.md#客户端接口) | `statuses.wxw_remote_visibility` | `true`，支持嘟文外站可见性 |

停用对应模块时省略该字段，嘟文可用格式读取 `statuses.supported_mime_types`

## 版权声明

> (> ʌ <) 都看到这了，点个 Star 吧 ~

基准源码

- [mastodon / AGPL-3.0][1]

互操作参考

- [mastodon-glitch / AGPL-3.0][2]
- [misskey / AGPL-3.0][3]

实例主题

- [Mastodon Bird UI / MIT][4] — Mastodon Bird UI
- [Tangerine Neue / MIT][5] — Tangerine UI
- [NIPPON COLORS][6] — 桜主题配色参考

相关依赖

- [Shiki / MIT][7] — 代码高亮
- [Commonmarker / MIT][8] — Markdown 解析与渲染
- [Elasticsearch Analysis IK / Apache-2.0][10] — 全文搜索中文分词
- [Elasticsearch Analysis STConvert / Apache-2.0][11] — 全文搜索繁简转换

###### 引用的项目、主题与相关依赖保留各自的版权及许可证

AGPL-3.0 © wxw.moe

  [1]: https://github.com/mastodon/mastodon
  [2]: https://github.com/glitch-soc/mastodon
  [3]: https://github.com/misskey-dev/misskey
  [4]: https://github.com/rollecode/mastodon-bird-ui
  [5]: https://github.com/mattbirchler/Tangerine-Neue-for-Mastodon
  [6]: https://nipponcolors.com
  [7]: https://github.com/shikijs/shiki
  [8]: https://github.com/gjtorikian/commonmarker
  [10]: https://github.com/infinilabs/analysis-ik
  [11]: https://github.com/infinilabs/analysis-stconvert
