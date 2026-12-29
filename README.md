# PopOver Menu

一个 macOS 菜单栏收纳工具：把不常用的菜单栏图标收进一个入口面板，左键即可打开对应应用的**原生菜单**（即使图标处于隐藏状态），需要时可一键固定或临时放回菜单栏并自动收回。

> 当前版本：**2.0**（针对 **macOS 27 / 27.3** 重构了扫描、隐藏、权限检测与菜单位置计算；已在 macOS 27.3 (26C62) 实机验证核心链路。macOS 14–26 保留分隔条回退代码，未在真机上回归）。

## 为什么 2.0 需要重构

macOS 27 重构了整个菜单栏，老代码在本机实测存在以下致命问题：

1. **菜单栏图标不再有独立窗口**：菜单栏由 `MenuBarAgent` 绘制在单一系统窗口中，layer-25 只剩正在弹出的菜单窗口。老版按 `kCGWindowLayer == kCGStatusWindowLevel`（25）扫描，实测扫到 **0 个图标**。
2. **拉长分隔条推不走图标**：macOS 27 中超长的 `NSStatusItem` 会被系统弹出（ejected）布局而不推走任何图标；且老版 📦 在分隔条左侧，会被分隔条向左扩展时最先推走。
3. **坐标系换算错误**：老版把本来就是左上角原点的坐标用 `screenHeight - y` 再翻转一次，模拟点击点到屏幕下半部；另外动画定时器在到达目标长度后永不停止（60Hz 永久空转）、自定义排序键含 PID/windowID（重启即丢）。
4. **macOS 27.3 权限体系再拆分**（本次实机逆向/实测确认）：
   - 系统设置 › 隐私与安全里新增**「系统与 App 保护覆盖」**（`TCCServiceAccessibilityApps` / `AccessibilityPerTarget`），而传统**「无障碍」**页只显示读屏器、语音控制等带 Apple 指定标识（entitlement）的辅助器具 App（普通工具即使勾了「无障碍」也常为 0 或无权）。
   - 普通菜单栏工具（Raycast、Hammerspoon、本工具等）应在**「系统与 App 保护覆盖」**中授权全局控制（「控制整台Mac和所有App」），或在其中按目标 App 授权。
   - 使用 `AXIsProcessTrustedWithOptions` 带 `kAXTrustedCheckOptionTargetBundleIdentifier`（目标 bundleID 或 `"*"`）检查权限；`AXIsProcessTrusted()` 仅供参考。

## 已实现功能（✅ = 本机 27.3 实机验证通过）

- ✅ **一键收纳 / 展开**：点击菜单栏本应用入口（`«`/`»` 方向箭头）弹出面板；收纳通过系统原生白名单生效，入口图标与系统时钟/控制中心等保留可见（已验证收起后菜单栏只剩入口 + 系统控件）。
- ✅ **隐藏状态下直接打开原生菜单（菜单镜像）**：左键面板中的图标，无需把图标放回菜单栏，直接在其入口下方弹出原生 `NSMenu`（静态菜单零闪烁直接读取；动态菜单短暂触发读取后关闭原菜单再弹镜像，后台线程执行不卡 UI）。已实测隐藏 Shottr 后直接弹出含子菜单、禁用置灰和勾选状态的完整菜单。
- ✅ **Pin 固定到菜单栏**：固定的应用单独常驻真实菜单栏（按 bundleID 粒度，重启记忆；已实测 Pin 后单独回到菜单栏、取消 Pin 后自动收回）。
- ✅ **临时显示 + 自动收回**：右键图标选择「临时显示到菜单栏」，到期自动收回（已实测 6 秒到期自动隐藏）；「在菜单栏中直接点击」会把该应用临时放回菜单栏并模拟真实点击，适合右键菜单或自定义悬浮面板类应用。
- ✅ **兼容 macOS 系统原生溢出 `«`（`menu-bar-overflow-indicator`）**：macOS 27 自带的溢出 `«` 收起时会把部分图标（如 Stats 的 CPU 等）从所属 App 的 `AXExtrasMenuBar` 里摘掉，导致常规扫描漏掉（只有手动点开系统 `«` 才会出现）。本工具采用：
  1. **粘性清单合并**：只要所属 App 还在运行，已识别过的图标即使暂时不在直接扫描结果中也会保留在面板（标记 `isInSystemOverflow` 并显示在 tooltip），应用退出后才移除；
  2. **安静窥视（Quiet Peek）**：在打开面板、点击「重新扫描」或执行 `popovermenu://refresh` 时，自动临时展开系统溢出（约 0.5s）扫描后**立即关闭**，绝不每 5 秒轮询反复闪动；
  3. **点击兜底**：点击被系统溢出收纳的图标时若缓存 AX 引用失效，自动短暂打开系统溢出获取新元素去触发菜单或动作，完成后关闭系统溢出。实测隐藏的 Stats CPU 可保留在面板，且左键触发成功打开了 Stats 原生性能弹窗（296×796）。
