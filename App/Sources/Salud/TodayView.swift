import SwiftUI

struct TodayView: View { var body: some View { Text("Hoy") } }
struct SleepView: View { var body: some View { Text("Sueño") } }
struct LiveHeartRateView: View { var body: some View { Text("Pulso") } }

enum HistoryRange: Hashable { case day, week, month }

struct MetricDetailView: View {
    let metric: Metric
    var range = HistoryRange.day
    var body: some View { Text(metric.name) }
}
