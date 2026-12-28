import WattDropKit
import SwiftUI

/// A titled bar below the diagram that pulls down to show its contents.
///
/// The content exists only while the section is open. Stopping the work behind
/// it is the monitor's job; see `MonitoringPlan`.
struct CollapsibleSection<Content: View>: View {
    let title: String
    /// Shown at the far end, open or closed, such as what is in force.
    var note: String?
    let isOpen: Bool
    let s: Scale
    let toggle: () -> Void
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: s(Ref.sectionRadius), style: .continuous)
        VStack(alignment: .leading, spacing: s(Ref.sectionRowGap)) {
            Button(action: toggle) {
                HStack(spacing: s(Ref.rowIconGap)) {
                    Text(title)
                        .font(.system(size: s(Ref.sectionFontSize), weight: .semibold))
                    Spacer(minLength: 0)
                    if let note {
                        Text(note)
                            .font(.system(size: s(Ref.runtimeCaptionSize)))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: s(Ref.sectionChevron), weight: .semibold))
                        .foregroundStyle(palette.muted)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .foregroundStyle(palette.label)
                .padding(.horizontal, s(Ref.sectionInset))
                .frame(height: s(Ref.sectionHeading))
                .background(palette.bar(hovered: isHovered), in: shape)
                .overlay(shape.strokeBorder(palette.barEdge, lineWidth: 1))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue([note, isOpen ? "expanded" : "collapsed"].compactMap { $0 }.joined(separator: ", "))
            if isOpen { content }
        }
        .padding(.bottom, isOpen ? s(Ref.openGap) : 0)
        .frame(width: s(Ref.contentWidth), alignment: .leading)
    }
}
