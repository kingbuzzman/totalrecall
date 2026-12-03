/// Others to pick from, as the People window's Merge Into and a clip's Move To list them: those who sound alike, the
/// most alike first, then the rest, in order of number.
package struct Likeness<Entry: Identifiable> where Entry.ID: Comparable {
    package let alike: [Entry]
    package let rest: [Entry]

    /// `entries`, by how far each sounds from what is being compared, as `distance` tells, nil for no telling: alike
    /// when closer than `cutoff`.
    package init(_ entries: [Entry], alikeUnder cutoff: Float, distance: (Entry) -> Float?) {
        let measured = entries.map { ($0, distance($0) ?? .infinity) }
        alike = measured.filter { $0.1 < cutoff }.sorted { $0.1 < $1.1 }.map(\.0)
        rest = measured.filter { $0.1 >= cutoff }.map(\.0).sorted { $0.id < $1.id }
    }

    package var all: [Entry] { alike + rest }
}
