import Foundation

/// A command of the Kitty graphics protocol (`ESC _ G keys ; payload ESC \`), as libghostty's `graphics_command.zig` reads
/// it: https://sw.kovidgoyal.net/kitty/graphics-protocol/
struct VTGraphicsCommand: Equatable, Sendable {
    /// `a`: what to do. Without it, `t`.
    enum Action: Equatable, Sendable {
        /// q: whether an image like this could be sent.
        case query(Transmission)
        /// t
        case transmit(Transmission)
        /// T
        case transmitAndDisplay(Transmission, Display)
        /// p
        case display(Display)
        /// d
        case delete(Delete)
        /// f
        case loadFrame(FrameLoading)
        /// a
        case animate(Animation)
        /// c
        case compose(Composition)
    }

    /// `q`: which answers the program does not want: `ok`, not the OKs; `failures`, none at all.
    enum Quiet: Equatable, Sendable { case no, ok, failures }

    var action: Action
    var quiet = Quiet.no
    /// `i`, `I` and `p`, which every action may have; 0: not given.
    var imageID: UInt32 = 0
    var imageNumber: UInt32 = 0
    var placementID: UInt32 = 0
    /// Decoded from Base64.
    var payload: [UInt8] = []

    /// How an image, or a frame of one, comes.
    struct Transmission: Equatable, Sendable {
        enum Format: Equatable, Sendable {
            case rgb, rgba, png
            /// Refused when the command is carried out, so that the answer can name the image.
            case unknown
        }
        enum Medium: Equatable, Sendable { case direct, file, temporaryFile, sharedMemory }

        var format = Format.rgba
        var medium = Medium.direct
        var width: UInt32 = 0
        var height: UInt32 = 0
        /// Of a file or shared memory: how much to read, from where.
        var size: UInt32 = 0
        var offset: UInt32 = 0
        /// The payload is deflated (zlib).
        var isCompressed = false
        /// More of the payload comes in the next commands.
        var hasMore = false
        /// The image is for a short time only: it may go before others when memory runs short.
        var isTransient = false
    }

    /// Where and how an image shows.
    struct Display: Equatable, Sendable {
        /// The part of the image, in its pixels; a size of 0: to its edge.
        var x: UInt32 = 0
        var y: UInt32 = 0
        var width: UInt32 = 0
        var height: UInt32 = 0
        /// Where in the cursor's cell it begins, in pixels.
        var offsetX: UInt32 = 0
        var offsetY: UInt32 = 0
        /// The cells it fills; 0: as many as it needs.
        var columns: UInt32 = 0
        var rows: UInt32 = 0
        var movesCursor = true
        /// Shown only where the program prints placeholders (U+10EEEE).
        var isVirtual = false
        /// Placed relative to another placement, by this many cells.
        var parentID: UInt32 = 0
        var parentPlacementID: UInt32 = 0
        var parentColumns: Int32 = 0
        var parentRows: Int32 = 0
        var z: Int32 = 0
    }

    /// `d`: which placements go. In upper case (`freesImages`) also images left without one.
    struct Delete: Equatable, Sendable {
        enum Which: Equatable, Sendable {
            case all
            /// The image or placement named by `i` and `p`.
            case id
            /// The newest image with the number `I`.
            case newest
            case atCursor
            case animationFrames(frame: UInt32)
            case cell(x: UInt32, y: UInt32)
            case cellAndZ(x: UInt32, y: UInt32, z: Int32)
            case idRange(first: UInt32, last: UInt32)
            case column(UInt32)
            case row(UInt32)
            case z(Int32)
        }
        var which: Which
        var freesImages = false
    }

    struct FrameLoading: Equatable, Sendable {
        var transmission: Transmission
        /// Where in the frame the sent pixels go.
        var x: UInt32 = 0
        var y: UInt32 = 0
        /// The frame (from 1) whose pixels a new one begins with; 0: it begins with `background`.
        var base: UInt32 = 0
        /// The frame to change; 0, or any past the last: a new one.
        var edited: UInt32 = 0
        /// Milliseconds until the next frame. 0: the default, or as it is; below 0: the frame is never shown by itself.
        var gap: Int32 = 0
        var overwrites = false
        /// 0xRRGGBBAA
        var background: UInt32 = 0
    }

    struct Animation: Equatable, Sendable {
        enum State: Equatable, Sendable { case stop, runAndWait, run }
        /// nil: as it is.
        var state: State?
        /// The frame whose `gap` is set.
        var frame: UInt32 = 0
        var gap: Int32 = 0
        /// The frame to show now.
        var current: UInt32 = 0
        /// 0: as it is, 1: for ever, more: one less than this.
        var loops: UInt32 = 0
    }

    /// Pixels of one frame put on another.
    struct Composition: Equatable, Sendable {
        var destination: UInt32 = 0
        var source: UInt32 = 0
        var x: UInt32 = 0
        var y: UInt32 = 0
        /// 0: all of it.
        var width: UInt32 = 0
        var height: UInt32 = 0
        var sourceX: UInt32 = 0
        var sourceY: UInt32 = 0
        var overwrites = false
    }
}

