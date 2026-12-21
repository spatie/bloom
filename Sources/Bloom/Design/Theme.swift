import SwiftUI
import AppKit
import BloomCore

/// Bloom's colours.
///
/// Two kinds of colour live here, and the split is the whole design.
///
/// **Ink stays semantic.** Text, the focus ring, the caret and the text selection resolve to an
/// AppKit semantic colour, because those already track Increase Contrast, Differentiate Without
/// Colour and the keyboard access setting. Hard-coding them is what made the first version of
/// this app look like a web page pretending to be a Mac.
///
/// **The accent and the meaning colours no longer do.** They were semantic once, and the reason
/// they stopped is written out on `accent` and on `negative`: an app whose accent is whatever the
/// user last picked in System Settings cannot be part of a brand built on one ramp, and the
/// system reds are tuned to be the one saturated thing on a screen rather than one of a dozen
/// small marks in a narrow column. Read those two before adding a third exception.
///
/// **Ground is Bloom's own, and it is what a theme changes.** The surfaces and the rule between
/// them are named colours read off the chosen `ColourTheme`, not `windowBackgroundColor` and
/// friends. On macOS 26 every one of those semantic grounds resolves to the same value: window,
/// text and control backgrounds are all pure white in light and all `#1E1E1E` in dark. An app
/// built on them has exactly one surface wearing five names, so nothing separates from anything
/// and the only thing left to divide a pane from its neighbour is a separator at ten percent ink,
/// which on white is very nearly nothing at all. That is the "everything is white and it feels
/// heavy" complaint, stated in numbers.
///
/// A theme is a small, deliberate set instead: a body, a panel one step off it, a sidebar one
/// step the other way, and a raised control. The Bloom theme's light members carry a slight cool
/// cast so the greys read as one family rather than as camera noise, and its dark members are a
/// deep blue rather than a neutral charcoal, which is the appearance this app was designed in and
/// the reason its dark mode does not read as an unlit light mode.
///
/// Every value in a theme is a step of a single ramp, so the relationships hold: body to panel is
/// small, body to sidebar is small, and the rule carries the actual separation. Adding another
/// surface to `ThemeSurfaces` is how this gets heavy again, so do not.
enum Palette {
    // MARK: Surfaces
    //
    // Computed rather than stored, because they are read off `ColourThemePreference` and a theme
    // can change while the window is open.

    /// The ground the centre column stands on: the transcript, Home, Search, Settings.
    ///
    /// Identical to `surface` on purpose. They are two names for the reading ground because the
    /// call sites mean different things by them, not because the colour differs; if they ever
    /// diverge the window has grown a surface it does not need.
    @MainActor static var windowBackground: Color { surface }
    /// Content areas: the transcript, the inspector, anything holding text.
    @MainActor static var surface: Color { themed(\.surface) }
    @MainActor static var surfaceNSColor: NSColor { themedNSColor(\.surface) }
    /// A raised control: a segmented control's selected cell, a bordered button, a browser chip.
    @MainActor static var surfaceRaised: Color { themed(\.raised) }
    /// A recessed strip: gutters, hunk headers, tool detail blocks, the composer box, the panel.
    ///
    /// The step off `surface` is meant to be small. It reads as recessed because it has a rule
    /// under it, not because it is a different colour, which is what keeps a window holding a
    /// dozen of these from looking like a stack of cards.
    @MainActor static var surfaceSunken: Color { themed(\.sunken) }
    /// The chrome: the title bar, and every strip of small controls.
    ///
    /// One value for all of them, which is what macOS itself does, and giving each strip a step
    /// of its own is how a window ends up with seven grounds and no shape.
    @MainActor static var sidebar: Color { Color(nsColor: sidebarNSColor) }
    @MainActor static var sidebarNSColor: NSColor { themedNSColor(\.sidebar) }
    @MainActor static var sidebarGlassTint: Color {
        let surfaces = ColourThemePreference.shared.choice.surfaces
        return cached(surfaces.glassTint ?? surfaces.sunken)
    }

    // MARK: Overlays
    //
    // `hover` is a tint painted over whatever is underneath, so it is an alpha on white or black
    // rather than a colour of its own. The two selection fills below are not: they are opaque
    // steps of Bloom's ramp, for the reasons written on each. Never write any of the three as
    // 0xRRGGBBAA, which was the original bug behind the solid black selection bar: 0x00000014 is
    // the number 20, indistinguishable from an opaque dark blue, so the alpha was never applied.

    /// Measured off the mockup: four percent ink in light, five and a half in dark. It was six in
    /// both, and six percent black on white is a visibly grey slab under the pointer where the
    /// same figure in dark is barely a lift.
    static let hover = Color(nsColor: hoverNSColor)

