import Foundation
import UIKit
import QuartzCore

/// 掉帧 / 卡顿监控。
///
/// 以前诊断日志只有「每 10 秒记一条上下文」，卡顿的时候什么都没有，出了问题只能靠猜。
/// 这里用 CADisplayLink 逐帧量间隔：哪一帧慢了、连续慢了几帧、这一段卡了多久、最差一帧多久，
/// 连同当时的页面一起写进诊断日志；另外用一个看门狗盯着主线程有没有整段冻住。
final class BeansJankMonitor {
    static let shared = BeansJankMonitor()

    // MARK: - 对外可读的统计

    private(set) var jankCount = 0
    private(set) var worstFrameMS: Double = 0
    private(set) var currentFPS: Double = 60
    private(set) var lastJankNote = "暂无"

    // MARK: - 主线程状态

    private var displayLink: CADisplayLink?
    private var heartbeat: Timer?
    private var started = false
    private var lastFrameTime: CFTimeInterval = 0
    /// 一帧的预算：按 60Hz 算，慢过 1.6 倍预算就算掉帧
    private let frameBudget: Double = 1.0 / 60.0
    private var intervalWindow: [Double] = []

    private var segmentActive = false
    private var segmentTotal: Double = 0
    private var segmentFrames = 0
    private var segmentWorst: Double = 0
    private var segmentLastFrame: CFTimeInterval = 0
    private var lastLogAt: CFTimeInterval = 0
    private var minuteStartedAt: CFTimeInterval = CACurrentMediaTime()
    private var loggedThisMinute = 0

    // MARK: - 看门狗（后台队列）

    private var watchdog: DispatchSourceTimer?
    private var mainTickAt: CFTimeInterval = CACurrentMediaTime()
    private var appActive = true
    private var stallOpen = false
    private var stallBeganAt: CFTimeInterval = 0

    private init() {}

    func start() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.mainTickAt = CACurrentMediaTime()

            let link = CADisplayLink(target: self, selector: #selector(self.frameTick(_:)))
            link.add(to: .main, forMode: .common)
            self.displayLink = link

            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.mainTickAt = CACurrentMediaTime()
                self.appActive = UIApplication.shared.applicationState == .active
            }
            RunLoop.main.add(timer, forMode: .common)
            self.heartbeat = timer

            self.startWatchdog()
        }
    }

    /// 一行性能摘要，给诊断面板和定时采样用
    func statusLine() -> String {
        String(
            format: "fps≈%.0f memory=%.0fMB jank=%d worst=%.0fms",
            currentFPS,
            Self.memoryFootprintMB(),
            jankCount,
            worstFrameMS
        )
    }

    // MARK: - 逐帧

    @objc private func frameTick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let previous = lastFrameTime
        lastFrameTime = now
        guard previous > 0 else { return }

        let delta = now - previous
        // 从后台回来、锁屏之类的大跳不算掉帧
        if delta > 0.5 { return }

        intervalWindow.append(delta)
        if intervalWindow.count > 90 { intervalWindow.removeFirst(intervalWindow.count - 90) }
        if intervalWindow.count >= 15, intervalWindow.count % 15 == 0 {
            let sum = intervalWindow.reduce(0, +)
            if sum > 0 { currentFPS = min(120, Double(intervalWindow.count) / sum) }
        }

        let slowThreshold = max(frameBudget * 1.6, 0.018)
        if delta > slowThreshold {
            if !segmentActive || now - segmentLastFrame > 0.2 {
                segmentActive = true
                segmentTotal = 0
                segmentFrames = 0
                segmentWorst = 0
            }
            segmentTotal += delta
            segmentFrames += 1
            segmentWorst = max(segmentWorst, delta)
            segmentLastFrame = now
        } else if segmentActive {
            settleSegment()
        }
    }

    /// 一段卡顿结束，达到门槛就写一条日志
    private func settleSegment() {
        let total = segmentTotal
        let frames = segmentFrames
        let worst = segmentWorst
        segmentActive = false
        segmentTotal = 0
        segmentFrames = 0
        segmentWorst = 0

        guard total >= 0.18 || worst >= 0.08 else { return }

        let now = CACurrentMediaTime()
        guard now - lastLogAt > 0.5 else { return }
        if now - minuteStartedAt > 60 {
            minuteStartedAt = now
            loggedThisMinute = 0
        }
        guard loggedThisMinute < 30 else { return }
        loggedThisMinute += 1
        lastLogAt = now

        jankCount += 1
        worstFrameMS = max(worstFrameMS, worst * 1000)
        lastJankNote = String(format: "卡 %.0fms / %d 帧，最差一帧 %.0fms", total * 1000, frames, worst * 1000)
        BeansDiagnostics.shared.recordJank(
            duration: total,
            frames: frames,
            worst: worst,
            fps: currentFPS
        )
    }

    // MARK: - 主线程冻住

    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "Beans.Jank.Watchdog", qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CACurrentMediaTime()
            let gap = now - self.mainTickAt
            if gap > 1.0 {
                if !self.stallOpen {
                    self.stallOpen = true
                    self.stallBeganAt = now - gap
                }
            } else if self.stallOpen {
                self.stallOpen = false
                guard self.appActive else { return }
                let frozen = now - self.stallBeganAt
                guard frozen > 1.0 else { return }
                self.jankCount += 1
                let note = String(format: "主线程冻住 %.1f 秒", frozen)
                self.lastJankNote = note
                let message = String(format: "mainStall duration=%.0fms", frozen * 1000)
                DispatchQueue.main.async {
                    BeansDiagnostics.shared.record(message, level: .warn)
                }
            }
        }
        watchdog = timer
        timer.resume()
    }

    // MARK: - 内存

    static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1024.0 / 1024.0
    }
}