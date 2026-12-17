import CmdsCore
import Testing

@Suite struct PaneReadNoteTests {
    @Test func notesAScreenfulWithNoHistory() {
        #expect(PaneReadNote.noScrollback(asked: 3000, history: 0, text: "a\nb\n") != nil)
    }

    @Test func silentWhenNothingNeedsSaying() {
        #expect(PaneReadNote.noScrollback(asked: nil, history: 0, text: "a") == nil)        // no lines asked
        #expect(PaneReadNote.noScrollback(asked: 3000, history: nil, text: "a") == nil)     // older app
        #expect(PaneReadNote.noScrollback(asked: 3000, history: 12, text: "a") == nil)      // has scrollback
        #expect(PaneReadNote.noScrollback(asked: 2, history: 0, text: "a\nb\n") == nil)     // got what it asked
        #expect(PaneReadNote.noScrollback(asked: 2, history: 0, text: "a\nb") == nil)
        #expect(PaneReadNote.noScrollback(asked: 3, history: 0, text: "a\nb") != nil)
    }
}
