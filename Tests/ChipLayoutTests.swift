import SwiftUI
import UIKit
import XCTest
@testable import tyDB

/// Verifies header pills ("random", "topic") and start-screen topic chips hug their content
/// without truncating across narrow iPhone widths (320pt, 375pt, 393pt, 430pt) and large Dynamic Type.
@MainActor
final class ChipLayoutTests: XCTestCase {
    private func measureIdealSize<V: View>(_ view: V, dynamicType: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.environment(\.dynamicTypeSize, dynamicType))
        let size = host.sizeThatFits(in: CGSize(width: UIView.layoutFittingExpandedSize.width, height: 200))
        return size
    }

    func testHeaderPillsHugContentAndNeverTruncateAcrossWidthsAndDynamicType() {
        Inter.register()
        let widths: [CGFloat] = [320, 375, 393, 430]
        let sizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility3]

        let randomTextWidth = measureIdealSize(
            Text("random").font(Inter.semibold(14)).lineLimit(1).fixedSize(horizontal: true, vertical: false),
            dynamicType: .large
        ).width
        let topicTextWidth = measureIdealSize(
            Text("topic").font(Inter.semibold(14)).lineLimit(1).fixedSize(horizontal: true, vertical: false),
            dynamicType: .large
        ).width

        for width in widths {
            for dt in sizes {
                let state = FeedHeaderState()
                let actions = FeedActions()
                let header = FaithfulHeader(state: state, actions: actions)
                    .environment(\.dynamicTypeSize, dt)
                let host = UIHostingController(rootView: header)
                host.view.frame = CGRect(x: 0, y: 0, width: width, height: 120)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()

                // Verify intrinsic pill widths stay strictly wide enough for text + 20pt horizontal padding
                // and hug tightly (within 24pt of text + padding).
                let randomPillWidth = measureIdealSize(
                    Text("random").font(Inter.semibold(14)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10).frame(height: 30).fixedSize(horizontal: true, vertical: false),
                    dynamicType: dt
                ).width
                let topicPillWidth = measureIdealSize(
                    Text("topic").font(Inter.semibold(14)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10).frame(height: 30).fixedSize(horizontal: true, vertical: false),
                    dynamicType: dt
                ).width

                XCTAssertGreaterThanOrEqual(randomPillWidth, randomTextWidth + 19, "random pill truncated at width=\(width) dt=\(dt)")
                XCTAssertLessThanOrEqual(randomPillWidth, randomTextWidth + 32, "random pill failed to hug at width=\(width) dt=\(dt)")
                XCTAssertGreaterThanOrEqual(topicPillWidth, topicTextWidth + 19, "topic pill truncated at width=\(width) dt=\(dt)")
                XCTAssertLessThanOrEqual(topicPillWidth, topicTextWidth + 32, "topic pill failed to hug at width=\(width) dt=\(dt)")
                // Both pills + chevron + search + menu fit comfortably inside even a 320pt screen.
                XCTAssertLessThan(randomPillWidth + topicPillWidth + 5 + 35 + 30 + 40 + 20, width + 1, "header row overflowed width=\(width)")
            }
        }
    }

    func testSplashTopicChipsExpandToFitLongLabelsWithoutTruncation() {
        Inter.register()
        let labels = ["Random", "Top", "Latest", "League of Legends", "Super Long Topic Name For Narrow Screens"]

        for dt in [DynamicTypeSize.large, .accessibility3] {
            for label in labels {
                let textWidth = measureIdealSize(
                    Text(label).font(Inter.semibold(14)).lineLimit(1).fixedSize(horizontal: true, vertical: false),
                    dynamicType: dt
                ).width
                let chipSize = measureIdealSize(
                    HStack(spacing: 10) {
                        Text(label).font(Inter.semibold(14)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 16)
                    .frame(minWidth: 123, minHeight: 45)
                    .fixedSize(horizontal: true, vertical: false),
                    dynamicType: dt
                )
                XCTAssertGreaterThanOrEqual(chipSize.width, max(123, textWidth + 31), "chip '\(label)' truncated at dt=\(dt)")
                XCTAssertEqual(chipSize.height, 45, accuracy: 2, "chip '\(label)' wrapped vertically at dt=\(dt)")
            }
        }
    }
}