    /// The same wash as an `NSColor`, for the transcript's text views. One definition, read two
    /// ways, so a span of inline code sits on the same ground whichever renderer drew it.
    static let hoverNSColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.055)
            : NSColor(white: 0, alpha: 0.04)
    }

    /// The scrim the search panel puts over the window behind it.
    ///
    /// An appearance provider rather than two call sites, so it follows a switch between light and
    /// dark without the panel being told about it, which is the same arrangement `hoverNSColor`
    /// above and the title bar's paint both keep. It is black in both, and the two opacities are
    /// `SearchPanelLayout`'s, where the measurement that forced two of them is written down.
    static let panelScrim = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(white: 0, alpha: SearchPanelLayout.dim(isDark: isDark))
    })

    /// A selected row in a list that is not the key window's focus.
    ///
    /// Named rather than `unemphasizedSelectedContentBackgroundColor`, which is a neutral grey:
    /// `#DCDCDC` on the light ramp and `#464646` on the dark one. On the deep blue ground that
    /// grey is the one thing in the window with no blue in it at all, so a resting selection read
    /// as a smudge. These are the same two steps, taken along Bloom's ramp instead.
    @MainActor static var selected: Color { themed(\.selected) }

    /// Selection in a focused list inside the key window, where macOS uses the accent colour.
    /// Selection and control emphasis supplied by macOS.
    ///
    /// Interactive colour follows the user's system accent. Brand colour remains available through
    /// `accent` and `accentFill` for identity and status marks that are not controls.
    static let controlAccent = Color(nsColor: .controlAccentColor)
    static let selectedEmphasized = controlAccent
    /// The ink that survives an emphasized fill. `alternateSelectedControlTextColor` is AppKit's
    /// name for it, and it is the one semantic colour in this file that is right without argument.
    static let selectedEmphasizedText = Color(nsColor: .alternateSelectedControlTextColor)

    // MARK: Lines

    /// The rule between two panes, and under every strip.
    ///
    /// `separatorColor` is ten percent ink, which composites to `#E6E6E6` on white: a 25 unit step
    /// that the eye reads as nothing, drawn at half a point. That is why the window used to have
    /// no edges. This is a 40 unit step in light and a 30 unit step in dark, and `Metrics.hairline`
    /// draws it at a full point, which is what AppKit's own split view divider has always been.
    @MainActor static var border: Color { themed(\.border) }

    // MARK: Text

    static let textPrimary = Color(nsColor: .labelColor)
    static let textSecondary = Color(nsColor: .secondaryLabelColor)
    /// Named rather than `tertiaryLabelColor`.
    ///
    /// The system's third rung is 26 percent ink, which is `#BDBDBD` on white: a contrast ratio of
    /// 1.9 to 1, below anything readable, and it is used sixty times in this app for content that
    /// is meant to be read rather than ignored. The system means it for a disabled control. This
    /// is the rung the interface actually wanted, measured off the mockup and sitting between the
    /// system's second and third.
    ///
    /// **Retuned when the contrast table was written, and this was the colour that made the case
    /// for writing one.** It was `#8A9AA2` and `#62808E`, which measured 2.91 to 1 on white, 2.77
    /// on the sunken surface and 3.27 on the raised dark one, against a floor of 4.5. It is the
    /// ink for diff gutter numbers, the `+` and `-` markers, check-run durations, workflow group
    /// headers and about sixty other things meant to be read, and `PullRequestSummary` already
    /// called one of them "a number nobody can read". The hue is unchanged; the value moved until
    /// the worst ground cleared AA. See `PaletteContrastTests`, which now says so on every build.
    static let textTertiary = dynamic(PaletteInk.textTertiary)

    /// The tertiary rung where the ground under it is glass, which is a different rung in each
    /// appearance because the ground moves in only one of them.
    ///
    /// `glassEffect` over a flat backdrop is that backdrop lifted toward white. In light the bar
    /// it lifts is already all but white, so `#F7FAFA` becomes about `#F9FBFB` and `textTertiary`
    /// holds 4.56 to 1 there: nothing has happened and the tuned ink is still the right one. In
    /// dark the same lift is the whole story, because `#0C1E2A` has somewhere to go:
    /// `textTertiary` measures 5.65 on the resting bar, crosses the 4.5 floor by an 8 percent lift
    /// and reaches 2.98 by 20. `secondaryLabelColor` is 5.07 and 4.01 at those two, and AppKit
    /// resolves it against the material's own effective appearance rather than against a number
    /// tuned for an opaque page.
    ///
    /// **The two halves differ because the ground differs, and unifying them costs whichever half
    /// is unified away.** Both land in the same place against their own ground, 4.56 in light and
    /// 4.51 to 5.07 in dark, so it is one weight to look at and two colours only underneath.
    /// See `PaletteContrastTests.aLiftedGroundCostsTheTertiaryInk` and `BrowserToolbarView`.
    static let textTertiaryOnGlass = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .secondaryLabelColor
            : NSColor(rgb: PaletteInk.textTertiary.light)
    })

    /// Ink on anything Bloom has filled with a colour of its own.
    ///
    /// Spelled as the selection's ink rather than built from the same `NSColor` a second time,
    /// which is what it was. Two names for one value is the arrangement `link` and `accent`
    /// already have and document; two independent constructions of one value is how the pair
    /// drifts the first time one of them is retuned.
    static let textInverted = selectedEmphasizedText

    /// What a field says before anything is typed into it. Half ink, where the tertiary label is
    /// a quarter, which is why a placeholder written as `textTertiary` reads as disabled.
    static let textPlaceholder = Color(nsColor: .placeholderTextColor)

    /// A control that is there and cannot be pressed.
    ///
    /// Semantic, and it is the exception `textTertiary` above argues for rather than a fourth rung
    /// of Bloom's own. That note says the system's third rung is what the system means for a
    /// disabled control and that Bloom's tertiary is deliberately not it, which leaves nothing in
    /// this file for a control that really is disabled. Written as `textTertiary`, the browser
    /// toolbar's Back arrow was a shade off the Forward arrow beside it and read as pressable at
    /// every size the pane is drawn at, which is measured off `BrowserToolbarGallery` rather than
    /// argued: the first row of that page has both arrows dead and looked exactly like the second,
    /// which has neither.
    ///
    /// `disabledControlTextColor` rather than `tertiaryLabelColor`, though they are close, because
    /// this is a control and not a label, and it is the one AppKit moves when the user turns on
    /// Increase Contrast.
    static let textDisabled = Color(nsColor: .disabledControlTextColor)

    // MARK: Text editing
    //
    // The three colours AppKit uses inside a text view. Each of them tracks something the accent
    // colour alone does not: the focus ring follows the Full Keyboard Access setting, the caret
    // follows the text colour on high contrast, and the selection is the paler fill a text run
    // gets rather than the solid one a list row gets.
    //
    // All three remain semantic and derive from `controlAccentColor`, the same source exposed as
    // `Palette.controlAccent`. Bloom's AccentColor asset supplies the default under Multicolour,
    // while an explicit user-selected accent wins. Native and custom interactive surfaces
    // therefore stay aligned.

    /// The focus ring around the control that has keyboard focus.
    static let focusRing = Color(nsColor: .keyboardFocusIndicatorColor)
    /// The caret.
    static let caret = Color(nsColor: .textInsertionPointColor)
    /// Selected text inside an editable or selectable text view.
    static let textSelection = Color(nsColor: .selectedTextBackgroundColor)

    // MARK: Meaning

    /// Bloom's brand accent for identity, links and status ink.
    ///
    /// It deliberately does not paint controls or selections. Those use `controlAccent`, which
    /// follows the user's system preference. See `PALETTE.md` in the brand folder.
    ///
    /// A pair, not a colour, because the ramp is explicit that its bottom half is for dark grounds
    /// and its top half for light. Bloom `#4FD8C4` measures 10.6 to 1 on the dark surface and 1.7
    /// to 1 on the light one, so it can never be text on light; the ramp's answer for that is Bloom
    /// Ink `#0C7A6E`, which measures 5.1. Both are the same hue, so a glyph that is teal in dark is
    /// recognisably the same glyph in light.
    ///
    /// This is for ink and strokes that convey Bloom identity or status, not interactive emphasis.
    static let accent = dynamic(PaletteInk.accent)

    /// The same pair as an `NSColor`, for the layers that hold a `CGColor` and therefore have to be
    /// handed a colour already resolved against the window's appearance.
    static let accentNSColor = dynamicNSColor(PaletteInk.accent)

    /// A brand fill capable of carrying light text, for identity surfaces such as the user's
    /// message bubble. Controls and selections use `controlAccent` instead.
    ///
    /// Spatie Blue, the ramp's anchor and the only colour in it that works on both grounds. White
    /// on it measures 5.2 to 1. Bloom itself cannot do this job: white on
    /// `#4FD8C4` is 1.6 to 1, an unreadable row.
    ///
    /// This also supplies the app's default AccentColor when the system preference is Multicolour.
    /// An explicit user-selected accent still wins for native and custom interactive controls.
    static let accentFill = dynamic(PaletteInk.accentFill)

    /// An address in running text: underlined, and this colour.
    ///
    /// The accent, deliberately and not a blue of its own. A link is the app pointing at
    /// somewhere else, which is the same thing every tinted glyph in the window is doing, and a
    /// system blue here would be the one colour in Bloom that came from somewhere else. It is
    /// named rather than spelled `accent` at the call site so that the day a link needs to stop
    /// looking like a chip's tick, there is one line to change. Measured 5.2 to 1 on the light
    /// page and 10.1 to 1 on the dark one, both AA for body text.
    ///
    /// The underline is not decoration and is not optional: it is what makes the link findable
    /// without colour vision, and `linkInverted` below leans on it almost entirely.
    static let link = accent

    /// The same ink as an `NSFont`-side colour, for the transcript's text views. Built from the
    /// same pair rather than converted from `link`, so the two can never drift apart and the
    /// dynamic pair survives: an `NSTextView` resolves it against the window it is in.
    static let linkNSColor = accentNSColor

    /// An address inside a filled bubble, which in practice means the user's own turn.
    ///
    /// `accent` cannot do this job. Bloom `#4FD8C4` on Spatie Blue measures 3.0 to 1, under AA for
    /// body text, and the bubble sets `colorScheme` to dark so that is the value it would resolve
    /// to. This is the same hue taken up the ramp until it clears the fill: `#CCF9F2` measures
    /// 4.6 to 1 on `#197593`, against 5.2 for the white text around it.
    ///
    /// That closeness to white is the honest cost of a fill this saturated. There is no colour
    /// that both clears AA on Spatie Blue and reads as obviously not-white beside it, so the
    /// underline carries the affordance here and the tint only confirms it. One value rather than
    /// a pair, because `accentFill` is one value in both appearances and this sits on that fill,
    /// not on the page.
    static let linkInverted = Color(nsColor: NSColor(rgb: 0xCCF9F2))

    /// Selected text inside that same filled bubble.
    ///
    /// `selectedTextBackgroundColor` cannot do this job for the reason written out on
    /// `UserTurnRowView`: the bubble names `colorScheme` dark whatever the page is doing, AppKit
    /// cannot read that, and the colour resolved on the light ramp is a pale blue that leaves white
    /// text on it at 1.5 to 1, unreadable exactly while it is being dragged over. This is the value
    /// the dark ramp resolves to, measured off a probe of the bubble: a muted slate that sits
    /// clearly on Spatie Blue and carries the same white text at 6.2 to 1.
    static let bubbleTextSelection = NSColor(rgb: 0x466288)

    /// Healthy, done, passed. The accent, not a green of its own.
    ///
    /// The ramp says so in as many words, and the reference render of this window agrees: its
    /// "checks passed" tick and its `+214` are both the same value as its accent, in both
    /// appearances. Sampled from it: `#0C7A6E` light, `#4FD8C4` dark, which is exactly `accent`.
    ///
    /// Merged used to be on this list and is not any more: it has `merged` below, because a merge
    /// is the one outcome that is neither good news nor bad and the app now says so in a colour
    /// rather than in a shape alone.
    ///
    /// This means passing checks and an unread turn still differ in shape rather than in colour.
    /// That is fine and deliberate: `WorkspaceStatusGlyph` already draws every state as a
    /// different shape, so the column can be read by someone who cannot tell the red one from the
    /// green one, and the reference collapses the same two the same way.
    ///
    /// **`running` was on that list too and is not any more**, which is the one collapse that was
    /// not fine: a finished workspace and a working one are the two states a glance most needs to
    /// tell apart, and they were the same value. See `running` below, and `PaletteContrastTests`,
    /// which now fails if the two ever meet again.
    static let positive = accent

    /// The wash and the rule of the agent's question card while it is holding the turn open.
    ///
    /// A named pair rather than an opacity at each call site, because the card paints the same
    /// tint twice, as its fill and as its border, and two literals in one view is how the two
    /// drift apart. The wash is deliberately faint: the card sits in the transcript for as long
    /// as the person thinks, so it has to mark itself out without shouting over the prose it
    /// interrupted.
    static let questionWash = accent.opacity(0.06)
    static let questionBorder = accent.opacity(0.4)
    /// The same card once the question is settled: barely off the page, behind the plain border,
    /// so a finished question reads as part of the record rather than as something still waiting.
    static let questionWashSettled = accent.opacity(0.03)

    /// The amber twin of the set above: the wash and the rule of a card that wants something of
    /// the reader without being an error. The permission ask while it is holding the turn open,
    /// and a retry while it is counting down.
    ///
    /// Named for the same reason `questionWash` is, and named because the two cards had already
    /// drifted apart: the ask card was `0.07` over `0.46` and the retry `0.07` over `0.28`, two
    /// amber plates a reader meets in one scroll with visibly different rules. The border takes
    /// `questionBorder`'s rung rather than either of the two literals it replaces, since neither
    /// of them had an argument behind it and the question card is the same card in another colour.
    static let cautionWash = warning.opacity(0.07)
    static let cautionBorder = warning.opacity(0.4)
    /// The ask card once it has been answered, matching `questionWashSettled`.
    static let cautionWashSettled = warning.opacity(0.03)

    /// Something went wrong: a failed check, an error row, a deletion count.
    ///
    /// Not `systemRed`. The system reds are tuned to be the one saturated thing on their screen,
    /// and this app puts a dozen small meaning marks in one narrow column: at that volume they
    /// read as a warning light panel rather than as an index. Measured off the reference render,
    /// which is a step darker on the light ground and a step paler and less saturated on the dark
    /// one. `#B23A2E` measures 6.0 to 1 on white.
    ///
    /// The dark member was `#E4695E`, which is 5.2 to 1 on the dark sidebar and 4.24 on the raised
    /// surface, and the raised one is the ground it is drawn on in a card. Lifted three and a half
    /// percent of its value, hue untouched, to `#EC6D61`, which clears AA on all three.
    static let negative = dynamic(PaletteInk.negative)

    /// The red twin of `cautionWash`, on the same rungs: a card naming work that is about to go.
    static let lossWash = negative.opacity(0.07)
    static let lossBorder = negative.opacity(0.4)

    /// The stop control, which is a quieter red than a failure is.
    ///
    /// `negative` is right for something that went wrong. The stop button is not a failure: it sits
    /// in the composer for the whole length of a turn, and at full saturation it reads as an alarm
    /// about work that is going perfectly well. This keeps the meaning and drops the volume.
    ///
    /// Two hex values rather than a blend of `negative`, so retuning that does not carry across to
    /// this: the pair has to be moved with it by hand. Which is exactly what happened when the
    /// contrast table arrived: the dark member went from `#CC7B76` to `#D07D78`, two percent of
    /// value, because 4.36 to 1 on the raised surface is under AA.
    static let stop = dynamic(PaletteInk.stop)

    /// Something needs attention but nothing is broken: setup that failed and can be run again,
    /// checks still going, a rate limit. Quieter than `systemOrange`, for the reason written on
    /// `negative`.
    ///
    /// The light member is amber rather than brown, and that took a hue rather than a step up the
    /// ramp. It was `#9A6410`, hue 37 at 81 percent saturation, and at that lightness an orange
    /// reads as brown: the strip's wash came out `#EDE3D4`, a tan, with a tan headline and a tan
    /// badge sitting in it, and "Checks running" looked like a stain rather than a state. Simply
    /// lifting it does not fix that and cannot be afforded either, because the same value carries
    /// white text on the strip's filled button and every step up the ramp is spent there: white on
    /// `#9A6410` measures 5.0 to 1 and the AA floor for a 13 point label is 4.5, so there is about
    /// one step of headroom in the whole colour.
    ///
    /// `#9C6C00` spends it on the hue instead. Hue 42 at full saturation, which is where amber
    /// stops being brown, and it lands slightly brighter as well. Sampled off the rendered strip:
    /// the wash is `#EDE4D1`, white on the fill measures 4.61 to 1, still AA for a label, and the
    /// headline measures 3.65 to 1 on its own wash against 3.93 before, which is AA for the 15
    /// point bold that headline is set in.
    ///
    /// The dark member is unchanged and is the reference the light one was aimed at: `#E8A33D` is
    /// what this state is supposed to feel like, and light is the appearance that was failing to.
    ///
    /// `#9C6C00` became `#9A6A00` when the contrast table was written, which is one and a half
    /// percent of value and invisible: it measured 4.39 to 1 on the sunken surface, and the sunken
    /// surface is where a strip sits.
    static let warning = dynamic(PaletteInk.warning)
    /// An agent mid turn: the sidebar's dot and the transcript's "Working" dot. A busy tab and a
    /// busy column's top edge sweep in `accentFill` instead; see `BusySweep`.
    ///
    /// **A hue of its own, and it must never equal `positive`.** It was `accent`, which is what
    /// `positive` is too, and the report was that "a green busy indicator is easily being confused
    /// with another green icon status": in one screenshot a passing workspace's tick sat two rows
    /// above a running workspace's dot and the Chat tab's dot was the same value again, so three
    /// marks meaning three different things were one colour and only their shapes told them apart.
    /// Hue is what a glance reads first, and it was saying nothing.
    ///
    /// It was orange for a day, which was the first answer to that report and is not this one. The
    /// owner looked at it in the window and asked for the house blue instead, and the whole of what
    /// follows is why the house blue could not simply be taken.
    ///
    /// **`accentFill` itself is not usable here, and the numbers say so twice.** In dark it is not
    /// an ink at all: `#197593` on `surfaceRaised` measures 2.62 to 1, under even the 3.0 floor a
    /// mark holds without being read, which is the whole reason that pair is one value in both
    /// appearances and is documented as a FILL that carries white text. And in light it is 17.9
    /// from `positive` by CIEDE2000, closer than `positive` is to the tertiary ink, which is the
    /// same bug in a new hue: a teal-blue dot two rows under a teal-green tick.
    ///
    /// So it is moved round the wheel until it stops being teal, and no further: hue 195 to 207 in
    /// light and to 211 in dark, twelve degrees and sixteen. That buys 31.1 and 30.4 from
    /// `positive`, both past the 27.9 and 28.8 that `warning` and `negative` already sit apart at,
    /// which is the closest two meaning colours in this app are deliberately drawn. It is still
    /// recognisably the same blue: 12.9 from `accentFill` in light, where `accent`'s own light
    /// member is 17.9 from it.
    ///
    /// What a blue costs that the orange did not is that it has two near neighbours instead of
    /// none. `merged` is GitHub violet, at 21.3 and 25.0, and `textTertiary` is a blue-grey in dark
    /// (`#769AAA`, hue 198), at 17.8 and 15.1. Both clear the 14.2 and 14.9 that `merged` and
    /// `textTertiary` are already drawn at in this window, so neither is a new kind of closeness,
    /// but they are why the lightness is where it is: darker in light and lighter in dark than the
    /// separation alone would want, so the mark is never a grey one. `PaletteContrastTests` pins
    /// all of it.
    static let running = dynamic(PaletteInk.running)

    /// The same pair as an `NSColor`, for `ActivityRuleView`'s layers. See `accentNSColor`.
    static let runningNSColor = dynamicNSColor(
        light: PaletteInk.running.light, dark: PaletteInk.running.dark
    )

    /// The house fill as an `NSColor`, for `BusySweepView`'s layers. See `accentNSColor`.
    static let accentFillNSColor = dynamicNSColor(PaletteInk.accentFill)

    /// The faint capsule under a busy tab that is not selected, for the sweep to live in. The house
    /// fill at `BusySweep.tabWash`, which is stronger in dark for the reason that type gives.
    static let busyTabWash = dynamicTint(PaletteInk.accentFill, BusySweep.tabWash)

    /// What Reduce Motion lays over a busy tab's selected capsule, which has no band to say it.
    static let busyTabStill = dynamicTint(PaletteInk.accentFill, BusySweep.tabStill)

    /// The top of the column's still wash under Reduce Motion. See `ColumnBusySignal`.
    static let busyColumnStill = dynamicTint(PaletteInk.accentFill, BusySweep.columnStill)

    /// A pull request that has landed.
    ///
    /// The one meaning in the app that is neither good news nor bad and needed a colour of its
    /// own. It was bought to get a red button off the merge confirmation: the only two colours a
    /// system confirmation dialog can draw its confirm button in are red and grey, red is what
    /// this app spends on losing work, and that is the whole reason `ConfirmationSheet` exists.
    /// Owning the dialog is what that argument actually won, and the colour that went on the
    /// button is `positive` rather than this one. See below.
    ///
    /// Purple rather than a second green, because purple for a merge is not this app's idea:
    /// GitHub has drawn merged in it for a decade and Conductor draws it in `purple-500` on light
    /// and `purple-400` on dark. Those two were the reference and neither is the value here.
    /// Tailwind's purples are magenta-leaning and land badly beside a teal and blue ramp;
    /// GitHub's own pair is violet, a short step round the wheel from `accentFill` `#197593`, so
    /// it reads as a sibling of the accent rather than as a colour from another app.
    ///
    /// A pair, for the reason `accent` is a pair: `#8250DF` measures 5.0 to 1 on the light
    /// surface and the dark member 5.3 to 1 on the dark one, and neither of them works on the
    /// other's ground.
    ///
    /// The dark member was GitHub's own `#A371F7` until the contrast table was written. That is
    /// 4.10 to 1 on the raised surface, and the strip's headline sits on a band over exactly
    /// that, so it went up three percent of its lightness to `#AA7BF8`. Hue and saturation are
    /// untouched, so it is still GitHub's violet.
    ///
    /// This is for ink, strokes and a wash of itself: the strip's headline and badge on a landed
    /// pull request, the sidebar's merge mark, and the eight percent band behind all of it. A
    /// filled control that has to carry white text uses `mergedFill`, for the reason written
    /// there.
    ///
    /// It is NOT the merge confirmation's button label, which is what it was first spent on. The
    /// owner reported that from a screenshot: this colour says a pull request HAS merged, so on
    /// the button that has not merged anything yet it named the state rather than the action, and
    /// the dialog was wearing its own answer. That button now takes the fill of the merge control
    /// it is attached to, `PullRequestStatus.Tone.fill`, so it matches the band's button.
    ///
    /// So it is the colour of merged and of nothing else. `PullRequestStatus.Tone` has a `merged`
    /// case, `PullRequestTint` resolves it here, and `WorkspaceStatusGlyph` draws the merge mark
    /// in it, so one landed pull request is one colour in every pane that reports it. Nothing else
    /// moved: passing checks, an open pull request and a closed one keep the tones they had.
    static let merged = dynamic(PaletteInk.merged)

    /// A merge as a fill with light text on it: the Archive button on a landed pull request.
    ///
    /// One value in both appearances, exactly as `accentFill` is, and it is the LIGHT member of
    /// the pair above rather than a third colour. That is forced by the arithmetic: white on
    /// `#8250DF` measures 5.05 to 1, and white on the dark member only 3.2, which is under the AA floor
    /// for the 13 point label a `.regular` button draws. A pair that is right for ink is wrong for
    /// a fill, and this is the same trap `accent` and `accentFill` document.
    ///
    /// It also has to separate from the band it stands in, which is the pair above at eight
    /// percent over the surface. Measured: 4.5 to 1 against the light band `#F5F1FC` and 3.2 to 1
    /// against the dark one `#162136`, both clear of the 3 to 1 a control has to hold to be
    /// findable at all.
    static let mergedFill = dynamic(PaletteInk.mergedFill)

    /// A message from another workspace, as ink: the name above it under the pointer, and the
    /// dotted edge of one still queued.
    ///
    /// **Starfish orange, and it was periwinkle first.** A filled periwinkle bubble beside the
    /// owner's filled teal one read as a second blue, which is the confusion the colour exists to
    /// prevent, and a round of deep berry, aubergine, graphite and copper fills all read as the
    /// same dark plate in another hue. What separates it is lightness as much as hue: this is a
    /// light fill with dark ink, where the owner's turn is a dark fill with white. The warm side of
    /// the wheel was free apart from caution, and caution is a small glyph where this is a bubble.
    ///
    /// The fill itself is too light to be ink on white, at 2 to 1, so the ink is the same hue taken
    /// down until it clears the text floor. `PaletteContrastTests` holds both.
    static let workspaceMessage = dynamic(PaletteInk.workspaceMessage)

    /// An agent stopped on a question or a permission, in the sidebar's status column.
    ///
    /// **Magenta, and it was the red of a failing check.** The argument for sharing was that the
    /// shape keeps states apart and the colour says how bad the news is. At eleven points down a
    /// column the shapes did not hold: a red question mark, a red cross and a red octagon read as
    /// one red dot three times, and the one state that halts work until the owner acts was the
    /// hardest of the three to pick out. Magenta is the one hue the column had left: red, amber,
    /// teal, blue and purple are all taken by a meaning of their own.
    static let waiting = dynamic(PaletteInk.waiting)
    /// The ground of a message from another workspace, on either side of the transcript.
    static let workspaceMessageFill = dynamic(PaletteInk.workspaceMessageFill)
    /// The words on that ground. One value in both appearances, because the fill barely moves
    /// between them and white on it would be under the floor in both.
    static let workspaceMessageInk = dynamic(PaletteInk.workspaceMessageInk)

    // MARK: Diffs
    //
    // Stated as an alpha over whatever the line is drawn on, rather than as an opaque hex per
    // appearance. That is the difference between a wash and a slab: a wash follows the surface,
    // so moving the dark ground from charcoal to deep blue leaves these correct, where the eight
    // opaque values they replaced each had to be retuned by hand or they drifted off the ground
    // and read as coloured tape stuck over the code.
    //
    // Thirteen and fourteen percent, because a deletion has to look as strong as an addition and
    // red carries further than green at the same alpha. The emphasis pair is roughly double, for
    // the run of characters inside a changed line.

    /// Added lines, and only added lines. The window's one green is `positive`, which is the
    /// accent, and a wash is the one place it cannot be used. At thirteen percent over the deep
    /// blue ground the ground wins: the result measures `#13333A`, whose dominant channel is
    /// blue, and on the light ground it comes out at three percent saturation, a neutral grey
    /// sitting next to a clearly pink deletion. A wash with no chroma cannot carry a meaning.
    ///
    /// Teal against red does separate better than green against red under deuteranopia, which is
    /// a real argument and was weighed. It loses to two things: green for an added line is close
    /// to universal across git tooling, and this is the diff the owner looked at and approved.
    static let diffPositive = dynamic(PaletteInk.diffPositive)

    @MainActor static var diffAddBackground: Color { cached(ColourThemePreference.shared.codeScheme.diffAdd).opacity(0.13) }
    @MainActor static var diffAddEmphasis: Color { cached(ColourThemePreference.shared.codeScheme.diffAdd).opacity(0.28) }
    @MainActor static var diffDeleteBackground: Color { cached(ColourThemePreference.shared.codeScheme.diffDelete).opacity(0.14) }
    @MainActor static var diffDeleteEmphasis: Color { cached(ColourThemePreference.shared.codeScheme.diffDelete).opacity(0.30) }

    /// A line under review, and the band holding its comment. The one amber wash in the window,
    /// on `warning`'s hue, because the diff's own washes have already spent green and red: a
    /// comment is neither an addition nor a problem, and either of those colours would claim it
    /// is. Two steps of the same wash rather than two hues, so a commented line and its band read
    /// as one annotation instead of a line with a strip stuck under it. Both are translucent for
    /// the reason the diff washes are: the ground shows through, so neither needs a dark twin.
    static let reviewLine = warning.opacity(0.14)
    static let reviewBand = warning.opacity(0.07)

    @MainActor static var codeBackground: Color { cached(ColourThemePreference.shared.codeScheme.background) }
    @MainActor static var codeForeground: Color { codeColours[.plain]! }
    @MainActor static var codeGutter: Color { cached(ColourThemePreference.shared.codeScheme.gutter) }
    @MainActor static var codeCaret: Color { cached(ColourThemePreference.shared.codeScheme.caret) }
    @MainActor static var codeSelection: Color { cached(ColourThemePreference.shared.codeScheme.selection) }

    @MainActor static var codeColours: [TokenKind: Color] {
        let scheme = ColourThemePreference.shared.codeScheme
        if let colours = cachedCodeColours[scheme] { return colours }
        let colours = Dictionary(uniqueKeysWithValues: TokenKind.allCases.map { ($0, cached(scheme.colour(for: $0))) })
        cachedCodeColours[scheme] = colours
        return colours
    }
    @MainActor private static var cachedCodeColours: [CodeScheme: [TokenKind: Color]] = [:]

    @MainActor private static func themed(_ key: KeyPath<ThemeSurfaces, PaletteInk.Pair>) -> Color {
        Color(nsColor: themedNSColor(key))
    }

    @MainActor private static func themedNSColor(_ key: KeyPath<ThemeSurfaces, PaletteInk.Pair>) -> NSColor {
        cachedNSColor(ColourThemePreference.shared.choice.surfaces[keyPath: key])
    }

    @MainActor private static func cached(_ pair: PaletteInk.Pair) -> Color {
        Color(nsColor: cachedNSColor(pair))
    }

    @MainActor private static func cachedNSColor(_ pair: PaletteInk.Pair) -> NSColor {
        if let colour = surfaceColours[pair] { return colour }
        let colour = dynamicNSColor(pair)
        surfaceColours[pair] = colour
        return colour
    }

    // Stable colour identities keep attributed-string caches useful across view updates.
    @MainActor private static var surfaceColours: [PaletteInk.Pair: NSColor] = [:]

    static func dynamicNSColor(_ ink: PaletteInk.Pair) -> NSColor {
        dynamicNSColor(light: ink.light, dark: ink.dark)
    }

    /// A colour that differs between appearances, for the few cases where no semantic colour
    /// means the right thing. Both arguments are plain 0xRRGGBB.
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: dynamicNSColor(light: light, dark: dark))
    }

    /// The same, from the core's table. Every named colour in this file goes through here, so the
    /// numbers are somewhere `Tests/BloomCoreTests` can walk them: see `PaletteInk`.
    static func dynamic(_ ink: PaletteInk.Pair) -> Color {
        dynamic(light: ink.light, dark: ink.dark)
    }

    /// A pair at an opacity that also differs between appearances, for a tint over chrome. Both
    /// halves come from the core, so `PaletteContrastTests` measures the composite that is drawn.
    static func dynamicTint(_ ink: PaletteInk.Pair, _ strength: BusySweep.Strength) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(rgb: ink.member(dark: isDark)).withAlphaComponent(strength.member(dark: isDark))
        })
    }

    /// The same thing as an `NSColor`, for the handful of places that talk to AppKit directly.
    static func dynamicNSColor(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light)
        }
    }
}

