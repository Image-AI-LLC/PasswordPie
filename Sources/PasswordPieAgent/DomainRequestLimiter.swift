import Foundation

/// Sliding-window rate limiter for on-demand website domain lookups (including misses).
/// Counts every domain lookup attempt BEFORE querying the vault, tracked by both the agent session
/// and the agent program identity, so an agent cannot rapidly probe domains to discover which sites
/// have saved accounts. When exceeded, the broker suspends the request and prompts the owner.
public struct DomainRequestLimiter: Sendable {
    /// Maximum domain requests permitted within `window` before suspending and asking the owner.
    public static let maxRequests = 5
    /// Sliding window duration in seconds.
    public static let window: TimeInterval = 60
    /// Cooldown applied after the owner explicitly denies a rate-limit prompt, preventing burst popup storms.
    public static let denyCooldown: TimeInterval = 60

    public struct Trigger: Equatable, Sendable {
        public let count: Int
        public let windowSeconds: Int
        public let recentDomains: [String]
        public let currentDomain: String
    }

    private struct Entry: Sendable {
        let time: Date
        let domain: String
    }

    private var events: [String: [Entry]] = [:]
    private var deniedUntil: [String: Date] = [:]

    public init() {}

    /// True while the owner recently denied a rate-limit prompt for this session or agent program.
    public func isDeniedCooldown(for caller: AgentCaller, now: Date) -> Bool {
        let session = deniedUntil[caller.sessionKey].map { now < $0 } ?? false
        let program = deniedUntil[DenialLimiter.programKey(caller)].map { now < $0 } ?? false
        return session || program
    }

    /// Records the deduplicated domain(s) of one request under both session and program keys.
    /// Returns a `Trigger` when the caller exceeds `maxRequests` within `window`.
    public mutating func record(domains: [String], by caller: AgentCaller, now: Date) -> Trigger? {
        let normalized = Self.uniqueDomains(domains)
        guard !normalized.isEmpty else { return nil }
        prune(now: now)
        let sessionKey = caller.sessionKey
        let programKey = DenialLimiter.programKey(caller)
        for domain in normalized {
            let entry = Entry(time: now, domain: domain)
            events[sessionKey, default: []].append(entry)
            events[programKey, default: []].append(entry)
        }
        return currentTrigger(currentDomain: normalized.last ?? normalized[0], for: caller)
    }

    /// Re-evaluates a request that was queued behind an earlier rate-limit prompt.
    /// If the owner allowed the earlier burst (clearing the window), this re-records the waking
    /// request's domain(s) into the fresh window so a parallel storm cannot slip through uncounted.
    public mutating func checkAfterWait(domains: [String], for caller: AgentCaller, now: Date) -> Trigger? {
        let normalized = Self.uniqueDomains(domains)
        guard !normalized.isEmpty else { return nil }
        prune(now: now)
        let sessionKey = caller.sessionKey
        let programKey = DenialLimiter.programKey(caller)
        let existingCount = max(events[sessionKey]?.count ?? 0, events[programKey]?.count ?? 0)
        if existingCount == 0 {
            // The window was just reset by `allowBurst`: count this waking request toward the new allowance.
            return record(domains: normalized, by: caller, now: now)
        }
        return currentTrigger(currentDomain: normalized.last ?? normalized[0], for: caller)
    }

    /// Called when the owner approves a rate-limit prompt: clears the current burst window so the
    /// suspended request resumes and subsequent requests get a fresh allowance of `maxRequests`.
    public mutating func allowBurst(for caller: AgentCaller, now: Date) {
        prune(now: now)
        events[caller.sessionKey] = []
        events[DenialLimiter.programKey(caller)] = []
        deniedUntil.removeValue(forKey: caller.sessionKey)
        deniedUntil.removeValue(forKey: DenialLimiter.programKey(caller))
    }

    /// Called when the owner denies a rate-limit prompt: applies a cooldown so remaining queued
    /// requests in the same burst fail immediately without spawning redundant prompts.
    public mutating func recordDenial(for caller: AgentCaller, now: Date) {
        prune(now: now)
        let until = now.addingTimeInterval(Self.denyCooldown)
        deniedUntil[caller.sessionKey] = until
        deniedUntil[DenialLimiter.programKey(caller)] = until
    }

    private func currentTrigger(currentDomain: String, for caller: AgentCaller) -> Trigger? {
        let sessionList = events[caller.sessionKey] ?? []
        let programList = events[DenialLimiter.programKey(caller)] ?? []
        let winning = programList.count >= sessionList.count ? programList : sessionList
        guard winning.count > Self.maxRequests else { return nil }
        let recent = Self.uniqueDomains(winning.map(\.domain))
        return Trigger(
            count: winning.count,
            windowSeconds: Int(Self.window),
            recentDomains: Array(recent.suffix(12)),
            currentDomain: currentDomain
        )
    }

    private mutating func prune(now: Date) {
        deniedUntil = deniedUntil.filter { now < $0.value }
        events = events.compactMapValues { list in
            let fresh = list.filter { now.timeIntervalSince($0.time) < Self.window }
            return fresh.isEmpty ? nil : fresh
        }
    }

    private static func uniqueDomains(_ domains: [String]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for raw in domains {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            ordered.append(trimmed)
        }
        return ordered
    }
}
