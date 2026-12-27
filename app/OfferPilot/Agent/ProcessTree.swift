import Foundation

/// 结束一个进程和它启动的所有子进程。AI 能执行命令之后，只结束 AI 自己会把正在跑的命令留在后台
enum ProcessTree {
    /// 先请它们自己退出，几秒后还在的强制结束
    static func terminate(_ root: pid_t) {
        let all = ([root] + descendants(of: root)).map { ($0, startTime(of: $0)) }
        all.forEach { kill($0.0, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            // 编号可能已被系统分给别的程序，启动时间对得上才是原来那个
            for (pid, started) in all where started != nil && startTime(of: pid) == started { kill(pid, SIGKILL) }
        }
    }

    private static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    /// 先列出来再动手：父进程一退，子进程就找不到归属了
    private static func descendants(of pid: pid_t) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 512)
        let count = proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        return children.prefix(Int(count)).flatMap { [$0] + descendants(of: $0) }
    }
}
