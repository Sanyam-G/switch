// Headless checks for the pure parts of Switch. Run from the repo root:
//   swiftc -parse-as-library Sources/Switch/TileRestore.swift tools/selfcheck.swift -o build/selfcheck && build/selfcheck
struct Tile: Identifiable, Equatable { let id: Int }

@main struct SelfCheck {
    static func check(_ ok: Bool, _ what: String) {
        guard ok else { fatalError("FAIL: \(what)") }
        print("ok   \(what)")
    }

    static func main() {
        let left = [Tile(id: 1), Tile(id: 3)]
        check(left.restoring(Tile(id: 2), at: 1, live: [1, 2, 3]) == [Tile(id: 1), Tile(id: 2), Tile(id: 3)], "a window that stayed open gets its tile back in place")
        check(left.restoring(Tile(id: 2), at: 1, live: [1, 3]) == left, "a window that closed stays out")
        check(left.restoring(Tile(id: 3), at: 0, live: [1, 3]) == left, "a tile already listed is not doubled")
        check(left.restoring(Tile(id: 2), at: 9, live: [2]).last == Tile(id: 2), "an index past the end appends")
        check(left.restoring(Tile(id: 2), at: -1, live: [2]).first == Tile(id: 2), "a negative index inserts first")
        check([Tile]().restoring(Tile(id: 2), at: 0, live: [2]) == [Tile(id: 2)], "an emptied list gets its tile back")
        print("all checks passed")
    }
}
