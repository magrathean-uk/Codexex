// magra-v1 app leg: the Dynamic Type fonts that the iPhone dashboard uses.

import SwiftUI

enum MagraType {
    /// Body, 17 medium. Web: type-body.
    static let body = Font.system(.body, weight: .medium)
    /// Check time under the allowance, 12 medium. Web: type-caption.
    static let caption = Font.system(.caption, weight: .medium)
}
