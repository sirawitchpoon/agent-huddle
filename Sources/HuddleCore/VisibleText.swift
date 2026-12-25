extension String {
  /// Writes out characters that a screen hides, as in `⟨U+202E⟩`. Direction marks can make a command look like
  /// something else than what the shell will run, so nothing invisible may stay invisible.
  public var showingHidden: String {
    rewriting { scalar in
      if Self.reorders(scalar) || Self.looksEmptyOrStruck(scalar) { return true }
      let properties = scalar.properties
      switch properties.generalCategory {
      case .control: return scalar != "\n" && scalar != "\t"
      case .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: return true
      case .spaceSeparator: return scalar != " "
      default: return properties.isDefaultIgnorableCodePoint
      }
    }
  }

  /// The same for prose such as titles and questions. Joiners stay as they are, because emoji and Thai text use them.
  public var showingHiddenInProse: String {
    rewriting { scalar in
      switch scalar.value {
      case 0x061C, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069, 0xE0000...0xE007F: true
      default:
        Self.looksEmptyOrStruck(scalar)
          || scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\t"
      }
    }
  }

  /// Letters of right-to-left scripts turn the text around them, even without a direction mark.
  private static func reorders(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
    default: false
    }
  }

  /// Blank letters, and marks that strike through the letter before them.
  private static func looksEmptyOrStruck(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800, 0xFFFC, 0x1D159, 0x0334...0x0338, 0x20D0...0x20FF: true
    default: false
    }
  }

  private func rewriting(_ isHidden: (Unicode.Scalar) -> Bool) -> String {
    guard unicodeScalars.contains(where: isHidden) else { return self }
    var result = String.UnicodeScalarView()
    for scalar in unicodeScalars {
      if isHidden(scalar) {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        result.append(contentsOf: "⟨U+\(String(repeating: "0", count: max(0, 4 - hex.count)))\(hex)⟩".unicodeScalars)
      } else {
        result.append(scalar)
      }
    }
    return String(result)
  }
}