- ✅ **排序与搜索**：拖拽排序 + 右键「向前/向后移动」微调，持久化键为跨重启稳定的 `bundleID#index`；支持关键词搜索。
- ✅ **防失联保护**：应用必须从 `/Applications` 启动。每次收纳后延迟复检入口图标是否被挤出，若连续两次不在栏上立即释放全部隐藏并提示；正常退出或崩溃/强杀时系统断言随进程失效，菜单栏自动全部恢复（已实测收纳中退出全部恢复）。
- ✅ **菜单项直达与选中重放引擎**：镜像菜单选中后的重放与 `invoke` URL 指令共用同一 `walkAndPress` 核心。已实测对隐藏的 Shottr 触发 `Settings` 返回 `success=true` 并真实打开 Shottr 的 `Settings` 窗口（随后已关闭窗口，未修改任何设置）。对隐藏的 Clash Verge 抓取镜像快照返回 15 个顶层菜单项及完整嵌套子菜单。WeatherMenu 等无标准 `NSMenu` 的自定义面板图标按预期走友好降级提示。
- ✅ **通知中心保护**：白名单生效期间 macOS 会忽略时钟点击。本工具监听全局左键抬起并做时钟 AX 命中测试，点击时钟时临时放行、必要时补触发时钟、检测通知中心关闭后自动恢复收纳。（逻辑已实现并通过代码审查；因验证期间用户处于全屏播放 Space，未在屏幕顶部做真实鼠标点击，未实机点击验证——通知中心打开期间被隐藏的图标会短暂显示，属同类工具共有机制限制。）
- ✅ **全局快捷键与开机自启**：默认 `⌥⌘B` 展开/收起（Carbon 热键，无需额外权限）；`SMAppService` 开机自启开关。实测 `RegisterEventHotKey` 注册成功（`hotkeyRegistered=true`），向应用事件队列同步派发 `kEventHotKeyPressed` 事件后两次真实翻转收纳状态（`true→false→true`）；`alma cu` 拒绝向后台应用发组合键以免抢焦点，故未做物理按键模拟测试。
- ✅ **自检与稳定性修复**：修复了自身图标 AX 子项被 group 包裹导致自检偶发误判为“被隐藏”的问题，并对首次激活做两次延迟复检，实测收起状态连续稳定保持不弹回。
- ✅ **单位与构建验证**：`swift test` 11 个单元测试全部通过；Release 编译零错误零告警。

## 安装与首次授权（重要）

### 1. 安装到「应用程序」并启动

```bash
make run
```

`make run` 会编译 Release、复制到 `/Applications/PopOverMenu.app`、签名并注册 LaunchServices、结束后台旧实例并启动。
> **为什么必须在 `/Applications`？** macOS 27 的白名单只保留 `/Applications` 内且能被 LaunchServices 解析到该路径的 App；在别的目录运行时 macOS 可能把本工具自身图标也隐藏（有防失联兜底，但仍须放对位置）。面板里的引导页在非 `/Applications` 运行时提供「移动并重启」一键迁移。

### 2. 签名说明（关系到权限是否会失效）

- `Makefile` 默认优先使用本机已有的自签名代码签名证书 `"Spk Local Code Signing"`（稳定证书身份，**重编译后辅助功能权限不失效**）。如果没有该证书会自动回退到 ad-hoc（`codesign --sign -`），此时每次重新编译替换二进制都可能导致权限失效（因为 ad-hoc 按二进制哈希 cdhash 匹配）。可用 `make CODESIGN_IDENTITY="你的证书名"` 指定。
- 关于 `--diagnose` 的责任进程注意：在 macOS 27.3 中，TCC 按 `myResponsiblePid()` 判定权限。直接用 shell 运行 `/Applications/PopOverMenu.app/Contents/MacOS/PopOverMenu --diagnose` 时，进程责任可能被算给父进程（如终端），导致诊断显示未授权；**用 `open "popovermenu://write-diagnostics"` 让 GUI 进程自己写报告到 `/tmp/PopOverMenu-diagnostics.txt` 才是准确的授权状态**。

### 3. 授予辅助功能权限（macOS 27.3 特别说明）

