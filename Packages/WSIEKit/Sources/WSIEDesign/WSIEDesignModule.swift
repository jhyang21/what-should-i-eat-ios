// WSIEDesign: tokens, motion, haptics, layout helpers, the dish glyph and every
// shared component. Features build screens from these and never write a
// literal color, size or duration (scripts/lint_design.py enforces it).
//
// Where things live:
//   Tokens.generated.swift  colors, type, spacing, radii, shadows, motion values (gen_tokens.py)
//   Glyphs.generated.swift  vessel slots and fills (gen_glyph_assets.py)
//   Typography.swift        .wsieText(_:color:)
//   Elevation.swift         .wsieShadow(_:)
//   Motion.swift            named motions and transitions; the only reader of Reduce Motion
//   RevealTimeline.swift    when each part of the reveal moves, and its haptics
//   Haptics.swift           WSIEHaptics player
//   AdaptiveLayout.swift    accessibility-size layout switch, flow layout
//   DishGlyph.swift         WSIEDishArt and WSIEDishGlyph
//   Components/             buttons, chips, question cards, dish card, diet note, places, states, map
//   Gallery/                the component gallery the screenshot tour walks

/// Names this module for the layering check in WSIEFeatures.
public enum WSIEDesignModule {
    public static let name = "WSIEDesign"
}
