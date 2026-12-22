import WattDropKit
import SwiftUI

/// A titled block below the diagram that opens and closes from its heading.
///
/// The content exists only while the section is open. Stopping the work behind
/// it is the monitor's job; see `MonitoringPlan`.
struct CollapsibleSection<Content: View>: View {
    let title: String
    let isOpen: Bool
    let s: Scale
    let toggle: () -> Void
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: s(Ref.sectionRowGap)) {
            Button(action: toggle) {
                HStack(spacing: s(Ref.rowIconGap)) {
                    Text(title)
                        .font(.system(size: s(Ref.sectionFontSize), weight: .semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: s(Ref.sectionChevron), weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .foregroundStyle(Palette(scheme).muted)
                .padding(.horizontal, s(Ref.rowInset))
                .frame(height: s(Ref.sectionHeading))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isOpen ? "expanded" : "collapsed")
            if isOpen { content }
        }
        .frame(width: s(Ref.contentWidth), alignment: .leading)
    }
}
