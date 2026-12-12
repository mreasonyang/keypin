import AppKit
import SwiftUI

/// All choices and service responses are synthetic. No application is launched.
@MainActor
struct PanelBench {
    static var samples = [String: [Double]]()
    static var threadSamples = [String: [Double]]()
    static var checksum = 0

    @inline(never)
    static func measure(_ name: String, count: Int, work: (Int) -> Int) {
        // One warm-up per path keeps the measurements about repeat operations.
        checksum &+= work(0)
        for _ in 0..<7 {
            autoreleasepool {
                let start = DispatchTime.now().uptimeNanoseconds
                let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                var value = 0
                for index in 0..<count { value &+= work(index) }
                let used = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                checksum &+= value
                samples[name, default: []].append(Double(elapsed) / 1_000 / Double(count))
                threadSamples[name, default: []].append(Double(used) / 1_000 / Double(count))
            }
        }
    }

    static func run() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let choices = (0..<200).map {
            InputChoice(id: "demo.input.\($0)", name: $0 == 0 ? "ABC" : "\($0) · Français — 日本語 · 简体中文")
        }
        let icon = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: 3, y: 2, width: 16, height: 14)).fill()
            return true
        }
        measure("sourceIcon", count: 60) { _ in
            MenuBarIcon.inputSourceImage(icon).isTemplate ? 1 : 0
        }
        let keys = ["app.name", "ui.search", "panel.language", "ui.current-badge", "ui.keep", "setup.next"]
        for language in [nil, "zh-Hans"] {
            L10n.languageCode = language
            precondition(L10n.text("ui.search") != "ui.search")
            measure(language == nil ? "systemText" : "explicitText", count: 1_000) { index in
                L10n.text(keys[index % keys.count]).utf8.count
            }
        }
        for count in [2, 200] {
            let sources = Array(choices.prefix(count))
            var search = SourceSearch()
            let terms = ["a", "ab", "abc", "ＡＢＣ", "简", "简体", "日本", "francais 日本", "input.19", "input.198"]
            measure("typing\(count)", count: count == 2 ? 500 : 60) { index in
                search.updateQuery(terms[index % terms.count])
                return search.results(in: sources).count
            }
            search.updateQuery("francais 日本")
            measure("navigate\(count)", count: count == 2 ? 500 : 100) { index in
                let matches = search.results(in: sources)
                search.move(by: index % 2 == 0 ? 1 : -1, in: matches, from: sources.last?.id)
                return matches.count + (search.cursorID?.utf8.count ?? 0)
            }
            let config = Config(sourceID: sources[0].id, enabled: true, language: "zh-Hans", onboardingCompleted: true)
            let services = AppServices(load: { config }, save: { _ in }, choices: { sources }, current: { sources[0] },
                                       loginEnabled: { false }, setLogin: { _ in }, apply: { $0(.success) })
            let model = AppModel(services: services, isPreview: true)
            model.start()
            measure("refresh\(count)", count: 500) { _ in
                model.refresh()
                return model.currentID.utf8.count
            }
            // The real app keeps one update model alive across presentations.
            // Measure hosting and layout without rebuilding this service.
            let updates = UpdateViewModel(info: AppBuildInfo(bundle: Bundle.main), isPreview: true)
            measure("layout\(count)", count: 8) { _ in
                autoreleasepool {
                    let host = NSHostingController(rootView: Panel(model: model, updates: updates, inWindow: true))
                    let size = host.sizeThatFits(in: CGSize(width: 388, height: 580))
                    precondition(size.width == 388 && size.height > 100 && size.height <= 580)
                    return Int(size.width)
                }
            }
        }
        let medians = samples.mapValues { $0.sorted()[$0.count / 2] }
        let cpu = threadSamples.mapValues { $0.sorted()[$0.count / 2] }
        let result: [String: Any] = ["unit": "microseconds per operation", "samples": samples,
                                     "threadSamples": threadSamples, "threadMedian": cpu,
                                     "median": medians, "checksum": checksum]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(data)
        print()
    }
}
