import AppKit
import SwiftUI
import XCTest
@testable import WeChatBridgeApp

final class FloatingCapsuleLayoutTests: XCTestCase {
    @MainActor
    func testMeasureAndFittedKeepHostingFrameAlignedWithPanelBounds() {
        let panel = FloatingCapsule.panel()
        let root = VStack(alignment: .leading, spacing: Space.s) {
            Text("选择场景")
                .font(Typo.paneBodyStrong)
            Text("每次转发只加载一个场景，也可以直接转发。")
                .font(Typo.paneCaption)
                .fixedSize(horizontal: false, vertical: true)
            Color.clear.frame(height: ScenePickerPanel.rowHeight)
            HStack {
                Text("直接转发")
                Spacer()
                Text("使用此场景")
            }
        }
        .padding(Space.s + 2)
        .frame(width: ScenePickerPanel.width)
        .fixedSize()

        let hosting = ToastHostingView(rootView: root)
        panel.contentView = hosting

        let measured = FloatingCapsule.measure(hosting)
        XCTAssertEqual(measured.width, ScenePickerPanel.width, accuracy: 1)
        XCTAssertEqual(hosting.frame.size.width, measured.width, accuracy: 1)
        XCTAssertEqual(hosting.frame.size.height, measured.height, accuracy: 1)

        let placed = NSRect(origin: NSPoint(x: 120, y: 120), size: measured)
        let fitted = FloatingCapsule.fitted(placed, to: hosting)
        panel.setFrame(fitted, display: true)

        XCTAssertEqual(hosting.frame.origin, .zero)
        XCTAssertEqual(hosting.frame.size.width, panel.contentLayoutRect.size.width, accuracy: 1)
        XCTAssertEqual(hosting.frame.size.height, panel.contentLayoutRect.size.height, accuracy: 1)
    }
}
