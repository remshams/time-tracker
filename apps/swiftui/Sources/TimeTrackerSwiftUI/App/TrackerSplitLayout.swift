import SwiftUI

struct TrackerSplitLayout<Sidebar: View, Detail: View>: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar()
                // While the sidebar is hidden, macOS gives its toolbar buttons only this minimum width, however wide the
                // window is. Below 300, the last of the four buttons moves into the » menu. The other 10 are a margin.
                .navigationSplitViewColumnWidth(min: 310, ideal: 340, max: 480)
        } detail: {
            detail()
                .frame(minWidth: 380)
        }
        .navigationSplitViewStyle(.balanced)
    }
}
