# Apple Handoff 播放器接力实施方案

日期为 2026-12-27。

状态为 `feat/handoff` 分支上的讨论基线。

## 目标和边界

本功能专指 Apple Continuity 里的应用接力。Aonsoku 在 iPhone、iPad 或 Mac 上发布当前播放器状态，另一台 Apple 设备接收后恢复同一份播放器快照。

第一版只接力播放器，不接力普通页面。接力内容包括当前曲目、播放进度、完整播放器队列和播放模式。目标设备恢复为暂停状态，用户手动点击播放后，从接力时记录的进度继续播放当前曲目。

源设备在接力后保持原状。Apple Handoff 不暂停源设备，也不转移协调服务里的播放会话所有权。它只是把播放器状态复制到目标设备。

## 与协调服务 Handoff 的区别

仓库现有的协调服务也使用 Handoff 一词描述播放会话迁移。那套能力继续保留，但必须和 Apple Handoff 分开。

- Apple Handoff 使用系统的 `NSUserActivity`
- Apple Handoff 不依赖协调服务器或设备注册
- Apple Handoff 不暂停源设备
- Apple Handoff 不提交播放会话世代
- Apple Handoff 不执行远程控制命令
- 协调服务 Handoff 继续负责明确的跨设备播放接管

代码和文档中使用 `AppleHandoff`、`CoordinationHandoff` 和 `PlaybackHandoff` 这样的明确名称，避免共用一个状态机或状态字段。

## 接力状态模型

接力载荷表示一个暂停的播放器快照。建议使用版本化的 Swift Codable 模型，由 AonsokuKit 提供编码和解码。

### 必填字段

- 载荷版本
- 活动类型
- 源设备平台和显示名称
- 当前曲目 ID
- 接力时的播放进度，单位为秒
- 当前曲目在上下文队列中的索引
- 上下文队列中的曲目 ID 顺序
- 用户队列中的曲目 ID 顺序
- 是否处于用户队列
- 随机播放开关
- 循环模式
- 接力生成时间
- 队列是否完整，以及是否发生载荷降级

### 可选字段

- 播放器的音量和 ReplayGain 状态
- 上下文来源类型、来源 ID 和来源名称
- 已播放用户队列历史，用于恢复前进和后退语义
- 源设备当时的播放状态，仅用于显示来源状态，不决定目标设备是否自动播放

目标设备收到完整载荷后始终以暂停状态构造播放器。播放按钮使用接力时的曲目和进度，下一曲、上一曲、队列菜单、随机播放和循环模式都基于恢复后的完整队列运行。

活动发布前需要检查载荷大小。超过 Apple Handoff 可接受的活动载荷限制时，活动降级为当前曲目和进度，并携带降级标志。目标设备恢复后只建立当前曲目，不伪造完整队列，同时向用户提示队列未完整接力。

活动载荷只传递可重建的标识和状态。不能包含密码、协调服务令牌、签名媒体 URL、认证封面 URL、本机文件路径或完整歌曲元数据缓存。目标设备使用自己的账号、`LibraryService` 和网络服务按曲目 ID 重新加载内容。

## Apple 平台机制

应用使用 `NSUserActivity` 发布播放器活动。活动声明反向域名形式的 `activityType`，设置 `isEligibleForHandoff`，填写播放器快照后调用 `becomeCurrent()`。当前曲目、队列或关键播放状态改变时更新活动。播放器没有可接力状态时调用 `resignCurrent()` 或 `invalidate()`。

`Aonsoku` 和 `AonsokuMac` 两个 target 都要在 `Info.plist` 的 `NSUserActivityTypes` 中注册相同的活动类型。活动类型建议使用 `com.realtvop.aonsoku.player`。

接收路径需要覆盖以下情况。

- iOS 场景已运行时通过 `scene(_:continue:)` 接收
- iOS 冷启动时读取 `UIScene.ConnectionOptions.userActivities`
- macOS 通过 `NSApplicationDelegate` 的 Handoff 回调接收
- macOS 在主窗口尚未创建时先创建或激活主窗口，再恢复播放器

