# 回响 iOS

SwiftUI 客户端开发版，最低 iOS 26。采用系统 TabView、导航栏和 Liquid Glass 控件。参考 Android 仓库 youareanimal/huixiang（5fb9fd4），网络协议对应 youareanimal/huixiang-web（a9c02ad）的 Gateway.kt 和 WebSession.kt。没有内嵌网页。

## 编译

在安装 Xcode 26 和 Homebrew 的 Mac 上运行以下命令。

```sh
brew install xcodegen
swiftc App/Models.swift Tests/Smoke.swift -o /tmp/huixiang-smoke && /tmp/huixiang-smoke
xcodegen generate
open HuiXiang.xcodeproj
```

首次构建需要联网拉取 swift-opus 及其 libopus 子模块。选择 iPhone 模拟器运行。真机需要在 Signing & Capabilities 设置团队及可用的 Bundle ID。工程由 project.yml 生成，请修改配置文件后重新生成。GitHub Actions 负责无签名构建和模型测试。

## 联调

1. 部署自己的回响 Web 网关，使用有效 HTTPS 证书，反向代理 /ws 和 /files/。客户端需要输入 HTTPS 根地址。网关启用 ACCESS_TOKEN 时输入相应口令，否则留空。
2. 仅连接可信网关。它会处理登录凭据、身份、语音和文件。游客身份按网关保存在本机钥匙串。昵称、网关地址和本地收藏保存在偏好设置中。退出连接后需重新登录。
3. 选择游客或 myTeamSpeak 登录。账号模式使用账号昵称及同步身份。输入 TeamSpeak 地址和可选端口，默认 9987。邀请链接解析主机和端口，密码和频道单独填写。
4. 使用两台设备验证频道切换、私聊、最近 50 条频道历史和戳一戳。长按频道可管理频道。管理权限由服务器校验。
5. 默认关闭麦克风。在 Opus 频道测试开麦、按住说话、能量阈值检测、扬声器静音、切换频道和断开连接。请在真机检查来电、锁屏、耳机切换和回声。
6. 在测试频道上传小文件，再下载并从分享面板保存，核对内容。测试无权限和同名文件错误。

## 已知差距

尚未完成原生 TeamSpeak 直连、自动重连、Android 音频处理和抖动缓冲、屏幕与摄像头串流、好友云聊天、后台恢复和通知。需要网关，无法直接复用 Kotlin/JVM 协议模块。未完成真机和服务端验收，不能作为发行版使用。
