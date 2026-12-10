import CoreGraphics

enum DetailLayout {
    static let sidePanelWidth: CGFloat = 286
    static let minimumNoteWidth: CGFloat = 440

    static func showsSidePanel(isOn: Bool, width: CGFloat, showsPDF: Bool) -> Bool {
        guard isOn else {
            return false
        }
        guard width > 0 else {
            return true
        }
        let noteMinimum =
            showsPDF
            ? PaperSplitLayout.smallestLeading + PaperSplitLayout.smallestTrailing + PaperSplitLayout.dividerWidth
            : minimumNoteWidth
        return width - sidePanelWidth - 1 >= noteMinimum
    }
}