extension NSColor {
    /// Plain 0xRRGGBB. There is deliberately no packed-alpha form: alpha belongs in
    /// `Color.opacity`, where it cannot be mistaken for part of the colour.
    convenience init(rgb: UInt32) {
        self.init(
            srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    /// Repo accent colours are stored as plain hex strings in SQLite.
    ///
    /// Read by `HexColor`, in the core and unit tested, rather than by a second rule here: this
    /// used to hand the string to `UInt32(_:radix:)`, which reads `abc` as the number `0x000ABC`
    /// and paints a project near black where every other tool reads `#AABBCC`.
    init(hexString: String) {
        guard let parsed = HexColor(hex: hexString) else {
            self.init(nsColor: NSColor(rgb: 0x4C8DF6))
            return
        }
        self.init(nsColor: NSColor(
            srgbRed: CGFloat(parsed.red) / 255,
            green: CGFloat(parsed.green) / 255,
            blue: CGFloat(parsed.blue) / 255,
            alpha: 1
        ))
    }

    /// The way back, for a colour the user picked in a colour well.
    ///
    /// Lives here rather than in whichever feature view happens to need it, because the two
    /// directions have to agree about the colour space and about upper case, and they can only be
    /// held to that if they can be read together. Two feature views had a copy each.
    var hexString: String? {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return [color.redComponent, color.greenComponent, color.blueComponent]
            .map { component in
                let byte = String(Int((component * 255).rounded()), radix: 16, uppercase: true)
                return byte.count == 1 ? "0" + byte : byte
            }
            .joined()
    }
}

/// Type scale, built on the system text styles so it follows the user's text size rather than
/// pinning everything to a point size we happened to like.
///
/// The rungs are `ScaledFont` rather than `Font` so that a subtree can be set larger without every
/// call site being rewritten; see that type for why macOS forces the question. Outside a
/// conversation the scale is one and each rung resolves to the same `Font` it always was.
///
/// Five rungs, and every name lands on one of them: 15 / 13 / 12 / 11 / 10, where 15 only ever
/// appears inside prose. There used to be three, because on macOS `.caption`, `.caption2` and
/// `.footnote` all resolve to 10 points: `caption` and `micro` were one size wearing two names,
/// `codeSmall` and `codeTiny` likewise, `title` was a hand-rolled `.headline`, and 11, the one
/// step the app actually wanted, was never used at all. `.subheadline` is that step, and it is
/// where everything that sat at 10 for want of anywhere else has moved to.
enum Typo {
    /// Large brand copy, expressed as a system text style so the welcome and about windows cannot
    /// drift into unrelated point sizes.
    static let display = ScaledFont(.largeTitle, weight: .light, design: .serif)
    /// A page heading inside the welcome sequence.
    static let displayHeading = ScaledFont(.title2, weight: .medium, design: .serif)
    static let displayTracking: CGFloat = -0.6
    /// 15. The only rung above reading size, for the two places something has to read as a heading
    /// rather than as a bold sentence: a heading inside agent prose, and the state of the pull
    /// request at the top of the inspector.
    ///
    /// The second one is here rather than local to the inspector because it is the same judgement,
    /// not a second one. A heading set at body size with a weight on it is a bold sentence, and
    /// the inspector's state line was a rung BELOW the file names it heads, which is worse again.
    /// Anything that has to sit above reading size belongs on this rung; a sixth rung invented for
    /// one strip is how a five rung scale stops being one.
    static let heading = ScaledFont(.title3, weight: .bold)
    /// 13 bold. `.headline` is the system's own heading style at reading size, so saying so lets
    /// macOS treat it as a heading rather than as body with a weight bolted on.
    static let title = ScaledFont(.headline)
    /// 13. Reading size: prose, and anything the user is meant to read rather than scan.
    static let body = ScaledFont(.body)
    static let bodyEmphasis = ScaledFont(.body, weight: .medium)
    /// 12. The workhorse: row labels, controls, anything scanned rather than read.
    static let label = ScaledFont(.callout)
    static let labelEmphasis = ScaledFont(.callout, weight: .medium)
    /// 11. Supporting text that still has to be legible: a hint under a field, a link out of a
    /// block, the name on a chip.
    static let caption = ScaledFont(.subheadline)
    static let captionEmphasis = ScaledFont(.subheadline, weight: .medium)
    /// 10, the floor, and the reason it is medium rather than regular. Only for something that is
    /// read off the thing beside it: a count, a duration, a unit.
    static let micro = ScaledFont(.footnote, weight: .medium)

    /// The letterspacing an uppercased `micro` label is set with: the question card's header
    /// chip. Capitals at ten points set nearly solid, and the scale carries no uppercase rung of
    /// its own, so the air has to be given by hand. Named so the next uppercased label cannot
    /// pick a second value.
    static let microTracking: CGFloat = 0.6

    /// The same rungs in monospace, for anything whose columns have to line up: code, a path, a
    /// diff stat. They step with their proportional twins so a filename set beside a label does
    /// not read as a size apart from it.
    static let code = ScaledFont(.callout, design: .monospaced)
    static let codeSmall = ScaledFont(.subheadline, design: .monospaced)
    static let codeTiny = ScaledFont(.footnote, design: .monospaced)
}

enum Metrics {
    static let sidebarWidth: CGFloat = 260
    static let inspectorWidth: CGFloat = 380
    /// Matches the row height AppKit uses for a source list.
    static let rowHeight: CGFloat = 28
    /// Corner radii. Radii only: a gap between two views comes from the spacing scale below, even
    /// where the number happens to match.
    static let corner: CGFloat = 6
    static let cornerSmall: CGFloat = 4

    static let gutter: CGFloat = 12

    /// Square drawing and click target for header controls, including the project's `+`.
    /// Twenty points leaves space around the hover fill in both section headers and project rows.
    static let headerButton = CGSize(width: 20, height: 20)
    /// One point, which on Retina is two physical pixels.
    ///
    /// It was one physical pixel, which is an iOS and web idea rather than a Mac one: AppKit's own
    /// split view divider, the rule under a table header and the line under a toolbar are all a
    /// full point. At half a point, drawn in a separator colour that is already only a 25 unit
    /// step, the rules in this window were not so much subtle as absent, and every pane floated.
    /// The name stays because a one point rule is still what everyone calls a hairline.
    static let hairline: CGFloat = 1
    /// A device-pixel-style outline for controls and cards. Structural pane dividers remain a full
    /// point through `hairline`.
    static let outline: CGFloat = 0.5

    // MARK: Spacing
    //
    // One scale for the whole window. These used to be literals at every call site, so the
    // sidebar and the inspector drifted a point or two apart on every row they both draw, and
    // where there was no literal a corner radius was borrowed instead, which tied a gap to a
    // rounding for no reason other than the two numbers happening to match.

    /// Between two things that read as one thing, such as a glyph and its count.
    /// Two lines that are one thing: a title and the line under it, set closer than a gap.
    ///
    /// One point rather than none, because none lets the two baselines collide at large text
    /// sizes. It is a hairline of air rather than a spacing choice, which is why it has a name of
    /// its own instead of being `spacingTight` used loosely.
    static let spacingHair: CGFloat = 1

    static let spacingTight: CGFloat = 2
    /// Between a label and the number beside it.
    static let spacingSmall: CGFloat = 4
    /// Between controls in a row.
    static let spacing: CGFloat = 6
    /// Between the groups a row falls into.
    static let spacingWide: CGFloat = 8
    /// What a row keeps from the edge of its pane.
    static let inset: CGFloat = 10
    /// What a full-width pane of content keeps from the window edge. Larger than `inset`, which
    /// is a row's margin inside a narrow column.
    static let pane: CGFloat = 24

    // MARK: Marks

    /// The project's mark: `RepoIcon`, in the sidebar header, on Home, in search results and in
    /// the toolbar title. It was a 9 point dot, which is the size of a bullet and could only ever
    /// carry a colour; at source list icon size it carries the project's initials as well.
    static let repoIcon: CGFloat = 16
    /// The same mark set inline in a line of caption text, where the full size outweighs the
    /// words beside it.
    static let repoIconSmall: CGFloat = 13
    /// The box a sidebar row's state glyph sits in, so the glyphs line up down the column
    /// whichever state each row is in. It is the point size of the name beside them, not the cap
    /// height of it, which measures 9.16 at that rung.
    ///
    /// A box, and not a size. What a mark draws INSIDE it is `glyphInk`, and the gap between the
    /// two is the whole of the report the three constants under this one were written for.
    static let glyph: CGFloat = 13

    /// What a round mark in that box actually puts on the page.
    ///
    /// Measured rather than chosen, because the number a mark is given says nothing about the
    /// number it draws. An SF Symbol sits inside its em box with its own bearing, so a filled one
    /// comes out under the box it is framed in; a `Circle()` fills the frame it is handed exactly.
    /// Hand the two the same 13 and they are not the same size, which is how a column meant to
    /// read as one family ends up reading as two.
    ///
    /// The report was "that green dot feels too big", with a filled tick, a busy dot and a dotted
    /// ring in three rows of one project. Measured off a headless render of the real symbols at
    /// twenty times, in the configuration this column asks for (`Typo.caption`, semibold,
    /// `.imageScale(.medium)`): every round mark draws 11.25 across, `circle.fill`,
    /// `checkmark.circle.fill`, `xmark.circle.fill`, `slash.circle`, `clock` and `circle.dotted`
    /// alike, which is what makes this one number instead of thirteen.
    static let glyphInk: CGFloat = 11.25

    /// The bare disc in that same column: the unread mark, which is `circle.fill` a type rung
    /// down, `Typo.micro` against `Typo.caption`.
    ///
    /// Ten elevenths of the ink above, because a symbol's ink tracks its point size one for one:
    /// measured, 11.25 at the eleven point rung and 10.25 at the ten. Written as the ratio of the
    /// two rungs rather than as a measurement of its own, so a column that changes rung moves
    /// both marks together.
    static let glyphDisc: CGFloat = glyphInk * 10 / 11

    /// A status dot, sized to sit on a text baseline rather than to be noticed on its own: the
    /// busy mark in the sidebar, on a tab and in the transcript, and the bullets the inspector and
    /// the settings set beside a line.
    ///
    /// Derived, and that is what the report bought. It was a free six, chosen against a
    /// measurement of the unread disc that had been taken at the wrong image scale, so the one
    /// mark in the column drawn as a shape rather than as a symbol came out at little over half
    /// of what it stood beside.
    ///
    /// The dot swells by `BusyDot.peakScale` while it works, and the one thing it must never do
    /// is reach the unread disc: that is the same shape in another hue, and two circles of one
    /// size would be told apart only by which of them happened to be moving. So the peak is set
    /// at nine tenths of the disc and the resting figure falls out of it: 6.8 at rest and 9.2 at
    /// the top of the pulse, against the disc's 10.2 and the box's 13.
    static let dot: CGFloat = glyphDisc * 0.9 / CGFloat(BusyDot.peakScale)
    /// What a `Chip` keeps inside its fill. Named because the transcript footer draws a two colour
    /// chip by hand next to a real one, and the two have to be the same shape.
    static let chipInsetH: CGFloat = 5
    static let chipInsetV: CGFloat = 2
    /// A strip of small controls along the edge of a pane: the sidebar's status bar, the
    /// inspector's pull request strip and its tab row.
    static let barHeight: CGFloat = 32
    /// A control drawn with a fill of its own inside one of those strips: Home's search field, the
    /// browser bar's address pill and the capsule its arrows sit in. Five points of ground above
    /// and below, which is the clearance a bare glyph in the same strip already has.
    static let controlHeight: CGFloat = 22
}

/// How far off the window a floating thing is lifted.
///
/// Three call sites had invented three recipes for one question: `MenuPanel` at 0.24 over twelve
/// points, `JumpToNewestPill` at 0.18 over four and 0.28 over twelve under the pointer, and the
/// pane drag ghost at 0.18 over eight. Nothing distinguished them; they were written on three
/// days. Two levels are enough for what the window actually has, and they are named for what the
/// thing is doing rather than for how dark the shadow is.
///
/// Black rather than the label colour, in both. A shadow tinted with `labelColor` becomes a white
/// glow in dark appearance, which is the opposite of what a shadow is for, and every one of the
/// three call sites had already had to write that down for itself.
enum Elevation {
    /// A control sitting on the page: the jump pill at rest.
    case resting
    /// A panel open over the window, or something carried under the pointer.
    case lifted

    var opacity: Double {
        switch self {
        case .resting: 0.18
        case .lifted: 0.24
        }
    }

    var radius: CGFloat {
        switch self {
        case .resting: Metrics.spacingSmall
        case .lifted: Metrics.gutter
        }
    }

    var offset: CGFloat {
        switch self {
        case .resting: Metrics.spacingTight
        case .lifted: Metrics.spacingSmall
        }
    }
}

extension View {
    func elevation(_ level: Elevation) -> some View {
        shadow(color: .black.opacity(level.opacity), radius: level.radius, y: level.offset)
    }
}

/// How a pane arrives and leaves.
///
/// One curve for every pane SwiftUI draws, because two panes that move at different speeds read as
/// two apps. Short and without overshoot: a pane is furniture, and furniture that springs is a
/// toy. Call sites drop it for Reduce Motion rather than substituting a slower one, because the
/// setting is about movement, not about speed.
///
/// The inspector column is the one pane not on this curve, and it is not on it because it is not
/// SwiftUI's: it is an `NSSplitViewItem` collapsing under AppKit's own animator. `inspector` below
/// is the number that movement actually runs at, and what it exists for is that something SwiftUI
/// draws has to travel with it.
enum Motion {
    static let pane: Animation = .easeOut(duration: 0.18)

    /// The inspector column arriving and leaving, and the pull request band arriving with it.
    ///
    /// It was three parts of one movement, drawn by three different things, and it is two now: the
    /// window's search field was the third and it is a panel rather than a toolbar item. The
    /// column is an `NSSplitViewItem` under AppKit's animator. The band along the top of it is a
    /// title bar accessory, because it sits in the title bar rather than inside the pane. The
    /// field was an `NSSearchToolbarItem`, packed by `NSToolbar` into whatever width that
    /// accessory left it.
    /// That is why they used to arrive at different times: the band was drawn or it was not, with
    /// nothing in between, so it appeared whole on the frame the toolbar button was pressed while
    /// the column spent a quarter of a second sliding in underneath it (the owner's words were "bit
    /// jarring now"), and the field then popped 379 points sideways on the frame the accessory
    /// changed size.
    ///
    /// So the number lives here rather than inside any of them, and all three read it.
    /// `DetailSplitViewController` sets it on the `NSAnimationContext` the collapse runs in, and
    /// `TitleBarStripController` walks the accessory's frame across it a frame at a time, which
    /// carries the band and the field together. See `InspectorSlide` for the curve, which has to be
    /// the `easeInEaseOut` the animation context is given for the same reason this length is shared.
    ///
    /// A quarter of a second is what an `NSAnimationContext` defaults to, which is what the column
    /// has always collapsed in, so writing it down changed nothing about how the pane feels. It is
    /// deliberately not `pane`: this movement belongs to the split view and the other two are
    /// joining it, and a speed chosen here that the split view then declined to use would put them
    /// back out of step, which is the whole bug.
    ///
    /// `hoverSeconds` below is the same idea for the hover speed, and exists for the same reason:
    /// an `NSAnimationContext` takes a `TimeInterval` and cannot be handed an `Animation`, so
    /// anything AppKit plays needs the length written down separately or it writes its own.
    static let inspectorSeconds: TimeInterval = 0.25

    /// A hover state fading in, and a disclosure settling. See the sidebar rows.
    ///
    /// Shorter than `pane`, and the only speed in this file that is: a hover has to be under way
    /// before the cursor has finished arriving, or the row reads as lagging rather than as
    /// responding. Named because five call sites had grown their own literals (0.12 twice, 0.15,
    /// 0.2 once) and a file that argues one window has one speed cannot also hold four of them.
    ///
    /// A sixth had grown one since: a tab's favicon crossfading in `TabItemIcon`, spelled out as
    /// `.easeInOut(duration: 0.12)`, which is this constant with the name taken off. Naming a
    /// speed only stops the drift if the next call site reads the name.
    static let hoverSeconds: TimeInterval = 0.12
    static let hover: Animation = .easeInOut(duration: hoverSeconds)

    /// A pane's own length, borrowed by anything that settles at the same speed.
    ///
    /// It used to be the row settle, and `RowArrival` no longer reads it: what a row arriving is
    /// owed is opacity paired with a small rise, which is two numbers rather than a curve, and two
    /// numbers describing what the transcript is allowed to animate belong in `TranscriptMotion`
    /// where there is something to test them. What is left here are the three call sites that
    /// wanted the length alone.
    ///
    /// The same curve and the same length as `pane`, deliberately and not by accident: a window
    /// with one speed is the whole argument above, and a row arriving is if anything a smaller
    /// event than a pane travelling, so it has no case for being the slower of the two. It is
    /// named separately because it answers a different question and a later answer to one of them
    /// should not silently become the answer to both.
    ///
    /// Opacity only, with no movement under it. A row that slid or grew into place would be
    /// announcing itself, and what is wanted is the opposite: something that reads as the row
    /// having settled rather than as anything having been played. `easeOut` is what makes the
    /// short length carry, because it puts most of the opacity in the first third and spends the
    /// rest arriving.
    static let arrival: Animation = .easeOut(duration: 0.18)

    /// A transcript being drawn again after it has been held back, when the conversation a pane was
    /// pointed at has landed in it.
    ///
    /// A duration rather than an `Animation` because what plays it is a `CATransition` on a layer.
    /// The same length as `pane`, deliberately: both are a pane's own movement finishing rather
    /// than an event of their own. Not `inspectorSeconds`, because a quarter of a second spent
    /// crossfading text that is already laid out reads as a wipe. See `TranscriptHoldView`.
    static let revealSeconds: TimeInterval = 0.18

    /// How long the pointer has to rest before a card opens under it.
    ///
    /// Not an animation, which is why it stands slightly apart from the rest of this file, and
    /// here anyway because it is the same kind of decision: how the window responds to a pointer.
    /// Shared by the remaining hover surfaces so they answer the same interaction consistently.
    ///
    /// The question is whether the pointer is resting on something or crossing it. Anything above
    /// a couple of hundred milliseconds tells the two apart without making the response feel lost.
    static let hoverCardDelay: Duration = .milliseconds(350)
}

// MARK: - Materials

/// Content strips stay opaque. The window title bar and navigation sidebar use their existing
/// native materials, not per-view effect layers added to the scrolling surfaces here.
extension View {
    /// The tab strip's background and lower divider.
    ///
    /// The busy signal used to light this divider. It sweeps through each busy tab's capsule now,
    /// because one line across every tab could not say which was working. See
    /// `BusySignalPlacement`.
    func tabStripMaterial() -> some View {
        background {
            ZStack(alignment: .bottom) {
                Palette.sidebar
                Hairline()
            }
        }
    }
}

// MARK: - Reusable chrome

/// A separator drawn at `Metrics.hairline`: one point, which is two physical pixels on Retina and
/// what AppKit's own split view divider has always been. See that constant for why it is not half
/// a point.
struct Hairline: View {
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(Palette.border)
            .frame(
                width: axis == .vertical ? Metrics.hairline : nil,
                height: axis == .horizontal ? Metrics.hairline : nil
            )
    }
}

/// Something the user has to read before pressing, or after it went wrong.
///
/// Here rather than beside the sheet that first drew it: `ProjectSetupSheet` and
/// `StartProjectView` say the same things about the same folders, so a warning worded and tinted
/// two ways would be the same fault the two dialogs were split to avoid.
struct Callout: View {
    enum Tone {
        case warning
        case negative

