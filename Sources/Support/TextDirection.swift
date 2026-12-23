import Foundation
import SwiftUI

/// Detects a string's own reading direction independent of the app's ambient UI locale,
/// ported from upstream's `TextDirectionUtils.kt`.
///
/// Useful when rendering movie/series titles, synopses, or episode descriptions whose script
/// differs from the interface language (for example, an Arabic title inside an English UI or
/// an English release filename inside an Arabic UI).
extension String {
    var isContentRTL: Bool {
        for scalar in unicodeScalars {
            let v = scalar.value
            // Strong RTL blocks: Hebrew (0590–05FF), Arabic (0600–06FF, 0750–077F, 08A0–08FF,
            // FB50–FDFF, FE70–FEFF), Syriac (0700–074F), Thaana (0780–07BF), NKo (07C0–07FF).
            if (0x0590...0x08FF).contains(v)
                || (0xFB1D...0xFDFF).contains(v)
                || (0xFE70...0xFEFF).contains(v) {
                return true
            }
            // Strong LTR letters: Latin, Greek, Cyrillic, CJK, Devanagari, Bengali, Tamil, etc.
            if scalar.properties.isAlphabetic {
                return false
            }
        }
        return false
    }

    var contentLayoutDirection: LayoutDirection {
        isContentRTL ? .rightToLeft : .leftToRight
    }
}
