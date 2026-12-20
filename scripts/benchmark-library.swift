// SPDX-License-Identifier: AGPL-3.0-or-later
// Run scripts/benchmark-library.sh from a macOS checkout. Only synthetic pins are used.
import MyPinsCore
import Foundation
@main struct Bench {
 static func main() async throws {
    let index = try SearchIndex(databaseURL: URL(fileURLWithPath: "/dev/null"), inMemory: true)
    let count = max(2000, Int(CommandLine.arguments.dropFirst().first ?? "") ?? 10000)
    print("Pins", count)
    let pins = (0..<count).map { i in
        Clip(url: "https://example.com/\(i)", title: (i % 10 == 0 ? "Amber" : "Blue") + " study \(i)", tags: ["tone\(i%4)"], folder: "Collection \(i % 20)")
    }
    let clock = ContinuousClock()
    func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
    var start = clock.now
    try await index.replaceAll(with: pins)
    print("Index", start.duration(to:clock.now))
    start = clock.now
    for var pin in pins.prefix(500) { pin.notes = "edited"; try await index.upsert(pin) }
    print("500 edits", start.duration(to: clock.now))
    start = clock.now
    for pin in pins.prefix(500) { try await index.delete(id:pin.id) }
    print("500 removals", start.duration(to: clock.now))
    for q in ["", "amber", "blue", "missingterm"] {
        var results = [Double]()
        var count = 0
        for _ in 0..<12 {
            start = clock.now
            let rows = try await index.search(query:q,limit:200)
            count = rows.count
            precondition(count == (q == "missingterm" ? 0 : (q == "amber" ? min(200, (pins.count + 9) / 10 - 50) : 200)))
            results.append(milliseconds(start.duration(to: clock.now)))
        }
        print("Search",q,count,"median ms",results.sorted()[6])
    }
    var full = [Double]()
    for _ in 0..<7 {
        start = clock.now
        let rows = try await index.search(query:"",limit:.max,sort:.newest)
        precondition(rows.count == pins.count - 500)
        full.append(milliseconds(start.duration(to: clock.now)))
    }
    print("Full gallery query median ms",full.sorted()[3])
    let ratios = (0..<10000).map { CGFloat(5 + ($0 % 17)) / 10 }
    for width: CGFloat in [390,1440] {
        for mode in GalleryViewMode.allCases {
            let engine = GalleryLayoutEngine(mode:mode, metrics:.init(targetSize:145))
            var measurements = [Double]()
            for _ in 0..<15 {
                start = clock.now
                let frames = engine.layout(aspectRatios:ratios,width:width)
                measurements.append(milliseconds(start.duration(to: clock.now)))
                precondition(frames.frames.count == ratios.count && frames.contentHeight.isFinite)
            }
            print(mode,width,"median ms",measurements.sorted()[7])
        }
    }
 }
}
