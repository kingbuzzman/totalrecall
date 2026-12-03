package import Foundation
import Shared

/// The people `--identify-speakers` has heard, so each keeps their number, or the name given them, from one call to the
/// next: a SQLite database, for `transcribe` at ~/.transcribe/speakers.db, or wherever `TRANSCRIBE_SPEAKERS` in the
/// environment says, and for TotalRecall.app in its Application Support folder. Every change goes in as it happens, so the people of a call
/// still going are already there.
///
/// A person has one or more voices: the ways they have been heard, each recognized on its own. Telling two people are
/// one merges them, which only files the one's voices under the other: no voice is averaged into another, so a merge
/// that turns out wrong can be undone by splitting a voice back out. With each voice go clips of its speech, as AAC
/// audio in an MPEG-4 file (the bytes of a .m4a), to hear who someone is by and to print their voice again with another
/// model. A voice's print is kept per speaker model, as one model's prints mean nothing to another.
package final class SpeakerDatabase: @unchecked Sendable {
    /// Someone heard, under the number transcripts call them by ("Them 3"), until given a name.
    package struct Person: Equatable, Sendable {
        package let id: Int
        package var name: String?
        /// Heard on your microphone: you.
        package var isYou: Bool
        /// When they were first heard.
        package var createdAt: Date
    }

    /// One way someone sounds, as the identifier recognizes them: the average of its prints in the database's model,
    /// and how many prints, `SpeakerIdentifier.secondsPerPrint` of speech each; with its person's name and whether that is
    /// you.
    package struct Voice: Equatable, Sendable {
        package let id: Int
        package let person: Int
        package var name: String?
        package var isYou: Bool
        package var print: [Float]
        package var prints: Int
        package var createdAt: Date
    }

    /// Some seconds of a voice's speech.
    package struct Clip: Equatable, Sendable {
        package let id: Int
        package let voice: Int
        /// A .m4a file's bytes.
        package let audio: Data
        package let seconds: Double
        package let recordedAt: Date
    }

    /// Each person keeps their longest clips, this many.
    static let clipsPerPerson = 20
    /// People whose voices are this alike, both heard this many prints at least, are one: different people's are rarely
    /// closer than 0.5, and have been as close as 0.43.
    static let samePerson: Float = 0.35
    static let samePersonPrints = SpeakerIdentifier.settledPrints
    /// People this far apart, between their most alike voices, or further, most likely are two: merging them asks
    /// first.
    package static let soundAlike = SpeakerIdentifier.soundAlike
    /// How long a voice is heard for each of its prints, in seconds.
    package static let secondsPerPrint = SpeakerIdentifier.secondsPerPrint

    package static var defaultURL: URL {
        if let path = ProcessInfo.processInfo.environment["TRANSCRIBE_SPEAKERS"] { return URL(typedPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".transcribe/speakers.db")
    }

    /// The tables, made if they are not there yet.
    private static let schema = [
        """
        CREATE TABLE IF NOT EXISTS people (
            id INTEGER PRIMARY KEY,
            name TEXT,
            is_you INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS voices (
            id INTEGER PRIMARY KEY,
            person_id INTEGER NOT NULL REFERENCES people (id) ON DELETE CASCADE,
            created_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS voice_prints (
            voice_id INTEGER NOT NULL REFERENCES voices (id) ON DELETE CASCADE,
            model TEXT NOT NULL,
            print BLOB NOT NULL,
            prints INTEGER NOT NULL,
            PRIMARY KEY (voice_id, model)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS clips (
            id INTEGER PRIMARY KEY,
            voice_id INTEGER NOT NULL REFERENCES voices (id) ON DELETE CASCADE,
            audio BLOB NOT NULL,
            seconds REAL NOT NULL,
            recorded_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS clip_prints (
            clip_id INTEGER NOT NULL REFERENCES clips (id) ON DELETE CASCADE,
            model TEXT NOT NULL,
            print BLOB NOT NULL,
            PRIMARY KEY (clip_id, model)
        )
        """,
        "CREATE INDEX IF NOT EXISTS voices_person_id ON voices (person_id)",
        "CREATE INDEX IF NOT EXISTS clips_voice_id ON clips (voice_id)",
    ]

    /// The speaker model whose prints this database reads and writes.
    let model: String
    let sqlite: SQLiteDatabase

    package init(url: URL = defaultURL, model: String = SpeakerModel.name) throws {
        self.model = model
        sqlite = try SQLiteDatabase(url: url)
        for statement in Self.schema { try sqlite.execute(statement) }
    }

    // MARK: - People

    /// Everyone, in the order they were first heard.
    package func people() throws -> [Person] {
        try sqlite.query("SELECT id, name, is_you, created_at FROM people ORDER BY id") { row in
            Person(id: row.integer(0), name: row.text(1), isYou: row.bool(2), createdAt: row.date(3))
        }
    }

    package func person(_ id: Int) throws -> Person? {
        try sqlite.query("SELECT id, name, is_you, created_at FROM people WHERE id = ?", [.integer(id)]) { row in
            Person(id: row.integer(0), name: row.text(1), isYou: row.bool(2), createdAt: row.date(3))
        }
        .first
    }

    /// Names someone, or with nil takes their name away. False if there is no such person.
    @discardableResult
    package func rename(_ person: Int, to name: String?) throws -> Bool {
        try changes("UPDATE people SET name = ? WHERE id = ?", [.textOrNull(name), .integer(person)])
    }

    /// Takes someone out, with their voices and clips. False if there is no such person.
    @discardableResult
    package func forget(_ person: Int) throws -> Bool {
        try changes("DELETE FROM people WHERE id = ?", [.integer(person)])
    }

    /// Makes `person` part of `target`, for one person taken for two, and forgets `person`: their clips go to `target`,
    /// and their voice into `target`'s, each weighed by how long it was heard. `target` keeps its name unless it has
    /// none, is you if either was, and was first heard when the earlier of the two was. A merge that was wrong is undone
    /// by forgetting the clips that are not `target`'s (`forgetClip`). False if either is missing, or they are the same.
    @discardableResult
    package func merge(_ person: Int, into target: Int) throws -> Bool {
        try sqlite.transaction {
            guard person != target, let merged = try self.person(person), let kept = try self.person(target) else {
                return false
            }
            try sqlite.execute(
                "UPDATE people SET name = ?, is_you = ?, created_at = ? WHERE id = ?",
                [
                    .textOrNull(kept.name ?? merged.name), .integer(kept.isYou || merged.isYou ? 1 : 0),
                    .real(min(kept.createdAt, merged.createdAt).timeIntervalSince1970), .integer(target),
                ]
            )
            try sqlite.execute(
                "UPDATE voices SET person_id = ? WHERE person_id = ?",
                [.integer(target), .integer(person)]
            )
            try sqlite.execute("DELETE FROM people WHERE id = ?", [.integer(person)])
            try foldVoices(of: target)
            try keepLongestClips(of: target)
            return true
        }
    }

    /// How alike two people sound: the distance between the most alike of their voices; nil when either has no voice
    /// in this model.
    package func distance(between person: Int, and other: Int) throws -> Float? {
        Self.distance(between: try voices(of: person), and: try voices(of: other))
    }

    /// The distance between the most alike of two people's voices; nil when either has none.
    static func distance(between theirs: [Voice], and others: [Voice]) -> Float? {
        theirs.flatMap { voice in others.map { voiceDistance(voice.print, $0.print) } }.min()
    }

    // MARK: - Voices

    /// Every voice with a print in this model, in the order they were first heard.
    package func voices() throws -> [Voice] {
        try voices(where: "1")
    }

    func voice(_ id: Int) throws -> Voice? {
        try voices(where: "voices.id = ?", [.integer(id)]).first
    }

    package func voices(of person: Int) throws -> [Voice] {
        try voices(where: "voices.person_id = ?", [.integer(person)])
    }

    /// Adds someone heard for the first time, with their first voice.
    func addPerson(print: [Float], prints: Int) throws -> Voice {
        try sqlite.transaction {
            let now = Date()
            let id = try addVoice(to: try addPerson(createdAt: now), createdAt: now.timeIntervalSince1970)
            try sqlite.execute(
                "INSERT INTO voice_prints (voice_id, model, print, prints) VALUES (?, ?, ?, ?)",
                [.integer(id), .text(model), .floats(print), .integer(prints)]
            )
            guard let voice = try voice(id) else {
                throw MessageError("speaker database: the voice just added is gone")
            }
            return voice
        }
    }

    /// Adds a voice to `person`, heard before, as they sound now: as when a speaker is named for them who sounds like
    /// none of their voices, on another microphone, or named so by mistake, which a voice of its own keeps apart. Nil if
    /// there is no such person.
    func addVoice(to person: Int, print: [Float], prints: Int) throws -> Voice? {
        try sqlite.transaction {
            guard try self.person(person) != nil else { return nil }
            let id = try addVoice(to: person, createdAt: Date().timeIntervalSince1970)
            try sqlite.execute(
                "INSERT INTO voice_prints (voice_id, model, print, prints) VALUES (?, ?, ?, ?)",
                [.integer(id), .text(model), .floats(print), .integer(prints)]
            )
            return try voice(id)
        }
    }

    /// Brings a voice up to date with `prints` more prints, whose average is `center`: averaged into its print as it is
    /// now, weighed by its prints, `weightAtMost` at most, read and written at once, so that a change made meanwhile, as
    /// from the People window, is built on rather than undone. False if there is no such voice.
    @discardableResult
    func blend(_ voice: Int, with center: [Float], prints: Int, weightAtMost cap: Int) throws -> Bool {
        try sqlite.transaction {
            guard let current = try self.voice(voice) else { return false }
            guard current.print.count == center.count else {
                throw MessageError(
                    "speaker database: voice \(voice)'s print has \(current.print.count) numbers, not \(center.count)"
                )
            }
            let (weight, added) = (Float(min(current.prints, cap)), Float(prints))
            let average = zip(current.print, center).map { ($0 * weight + $1 * added) / (weight + added) }
            try sqlite.execute(
                "UPDATE voice_prints SET print = ?, prints = ? WHERE voice_id = ? AND model = ?",
                [.floats(average), .integer(current.prints + prints), .integer(voice), .text(model)]
            )
            return true
        }
    }

    /// Whether `prints`, of lines a transcript says `person` said, are their voice: within `SpeakerIdentifier.sameVoice`
    /// of one of theirs, on average. A transcript's number may be another database's, such as `transcribe`'s for one
    /// `record-meetings` made, or one given to someone else since, as a person merged away leaves theirs to the next
    /// one added: this tells it is who the transcript means before they are named from it.
    package func sounds(like person: Int, prints: [[Float]]) throws -> Bool {
        guard !prints.isEmpty else { return false }
        let center = LineVoices.average(prints)
        return try voices(of: person).contains { voiceDistance($0.print, center) < SpeakerIdentifier.sameVoice }
    }

    /// Saves what a voice has come to sound like, as it is heard. False if there is no such voice.
    @discardableResult
    func update(_ voice: Int, print: [Float], prints: Int) throws -> Bool {
        try changes(
            "UPDATE voice_prints SET print = ?, prints = ? WHERE voice_id = ? AND model = ?",
            [.floats(print), .integer(prints), .integer(voice), .text(model)]
        )
    }

    /// Marks the person a voice is as you, heard on your microphone. False if there is no such voice.
    @discardableResult
    func markAsYou(_ voice: Int) throws -> Bool {
        try changes(
            "UPDATE people SET is_you = 1 WHERE id = (SELECT person_id FROM voices WHERE id = ?)",
            [.integer(voice)]
        )
    }

}

/// What the rest is built on.
extension SpeakerDatabase {

    /// Makes someone's voices one, the first: each model's print the average of theirs, weighed by how many prints each
    /// has, and every clip that one's.
    private func foldVoices(of person: Int) throws {
        let ids = try sqlite.query("SELECT id FROM voices WHERE person_id = ? ORDER BY id", [.integer(person)]) {
            $0.integer(0)
        }
        guard let kept = ids.first else { return }
        for voice in ids.dropFirst() {
            let prints = try sqlite.query(
                "SELECT model, print, prints FROM voice_prints WHERE voice_id = ?",
                [.integer(voice)]
            ) { ($0.text(0) ?? "", $0.floats(1), $0.integer(2)) }
            for (model, print, count) in prints {
                let existing = try sqlite.query(
                    "SELECT print, prints FROM voice_prints WHERE voice_id = ? AND model = ?",
                    [.integer(kept), .text(model)]
                ) { ($0.floats(0), $0.integer(1)) }
                .first
                guard let (keptPrint, keptCount) = existing, keptPrint.count == print.count else {
                    try sqlite.execute(
                        "INSERT OR REPLACE INTO voice_prints (voice_id, model, print, prints) VALUES (?, ?, ?, ?)",
                        [.integer(kept), .text(model), .floats(print), .integer(count)]
                    )
                    continue
                }
                let (a, b) = (Float(max(keptCount, 1)), Float(max(count, 1)))
                try sqlite.execute(
                    "UPDATE voice_prints SET print = ?, prints = ? WHERE voice_id = ? AND model = ?",
                    [
                        .floats(zip(keptPrint, print).map { ($0 * a + $1 * b) / (a + b) }),
                        .integer(keptCount + count), .integer(kept), .text(model),
                    ]
                )
            }
            try sqlite.execute("UPDATE clips SET voice_id = ? WHERE voice_id = ?", [.integer(kept), .integer(voice)])
            try sqlite.execute("DELETE FROM voices WHERE id = ?", [.integer(voice)])
        }
    }

    func addPerson(createdAt: Date) throws -> Int {
        try sqlite.execute("INSERT INTO people (created_at) VALUES (?)", [.real(createdAt.timeIntervalSince1970)])
        return sqlite.lastInsertedID
    }

    /// Adds a voice of `person`'s, without a print yet.
    func addVoice(to person: Int, createdAt: Double) throws -> Int {
        try sqlite.execute(
            "INSERT INTO voices (person_id, created_at) VALUES (?, ?)",
            [.integer(person), .real(createdAt)]
        )
        return sqlite.lastInsertedID
    }

    /// Voices joined with their person and their print in this model.
    private func voices(where condition: String, _ values: [SQLiteDatabase.Value] = []) throws -> [Voice] {
        try sqlite.query(
            """
            SELECT voices.id, voices.person_id, people.name, people.is_you, voice_prints.print, voice_prints.prints,
                voices.created_at
            FROM voices JOIN people ON people.id = voices.person_id
                JOIN voice_prints ON voice_prints.voice_id = voices.id AND voice_prints.model = ?
            WHERE \(condition) ORDER BY voices.id
            """,
            [.text(model)] + values
        ) { row in
            Voice(
                id: row.integer(0),
                person: row.integer(1),
                name: row.text(2),
                isYou: row.bool(3),
                print: row.floats(4),
                prints: row.integer(5),
                createdAt: row.date(6)
            )
        }
    }

    func keepLongestClips(of person: Int) throws {
        try sqlite.execute(
            """
            DELETE FROM clips WHERE voice_id IN (SELECT id FROM voices WHERE person_id = ?) AND id NOT IN (
                SELECT clips.id FROM clips JOIN voices ON voices.id = clips.voice_id
                WHERE voices.person_id = ? ORDER BY clips.seconds DESC, clips.id LIMIT ?
            )
            """,
            [.integer(person), .integer(person), .integer(Self.clipsPerPerson)]
        )
    }

    /// Runs a change, and tells whether it changed any row.
    func changes(_ sql: String, _ values: [SQLiteDatabase.Value]) throws -> Bool {
        try sqlite.transaction {
            try sqlite.execute(sql, values)
            return sqlite.changes > 0
        }
    }
}

extension SQLiteDatabase.Row {
    func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: real(column)) }
}
