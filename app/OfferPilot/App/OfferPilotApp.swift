import SwiftUI
import SwiftData

/// App 入口：主窗口 + SwiftData 本地存储
@main
struct OfferPilotApp: App {
    init() {
        // 启动时注册全局快捷键 ⌃⌥S（静态属性首次访问时才创建）
        _ = AppHotKeys.toggleSubtitles
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 960, minHeight: 600)
        }
        // 隐藏标题栏，内容铺满窗口（Codex 风格）
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .modelContainer(for: [JobApplication.self, Conversation.self])
    }
}
