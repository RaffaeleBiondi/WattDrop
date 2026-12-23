import WattDropKit
import SwiftUI

/// The panel's chart with the whole page to itself, and the last stretch on
/// battery.
struct HistoryPageView: View {
    let data: WindowData
    @Binding var window: PowerHistory.Window
    @Binding var hidden: Set<HistorySeries>

    var body: some View {
        PageScaffold(title: "History", caption: "Recorded while the display is on.") { width in
            if let history = data.history {
                HistoryView(points: history.points, totals: history.totals,
                            current: HistoryWatts(data.snapshot),
                            window: $window, hidden: $hidden, width: width)
            } else {
                MeasuringText()
            }
            if let session = data.session {
                PageSection(title: "Battery session") {
                    BatterySessionView(summary: session, s: Scale(panelWidth: Ref.width), width: width)
                }
            }
        }
    }
}
