import Foundation

public enum SmartRecommendationEngine {
    public static func recommend(from snapshots: [ProviderSnapshot], now: Date = .now) -> SmartRecommendation {
        struct Candidate {
            let provider: ProviderKind
            let window: QuotaWindow
            let expiring: QuotaWindow?
            var score: Double { window.remainingPercent + (expiring == nil ? 0 : 100) }
        }

        let candidates = snapshots.compactMap { snapshot -> Candidate? in
            guard snapshot.status == .connected else { return nil }
            let usable = snapshot.windows.filter { !$0.isLimitReached && $0.remainingPercent > 0 }
            let window: QuotaWindow?
            var relevant = usable
            if snapshot.provider == .geminiLocal {
                // Local tiers can be used independently.
                window = usable.max {
                    func score(_ w: QuotaWindow) -> Double {
                        w.remainingPercent + (w.paceStatus(now: now) == .expiringUnused ? 100 : 0)
                    }
                    return score($0) < score($1)
                }
                relevant = window.map { [$0] } ?? []
            } else if snapshot.provider == .antigravity {
                // Antigravity model groups (e.g., Gemini vs Claude / GPT) have independent quota pools;
                // each group is constrained by its tightest bucket (5h vs weekly).
                let grouped = Dictionary(grouping: snapshot.windows) { w -> String in
                    if let sep = w.label.range(of: " · ") {
                        return String(w.label[..<sep.lowerBound])
                    }
                    return w.id
                }
                let groupTightest: [(tightest: QuotaWindow, members: [QuotaWindow])] = grouped.values.compactMap { members in
                    guard let tightest = members.min(by: {
                        ($0.isLimitReached ? 0 : $0.remainingPercent) < ($1.isLimitReached ? 0 : $1.remainingPercent)
                    }), !tightest.isLimitReached, tightest.remainingPercent > 0 else { return nil }
                    return (tightest, members)
                }
                let chosen = groupTightest.max { lhs, rhs in
                    func groupScore(_ item: (tightest: QuotaWindow, members: [QuotaWindow])) -> Double {
                        let hasExpiring = item.tightest.remainingPercent >= 20 && item.members.contains { $0.paceStatus(now: now) == .expiringUnused }
                        return item.tightest.remainingPercent + (hasExpiring ? 100 : 0)
                    }
                    return groupScore(lhs) < groupScore(rhs)
                }
                window = chosen?.tightest
                relevant = chosen?.members ?? []
            } else {
                window = snapshot.primaryWindow
                if snapshot.provider == .chatgpt { relevant = usable.filter { ["primary", "secondary"].contains($0.id) } }
            }
            guard let window, window.remainingPercent > 0, !window.isLimitReached else { return nil }
            let expiring = window.remainingPercent >= 20 ? relevant.filter { $0.paceStatus(now: now) == .expiringUnused }
                .min { ($0.resetAt ?? .distantFuture) < ($1.resetAt ?? .distantFuture) } : nil
            return Candidate(provider: snapshot.provider, window: window, expiring: expiring)
        }.sorted {
            $0.score == $1.score ? $0.provider.rawValue < $1.provider.rawValue : $0.score > $1.score
        }
        guard let best = candidates.first else {
            return SmartRecommendation(recommendedProvider: nil, headline: "暂无可推荐的额度",
                                       reason: "等待可用的额度数据，或在设置中检查登录状态。", rankedProviders: [])
        }
        let name = best.provider.displayName
        let percent = best.window.remainingPercent.formatted(.number.precision(.fractionLength(0...1)))
        let headline = best.expiring.map { "建议先用\(name)，\($0.formattedCountdown(now: now))" } ?? "当前优先用\(name)"
        let reason = best.expiring.map { "\($0.label)即将重置，剩余额度可以优先使用。" } ?? "\(best.window.label)还剩 \(percent)%。"
        return SmartRecommendation(recommendedProvider: best.provider, headline: headline, reason: reason,
                                   rankedProviders: candidates.map(\.provider))
    }
}
