import HealthKit

enum HealthKitAuthorizer {
    /// 2026-12 以降は体組成（体重・体脂肪率）だけを同期する。
    /// ワークアウト・睡眠・日次カロリーは Garmin Connect Personal API を Supabase から都度参照する。
    static let readTypes: Set<HKObjectType> = [
        HKQuantityType(.bodyMass),
        HKQuantityType(.bodyFatPercentage),
    ]

    static func requestAuthorization(store: HKHealthStore) async throws {
        try await store.requestAuthorization(toShare: [], read: readTypes)
    }
}
