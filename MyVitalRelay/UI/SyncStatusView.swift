import SwiftUI

struct RecentBodyCompositionRow: Decodable, Identifiable {
    let id: UUID
    let date: String
    let measuredAt: String
    let weightKg: Double?
    let bodyFatPct: Double?

    enum CodingKeys: String, CodingKey {
        case id, date
        case measuredAt = "measured_at"
        case weightKg = "weight_kg"
        case bodyFatPct = "body_fat_pct"
    }
}

struct SyncStatusView: View {
    @Environment(AuthService.self) private var auth
    @Environment(SyncEngine.self) private var syncEngine
    @State private var recentBody: [RecentBodyCompositionRow] = []

    var body: some View {
        NavigationStack {
            List {
                statusSection
                bodySection
            }
            .navigationTitle("MyVitalRelay")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await auth.signOut() }
                    } label: {
                        Label("サインアウト", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await syncEngine.sync()
                            await loadRecent()
                        }
                    } label: {
                        if syncEngine.isSyncing {
                            ProgressView()
                        } else {
                            Label("今すぐ同期", systemImage: "arrow.triangle.2.circlepath")
                                .labelStyle(.titleAndIcon)
                        }
                    }
                    .disabled(syncEngine.isSyncing)
                }
            }
            .task { await loadRecent() }
            .refreshable {
                await syncEngine.sync()
                await loadRecent()
            }
        }
    }

    // MARK: - 同期状況

    private var statusSection: some View {
        Section {
            HStack(spacing: 14) {
                statusBadge
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.headline)
                    Text(lastSyncText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)

            HStack(spacing: 10) {
                statChip(icon: "scalemass.fill", tint: .purple,
                         label: "体組成", count: syncEngine.lastSyncedBodyCount)
            }
            .padding(.vertical, 4)

            if let error = syncEngine.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("同期状況")
        } footer: {
            Text("体重・体脂肪率を同期します。下に引っ張ると再同期します（ワークアウト・睡眠は Garmin から直接参照するため同期しません）")
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        ZStack {
            Circle()
                .fill(statusColor.opacity(0.15))
                .frame(width: 44, height: 44)
            if syncEngine.isSyncing {
                ProgressView()
            } else {
                Image(systemName: statusSymbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
        }
    }

    private var statusTitle: String {
        if syncEngine.isSyncing { return "同期中…" }
        if syncEngine.lastError != nil { return "同期エラー" }
        return syncEngine.lastSyncAt == nil ? "未同期" : "同期済み"
    }

    private var statusSymbol: String {
        if syncEngine.lastError != nil { return "exclamationmark.icloud.fill" }
        return syncEngine.lastSyncAt == nil ? "icloud.slash.fill" : "checkmark.icloud.fill"
    }

    private var statusColor: Color {
        if syncEngine.isSyncing { return .accentColor }
        if syncEngine.lastError != nil { return .red }
        return syncEngine.lastSyncAt == nil ? .secondary : .green
    }

    private var lastSyncText: String {
        guard let at = syncEngine.lastSyncAt else { return "最終同期: 未実行" }
        return "最終同期: \(at.formatted(date: .abbreviated, time: .shortened))"
    }

    private func statChip(icon: String, tint: Color, label: String, count: Int) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
            Text("\(count)")
                .font(.headline.monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(tint.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 直近レコード

    private var bodySection: some View {
        Section {
            recentList(recentBody, empty: "レコードなし") { row in
                recordRow(icon: "scalemass.fill", tint: .purple) {
                    Text(bodySummary(row))
                } detail: {
                    Text(formatTimestamp(row.measuredAt))
                }
            }
        } header: {
            Label("直近の体組成", systemImage: "scalemass.fill")
        }
    }

    private func recordRow(
        icon: String,
        tint: Color,
        @ViewBuilder title: () -> Text,
        @ViewBuilder detail: () -> Text
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.12))
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                title()
                    .font(.subheadline)
                detail()
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func recentList<Row: Identifiable, Content: View>(
        _ rows: [Row],
        empty: String,
        @ViewBuilder content: @escaping (Row) -> Content
    ) -> some View {
        if rows.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            ForEach(rows) { row in
                content(row)
            }
        }
    }

    // MARK: - 表示用フォーマット

    private func bodySummary(_ row: RecentBodyCompositionRow) -> String {
        let parts = [
            row.weightKg.map { String(format: "%.1f kg", $0) },
            row.bodyFatPct.map { String(format: "%.1f %%", $0) },
        ].compactMap { $0 }
        return parts.isEmpty ? "-" : parts.joined(separator: " / ")
    }

    private static let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    /// DBのISO8601文字列をそのまま出さず、端末ロケールの短い表記にする（パース不能なら原文のまま）。
    private func formatTimestamp(_ value: String) -> String {
        let date = Self.isoWithFraction.date(from: value) ?? Self.iso.date(from: value)
        guard let date else { return value }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func loadRecent() async {
        let client = SupabaseClientProvider.shared
        do {
            recentBody = try await client.from("body_composition_sample")
                .select("id, date, measured_at, weight_kg, body_fat_pct")
                .order("measured_at", ascending: false)
                .limit(10)
                .execute()
                .value
        } catch {
            recentBody = []
        }
    }
}
