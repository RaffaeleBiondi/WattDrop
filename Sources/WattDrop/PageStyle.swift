import WattDropKit
import SwiftUI

/// Sizes shared by the pages of the window, which do not scale as the panel does.
enum PageStyle {
    static let inset: CGFloat = 24
    static let maximumWidth: CGFloat = 780
    /// Between two sections of a page, and between a section's title and contents.
    static let sectionGap: CGFloat = 22
    static let titleGap: CGFloat = 8
    static let radius: CGFloat = 10
    static let cardInset: CGFloat = 14
    static let title: CGFloat = 20
    static let heading: CGFloat = 13
    static let body: CGFloat = 13
    static let caption: CGFloat = 11
}

/// A page: its title, then its contents, scrolling when they do not fit. The
/// contents are told how wide they may be, for the views that need a number.
struct PageScaffold<Content: View>: View {
    let title: String
    var caption: String?
    @ViewBuilder var content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { space in
            let width = max(200, min(PageStyle.maximumWidth, space.size.width - PageStyle.inset * 2))
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PageStyle.sectionGap) {
                    PageHeader(title: title, caption: caption)
                    content(width)
                }
                .frame(width: width, alignment: .leading)
                .padding(.horizontal, PageStyle.inset)
                .padding(.top, 8)
                .padding(.bottom, PageStyle.inset)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct PageHeader: View {
    let title: String
    var caption: String?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: PageStyle.title, weight: .semibold))
                .foregroundStyle(Palette(scheme).label)
                .accessibilityAddTraits(.isHeader)
            if let caption {
                Text(caption)
                    .font(.system(size: PageStyle.body))
                    .foregroundStyle(Palette(scheme).muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A titled part of a page, straight on the page's own background.
struct PageSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: PageStyle.titleGap) {
            Text(title)
                .font(.system(size: PageStyle.heading, weight: .semibold))
                .foregroundStyle(Palette(scheme).label)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// A surface for things that belong together, such as a group of settings.
struct PageCard<Content: View>: View {
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, PageStyle.cardInset)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette(scheme).surface(.neutral),
                        in: RoundedRectangle(cornerRadius: PageStyle.radius, style: .continuous))
    }
}

/// A name, what it means, and a value or a control at the far end.
struct PageRow<Control: View>: View {
    let title: String
    var caption: String?
    @ViewBuilder var control: Control

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: PageStyle.body))
                    .foregroundStyle(Palette(scheme).label)
                if let caption {
                    Text(caption)
                        .font(.system(size: PageStyle.caption))
                        .foregroundStyle(Palette(scheme).muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.vertical, 8)
        .frame(minHeight: 38)
        .accessibilityElement(children: .contain)
    }
}

/// Between two rows of a card.
struct PageDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle().fill(Palette(scheme).barEdge.opacity(0.6)).frame(height: 1)
    }
}

/// Stands where a control would be when the helper is not there to obey it.
/// Draws nothing once it is.
struct HelperNeededRow: View {
    let state: HelperModel.State
    /// What cannot be done, as in "Setting the fan speed".
    let task: String

    @Environment(\.openPage) private var openPage

    var body: some View {
        if state != .ready {
            PageCard {
                PageRow(title: title, caption: caption) {
                    if state == .missing || state == .outdated {
                        Button(state == .missing ? "Set Up\u{2026}" : "Update\u{2026}") { openPage(.general) }
                    }
                }
            }
        }
    }

    private var title: String {
        switch state {
        case .unknown: "Looking for the helper\u{2026}"
        case .working: "Setting up the helper\u{2026}"
        case .outdated: "\(task) needs the helper updated"
        case .missing, .ready: "\(task) needs the helper"
        }
    }

    private var caption: String? {
        state == .missing ? "Until it is installed, WattDrop only reads." : nil
    }
}

private struct OpenPageKey: EnvironmentKey {
    static let defaultValue: (WindowPage) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Goes to another page of the window.
    var openPage: (WindowPage) -> Void {
        get { self[OpenPageKey.self] }
        set { self[OpenPageKey.self] = newValue }
    }
}
