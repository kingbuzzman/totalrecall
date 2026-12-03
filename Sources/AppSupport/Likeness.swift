/// Others to pick from, as the People window's Merge Into and a clip's Move To list them: those who sound alike, then
/// the rest, each the most alike first, the highest percentage, those with nothing to tell by last; two as alike by
/// number.
package struct Likeness<Entry: Identifiable> where Entry.ID: Comparable {
    package let alike: [Entry]
    package let rest: [Entry]

    /// `entries`, by how far each sounds from what is being compared, as `distance` tells, nil for no telling: alike
    /// when closer than `cutoff`.
    package init(_ entries: [Entry], alikeUnder cutoff: Float, distance: (Entry) -> Float?) {
        let measured: [(entry: Entry, distance: Float)] = entries.map { ($0, distance($0) ?? .infinity) }
            .sorted { $0.distance == $1.distance ? $0.entry.id < $1.entry.id : $0.distance < $1.distance }
        alike = measured.filter { $0.distance < cutoff }.map(\.entry)
        rest = measured.filter { $0.distance >= cutoff }.map(\.entry)
    }

    package var all: [Entry] { alike + rest }
}