## 代码落点

### 共享 Apple 服务

在 `ios/AonsokuKit` 增加独立的 `AppleHandoffService` 和播放器活动模型。服务负责创建、更新、失效和解码 `NSUserActivity`，不负责播放，也不直接操作 Router。

服务通过受控接口向 `AppModel` 暴露以下能力。

- 发布当前播放器快照
- 失效当前播放器活动
- 接收并校验外部播放器快照
- 将恢复请求交给 `PlayerStore`

UIKit、AppKit 和系统生命周期条件只放在现有 `Platform/` 边界或平台 AppDelegate 文件中。共享状态模型不能导入 UIKit 或 AppKit。

### 播放器状态来源

活动内容由 `PlayerStore` 的当前状态生成。队列导出可以复用统一核心的队列快照语义，但 Apple Handoff 需要独立的 Apple 载荷包装，不能复用协调服务事务对象。

活动更新应发生在以下状态变化之后。

- 当前曲目改变
- 上下文队列或用户队列改变
- 当前索引改变
- 随机播放或循环模式改变
- 用户主动暂停、恢复或跳转
- 播放进度达到节流更新时间

播放进度不需要每个音频时钟都更新。服务应使用节流更新，避免频繁写入系统活动。

### iOS

`ios/Aonsoku/iOS/App/AppDelegate.swift` 和 `ios/Aonsoku/iOS/App/SceneDelegate.swift` 把系统回调交给 `AppleHandoffService`。恢复请求交给 `PlayerStore`，由播放器构造完整队列并设置当前曲目和进度，最后保持暂停。

### macOS

`ios/Aonsoku/Mac/App/MacAppDelegate.swift` 负责接收 AppKit Handoff 回调。接收后确保主窗口可见，再将播放器恢复请求交给共享服务和 `PlayerStore`。macOS 不得写入 Electron 的数据目录或用户 Documents 目录。

## 恢复流程

目标设备收到活动后按以下顺序处理。

1. 验证活动类型和载荷版本
2. 验证当前用户和账号作用域
3. 验证当前曲目、队列索引和队列 ID
4. 通过本机库或网络服务加载队列歌曲
5. 构造上下文队列和用户队列
6. 恢复当前曲目、进度、随机播放和循环模式
7. 将播放器设置为暂停
8. 打开或聚焦播放器界面
9. 用户点击播放后从接力进度继续

恢复失败时保留目标设备原来的播放器状态，显示可理解的错误，不清空本地队列。

## 第一版不包含的能力

- 页面导航接力
- 自动播放
- 暂停或控制源设备
- 协调服务器注册和远程命令
- 播放会话所有权转移
- 将完整歌曲元数据或媒体 URL写入活动
- Android 或 Web 作为 Apple Handoff 接收端

## 验收标准

- iPhone、iPad 和 Mac 可以互相发布和接收播放器活动
- 接力后目标设备显示相同的当前曲目、进度、队列和播放模式
- 目标设备始终保持暂停，用户点击播放后从接力进度开始
- 源设备保持原来的播放或暂停状态
- 下一曲、上一曲、随机播放、循环和用户队列在目标设备正常工作
- 接力不触发协调服务 Handoff，不暂停或控制源设备
- 活动中没有密码、令牌、签名 URL、本地路径或完整元数据缓存
- 应用运行中和冷启动都能恢复播放器
- 目标设备恢复失败时不破坏本地播放器状态
- 超大队列只恢复当前曲目和进度，并明确提示队列未完整恢复

## 实施顺序

1. 定义 `AppleHandoffPlayerState` 和活动类型常量
2. 在 iOS 和 macOS target 注册 `NSUserActivityTypes`
3. 接入播放器状态到 `AppleHandoffService` 的节流发布
4. 接入 iOS 场景和冷启动接收
5. 接入 macOS AppKit 接收和主窗口恢复
6. 将快照恢复接入 `PlayerStore`，确保目标设备保持暂停
7. 验证三端互接、队列恢复和进度恢复
8. 更新 Apple 架构文档和上游 PR 说明
