import AppKit
import Foundation

enum MenuBarHidingError: LocalizedError, Equatable {
    case frameworkUnavailable
    case configurationFailed
    case activationFailed(String)
    case ownIconHidden

    var errorDescription: String? {
        switch self {
        case .frameworkUnavailable:
            return "当前系统不支持原生菜单栏收纳（MenuBarClientCore 接口不可用）。请升级系统或改用旧版。"
        case .configurationFailed:
            return "无法生成菜单栏收纳白名单配置。"
        case .activationFailed(let reason):
            return "系统拒绝了菜单栏收纳请求：\(reason)。请检查辅助功能权限是否已授予，并确认应用位于「应用程序」文件夹。"
        case .ownIconHidden:
            return "检测到本应用入口图标也被隐藏，已自动恢复全部菜单栏图标以防失联。"
        }
    }
}

/// 菜单栏隐藏引擎抽象
@MainActor
protocol MenuBarHidingEngine: AnyObject {
    var isAvailable: Bool { get }
    /// 应用 bundle 白名单；保持其余非系统图标隐藏。
    func restrict(allowedBundleIDs: [String], completion: @escaping ((any Error)?) -> Void)
    /// 释放全部隐藏限制，恢复菜单栏。
    func release()
}

@objc private protocol MBAssessmentAssertionProtocol {
    @objc(activateWithConfiguration:completionHandler:)
    func activate(with configuration: AnyObject, completionHandler: @escaping (NSError?) -> Void)
    func invalidate()
}

/// macOS 27+ 原生隐藏引擎：桥接私有 MenuBarClientCore 的 MBAssessmentModeAssertion。
/// 所有类与 selector 均先检查后调用；任何一步缺失都会返回错误而不崩溃。
@MainActor
final class NativeAssessmentHidingEngine: MenuBarHidingEngine {
    private static let frameworkPath = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"
    private static let initSelector = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")

    private let configurationClass: NSObject.Type?
    private let assertionClass: NSObject.Type?

    private var active: (any MBAssessmentAssertionProtocol)?
    private var pending: (any MBAssessmentAssertionProtocol)?
    private var generation = 0

    init() {
        let loaded = dlopen(Self.frameworkPath, RTLD_NOW) != nil
        let cfg = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type
        let asr = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type
        let actSel = NSSelectorFromString("activateWithConfiguration:completionHandler:")
        let invSel = NSSelectorFromString("invalidate")

        if loaded,
           let cfg, let asr,
           cfg.instancesRespond(to: Self.initSelector),
           asr.instancesRespond(to: actSel),
           asr.instancesRespond(to: invSel) {
            self.configurationClass = cfg
            self.assertionClass = asr
        } else {
            self.configurationClass = nil
            self.assertionClass = nil
        }
    }

    var isAvailable: Bool { configurationClass != nil && assertionClass != nil }

    func restrict(allowedBundleIDs: [String], completion: @escaping ((any Error)?) -> Void) {
        guard let configurationClass, let assertionClass else {
            completion(MenuBarHidingError.frameworkUnavailable)
            return
        }
        generation += 1
        let currentGen = generation

        pending?.invalidate()
        pending = nil

        let allocated = (configurationClass as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        let systemItems = AllowListPolicy.systemItemIdentifiers() as NSArray
        guard let configuration = allocated?.perform(Self.initSelector, with: systemItems, with: allowedBundleIDs as NSArray)?.takeRetainedValue() else {
            completion(MenuBarHidingError.configurationFailed)
            return
        }

        let rawAssertion = assertionClass.init()
        let assertion = unsafeBitCast(rawAssertion, to: (any MBAssessmentAssertionProtocol).self)
        pending = assertion

        assertion.activate(with: configuration) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                // 过期回调（被更新的 restrict/release 取代）直接作废自己的 assertion，绝不影响当前状态
                guard currentGen == self.generation, self.pending === (assertion as AnyObject) else {
                    assertion.invalidate()
                    return
                }
                self.pending = nil
                if let error {
                    assertion.invalidate()
                    completion(MenuBarHidingError.activationFailed(error.localizedDescription))
                    return
                }
                // 新 assertion 生效后再释放旧的，避免全量图标闪一下
                self.active?.invalidate()
                self.active = assertion
                completion(nil)
            }
        }
    }

    func release() {
        generation += 1
        pending?.invalidate()
        pending = nil
        active?.invalidate()
        active = nil
    }
}

/// macOS 14–26 回退引擎：通过拉长/缩短分隔条 NSStatusItem 把左侧图标推出屏幕。
/// 仅在非 macOS 27 系统启用；原生隐藏不可用的极端情况下不自动回退以免行为不可预期。
@MainActor
final class LegacySeparatorHidingEngine: MenuBarHidingEngine {
    private var separatorItem: NSStatusItem?
    private let expandLength: CGFloat = 24
    private(set) var collapsedLength: CGFloat = 2000

    var isAvailable: Bool { separatorItem != nil }

    func setup() {
        guard separatorItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: expandLength)
        item.autosaveName = "PopOverMenuSep_v4"
        item.length = expandLength
        if let button = item.button {
            button.title = ""
            button.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "收纳分隔条")
            button.isBordered = false
            button.appearsDisabled = false
        }
        separatorItem = item
    }

    func restrict(allowedBundleIDs: [String], completion: @escaping ((any Error)?) -> Void) {
        if separatorItem == nil { setup() }
        let widest = NSScreen.screens.map(\.frame.width).max() ?? 1920
        // 限制在 1000pt 以内宽度在 macOS 27 会弹出的边界不影响 <27，但 <27 单屏宽 1.5 倍足够推出
        collapsedLength = min(widest + 200, 4000)
        separatorItem?.length = collapsedLength
        completion(nil)
    }

    func release() {
        separatorItem?.length = expandLength
    }

    func cleanup() {
        release()
        if let item = separatorItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        separatorItem = nil
    }
}
