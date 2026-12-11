import Foundation
import HealthKit
import Observation
import Supabase

@Observable
@MainActor
final class SyncEngine {
    private(set) var isSyncing = false
    private(set) var lastSyncAt: Date?
    private(set) var lastSyncedBodyCount = 0
    private(set) var lastError: String?

    private let store = HKHealthStore()
    private let client = SupabaseClientProvider.shared
    private var backgroundDelivery: BackgroundDeliveryManager?
    private var started = false

    init() {
        lastSyncAt = UserDefaults.standard.object(forKey: "lastSyncAt") as? Date
    }

    /// サインイン後に呼ばれる。認可要求→バックグラウンド配信有効化→初回同期。
    func start() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            lastError = "この端末ではHealthKitを利用できません"
            return
        }
        do {
            try await HealthKitAuthorizer.requestAuthorization(store: store)
            if !started {
                let manager = BackgroundDeliveryManager(store: store) { [weak self] in
                    await self?.sync()
                }
                try await manager.enable()
                backgroundDelivery = manager
                started = true
            }
        } catch {
            lastError = error.localizedDescription
        }
        await sync()
    }

    func sync() async {
        guard !isSyncing else { return }
        guard let userId = (try? await client.auth.session)?.user.id else { return }
        isSyncing = true
        defer { isSyncing = false }

        do {
            // 2026-12: Garmin のワークアウト・睡眠・日次カロリーは Garmin Connect Personal API を
            // Supabase から都度参照する構成に移行したため、HealthKit からは体組成だけを同期する。
            lastSyncedBodyCount = try await syncBodyComposition(userId: userId)
            lastSyncAt = .now
            UserDefaults.standard.set(lastSyncAt, forKey: "lastSyncAt")
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func syncBodyComposition(userId: UUID) async throws -> Int {
        let fetcher = BodyCompositionFetcher(store: store)
        let result = try await fetcher.fetchNewSamples(
            after: BodyCompositionAnchorStore.loadBodyMass(),
            bodyFatAnchor: BodyCompositionAnchorStore.loadBodyFat()
        )
        let records = result.samples.compactMap {
            BodyCompositionMapper.record(from: BodyCompositionSnapshot(sample: $0), userId: userId)
        }
        if !records.isEmpty {
            try await client.from("body_composition_sample")
                .upsert(records, onConflict: "healthkit_uuid")
                .execute()
            await IntervalIcuSyncRequestEnqueuer.enqueueIfNeeded(
                client: client,
                bodyRecords: records
            )
        }
        if let anchor = result.bodyMassAnchor {
            BodyCompositionAnchorStore.saveBodyMass(anchor)
        }
        if let anchor = result.bodyFatAnchor {
            BodyCompositionAnchorStore.saveBodyFat(anchor)
        }
        return records.count
    }
}
