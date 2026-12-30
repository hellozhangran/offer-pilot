import AppKit
import Observation

/// 从主窗口外面（如浮条）跳到某个页面
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    enum Route: Equatable {
        /// 复盘这场面试
        case review(UUID)
    }

    /// 等主窗口处理的跳转
    var pending: Route?

    func open(_ route: Route) {
        pending = route
        // 主窗口可能被关掉或最小化了；重新「打开」一次自己，系统会把窗口带回来
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }
}
