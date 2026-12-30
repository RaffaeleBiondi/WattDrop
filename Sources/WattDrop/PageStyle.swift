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

    /// What a pop-up menu needs to show any of these choices.
    ///
    /// The least a picker is given: SwiftUI first measures its pop-up while that is
    /// still empty, and if that size sticks, only one letter fits.
    @MainActor
    static func popUpWidth(_ choices: [String]) -> CGFloat {
        let button = NSPopUpButton()
        button.addItems(withTitles: choices)
        return button.intrinsicContentSize.width
    }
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

/// Says what the page lacks without the helper, and offers to install it.
struct HelperNeededRow: View {
    @ObservedObject var helper: HelperModel
    /// What cannot be done, as in "Measuring the whole CPU".
    let task: String
    let caption: String

    var body: some View {
        switch helper.state {
        case .missing: row("\(task) needs the helper", button: "Install\u{2026}")
        case .outdated: row("\(task) needs the helper updated", button: "Update\u{2026}")
        case .silent: row("\(task) needs the helper, which does not answer", button: "Install Again\u{2026}")
        case .working:
            PageCard { PageRow(title: "Waiting for macOS\u{2026}") { ProgressView().controlSize(.small) } }
        // Not worth a line that would be gone in a moment.
        case .unknown, .ready: EmptyView()
        }
    }

    private func row(_ title: String, button: String) -> some View {
        PageCard {
            PageRow(title: title, caption: helper.problem ?? caption) {
                Button(button) { Task { await helper.install() } }
            }
        }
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
