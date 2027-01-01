# X# - WorkStation · iOS

桌面工作站的 iOS 伴侣，最低支持 iOS 16，Bundle ID 为 `app.xsharp.workstation`。账号、色标与会话清单由桌面下发。手机只调整本机保存和流量偏好，打开应用后按需手动同步。无 APNs、后台刷新或常驻任务。

## 构建与测试

用带 iOS 17 或更新 SDK 的 Xcode 打开 `WorkStation.xcodeproj`，选择共享方案 `WorkStation` 与 iPhone 模拟器。用 **Product → Run** 启动应用，**Product → Test** 运行 `WorkStationTests`。只使用系统框架和 SQLite，无需安装第三方依赖。

在 macOS 上也可用 `xcrun simctl list devices available` 查看可用 iPhone 模拟器，将其 UDID 赋给 `SIMULATOR_ID` 后执行：

```sh
xcodebuild -project WorkStation.xcodeproj -scheme WorkStation \
  -configuration Debug -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO build test
```

[GitHub Actions 工作流](.github/workflows/ios.yml) 在推送、拉取请求或手动触发时运行。macOS runner 自动选择可用的 iOS 16 以上（含 16）iPhone 模拟器，执行上述无签名构建和单测。测试使用临时目录、模拟通道与合成数据，无需真实账号、配对码或签名材料。CI 结果以 Actions 记录为准。

## 真机侧载

1. 在 Mac 上用 Xcode 登录自己的 Apple 账号，连接并信任 iPhone，按设备提示启用开发者模式。
2. 打开应用 target 的 **Signing & Capabilities**，启用自动签名并选自己的 Personal Team。若默认标识符不可注册，只在本机签名配置中换成唯一的 Bundle ID。
3. 选择连接的 iPhone，执行 **Product → Run**。真机须使用个人签名，签名过期后重新构建安装。无需购买开发者会员，模拟器构建产物不能直接安装到手机。签名材料和个人工程配置请留在本机。

## 配对与同步

1. 先准备遵循 Android 仓库 `CHANNEL.md` 的桌面适配器及专用 HTTPS 目录。可选局域网直连或 WebDAV 中转。现有 mini 只提供本机 CLI，单独生成配对码无法提供此目录。目录须使用系统信任的证书，支持 GET（准确的 Content-Length）和 PUT（含条件创建），禁止重定向。请限制访问，不使用公开目录，地址中不要放凭据、查询参数或片段。
2. 在桌面生成 10 分钟内有效的一次性配对码。手机进入**账号 → 配对桌面**，选择同一通道，填写目录地址并手输 32 位十六进制码（可含连字符）。局域网模式需允许本地网络访问。若提交结果不确定，在桌面核对设备并申请新码。
3. 在桌面确认新设备，回到手机点**立即同步**。只有确认后才接收配置。此后每次打开应用由用户手动同步，心跳超过 5 分钟显示桌面离线，本机存档仍可查看。
4. 在**设置**逐个勾选会话，默认全不选。回到**账号**点**立即同步**，在**存档**按会话分页查看。按账号、会话和消息 ID 去重。取消勾选停止更新并保留已下载内容。仅同步文字与缩略图，点击原图或视频时才下载，校验完整摘要后缓存。
5. **设置 → 同步流量**默认仅 Wi-Fi、每日 100 MiB。可修改上限后点**保存上限**，0 表示不限。配对、同步、原件与撤销按加密信封字节计量，按本机自然日重置，失败传输也可能消耗预留额度。网页浏览不受此策略控制。
6. **设置 → 解除配对**会清除本机设备密钥、该配对的配置、存档、媒体与账号网页分区，并尝试通知桌面。若撤销请求未送达，请在桌面移除设备。当天用量与未过期的配对码消费记录保留。

## 本机隔离与通道

- 点账号进入独立的 X 网页分区，请在 X 网页内登录对应账号。iOS 17 起按账号使用独立持久化 `WKWebsiteDataStore`。iOS 16 每账号使用独立内存分区，进程结束后需重新登录。应用不采集密码、不读取或导出 Cookie。
- 与 Android 通道共用 `.offer`、条件创建的 `.join`、`.state`、会话分页、媒体分块与 `.revoke` 约定。设备密钥和目录地址存入本机钥匙串。iOS 不写 `.push`，不登记推送令牌。配置仅从桌面接收。
- 不要提交个人签名、密钥、配对码、会话数据或本机存档。

## 许可

[PolyForm Noncommercial License 1.0.0](LICENSE)。应用的**设置 → 关于**包含完整许可和署名。再分发和衍生作品须在关于或致谢页保留署名。

Required Notice: X# - WorkStation
