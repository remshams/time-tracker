import SwiftUI
import TrackerClient

/// A bar split by task, as wide as the tasks' part of `fullSeconds`. A task keeps at least the `minimum` width, which the
/// wider ones give up, so the bar stays as wide as its time.
struct TaskSplitBar: View {
    let totals: [DayOverviewTaskTotal]
    let fullSeconds: Int
    let height: CGFloat
    var gap: CGFloat = 0
    var minimum: CGFloat = 0

    var body: some View {
        let seconds = totals.reduce(0) { $0 + $1.seconds }
        GeometryReader { proxy in
            let share = proxy.size.width * Double(seconds) / Double(max(1, fullSeconds))
            let layout = DailyTotalsBarLayout(
                groups: [totals.map { Double($0.seconds) / Double(max(1, seconds)) }], width: max(minimum, share),
                gap: gap, groupGap: gap, minimum: minimum)
            ZStack(alignment: .leading) {
                Capsule().fill(.quinary)
                HStack(spacing: layout.gap) {
                    ForEach(Array(zip(totals, layout.widths.flatMap(\.self))), id: \.0.id) { total, width in
                        Rectangle()
                            .fill(ColorRole.task(TaskColor.forTaskID(total.taskId)))
                            .frame(width: width)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
