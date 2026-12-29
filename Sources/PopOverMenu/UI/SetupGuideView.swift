import SwiftUI
import Combine

/// 首次使用引导 / 权限与运行位置检查页。
/// macOS 27 使用原生白名单收纳，无需拖动分隔条；应用需位于 /Applications 且具备辅助功能权限。
struct SetupGuideView: View {
    let onComplete: () -> Void
    let onSkip: () -> Void
    let onMoveToApplications: () -> Void

    @ObservedObject private var manager = MenuBarManager.shared
    @State private var trusted = false
    private let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "menubar.rectangle")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                Text("PopOver Menu 使用指南")
                    .font(.headline)
            }

            VStack(alignment: .leading, spacing: 8) {
                guideRow(icon: "checkmark.seal", color: .green, text: "无需拖动分隔条，未固定的应用图标自动收进本面板")
                guideRow(icon: "clock", color: .blue, text: "时钟、Wi-Fi、控制中心等系统控件保留在菜单栏")
                guideRow(icon: "cursorarrow.click", color: .purple, text: "左键图标：直接弹出该应用的原生菜单（无需先展开）")
                guideRow(icon: "contextualmenu.and.cursorarrow", color: .orange, text: "右键图标：固定到菜单栏、临时显示（自动收回）或微调顺序")
                guideRow(icon: "keyboard", color: .indigo, text: "全局快捷键 ⌥⌘B：随时展开 / 收起菜单栏图标")
            }
            .font(.system(size: 12))

            Divider()

            // 权限状态
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: trusted ? "lock.open.fill" : "lock.fill")
                        .foregroundColor(trusted ? .green : .orange)
                    Text(trusted ? "辅助功能权限已授予" : "尚未授予辅助功能权限")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    if !trusted {
                        Button("打开系统设置授权") {
                            _ = AccessibilityService.shared.checkPermission(prompt: true)
                            AccessibilityService.shared.openSystemSettingsAccessibility()
                        }
                        .controlSize(.small)
                    }
                }
                if !trusted, ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 {
                    Text("macOS 27.3+ 提示：普通工具在「隐私与安全 › 系统与 App 保护覆盖」中添加并允许（不是只给读屏器用的「无障碍」页）。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8)
            .background((trusted ? Color.green : Color.orange).opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

            if !manager.isRunningFromApplications {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.questionmark")
                        .foregroundColor(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未在「应用程序」文件夹运行")
                            .font(.system(size: 12, weight: .medium))
                        Text("macOS 27 只让 /Applications 中的应用保留白名单可见")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("移动并重启") {
                        onMoveToApplications()
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button("稍后设置") {
                    onSkip()
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)

                Spacer()

                Button(trusted ? "完成，开始收纳" : "完成（稍后再开启）") {
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 390)
        .onAppear { trusted = manager.accessibilityTrusted }
        .onReceive(timer) { _ in
            let now = manager.accessibilityTrusted
            if now != trusted { trusted = now }
        }
    }

    private func guideRow(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundColor(color)
                .frame(width: 18)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
