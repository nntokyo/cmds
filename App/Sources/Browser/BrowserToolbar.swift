import AppKit
import CmdsCore

/// The toolbar of a browser pane. In a narrow pane the width indicator goes away before the address field is squeezed
/// (#1428). `NSStackView`'s own priorities cannot say so: the field can shrink to nothing, so for the stack view
/// everything always fits. A profile's name is shortened next, and before only a scrap of it is left the button shows its
/// icon alone.
final class BrowserToolbar: NSStackView {
    weak var addressField: NSView?
    weak var indicator: NSTextField?
    weak var profileButton: NSButton?

    override func layout() {
        super.layout()
        guard let addressField, let indicator else { return }
        // The room the two share is the same, but for rounding, whether the indicator is shown or not: this settles in one
        // more pass.
        let room = addressField.frame.width + (indicator.isHidden ? 0 : indicator.frame.width + spacing)
        let shows = BrowserToolbarRoom.showsIndicator(room: room, indicator: indicator.intrinsicContentSize.width + spacing,
                                                     shown: !indicator.isHidden)
        if indicator.isHidden == shows { indicator.isHidden = !shows }
        guard let profileButton, !profileButton.title.isEmpty else { return }
        let named = profileButton.imagePosition == .imageLeading
        let hasRoom = BrowserToolbarRoom.showsProfileName(room: room + profileButton.frame.width, shown: named)
        if named != hasRoom { profileButton.imagePosition = hasRoom ? .imageLeading : .imageOnly }
    }
}
