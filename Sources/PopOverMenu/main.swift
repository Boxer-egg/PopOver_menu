import AppKit

// 只读诊断模式：/Applications/PopOverMenu.app/Contents/MacOS/PopOverMenu --diagnose
// 以应用自身身份读取辅助功能权限状态、引擎可用性、LaunchServices 解析路径及菜单栏扫描结果后退出。
if CommandLine.arguments.contains("--diagnose") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    // 兜底超时，保证诊断命令永不挂起
    DispatchQueue.global().asyncAfter(deadline: .now() + 12.0) {
        FileHandle.standardError.write(Data("DIAGNOSE TIMEOUT\n".utf8))
        exit(2)
    }

    Task { @MainActor in
        let report = await MenuBarManager.shared.runDiagnostics()
        print(report)
        fflush(stdout)
        exit(0)
    }
    dispatchMain()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
