# Streaming 媒体地址映射

镜像站可使用自己的媒体域名。Streaming 按 WebSocket 或服务器发送事件（SSE）请求的 `Host` 选择映射，在发送事件前替换载荷中的媒体地址。

在 Docker Compose 的 `streaming` 服务中设置 `STREAMING_MEDIA_HOSTS`。

```yaml
services:
  streaming:
    environment:
      STREAMING_MEDIA_HOSTS: >-
        {
          "wss.example.net": {"s3.example.com": "s3.example.net", "cache.example.com": "cache.example.net"},
          "wss.example.org": {"s3.example.com": "s3.example.org", "cache.example.com": "cache.example.org"}
        }
```

- 外层键填写请求域名，省略端口。匹配时忽略域名大小写和请求中的端口。
- 内层键是原媒体地址，值是替换地址。按上例，连接 `wss.example.net` 时，事件中的 `s3.example.com` 会替换为 `s3.example.net`。
- 变量为空、请求域名未配置或其映射为空时，发送原始载荷。没有匹配到的地址保留原值。
- 变量须为有效的 JSON 对象。格式错误会阻止 Streaming 启动。使用旧版 `source` 和 `hosts` 的配置需改成上例的结构。

替换按字面匹配整个事件载荷。同一位置能匹配多个来源时，优先使用较长的一项，每处只替换一次。REST API 仍返回原来的媒体地址。