// MARK: - Reading

extension VTGraphicsCommand {
    init(action: Action) { self.action = action }

    /// `string`: what is between `ESC _ G` and `ESC \`. Nil when it is no command; then nothing answers it.
    init?(_ string: ArraySlice<UInt8>) {
        guard let (keys, payload) = Keys.read(string), let action = Action(keys), let data = Self.decoded(payload) else { return nil }
        self.action = action
        quiet = switch keys["q"] ?? 0 {
        case 0: .no
        case 1: .ok
        default: .failures
        }
        (imageID, imageNumber, placementID) = (keys["i"] ?? 0, keys["I"] ?? 0, keys["p"] ?? 0)
        self.payload = data
    }

    /// The keys, one letter each, and their values: a number, or the code of a single character. Signed ones are kept as
    /// their bits.
    fileprivate struct Keys {
        private var values: [UInt8: UInt32] = [:]

        subscript(_ key: Unicode.Scalar) -> UInt32? { values[UInt8(ascii: key)] }
        func signed(_ key: Unicode.Scalar) -> Int32 { Int32(bitPattern: self[key] ?? 0) }
        /// The character a key is set to, `standard` without the key. Nil: not a character.
        func letter(_ key: Unicode.Scalar, else standard: Unicode.Scalar) -> Unicode.Scalar? {
            guard let value = self[key] else { return standard }
            return UInt8(exactly: value).map { Unicode.Scalar($0) }
        }

        /// The most characters a value has: a 32-bit number and its sign.
        private static let longest = 11

        /// Nil when a number is none, or not a 32-bit one. Keys that are no letter, and values too long, are left out; the
        /// keys after them still count (libghostty drops those after a long one too).
        static func read(_ string: ArraySlice<UInt8>) -> (Keys, payload: ArraySlice<UInt8>)? {
            var keys = Keys(), rest = string
            while true {
                // A command may have a payload only; one that ends in a key is none.
                guard let end = rest.firstIndex(where: { $0 == UInt8(ascii: "=") || $0 == UInt8(ascii: ";") }) else { return nil }
                let key = rest[..<end]
                // Too long for a key, it goes on to the next `=`.
                if rest[end] == UInt8(ascii: ";"), key.count <= longest { return (keys, rest[(end + 1)...]) }
                guard let equals = rest[end...].firstIndex(of: UInt8(ascii: "=")) else { return nil }
                rest = rest[(equals + 1)...]
                let stop = rest.firstIndex { $0 == UInt8(ascii: ",") || $0 == UInt8(ascii: ";") } ?? rest.endIndex
                let value = rest[..<stop]
                if key.count == 1, let letter = key.first, value.count <= longest {
                    guard let number = number(value, isSigned: "zHV".utf8.contains(letter)) else { return nil }
                    if Unicode.Scalar(letter).properties.isAlphabetic, letter < 0x80 { keys.values[letter] = number }
                }
                if stop == rest.endIndex { return (keys, []) }
                let isLast = rest[stop] == UInt8(ascii: ";")
                rest = rest[(stop + 1)...]
                if isLast { return (keys, rest) }
            }
        }

        private static func number(_ value: ArraySlice<UInt8>, isSigned: Bool) -> UInt32? {
            if value.count == 1, let byte = value.first, !(0x30...0x39).contains(byte) { return UInt32(byte) }
            let text = String(decoding: value, as: UTF8.self)
            return isSigned ? Int32(text).map { UInt32(bitPattern: $0) } : UInt32(text)
        }
    }

    /// Base64 with or without its padding; line breaks and spaces do not count. Nil when it is none.
    private static func decoded(_ payload: ArraySlice<UInt8>) -> [UInt8]? {
        if payload.isEmpty { return [] }
        var text = payload.filter { ![0x20, 0x09, 0x0A, 0x0C, 0x0D].contains($0) }
        if text.last != UInt8(ascii: "=") {
            guard text.count % 4 != 1 else { return nil }
            text += [UInt8](repeating: UInt8(ascii: "="), count: (4 - text.count % 4) % 4)
        }
        guard text.count % 4 == 0, !text.suffix(3).allSatisfy({ $0 == UInt8(ascii: "=") }) else { return nil }
        return Data(base64Encoded: Data(text)).map { [UInt8]($0) }
    }
}

