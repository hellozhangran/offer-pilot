import Carbon.HIToolbox
import Foundation

/// 全局快捷键（App 不在前台也能触发，比如焦点在 Zoom 里）
/// 用 Carbon 的 RegisterEventHotKey：不需要辅助功能权限
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    /// keyCode 用 kVK_* 常量，modifiers 用 controlKey / optionKey 等 Carbon 掩码
    init(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        // C 回调不能捕获上下文，通过 userData 拿回 self
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue().action()
            return noErr
        }, 1, &eventType, context, &handlerRef)

        // 签名 'OPLT'：标识这是 OfferPilot 注册的快捷键
        let hotKeyID = EventHotKeyID(signature: OSType(0x4F50_4C54), id: 1)
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}

/// App 级快捷键注册表
enum AppHotKeys {
    /// ⌃⌥S 显示 / 隐藏字幕窗（避开 ⇧⌘S「另存为」）；只记录时没有字幕窗，改为收起 / 展开小浮条
    static let toggleSubtitles = GlobalHotKey(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey) {
        DispatchQueue.main.async {
            let session = InterviewSession.shared, strip = InterviewStripController.shared
            if session.isRunning, session.mode == .record {
                strip.setCollapsed(!strip.isCollapsed)
            } else {
                SubtitlePanelController.shared.toggle()
            }
        }
    }
}
