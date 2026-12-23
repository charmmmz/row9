# Row 9 iOS 的 TestFlight 构建

## Xcode Cloud 自动构建

向 `charmmmz/row9` 的 `main` 分支推送任意文件变更，都会触发 Xcode Cloud 的 `Main` 工作流。
再次推送时，系统会取消同一分支上仍在排队或运行的同类自动构建。

- 工作流使用最新正式版 Xcode 和 macOS，打开仓库中的
  `ios/Row9/Row9.xcodeproj`，按共享方案 `Row9` 执行 Release 归档。
- `Archive - iOS` 的分发选项为 `App Store Connect`。归档上传后，打开下方的
  `Row 9` 应用记录，在 TestFlight → iOS 中查看处理结果。
- 构建成功并通过 Apple 处理后，`TestFlight Internal Testing - iOS` 会把
  `Archive - iOS` 的构建分发给新应用的 `Row 9 Internal` 组。此流程不涉及外部测试或 App Store 审核。
  如需排查未收到的构建，请检查 `Main` 的 Post-Actions 是否仍关联该组。
  [Xcode Cloud 的自动分发](https://developer.apple.com/documentation/xcode/distributing-your-xcode-cloud-builds-through-testflight)
  需要这一步，仅打开测试组的自动分发开关无法覆盖云构建。
- 如需补跑，在 App Store Connect 的 Xcode Cloud 中选择 `Row9` → Builds →
  Start Build，选择 `Main` 和 `main`，无需推送空提交。

服务端镜像仍由 GitHub Actions 独立构建。

## 应用标识

新应用和 [Row 9 Legacy](https://appstoreconnect.apple.com/apps/6847016643/distribution/info) 是两条独立的记录。原有构建和测试组留在旧记录下。测试者需要在 TestFlight 中接受新组的邀请，安装新版后重新登录并授权通知。新应用无法直接读取旧版钥匙串。切换推送配置前请查看 [APNs 部署说明](../docker/readme.md#ios-live-activity--apns-推送配置)。

| 项目 | 值 |
| --- | --- |
| App Store Connect | [Row 9](https://appstoreconnect.apple.com/apps/6847510458/distribution/info)（Apple ID `6847510458`） |
| App Bundle ID | `com.charm.row9` |
| SKU | `row9-ios` |
| Widget Bundle ID | `com.charm.row9.widgets` |
| 通知内容扩展 | `com.charm.row9.notification` |
| 通知服务扩展 | `com.charm.row9.notification-service` |
| App 和 Widget 的共享群组 | `group.com.charm.row9` |
| App 版本 | `0.1.0` |
| 首个构建号 | `1` |
| 最低系统版本 | iOS 17.0 |
| 签名 Team | `3MSS7DJGVR` |

`MARKETING_VERSION` 决定 TestFlight 显示的 App 版本。
[Xcode Cloud 自动递增构建号](https://developer.apple.com/documentation/xcode/setting-the-next-build-number-for-xcode-cloud-builds)，
无需为每次推送修改 `CURRENT_PROJECT_VERSION`。本地导出使用工程里的构建号，手动上传前要确认
该版本下的构建号尚未使用。修改 `ios/Row9/project.yml` 后，请重新运行 XcodeGen
并提交生成的工程和共享方案。

## 本地验证

主屏幕图标和 App 内的放映员头像共用[透明原图](../assets/row9.png)。更换原图后，在仓库根目录运行
`python3 ios/Row9/sync_marks.py` 同步素材，运行 `python3 ios/Row9/sync_marks.py --check` 检查是否一致。
如需调整图层位置或深浅色背景，用 [Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
打开 [AppIcon.icon](../ios/Row9/Row9App/AppIcon.icon)。

```bash
cd ios/Row9
xcodegen generate

xcodebuild test \
  -project Row9.xcodeproj \
  -scheme Row9 \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5'

xcodebuild archive \
  -project Row9.xcodeproj \
  -scheme Row9 \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath /tmp/Row9-0.1.0-1.xcarchive

xcodebuild -exportArchive \
  -archivePath /tmp/Row9-0.1.0-1.xcarchive \
  -exportPath /tmp/Row9-0.1.0-1-export \
  -exportOptionsPlist ExportOptions-TestFlight.plist
```

手动上传前在 Xcode Organizer 中执行 Validate App，确认归档的版本和构建号符合预期，
App 与 Widget 的签名来自同一 Team，并确认分发归档的 `aps-environment` 为
`production`。

## 签名与测试分发

1. 在 Apple Developer 中确认 App ID `com.charm.row9` 已启用 Push
   Notifications。为上表中的三个扩展建立对应标识。将 `group.com.charm.row9` 同时分配给主应用和 Widget，
   用于读取锁屏缩略图。通知内容与通知服务扩展不需要访问该群组。重新生成受影响的签名配置文件，
   或让 Xcode 自动管理签名。检查归档的 `PlugIns` 目录包含三个扩展。
2. 在 App Store Connect 选择已有的 `Row 9` 记录，核对主 App 的
   Bundle ID。该记录于 2026-12-15 创建，主要语言为简体中文，采用受限访问。
3. Xcode 根据分发描述文件写入生产环境的 `aps-environment`，无需手改工程。
   云端已上传的归档无需在 Organizer 重复上传。
4. 在 TestFlight → Internal Testing → `Row 9 Internal` 中核对成员和构建。
   首次受邀者需在设备上用 TestFlight 接受邀请。需要补发旧构建时，可
   [手动添加到测试组](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)。
   需要邀请外部测试者时，再准备
   TestFlight App Review 信息并提交首个外部测试构建。

## TestFlight 元数据草案

### Beta App Description

> Row 9 是连接自托管 Row 9 服务的原生 iOS 客户端，可查看个性化首页和播放状态，
> 搜索媒体资源，管理下载与订阅，并通过通知和 Live Activity 跟踪下载进度。使用前需要
> 一个可由测试设备访问的 Row 9 服务。

### What to Test

> 请重点测试首次登录与会话恢复、首页推荐和媒体详情、资源搜索与下载、下载列表实时更新、
> 订阅管理、播放状态、通知及 Live Activity。反馈时请注明 iPhone 型号、iOS 版本、
> Row 9 服务端版本，以及使用局域网地址还是 HTTPS 外网地址。

### Review Notes

外部 TestFlight 审核需要 Apple 能实际进入 App。不要把审核账号密码提交到 Git：

- 在 App Store Connect 的 Beta App Review Information 中填写一个临时审核账号。
- 服务器地址必须能从 Apple 审核网络访问，不能只在家庭局域网、VPN 或私有 DNS 中可用。
- 账号至少应能打开首页、搜索、下载列表、订阅和设置；如不允许真实下载，在审核说明中
  明确哪些操作使用只读或演示数据。
- 审核结束后撤销临时账号，并检查服务日志中是否还有有效会话。

Feedback Email、审核联系人电话和临时账号必须在 App Store Connect 中人工填写。

## 旧版 Row 9 Legacy 的构建记录

### 2026-12-15 旧版首次云构建验证

手动从 `main` 的 `b9143373` 启动 `Main`，Xcode Cloud 的 Build 1 归档成功。
首包 `0.1.0 (1)` 在配置自动分发前已上传，手动加入 `Row 9 Internal` 后显示
`Ready to Test`。随后核对了 `Main` 保存的内测组设置，未重复构建同一提交。

### 2026-07-28 旧版本地首包验证记录

- Xcode 26.6、iOS 26.5 SDK 满足当前 App Store Connect 的 iOS 26 SDK 要求。
- 完整测试通过：177 个单元测试和 2 个 UI 测试，0 失败。
- `0.1.0 (1)` Release Archive 成功，App 与 Widget 的显示名、版本和最低系统版本正确。
- App Store Connect 导出成功，App 与 Widget 使用同一 Team 的 Cloud Managed Apple
  Distribution 签名和 Store Provisioning Profile。
- 导出的 App entitlement 为 `aps-environment=production`、`get-task-allow=false`，
  并包含 TestFlight 所需的 `beta-reports-active`。
- 导出的 IPA 包含有效的 `PrivacyInfo.xcprivacy`，深度代码签名校验通过。

本次本地验证未包含在线 Validate/Upload、元数据填写，以及真实 TestFlight 安装后的
登录、推送和 Live Activity 验证。

## 隐私与合规

- App 的隐私政策 URL 使用已公开的
  `https://github.com/charmmmz/row9/blob/main/docs/ios-privacy.md`。
- 当前客户端没有广告、分析 SDK 或跨 App/网站跟踪；App Store Connect 的隐私回答必须
  与实际部署和未来引入的 SDK 保持一致。
- App 使用 `UserDefaults` 保存仅本 App 可访问的偏好，隐私清单以 Apple 批准原因
  `CA92.1` 声明。
- App 只使用 Apple 系统提供的 HTTPS、Keychain 和 APNs 能力，没有实现自有加密算法，
  因此 Info.plist 将 `ITSAppUsesNonExemptEncryption` 设为 `NO`。如果未来加入 VPN、
  自定义加密或相关第三方库，需要重新评估出口合规。
- App 支持连接局域网中的自托管服务，因此包含本地网络用途说明。首次触发系统权限提示时，
  应分别验证允许和拒绝两条路径。

## 首包验收清单

- [ ] XcodeGen 生成结果与 `project.yml` 一致，Git diff 中没有意外工程改动。
- [ ] 单元测试和 UI 测试通过。
- [ ] Release Archive 和 Validate App 通过。
- [ ] App 图标为无透明通道的 1024×1024 RGB PNG。
- [ ] 真机验证冷启动、登录、退出登录、前后台恢复和网络错误提示。
- [ ] 在 iPhone 竖屏、iPhone 横屏和 iPad 分屏/旋转状态下检查主要页面布局。
- [ ] 分别使用 HTTPS 外网地址和局域网地址验证登录。
- [ ] 真机允许通知后，服务端记录生产 APNs token。跟踪入库任务，核对灵动岛暂停与继续、等待入库和可观看提醒。仅下载任务应只收到下载完成提醒。
- [ ] 长按通知检查剧照和待播操作。无图时仍可查看文字，切换账号后旧通知不能操作新账号的任务。
- [ ] 真机开始下载后可以启动、更新并结束 Live Activity。
- [ ] App Store Connect 中已填写 Beta 描述、What to Test 和 Feedback Email。
- [ ] 外部测试前已填写审核联系人、可访问的服务器地址和临时审核账号。
- [ ] App Privacy 选择与本隐私说明及实际服务器数据流一致。