        var color: Color {
            switch self {
            case .warning: Palette.warning
            case .negative: Palette.negative
            }
        }
    }

    let text: String
    let symbol: String
    let tone: Tone

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.spacingWide) {
            Image(systemName: symbol)
                .font(Typo.caption)
                .foregroundStyle(tone.color)
                .accessibilityHidden(true)
            Text(text)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Metrics.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.color.opacity(0.10), in: RoundedRectangle(cornerRadius: Metrics.corner))
    }
}

/// The small rounded label used for tool names, file chips, counts and states.
/// How a whole number is set when it is read rather than calculated with.
///
/// **One rule, because there were two and one of them was wrong.** `DiffStatLabel` worked this out
/// first and wrote it down: a bare count goes through `formatted` rather than `String(value)`, so
/// the digits are the reader's own on a machine that does not use Western ones, and it drops the
/// grouping separator, because a separator on a number nobody is going to add up is noise.
/// `CountLabel` arrived later and used a plain `.number`, which is the same decision taken the
/// other way by not taking it, and the search panel's chips came out reading "Everything 3.752"
/// on a machine whose separator is a full stop. Four digits that read as a decimal.
///
/// So the style lives here and both of them read it, rather than each holding an opinion about
/// figures. It is not a rule about badges: `DiffStatLabel`'s abbreviated form keeps a separator,
/// `2,8k`, and is right to, because that one is a DECIMAL separator doing real work rather than a
/// thousands separator being decorative.
enum Figures {
    /// A whole number, in the reader's own digits, with no thousands separator.
    static let count = IntegerFormatStyle<Int>.number.grouping(.never)
}

