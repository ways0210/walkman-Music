import SwiftUI
import UIKit

/// 歌词区域的左右/上滑识别。
///
/// 为什么不用 SwiftUI 的 DragGesture：歌词本体是个 ScrollView，
/// 它自己的滚动手势会把 SwiftUI 的拖动手势吃掉，横向滑动根本传不出来。
/// 这里直接找到底层的 UIScrollView，挂上系统的轻扫识别器，
/// 并且允许和滚动同时识别，这样上下滚动、点击歌词、左右切页都不打架。
struct LyricsSwipeCatcher: UIViewRepresentable {
    var onSwipeLeft: () -> Void
    var onSwipeRight: () -> Void
    var onSwipeUp: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onSwipeLeft: () -> Void = {}
        var onSwipeRight: () -> Void = {}
        var onSwipeUp: () -> Void = {}
        weak var attachedScroll: UIScrollView?

        func attach(to scroll: UIScrollView) {
            guard attachedScroll !== scroll else { return }
            attachedScroll = scroll
            let existing = scroll.gestureRecognizers?.contains { $0 is LyricsSwipeRecognizer } ?? false
            guard !existing else { return }
            for direction in [UISwipeGestureRecognizer.Direction.left, .right, .up] {
                let recognizer = LyricsSwipeRecognizer(
                    target: self,
                    action: #selector(handleSwipe(_:))
                )
                recognizer.direction = direction
                recognizer.delegate = self
                recognizer.cancelsTouchesInView = false
                scroll.addGestureRecognizer(recognizer)
            }
        }

        @objc private func handleSwipe(_ recognizer: UISwipeGestureRecognizer) {
            switch recognizer.direction {
            case .left: onSwipeLeft()
            case .right: onSwipeRight()
            case .up: onSwipeUp()
            default: break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: InstallerView, context: Context) {
        context.coordinator.onSwipeLeft = onSwipeLeft
        context.coordinator.onSwipeRight = onSwipeRight
        context.coordinator.onSwipeUp = onSwipeUp
        uiView.coordinator = context.coordinator
    }

    final class InstallerView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let coordinator else { return }
            var node: UIView? = superview
            while let current = node {
                if let scroll = current as? UIScrollView {
                    coordinator.attach(to: scroll)
                    return
                }
                node = current.superview
            }
        }
    }
}

private final class LyricsSwipeRecognizer: UISwipeGestureRecognizer {}