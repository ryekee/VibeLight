# VibeLight 推送通知（Bark）设计文档

**日期**：2026-06-15
**状态**：草稿（待用户确认）
**作者**：通过 brainstorming 与 Carmela 协作产出

---

## 1. 目标

在现有"灯光提醒"之外，给用户增加**可选的手机推送通知**：当某个 Claude Code 会话进入需要用户介入或刚完成的状态时，向用户的手机推一条消息。

灯光是**持续的环境信号**（一直亮着无所谓）；推送是**打断性的离散信号**（推多了即骚扰）。因此本功能的核心不是"能不能推"，而是"克制地在正确时机推"，并且**默认关闭、由用户在设置里显式开启**。

推送通道采用 [Bark](https://github.com/Finb/Bark)：用户在 iPhone 装 Bark app 拿到 device key，服务端（公共 `https://api.day.app` 或自托管）即可通过一个 HTTP 请求推送到设备。Bark 走 APNs，**不依赖本地网络**——这正好补上"离家时灯够不着"的盲区。

**v1 范围**：
- 仅 Bark 一种通道（协议化，未来可加 ntfy / Pushover / macOS 原生通知）。
- 仅 Claude Code（与现有事件源一致）。
- 按**单个会话**触发，消息携带项目路径。

**非目标（本期不做）**：
- 点击推送跳回终端（依赖未实现的 P5「terminal pane jump-back」）。
- 自定义推送图标。
- 全局推送限流。
- 把推送配置加进 onboarding 向导（保持向导聚焦核心灯光流程）。

## 2. 触发模型

### 2.1 触发状态

7 个状态中，仅以下三个触发推送（其余状态只反映在灯光上）：

| 状态 | 含义 | 触发来源 |
|---|---|---|
| `WAITING_INPUT` | Agent 在等你输入 | `notification` hook（非权限消息） |
| `NEEDS_AUTH` | Agent 请求工具授权 | `notification` hook（含 `permission`/`approve`） |
| `DONE` | Agent 完成一轮回复 | `stop` hook |

每个状态在设置中有独立开关，默认三个全开。`triggerStates` 在配置中用 `Set<State>` 表示，便于未来增减而不改结构。

### 2.2 粒度：按单个会话

推送按**单个会话**触发，而非全局有效状态（effective state）。灯光显示的是 arbiter 跨所有会话仲裁出的单一状态（多会话时只显示优先级最高者）；但推送的价值在于告诉用户**具体哪个会话**需要处理，因此消息携带该会话的项目路径（`cwd` 末段）。

后果：N 个会话同时进入触发态会产生 N 条推送。通过"按项目分组"（Bark `group` 参数）缓解通知中心刷屏。全局限流标记为未来工作，本期不做。

### 2.3 边沿触发与去重

推送**只在状态跨越边沿时**触发：仅当某会话的状态从"非该状态"变为"该触发状态"时推一次。

- 同一状态的重复事件（如多次 `notification` hook 都落在 `WAITING_INPUT`）**不重复推**。
- `DONE` 在 `stop` hook 那一刻推一次；下一个 prompt 进来转 `working`，再次 `stop` 才会再推——符合"每跑完一轮提醒一次"的预期。

### 2.4 与 Pause / 离家的交互

- **Pause（菜单暂停）静音推送**：Pause 视为"勿扰"，同时停灯光与推送。
- **离家不静音推送**：离家时 HA 不可达、灯灭，但推送照常——这正是推送最有价值的场景。

实现上天然成立：`EventRouter` 的 `paused` 标志由菜单 Pause 控制；而"离家"（`isAtHome`）目前**仅是菜单/设置页的状态指示灯**，并未通过 `setPaused` 掐断驱动。因此边沿检测里只需判断 `!paused`，即得到"Pause 静音、离家不静音"，无需额外逻辑。

## 3. 架构与组件归属

沿用现有分层（`Core` 纯模型无 I/O，`Net` 管 I/O，`app` 管 UI）。

```
┌──────────────────┐   POST /event    ┌────────────────────────────┐
│ Claude Code hook │ ───────────────► │ EventRouter                │
└──────────────────┘                  │  ├─ store.handle(event)    │ ──► LightDriver ──► HA ──► 💡
                                       │  ├─ 边沿检测（前后状态 diff）│
                                       │  └─ notifier.notify(...)   │ ──► Bark ──► APNs ──► 📱
                                       └────────────────────────────┘
```

### 3.1 `VibeBrokerCore`（纯模型，无 I/O）

- **`NotificationConfig`**（新）：
  ```swift
  public struct NotificationConfig: Codable, Sendable, Equatable {
      public let enabled: Bool
      public let serverURL: URL          // 默认 https://api.day.app，可填自托管
      public let deviceKey: String       // Bark app 里的设备 key
      public let triggerStates: Set<State>   // 默认 [.waitingInput, .needsAuth, .done]
  }
  ```
- **`Config`** 增加字段 `notifications: NotificationConfig`，并更新内部 `Raw` 解析。`notifications` 在 `parse` 中**可选**：缺省即视为 `enabled=false`（NoopNotifier），保证老配置文件向后兼容、不报错。

### 3.2 `VibeBrokerNet`（I/O 层）

- **`Notifier`**（新协议，与 `LightDriver` 平行）：
  ```swift
  public protocol Notifier: Sendable {
      func notify(_ event: NotificationEvent) async
  }
  ```
- **`NotificationEvent`**（新 struct）：投递所需最小信息
  ```swift
  public struct NotificationEvent: Sendable, Equatable {
      public let state: State
      public let cwd: String?
      public let sessionId: String
      public let message: String?   // 触发事件的 hook 消息（如有），来自 event.notificationMessage
  }
  ```
- **`BarkNotifier`**：持有 `NotificationConfig`，把 `NotificationEvent` 映射为 Bark 请求，用 `URLSession` 发出（与 `HAClient` 同款 HTTP 写法）。另提供 `sendTest()` 供设置页验证配置。
- **`NoopNotifier`**：空实现，未启用/未配置时使用。
- **`EventRouter`**：新增持有 `any Notifier`，在 `handleEvent` 内做边沿检测（见 §4）。新增 `setNotifier(_:)`，与现有 `setDriver(_:)` 对称。
- **`BrokerHost`**：像构造 `driver` 一样从 config 构造 notifier（`enabled && !deviceKey.isEmpty` → `BarkNotifier`，否则 `NoopNotifier`）；`reload(config:)` 时重建并 `router.setNotifier(...)`。

### 3.3 `vibelight-app`（SwiftUI）

- **`NotificationsPage`**（新设置页）：见 §7。
- **`SettingsDestination`** 枚举 + 侧栏（`SettingsSection`）注册新页，沿用 `IntegrationsPage` 模式。
- **`SettingsStore`** 新增：`pushEnabled: Bool`、`barkServerURL: String`、三个触发状态开关（默认全开）。对应 `Keys` 与 `resetAll()` 同步更新。
- **`PushKeyStore`**（新，仿 `TokenStore`）：device key 属密钥，文件存储，不进 UserDefaults。
- **`ConfigBuilder`**：把上述设置 + `PushKeyStore` 组装进 `Config.notifications`。

> 设计要点：`BarkNotifier` 只依赖 `NotificationConfig` 与 `NotificationEvent`，不依赖 app 层，因此 headless CLI（`vibelight-broker`）同样能用。协议化后将来加其他通道只是再写一个 `Notifier` 实现。

## 4. 数据流与边沿检测

在 `EventRouter.handleEvent` 内，围绕已有的 `store.handle` 增加（伪代码）：

```
1. before = snapshot()[event.sessionId]?.state          // 取旧状态
2. await store.handle(event)                             // 现有逻辑
3. after  = snapshot()[event.sessionId]                  // 现有代码已在此处取 snapshot，可复用
4. if let rec = after,
      rec.state != before,                               // 真正发生了跨越
      config.notifications.enabled,
      config.notifications.triggerStates.contains(rec.state),
      !paused {                                           // Pause 静音；away 不走 paused，故不静音
      let ev = NotificationEvent(state: rec.state, cwd: rec.cwd,
                                 sessionId: rec.id, message: event.notificationMessage)
      Task { await notifier.notify(ev) }                  // fire-and-forget，不阻塞事件处理
   }
```

刻意决定：
- **只在边沿触发**（`rec.state != before`），避免同状态反复推。
- **不走 debounce**：debounce 是为防灯光在快速 REST 下抖动；推送本就只在真实状态变化时发，无抖动问题，故即时推、异步发。
- **`message` 就地取自 `event.notificationMessage`**，无需回 store 查（store 也不保存它）。
- **Pause 检查复用现成的 `paused`**，天然得到目标交互行为。

## 5. Bark 请求与「智能默认」映射

终点为 `<serverURL>/<deviceKey>`，用 **POST + JSON body**（比拼 URL 路径更稳，支持中文/特殊字符）。

`BarkNotifier` 按状态映射默认值：

| 触发状态 | title | level | sound | 备注 |
|---|---|---|---|---|
| `WAITING_INPUT` | ⏳ Claude 在等你 | `timeSensitive` | `bell` | 需穿透专注模式 |
| `NEEDS_AUTH` | 🔐 需要你授权 | `timeSensitive` | `alarm` | 最紧急；用 timeSensitive 而非 critical（critical 太吵且需单独授权） |
| `DONE` | ✅ Claude 跑完了 | `active` | 默认 | 信息性，不打断专注模式 |

公共字段：
- **body** = 项目名（`cwd` 末段，如 `myproject`；`cwd` 为空时用 `sessionId` 前缀）+ `message`（若有，截断约 100 字）。
- **group** = 项目名 —— 同项目推送在通知中心归组，不刷屏，也便于单独静音某项目。

本期**不做**（YAGNI，标为未来）：`url`（点击跳转，依赖未实现的终端跳回）、`icon`（需托管图片）、`critical` 级别（太侵入）。

## 6. 错误处理

与项目"绝不阻塞、静默降级"的既有哲学一致：
- 推送以 `Task{}` **fire-and-forget** 发出，绝不阻塞事件处理或灯光渲染。
- `URLSession` 设短超时（5 s）；任何失败（无网络、key 错、服务器 5xx）以 `try?` **静默吞掉**、不上抛——与现有灯光驱动（`BrokerEmulatedDriver`/`ScenePackDriver` 同样 `try?` 吞掉 HA REST 失败）的约定一致。诊断入口是下面的「发送测试通知」按钮（投递路径刻意不打日志，避免泄露 device key / 推送正文）。
- 未启用 / `deviceKey` 为空 → `BrokerHost` 装 `NoopNotifier`；`EventRouter` 另有 `enabled` 闸，关时连 `NotificationEvent` 都不构造。
- 设置页提供 **「发送测试通知」按钮**（仿 `NetworkPage` 探测按钮）：`BarkNotifier.sendTest()` 返回 `Result`，UI 内联显示 ✓ 已发送 / ✗ 错误——这是用户验证 `serverURL` + `deviceKey` 是否正确的可靠途径。

## 7. 设置页 UI（`NotificationsPage`）

挂到 `SettingsDestination` 枚举 + 侧栏，沿用 `IntegrationsPage` 风格：

- **启用推送通知**（Toggle）。
- **Bark 服务器 URL**（TextField）：默认 `https://api.day.app`，提示"公共服务器或你的自托管地址"。
- **Device Key**（`SecureField`）：存到 `PushKeyStore`（文件）。
- **「发送测试通知」按钮** → 内联 ✓/✗。
- **「在以下情况通知我」** 三个 Toggle：等你输入（`WAITING_INPUT`）/ 请求授权（`NEEDS_AUTH`）/ 一轮完成（`DONE`），默认全开。
- 脚注：「Pause 时推送同样静音；离家时推送照常。」+ 一句去 App Store 装 Bark 的提示。

## 8. 测试策略（TDD，沿用项目习惯）

- **`BarkNotifierTests`**（新）：注入可捕获请求的 transport（mock `URLProtocol`），断言三种状态各自构造出的 URL、method、JSON 字段（title/body/level/group/sound）；断言公共服务器与自托管 URL 的拼接；断言 `message` 截断与缺省 `cwd` 处理；`sendTest()` 成功/失败路径。
- **`EventRouterTests`**（扩展现有）：注入 **mock `Notifier`** 记录调用，断言：
  - 跨入每个触发态各推一次；跨入非触发态（working/idle/compacting/error）不推。
  - `paused` 时不推。
  - 同状态重复事件（无边沿）不推。
  - 两个会话 → 两条；`DONE → working → DONE` 推两次。
  - `enabled=false` 不推。
- **`ConfigTests`**（扩展）：`NotificationConfig` 解析、默认值、**向后兼容**（缺 `notifications` 块 → 默认 disabled，不报错）。

## 9. 文档与配置样例

- `Resources/config.example.json` 增加 `notifications` 示例块。
- `README.md`：在功能列表与设置页说明中补充推送通知；"Open tasks/Stretch"里把相关未来项（点击跳回、其他通道、全局限流）列出。

## 10. 实现顺序建议（供后续 writing-plans 细化）

1. `Core`：`NotificationConfig` + `Config` 解析 + 向后兼容（含 `ConfigTests`）。
2. `Net`：`Notifier` 协议 + `NotificationEvent` + `NoopNotifier`；`EventRouter` 边沿检测 + `setNotifier`（含 `EventRouterTests`）。
3. `Net`：`BarkNotifier` + `sendTest()`（含 `BarkNotifierTests`）；`BrokerHost` 构造与 `reload` 接线。
4. `app`：`PushKeyStore` + `SettingsStore` 字段 + `ConfigBuilder` 接线。
5. `app`：`NotificationsPage` + 侧栏注册 + 测试按钮。
6. 文档与 `config.example.json`。