struct Chip: View {
    var text: String
    var systemImage: String?
    var tint: Color = Palette.textSecondary
    var background: Color = Palette.hover
    var monospaced: Bool = false

    @Environment(\.isOnEmphasizedSelection) private var isOnSelection

    var body: some View {
        // A chip carries content, not metadata: the file a tool read, the model a session started
        // on. At 10 it was the smallest thing in the window while saying the most, and it was the
        // one place drawing a raw `.caption2` rather than a rung of the scale.
        HStack(spacing: Metrics.spacingSmall) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(Typo.micro)
                    .imageScale(.small)
            }
            Text(text)
                .font(monospaced ? Typo.codeSmall : Typo.caption)
                .lineLimit(1)
        }
        .foregroundStyle(isOnSelection ? Palette.selectedEmphasizedText : tint)
        .padding(.horizontal, Metrics.chipInsetH)
        .padding(.vertical, Metrics.chipInsetV)
        .background(
            isOnSelection ? Palette.selectedEmphasizedText.opacity(0.2) : background,
            in: RoundedRectangle(cornerRadius: Metrics.cornerSmall)
        )
    }
}

/// A number set beside a control's label, for reading rather than for adding up.
///
/// # It was a filled round, and macOS does not draw one here
///
/// The owner asked for the count "in a round" and got one: a filled capsule inside the chip's own
/// capsule. He then looked at it twice and said the chips do not feel native, that the number
/// touches the border of the thing holding it, and to make it breathe. All three are the same
/// fault. Two nested capsules is a web pill, not a Mac control, and the inner one had nowhere to
/// sit because the outer one is only as tall as its text.
///
/// **A filled round on macOS means unread, not "how many".** Mail draws one in the sidebar for
/// messages you have not read, and a notification badge is the same idiom: it is a thing wanting
/// your attention. A count on a filter is a different sentence, "this is how much pressing me
/// would show", and macOS sets that as a plain trailing number in a quieter ink, which is what a
/// `List` row's own `badge` is and what a segmented control does when it puts a number in its
/// title. So this is that: no fill, no shape, one step quieter than the label beside it.
///
/// # Its width is still reserved, because that complaint was separate and still stands
///
/// The counts change on nearly every keystroke, and a number sized to its own content takes the
/// chip, the row of chips and the eye with it. Three digits of monospaced figures are laid out
/// behind the number and hidden, so one, ten and a hundred are the same width and only a thousand
/// grows. A nought is drawn rather than left out, for the reason `HomeScopeCounts.badge` argues
/// the other way for Home's resting strip and which does not hold here: this only appears while a
/// search is running, where "Transcripts 0" is a real answer and the reason not to press that
/// chip, and a number that disappeared at nought would be a fourth thing moving while somebody
/// types.
struct CountLabel: View {
    var count: Int
    /// Whether the control under it is drawn in the accent, which the ink answers to. Passed
    /// rather than read from `isOnEmphasizedSelection`, because a chip paints its own selection
    /// rather than sitting inside a selected row.
    var isOnSelection = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the number is always at least as wide as. Three digits, in figures that are all one
    /// width, so nothing under a thousand moves it. A thousand and over grows it by one digit and
    /// no more, because it is set without a thousands separator: see `Figures.count`.
    private static let reserved = "000"

