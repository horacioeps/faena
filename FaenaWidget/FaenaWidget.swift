import SwiftUI
import WidgetKit

/// «Hoy» widget: how many tasks are left and the first ones, using the snapshot the app leaves on reload.
struct HoyEntry: TimelineEntry {
    var date: Date
    var items: [AppGroup.TodayItem]?
}

struct HoyProvider: TimelineProvider {
    func placeholder(in context: Context) -> HoyEntry {
        HoyEntry(date: Date(), items: [
            .init(title: tr("Revisar la memoria"), priority: "high", evening: false, overdue: true),
            .init(title: tr("Llamar a Marta"), priority: nil, evening: false, overdue: false),
            .init(title: tr("Leer el paper"), priority: nil, evening: true, overdue: false),
        ])
    }

    func getSnapshot(in context: Context, completion: @escaping (HoyEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        Task { completion(HoyEntry(date: Date(), items: await AppGroup.fetchToday())) }
    }

    /// The widget fetches tasks from the server every 30 minutes (and when the app reloads).
    func getTimeline(in context: Context, completion: @escaping (Timeline<HoyEntry>) -> Void) {
        Task {
            let entry = HoyEntry(date: Date(), items: await AppGroup.fetchToday())
            completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(30 * 60))))
        }
    }
}

struct HoyWidgetView: View {
    var entry: HoyEntry
    @Environment(\.widgetFamily) private var family

    private var limit: Int {
        switch family {
        case .systemSmall: 3
        case .systemMedium: 4
        default: 11
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "star.fill").foregroundStyle(Color(red: 0.99, green: 0.78, blue: 0.10))
                Text("Hoy").font(.headline)
                Spacer()
                if let items = entry.items {
                    let overdue = items.filter(\.overdue).count
                    if overdue > 0 {
                        Text("\(overdue)").font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 5).background(Capsule().fill(.red))
                    }
                    Text("\(items.count)").font(.headline).foregroundStyle(.secondary)
                }
            }
            if let items = entry.items, !items.isEmpty {
                ForEach(items.prefix(limit), id: \.self) { item in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(color(item.priority), lineWidth: 1.3)
                            .frame(width: 11, height: 11)
                        Text(item.title).font(.caption).lineLimit(1)
                        if item.evening { Image(systemName: "moon.fill").font(.caption2).foregroundStyle(.indigo) }
                    }
                }
                Spacer(minLength: 0)
            } else {
                Spacer()
                Text(entry.items == nil ? "Abre Faena una vez (y con red) para ver aquí tus tareas." : "Nada para hoy")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .containerBackground(.background, for: .widget)
    }

    private func color(_ p: String?) -> Color {
        switch p {
        case "highest": .red
        case "high": .orange
        case "medium": .yellow
        case "low": .blue
        default: .secondary
        }
    }
}

@main
struct FaenaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FaenaHoy", provider: HoyProvider()) { entry in
            HoyWidgetView(entry: entry)
        }
        .configurationDisplayName("Hoy")
        .description("Las tareas de Hoy de Faena.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