private extension VTGraphicsCommand.Action {
    init?(_ keys: VTGraphicsCommand.Keys) {
        func transmission() -> VTGraphicsCommand.Transmission? { .init(keys) }
        switch keys.letter("a", else: "t") {
        case "q": guard let sent = transmission() else { return nil }; self = .query(sent)
        case "t": guard let sent = transmission() else { return nil }; self = .transmit(sent)
        case "T": guard let sent = transmission() else { return nil }; self = .transmitAndDisplay(sent, .init(keys))
        case "p": self = .display(.init(keys))
        case "d": guard let delete = VTGraphicsCommand.Delete(keys) else { return nil }; self = .delete(delete)
        case "f":
            guard let sent = transmission() else { return nil }
            self = .loadFrame(.init(transmission: sent, x: keys["x"] ?? 0, y: keys["y"] ?? 0, base: keys["c"] ?? 0,
                                    edited: keys["r"] ?? 0, gap: keys.signed("z"), overwrites: keys["X"] == 1,
                                    background: keys["Y"] ?? 0))
        case "a":
            let state: VTGraphicsCommand.Animation.State? = switch keys["s"] {
            case 1: .stop
            case 2: .runAndWait
            case 3: .run
            default: nil
            }
            self = .animate(.init(state: state, frame: keys["r"] ?? 0, gap: keys.signed("z"), current: keys["c"] ?? 0,
                                  loops: keys["v"] ?? 0))
        case "c":
            self = .compose(.init(destination: keys["c"] ?? 0, source: keys["r"] ?? 0, x: keys["x"] ?? 0, y: keys["y"] ?? 0,
                                  width: keys["w"] ?? 0, height: keys["h"] ?? 0, sourceX: keys["X"] ?? 0,
                                  sourceY: keys["Y"] ?? 0, overwrites: keys["C"] ?? 0 != 0))
        default: return nil
        }
    }
}

private extension VTGraphicsCommand.Transmission {
    init?(_ keys: VTGraphicsCommand.Keys) {
        self.init()
        format = switch keys["f"] ?? 32 {
        case 24: .rgb
        case 0, 32: .rgba
        case 100: .png
        default: .unknown
        }
        switch keys.letter("t", else: "d") {
        case "d": medium = .direct
        case "f": medium = .file
        case "t": medium = .temporaryFile
        case "s": medium = .sharedMemory
        default: return nil
        }
        (width, height, size, offset) = (keys["s"] ?? 0, keys["v"] ?? 0, keys["S"] ?? 0, keys["O"] ?? 0)
        if keys["o"] != nil {
            guard keys.letter("o", else: "z") == "z" else { return nil }
            isCompressed = true
        }
        // Only what comes in the commands themselves comes in parts; mpv sets `m` with shared memory (as Kitty).
        hasMore = medium == .direct && keys["m"] ?? 0 > 0
        isTransient = (keys["N"] ?? 0) & 1 != 0
    }
}

private extension VTGraphicsCommand.Display {
    init(_ keys: VTGraphicsCommand.Keys) {
        (x, y, width, height) = (keys["x"] ?? 0, keys["y"] ?? 0, keys["w"] ?? 0, keys["h"] ?? 0)
        (offsetX, offsetY, columns, rows) = (keys["X"] ?? 0, keys["Y"] ?? 0, keys["c"] ?? 0, keys["r"] ?? 0)
        movesCursor = keys["C"] != 1
        isVirtual = keys["U"] ?? 0 != 0
        (parentID, parentPlacementID) = (keys["P"] ?? 0, keys["Q"] ?? 0)
        (parentColumns, parentRows, z) = (keys.signed("H"), keys.signed("V"), keys.signed("z"))
    }
}

private extension VTGraphicsCommand.Delete {
    init?(_ keys: VTGraphicsCommand.Keys) {
        guard let letter = keys.letter("d", else: "a") else { return nil }
        let x = keys["x"] ?? 0, y = keys["y"] ?? 0
        switch letter {
        case "a", "A": which = .all
        case "i", "I": which = .id
        case "n", "N": which = .newest
        case "c", "C": which = .atCursor
        case "f", "F": which = .animationFrames(frame: keys["r"] ?? 0)
        case "p", "P": which = .cell(x: x, y: y)
        case "q", "Q": which = .cellAndZ(x: x, y: y, z: keys.signed("z"))
        case "r", "R": which = .idRange(first: x, last: y)
        case "x", "X": which = .column(x)
        case "y", "Y": which = .row(y)
        case "z", "Z": which = .z(keys.signed("z"))
        default: return nil
        }
        freesImages = letter.properties.isUppercase
    }
}

// MARK: - Answering

/// What a program is told about its command.
struct VTGraphicsResponse: Equatable, Sendable {
    var imageID: UInt32 = 0
    var imageNumber: UInt32 = 0
    var placementID: UInt32 = 0
    /// The number a new animation frame got.
    var frame: UInt32 = 0
    var message = "OK"

    var isOK: Bool { message == "OK" }

    /// Nil when the command named no image: such a one is not answered.
    var encoded: [UInt8]? {
        guard imageID != 0 || imageNumber != 0 else { return nil }
        let keys = [("i", imageID), ("I", imageNumber), ("p", placementID), ("r", frame)]
        let named = keys.filter { $0.1 != 0 }.map { "\($0.0)=\($0.1)" }.joined(separator: ",")
        return Array("\u{1B}_G\(named);\(message)\u{1B}\\".utf8)
    }
}