    var body: some View {
        // Leading, so the digits sit against the label they belong to and the reserved slack falls
        // at the end, inside the capsule where the padding already is. Trailing put a lone "3" two
        // characters away from "Workspaces", reading as a number somebody had left there.
        ZStack(alignment: .leading) {
            Text(verbatim: Self.reserved)
                .monospacedDigit()
                .hidden()
            Text(count, format: Figures.count)
                .monospacedDigit()
                .lineLimit(1)
                .contentTransition(.numericText(value: Double(count)))
        }
        .animation(reduceMotion ? nil : Motion.hover, value: count)
        .font(Typo.caption)
        // One step quieter than the label it follows, in both states, because it is the label's
        // subordinate rather than a second thing to read.
        .foregroundStyle(
            isOnSelection ? Palette.selectedEmphasizedText.opacity(0.76) : Palette.textTertiary
        )
        .accessibilityHidden(true)
    }
}

/// `+118 -4` as seen next to a workspace in the sidebar.
struct DiffStatLabel: View {
    var additions: Int
    var deletions: Int
    var compact: Bool = false
    /// Drawn in one quiet ink rather than in green and red.
    ///
    /// For the sidebar, where the figures sit on every row of a list whose job is to say which
    /// agent wants something: two colours down a column of a dozen made the least urgent thing in
    /// the pane the most visible. Everywhere the diff is what you are actually reading, which is
    /// the hover card, Home and the inspector, it keeps its colours.
    var quiet: Bool = false

