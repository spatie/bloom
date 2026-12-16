#if canImport(CoreServices)
import Foundation
import CoreServices
import Synchronization

/// Tells the app which worktrees have actually changed, so the six second loop stops asking git
/// about the ones that have not.
///
/// # Why this exists
///
/// `DiffRefreshSchedule` carries the measurement the polling loop was cut down by: one pass over
/// one worktree is six `git` processes, seventeen of them cost 2,864ms of process time, and the
/// answer was to ask about fewer of them per tick. That is the best a poll can do, and it is still
/// the wrong shape: every one of those processes runs to find out whether anything happened, and
/// on an idle machine the answer is always no. `IdleProbe` over three of this machine's small
/// worktrees measures 18 processes and 105ms of CPU per pass with nothing happening at all, and
/// one pass in five of that run took 3,499ms of child CPU, which is what a big repository costs
/// when the answer is still no.
///
/// So the file system is asked to say when something happens instead. A worktree that has changed
/// is refreshed on the next tick rather than up to a minute later, and a worktree that has not is
/// not asked about at all until the backstop age comes round.
///
/// # What it reports, and what it deliberately does not
///
/// By default, reports only the changed roots for git refreshes. Language-server clients can
/// also request individual file events with `onFilesChanged`.
///
/// `.git` is deliberately NOT excluded. A commit, a checkout, a stash and an index update all move
/// what `git diff` says and all of them land in there, and a watcher that ignored it would leave
/// the counts stale for exactly the operations an agent performs most.
///
/// # Why one stream for every worktree rather than one each
///
/// FSEvents takes a list of paths and answers with the path that changed, so a single stream
/// covers every workspace in the sidebar for the cost of one. Twenty streams would be twenty
/// kernel subscriptions and twenty queues to shut down in the right order when the list moves,
/// which it does on every workspace created, archived or restored.
public final class WorktreeWatcher: Sendable {
    /// What a batch of file system events becomes: the worktree roots that changed.
    private let onChange: @Sendable (Set<String>) -> Void
    private let onFilesChanged: (@Sendable ([(path: String, type: Int)]) -> Void)?

    /// How long FSEvents holds events back to coalesce them.
    ///
    /// One second, which is the same order as the tick this feeds and an eternity next to the
    /// write storm a `git checkout` or an agent's edit produces. The point of the latency is that
    /// a thousand writes arrive as one wake-up; making it shorter would buy a refresh that lands
    /// in the same tick either way.
    public static let latency: TimeInterval = 1

    /// What an event is read against: built for one list of roots and replaced with its stream.
    private struct Routing {
        /// The roots with every symlink resolved, longest first so that a nested worktree is
        /// matched before the checkout it sits inside. FSEvents answers with the real path
        /// whatever it was handed, so this is the spelling an event can be compared with.
        var matching: [String] = []
        /// Real path back to the spelling the caller uses.
        var origins: [String: String] = [:]
        var metadata: [String: Set<String>] = [:]
    }

    /// Unchecked because a stream ref is not `Sendable`: it is only started, swapped and torn
    /// down on `queue`, and in `deinit` once nothing else can reach it.
    private struct Stream: @unchecked Sendable {
        let ref: FSEventStreamRef
    }

    private struct Watched {
        /// The roots the latest call asked for, as the caller spelled them, which is what a change
        /// is reported back as and what a second call is compared against.
        var given: [String] = []
        /// The roots the running stream was built for, which catches up with `given` on `queue`.
        var installed: [String] = []
        var stream: Stream?
        var routing = Routing()
    }

    private let watched = Mutex(Watched())
    private let queue: DispatchQueue

    public convenience init(onFilesChanged: (@Sendable ([(path: String, type: Int)]) -> Void)? = nil,
                            onChange: @escaping @Sendable (Set<String>) -> Void) {
        let queue = DispatchQueue(label: "be.spatie.bloom.worktree-watcher", qos: .utility)
        self.init(queue: queue, onFilesChanged: onFilesChanged, onChange: onChange)
    }

    /// The queue is a parameter so a test can hold it and see what `watch` does before it runs.
    init(queue: DispatchQueue,
         onFilesChanged: (@Sendable ([(path: String, type: Int)]) -> Void)? = nil,
         onChange: @escaping @Sendable (Set<String>) -> Void) {
        self.queue = queue
        self.onChange = onChange
        self.onFilesChanged = onFilesChanged
    }

    deinit {
        // Not `stop()`, which queues the teardown on a block that would need this object alive.
        // Nothing else can hold a reference by the time this runs, and the stream still has to be
        // released or the kernel subscription outlives us.
        watched.withLock { state in
            Self.tearDown(state.stream)
            state.stream = nil
        }
    }

