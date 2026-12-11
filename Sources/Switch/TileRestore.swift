extension Array where Element: Identifiable {
    /// The list with `closed` back at `index` when its window is still listed (an unsaved-changes
    /// sheet, or an app that refused the close). Unchanged when the window is gone or already listed.
    func restoring(_ closed: Element, at index: Int, live: Set<Element.ID>) -> [Element] {
        guard live.contains(closed.id), !contains(where: { $0.id == closed.id }) else { return self }
        var out = self
        out.insert(closed, at: Swift.min(Swift.max(index, 0), out.count))
        return out
    }
}