    @Environment(\.isOnEmphasizedSelection) private var isOnSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Metrics.spacingSmall) {
            if additions > 0 {
                Text("+\(Self.abbreviate(additions))")
                    .contentTransition(.numericText(value: Double(additions)))
                    .foregroundStyle(additionsInk)
            }
            if deletions > 0 {
                Text("-\(Self.abbreviate(deletions))")
                    .contentTransition(.numericText(value: Double(deletions)))
                    .foregroundStyle(deletionsInk)
            }
        }
        // The digits roll rather than jump when the six second refresh moves them, which is how
        // a changing figure is drawn everywhere else on this Mac. Keyed on the two values, so the
        // refreshes that change nothing, which are most of them, animate nothing.
        .animation(reduceMotion ? nil : Motion.hover, value: additions)
        .animation(reduceMotion ? nil : Motion.hover, value: deletions)
        // One rung, two designs: `compact` is the monospaced form used inside a chip, where the
        // digits have to line up with a filename set in the same face, not a smaller form. It was
        // written as a size step and never was one, because both styles resolved to 10.
        .font(compact ? Typo.codeSmall : Typo.caption)
        .monospacedDigit()
    }

    /// One ink for the additions: inverted on a loud selection, quiet where the caller asked for
    /// quiet, green otherwise. Named rather than written inline because the deletions need the same
    /// three-way answer and two copies of it drift.
    private var additionsInk: Color {
        if isOnSelection { return Palette.selectedEmphasizedText }
        return quiet ? Palette.textTertiary : Palette.positive
    }

    private var deletionsInk: Color {
        if isOnSelection { return Palette.selectedEmphasizedText.opacity(0.75) }
        return quiet ? Palette.textTertiary : Palette.negative
    }

    /// The three styles the counts are set in, composed once rather than per call.
    ///
    /// This label draws two numbers for every changed file in the inspector, and a running agent
    /// rewrites that list every six seconds, so `abbreviate` runs a few hundred times a minute
    /// while nothing the reader can see has moved.
    ///
    /// The plain case is `Figures.count`, which is where the argument for it now lives: this
    /// label made that decision first and `CountLabel` needed the same one, so it is one style
    /// read twice rather than two that can drift.
    private static let thousandsStyle = FloatingPointFormatStyle<Double>.number
        .precision(.fractionLength(1))
    private static let wholeThousandsStyle = FloatingPointFormatStyle<Double>.number
        .precision(.fractionLength(0))
        .grouping(.never)

    /// 2.8k rather than 2793, because the sidebar has no room for the exact number.
    ///
    /// `formatted` rather than `String(format:)`, which is not locale aware: the composer's token
    /// gauge a few inches away already used `formatted`, so on a machine set to a comma decimal
    /// separator one number in this window read `174,0k` and the other `2.8k`.
    static func abbreviate(_ value: Int) -> String {
        if value < 1_000 { return value.formatted(Figures.count) }
        let thousands = Double(value) / 1_000
        return thousands < 10
            ? "\(thousands.formatted(thousandsStyle))k"
            : "\(thousands.formatted(wholeThousandsStyle))k"
    }
}