    /// Points the watcher at exactly these worktrees, replacing whatever it was watching.
    ///
    /// Rebuilt rather than amended, because FSEvents has no way to add a path to a running stream
    /// and the list changes only when a workspace is created, archived or restored. A call that
    /// names the same roots as last time does nothing at all, which is what makes it safe to call
    /// from the same place the workspace list is published from.
    ///
    /// **Only the decision is taken here; the stream is rebuilt on `queue`.** Starting one waits
    /// on `fseventsd`, and the caller is `AppModel.reload` on the main thread, which that held for
    /// up to four and a half seconds each time a workspace was created, archived or restored.
    public func watch(roots: [String]) {
        let wanted = Self.ordered(roots)
        let moved = watched.withLock { state in
            guard state.given != wanted else { return false }
            state.given = wanted
            return true
        }
        guard moved else { return }
        queue.async { self.catchUp() }
    }

    /// Stops watching. The stream is torn down on `queue`, so a batch FSEvents has already
    /// delivered may still be reported after this returns.
    public func stop() {
        watch(roots: [])
    }

    /// The roots the running stream watches, which lags `watch` until `queue` has caught up.
    var watchedRoots: [String] {
        watched.withLock { $0.installed }
    }

    /// Brings the stream in line with the latest list. Runs on `queue`, so it never overlaps an
    /// event or another rebuild, and it reads `given` when it runs rather than when it was queued:
    /// several calls in a row cost one stream, and the newest list is always the one started.
    ///
    /// The lock is never held across the start, or `watch` on the main thread would wait on it.
    private func catchUp() {
        let taken = watched.withLock { state -> (wanted: [String], old: Stream?)? in
            guard state.installed != state.given else { return nil }
            let old = state.stream
            state.stream = nil
            state.installed = []
            state.routing = Routing()
            return (state.given, old)
        }
        guard let taken else { return }
        Self.tearDown(taken.old)
        let wanted = taken.wanted

        var routing = Routing()
        for root in wanted { routing.origins[Self.resolve(root)] = root }
        routing.matching = Self.ordered(Array(routing.origins.keys))
        routing.metadata = Self.metadataRoots(for: wanted)
        let stream = wanted.isEmpty ? nil : makeStream(for: Array(Set(wanted + Array(routing.metadata.keys))))

        // A list that moved while this one was starting has a rebuild queued behind this one.
        let current = watched.withLock { state in
            guard state.given == wanted else { return false }
            state.stream = stream
            state.installed = wanted
            state.routing = routing
            return true
        }
        if !current { Self.tearDown(stream) }
    }

    // MARK: - The stream

