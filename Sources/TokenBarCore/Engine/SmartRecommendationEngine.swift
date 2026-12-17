import Foundation

public enum SmartRecommendationEngine {
    private struct Candidate {
        let provider: ProviderKind
        let poolID: String
        let window: QuotaWindow
        let expiring: QuotaWindow?
        let estimated: Bool

        var score: Double { window.remainingPercent + (expiring == nil ? 0 : 100) }
        var resetAt: Date { expiring?.resetAt ?? window.resetAt ?? .distantFuture }

        static func preferred(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return (lhs.resetAt, lhs.poolID, lhs.window.id, lhs.provider.rawValue)
                < (rhs.resetAt, rhs.poolID, rhs.window.id, rhs.provider.rawValue)
        }
    }

    public static func recommend(from snapshots: [ProviderSnapshot], now: Date = .now) -> SmartRecommendation {
        let candidates = snapshots.compactMap { snapshot -> Candidate? in
            guard snapshot.status == .connected else { return nil }
            var windows = snapshot.windows
            // ChatGPT add-ons (e.g. code review) do not constrain the main conversation quota.
            if snapshot.provider == .chatgpt, windows.contains(where: { QuotaWindow.isChatBase($0.id) }) {
                windows = windows.filter { $0.poolID != nil || QuotaWindow.isChatBase($0.id) }
            }
            let pools = Dictionary(grouping: windows) { $0.resolvedPoolID(for: snapshot.provider) }
            return pools.compactMap { poolID, members -> Candidate? in
                guard members.allSatisfy({ $0.effectiveRemainingPercent != nil }),
                      let tightest = members.min(by: {
                          ($0.remainingPercent, $0.resetAt ?? .distantFuture, $0.id)
                              < ($1.remainingPercent, $1.resetAt ?? .distantFuture, $1.id)
                      }), !tightest.isDepleted else { return nil }
                let expiring = tightest.remainingPercent >= 20
                    ? members.filter { $0.paceStatus(now: now) == .expiringUnused }.min {
                        ($0.resetAt ?? .distantFuture, $0.id) < ($1.resetAt ?? .distantFuture, $1.id)
                    } : nil
                return Candidate(provider: snapshot.provider, poolID: poolID, window: tightest,
                                 expiring: expiring, estimated: snapshot.isEstimated)
            }.min(by: Candidate.preferred)
        }.sorted(by: Candidate.preferred)

        guard let best = candidates.first else {
            return SmartRecommendation(recommendedProvider: nil, headline: "暂无可推荐的额度",
                                       reason: "等待可用的额度数据，或在设置中检查登录状态。", rankedProviders: [])
        }
        let name = best.provider.displayName
        let percent = best.window.remainingPercent.formatted(.number.precision(.fractionLength(0...1)))
        let headline = best.expiring.map { "建议先用\(name)，\($0.formattedCountdown(now: now))" } ?? "当前优先用\(name)"
        let reason = best.expiring.map { "\($0.label)即将重置，剩余额度可以优先使用。" } ?? "\(best.window.label)还剩 \(percent)%。"
        return SmartRecommendation(recommendedProvider: best.provider, headline: headline,
                                   reason: best.estimated ? "根据估算，\(reason)" : reason,
                                   rankedProviders: candidates.map(\.provider))
    }
}