/// Whether the content is sitting on an emphasized (accent coloured) selection.
///
/// A selected row inverts its text, but a label that hard-codes a colour, such as a green plus
/// count, keeps its own and ends up unreadable on the accent fill. Descendants read this to pick
/// a variant that survives the inversion, which is what AppKit does for secondary text in a
/// selected table row.
private struct OnEmphasizedSelectionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isOnEmphasizedSelection: Bool {
        get { self[OnEmphasizedSelectionKey.self] }
        set { self[OnEmphasizedSelectionKey.self] = newValue }
    }
}

/// Rows in the sidebar and the file list share this hover and selection treatment.
///
/// Selection follows the AppKit convention rather than a single fixed colour: the accent colour
/// only when the window is active, a quiet grey otherwise. A row that stays vivid blue in a
/// background window is one of the clearest tells that an app is not really native.
struct RowBackground: ViewModifier {
    var isSelected: Bool
    var isHovered: Bool
    /// Whether the list this row belongs to has keyboard focus.
    ///
    /// Default false, because most of the lists that draw a selection in this window never take
    /// focus. The inspector's changed files are picked with the pointer while the composer holds
    /// the keyboard, and AppKit's rule for that is the quiet grey, not the accent: the emphasized
    /// fill means "the arrow keys move this", and painting it on a list the arrow keys do not move
    /// is a promise the window does not keep. It was keyed on the window being main instead, which
    /// is why every one of those rows sat in a saturated accent fill all the time.
    ///
    /// The menus over the composer pass true, since they really are driven by the arrow keys.
    var isFocused: Bool = false

    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: Metrics.corner)
                    .fill(fill)
            }
            .foregroundStyle(isEmphasized ? Palette.selectedEmphasizedText : Palette.textPrimary)
            .environment(\.isOnEmphasizedSelection, isEmphasized)
    }

    private var isEmphasized: Bool {
        isSelected && isFocused && activeState != .inactive
    }

    private var fill: Color {
        if isSelected {
            return isEmphasized ? Palette.selectedEmphasized : Palette.selected
        }
        return isHovered ? Palette.hover : .clear
    }
}

extension View {
    func rowBackground(
        isSelected: Bool, isHovered: Bool, isFocused: Bool = false
    ) -> some View {
        modifier(
            RowBackground(isSelected: isSelected, isHovered: isHovered, isFocused: isFocused)
        )
    }

    /// Tracks hover without each call site needing its own @State.
    func onHoverChange(_ handler: @escaping (Bool) -> Void) -> some View {
        onHover(perform: handler)
    }
}

// MARK: - Link buttons

extension View {
    /// A `Button` that reads as a link, in Bloom's teal rather than the system accent.
    ///
    /// `.buttonStyle(.link)` alone draws system blue: measured `#2B66D3` on this machine, and
    /// whatever the user picked in Appearance on anyone else's. Several of these sit in the
    /// transcript inches from prose links that `Palette.linkNSColor` already paints teal, so the
    /// same word rendered two colours depending on whether it was markdown or a control.
    ///
    /// `foregroundStyle`, not `tint`. This was `.tint(Palette.link)` and every link button still
    /// drew system blue: the link style ignores a tint entirely. Rendered offscreen side by side,
    /// a red tint and a `#197593` tint both came out the same blue as no tint at all, and only a
    /// foreground style changed the ink. "Show output" shipped in 1.16.0 with the tint and was
    /// reported blue in the window.
    ///
    /// A modifier rather than a note in a review, because there are a dozen call sites and the
    /// next one is the one that would be missed.
    func linkButton(_ ink: Color = Palette.link) -> some View {
        buttonStyle(.link).foregroundStyle(ink)
    }
}

// MARK: - Focus rings

extension ControlActiveState {
    /// Whether a focus ring drawn under this state should be visible at all.
    ///
    /// AppKit draws a focus ring only in the key window, and every hand-drawn ring in Bloom was
    /// drawing one in every window at once: with five workspaces open, four of them showed a lit
    /// composer while the fifth was the one actually taking the keys.
    ///
    /// Named here rather than written out at each ring, because there are five of them and the
    /// sixth is the one that would be missed.
    var showsFocusRing: Bool { self != .inactive }
}
