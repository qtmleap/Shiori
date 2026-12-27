import JellyfinSDKUI
import ShioriCore

extension JellyfinLoginTheme {
    /// The colors of the active shelf. The screen itself stays clear, so the gradient of `shioriSheetStyle` shows through;
    /// the Quick Connect sheet cannot show it and gets a flat color.
    init(appearance: ShelfAppearance) {
        let palette = ShioriPalette(appearance: appearance)
        self.init(
            screenBackground: .clear,
            sheetBackground: palette.backgroundTop,
            surface: palette.surface,
            fieldBorder: palette.fieldBorder,
            primaryText: palette.primaryText,
            secondaryText: palette.secondaryText,
        )
    }
}
