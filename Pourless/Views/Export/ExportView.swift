import SwiftUI
import UIKit

/// Builds a recap image of a month or a year and lets the user share it.
/// The share sheet also saves it to Photos, which needs the add-only photo permission text in the build settings.
struct ExportView: View {
    @Environment(LogStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var isYear: Bool
    @State private var month: MonthKey
    @State private var year: Int
    @State private var dark = false
    @State private var showStats = true
    @State private var image: UIImage?

    init(startWithYear: Bool, month: MonthKey, year: Int) {
        _isYear = State(initialValue: startWithYear)
        _month = State(initialValue: month)
        _year = State(initialValue: year)
    }

    private struct Config: Hashable {
        var isYear: Bool
        var month: MonthKey
        var year: Int
        var dark: Bool
        var showStats: Bool
        var palette: Palette
        var scale: LevelScale
        var firstWeekday: Int
        var entryCount: Int
    }

    private var config: Config {
        Config(
            isYear: isYear, month: month, year: year, dark: dark, showStats: showStats,
            palette: settings.palette, scale: settings.scale, firstWeekday: settings.firstWeekday,
            entryCount: store.entries.count
        )
    }

    private var title: String {
        isYear ? String(year) : Fmt.monthTitle(month)
    }

    var body: some View {
        let today = router.today
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Picker("Period", selection: $isYear) {
                        Text("Month").tag(false)
                        Text("Year").tag(true)
                    }
                    .pickerStyle(.segmented)

                    PeriodHeader(
                        title: title,
                        canGoBack: true,
                        canGoForward: isYear ? year < today.year : month < today.monthKey,
                        back: { if isYear { year -= 1 } else { month = month.previous } },
                        forward: { if isYear { year += 1 } else { month = month.next } }
                    )

                    Group {
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .shadow(color: .black.opacity(0.15), radius: 16, y: 6)
                        } else {
                            ProgressView().frame(height: 300)
                        }
                    }
                    .frame(maxWidth: 340, maxHeight: 520)

                    VStack(spacing: 0) {
                        Toggle("Dark background", isOn: $dark)
                            .padding(.vertical, 6)
                        Divider()
                        Toggle("Show totals", isOn: $showStats)
                            .padding(.vertical, 6)
                    }
                    .card(padding: 14)

                    if let image {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview(Text(verbatim: "Pourless · \(title)"), image: Image(uiImage: image))
                        ) {
                            Label("Share image", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(PillButtonStyle(background: Theme.accent))
                    }

                    Text("The image is made on your iPhone. Nothing is uploaded.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(16)
                .contentColumn(maxWidth: Layout.readableWidth)
            }
            .background(Theme.background)
            .navigationTitle("Share your progress")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: config) { render(today: today) }
        }
    }

    @MainActor
    private func render(today: DayKey) {
        let card = RecapCard(
            period: isYear ? .year(year) : .month(month),
            entries: store.entries,
            palette: settings.palette,
            scale: settings.scale,
            firstWeekday: settings.firstWeekday,
            today: today,
            dark: dark,
            showStats: showStats
        )
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        image = renderer.uiImage
    }
}