    private func makeStream(for roots: [String]) -> Stream? {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        // Only language-server watchers need individual files; diff refreshes use directories.
        // `.noDefer` makes the first event of a burst arrive at the start of the latency window
        // rather than the end, so a single save is seen a second sooner than a storm is.
        let flags = UInt32(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagWatchRoot
        )

        let fileFlags = onFilesChanged == nil ? UInt32(0) : UInt32(kFSEventStreamCreateFlagFileEvents)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { stream, info, count, paths, eventFlags, _ in
                guard let info, count > 0 else { return }
                let watcher = Unmanaged<WorktreeWatcher>.fromOpaque(info).takeUnretainedValue()
                let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
                let flags = Array(UnsafeBufferPointer(start: eventFlags, count: count))
                watcher.deliver(changed, flags: flags, from: stream)
            },
            &context,
            roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            Self.latency,
            flags | fileFlags
        ) else { return nil }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        return Stream(ref: stream)
    }

    private static func tearDown(_ stream: Stream?) {
        guard let stream = stream?.ref else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// One batch of events, read against the tables of the stream it came from. A batch from a
    /// stream that has since been replaced is dropped rather than routed with the new tables.
    private func deliver(_ paths: [String], flags: [FSEventStreamEventFlags], from stream: ConstFSEventStreamRef) {
        let sender = UInt(bitPattern: stream)
        let routing = watched.withLock { state in
            UInt(bitPattern: state.stream?.ref) == sender ? state.routing : nil
        }
        guard let routing else { return }
        report(paths, routing: routing)
        reportFiles(paths, flags: flags, routing: routing)
    }

    /// One batch of events, reduced to the worktrees they happened in.
    ///
    /// A path that matches no root is dropped rather than reported: FSEvents answers about the
    /// directory it watched when a root itself is moved or deleted, and a caller told about a
    /// worktree it does not have would ask git about a path that is not there.
    private func report(_ paths: [String], routing: Routing) {
        let (matching, origins, metadata) = (routing.matching, routing.origins, routing.metadata)
        // The main checkout's metadata is also inside a watched file root. Route those events
        // only through the metadata filter, or ignored object writes would still wake it.
        let files = paths.filter { path in
            !metadata.keys.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        var changed = Set(Self.roots(of: files, in: matching).compactMap { origins[$0] })
        changed.formUnion(Self.metadataWorktrees(changed: paths, metadata: metadata))
        guard !changed.isEmpty else { return }
        onChange(changed)
    }

    private func reportFiles(_ paths: [String], flags: [FSEventStreamEventFlags], routing: Routing) {
        guard let onFilesChanged else { return }
        let (matching, origins) = (routing.matching, routing.origins)
        let changes = zip(paths, flags).compactMap { path, flags -> (path: String, type: Int)? in
            let actual = Self.standardise(path)
            guard let root = matching.first(where: { actual.hasPrefix($0 + "/") }), let origin = origins[root] else { return nil }
            let given = origin + actual.dropFirst(root.count)
            let exists = FileManager.default.fileExists(atPath: given)
            let created = flags & UInt32(kFSEventStreamEventFlagItemCreated) != 0
            return (given, exists ? (created ? 1 : 2) : 3)
        }
        if !changes.isEmpty { onFilesChanged(changes) }
    }

    // MARK: - The arithmetic, which is the part worth testing

    static func metadataRoots(for roots: [String]) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for root in roots {
            guard let paths = Git.repositoryPaths(in: root) else { continue }
            result[resolve(paths.gitDirectory), default: []].insert(root)
            // A shared subscription covers packed refs and config as well as loose refs.
            // The routing filter excludes object writes and hidden snapshot refs.
            result[resolve(paths.commonDirectory), default: []].insert(root)
        }
        return result
    }

    static func metadataWorktrees(changed paths: [String], metadata: [String: Set<String>]) -> Set<String> {
        var worktrees: Set<String> = []
        let ordered = Self.ordered(Array(metadata.keys))
        for path in paths {
            // A per-worktree index is beneath the common directory. The most specific match
            // belongs only to that worktree; common refs deliberately reach every sibling.
            if let root = ordered.first(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                let relative = path == root ? "" : String(path.dropFirst(root.count + 1))
                guard metadataAffectsWorktree(relative) else { continue }
                worktrees.formUnion(metadata[root] ?? [])
            }
        }
        return worktrees
    }

    private static func metadataAffectsWorktree(_ relative: String) -> Bool {
        // Directory-level FSEvents can coalesce to an ancestor. An exact metadata root or
        // refs parent cannot tell us which child changed, so invalidate conservatively.
        let parts = relative.split(separator: "/").map(String.init)
        guard let first = parts.first else { return true }
        if first == "refs" {
            guard parts.count > 1 else { return true }
            return ["heads", "remotes", "tags"].contains(parts[1])
        }
        if first == "logs" {
            guard parts.count > 1 else { return true }
            return metadataAffectsWorktree(parts.dropFirst().joined(separator: "/"))
        }
        if first == "worktrees" { return parts.count == 1 }
        return [
            "HEAD", "index", "index.lock", "packed-refs", "packed-refs.lock", "config",
            "config.worktree", "commondir", "gitdir", "shallow", "MERGE_HEAD", "REBASE_HEAD",
            "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-apply", "rebase-merge", "sequencer",
        ].contains(first)
    }

    /// The roots a batch of changed paths belong to.
    ///
    /// Longest root first, so a worktree nested inside another checkout is attributed to itself
    /// rather than to its parent. A trailing separator is required on the match so that
    /// `/a/workspaces/beta-two` is not read as a change inside `/a/workspaces/beta`.
    public static func roots(of paths: [String], in roots: [String]) -> Set<String> {
        var changed: Set<String> = []
        for path in paths {
            let standardised = standardise(path)
            for root in roots where standardised == root || standardised.hasPrefix(root + "/") {
                changed.insert(root)
                break
            }
        }
        return changed
    }

    /// The roots as they are compared: standardised, deduplicated, longest first, and in one order
    /// whatever order they came in.
    ///
    /// **Longest first alone was not an order.** Two worktrees whose paths were the same length
    /// kept the order a `Set` happened to give them, which moves from call to call, so `watch`
    /// read an unchanged list as a new one and rebuilt the stream on almost every reload of the
    /// store. Starting a stream waits on `fseventsd`, and in the owner's Bloom that held the main
    /// thread for up to four and a half seconds at a time, twenty seconds in twenty minutes.
    public static func ordered(_ roots: [String]) -> [String] {
        Array(Set(roots.map(standardise))).sorted { left, right in
            left.count == right.count ? left < right : left.count > right.count
        }
    }

    /// A path with every symlink resolved, which is the spelling FSEvents reports in.
    ///
    /// `realpath` rather than `URL.resolvingSymlinksInPath`, which on this platform does the
    /// opposite of what its name promises for the one directory that needs it: handed
    /// `/private/var/folders/...` it answers `/var/folders/...`, so a watcher that trusted it
    /// matched none of its own events under `NSTemporaryDirectory`. Resolved once per change to
    /// the workspace list rather than per event.
    ///
    /// A path that does not exist resolves to itself, which is right: a worktree removed from
    /// under the watcher has nothing to compare against and nothing left to report.
    static func resolve(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return standardise(path) }
        defer { free(real) }
        return standardise(String(cString: real))
    }

    /// A path with its trailing separator removed.
    private static func standardise(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }
}
#endif