1. 点击菜单栏本工具的 `«`/`»` 图标打开面板，或首次启动时的引导页，点击 **打开系统设置授权**。
2. 在 **系统设置 › 隐私与安全 › 系统与 App 保护覆盖**（英文名 *System & App Protection Override*）中开启 `PopOverMenu` 的访问权限（若列表没有，点击 `+` 菜单 →「最近请求」选择 `PopOverMenu.app`，或「选取 App…」选 `/Applications/PopOverMenu.app`）。
   - 若只需临时用个别目标 App，也可以在该应用详情里按目标 App 设置「始终」。
3. 应用每 2 秒自动检测权限，授权后无需重启即生效。随后在面板或右键菜单中开启收纳即可。

## 使用方式

| 操作 | 效果 |
|---|---|
| 点击菜单栏 `«`/`»` 图标 | 打开/关闭收纳面板（左键打开菜单栏收纳，右键图标弹出快捷菜单） |
| 面板中左键某个图标 | 直接弹出该图标的原生菜单（隐藏状态也有效） |
| 面板中右键某个图标 | 临时显示到菜单栏 / 在菜单栏直接点击（处理右键与自定义面板）/ 固定或取消固定 / 向前向后移动 |
| 面板搜索框 | 按应用名、图标描述或 bundleID 过滤图标 |
| `⌥⌘B` | 全局展开 / 收起菜单栏收纳 |
| 面板底部「退出」或状态栏右键「退出」 | 退出并立即恢复全部菜单栏图标 |

## URL Scheme（可接 Raycast / Alfred / 快捷指令）

前缀均为 `popovermenu://`：

- `toggle-panel` 开关面板
- `collapse` / `expand` / `toggle` 收纳 / 展开 / 切换收纳
- `open?bundle=<bundleID>` 打开指定应用的镜像菜单
- `close-menu` 关闭当前弹出的镜像菜单
- `invoke?bundle=<bundleID>&title=<菜单项标题>`（支持 `a>b` 子菜单路径）：**不弹窗直接按标题触发**目标应用的指定菜单项（与菜单镜像的选中重放共用同一套路径查找与重放引擎，已在隐藏 Shottr 上实测触发 `Settings` 成功打开设置窗口）
- `pin?bundle=<bundleID>` / `unpin?bundle=<bundleID>`
- `show-temp?bundle=<bundleID>&duration=20` 临时显示指定应用
- `show-all-temp?duration=20` 全部临时显示并定时收回
- `refresh`（带一次系统溢出安静窥视） / `snapshot?bundle=...&label=...`（诊断：抓取指定菜单快照写 `/tmp/PopOverMenu-snapshot.txt`） / `onboarding` / `request-permission` / `write-diagnostics` / `quit`

## 已知边界与限制

1. **私有框架依赖（仅 macOS 27）**：原生隐藏使用未公开的 `MenuBarClientCore` 框架（运行时 `dlopen` + selector 检查，接口变化时报错并保持展开，不会崩溃），未来系统大版本升级需留意适配；**不适合上架 Mac App Store**。macOS 14–26 回退引擎不依赖私有框架。
2. **按应用（bundle）粒度**：白名单按 bundleID 匹配，同一 App 的多个菜单栏图标会一起显示/隐藏（Pin 也以应用为单位共享）；面板仍逐图标展示并标注子项描述（如 `Stats · CPU: 迷你` / `Stats · 网络: 流量图`）。
3. **其他 App 的路径限制**：macOS 27 白名单只能让位于 `/Applications` 且 LaunchServices 解析匹配的 App 保持可见。运行在其他目录的第三方工具会保持隐藏（仍可在面板点击或临时触发）。
4. **非标准菜单类图标**：少数图标点开的是自定义悬浮窗而非 `NSMenu`（如剪贴板面板）。左键会直接触发其默认动作；需要完整交互请用右键的「临时显示到菜单栏」或「在菜单栏中直接点击」。
5. **菜单镜像选中重放**：选择镜像菜单项时会重新 AXPress 打开原菜单并按索引路径 + 标题校验后触发真实菜单项，少数实时刷新标题的菜单项可能需标题一致才能命中（不匹配则安全关闭原菜单而不乱点）。

## 相关文档

- `需求.md`：产品需求文档
- `docs/优化建议与同类调研.md`：GitHub 同类项目对比、老版代码缺陷清单、按实用性与可用程度排序的优化路线

## 技术栈

Swift 6 / SwiftUI / AppKit / Accessibility (AX) API / MenuBarClientCore（macOS 27 运行时桥接）/ Carbon HotKey / ServiceManagement (`SMAppService`)
