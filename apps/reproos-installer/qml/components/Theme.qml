pragma Singleton

import QtQuick

QtObject {
    // Self-hosted ReproOS brand typography (aligned with reproos-web-site)
    readonly property FontLoader displayFontLoader: FontLoader {
        source: "qrc:/assets/fonts/FunnelDisplay-latin.ttf"
    }
    readonly property FontLoader bodyFontLoader: FontLoader {
        source: "qrc:/assets/fonts/Geist-latin.ttf"
    }
    readonly property FontLoader monoFontLoader: FontLoader {
        source: "qrc:/assets/fonts/FragmentMono-Regular.ttf"
    }

    readonly property string fontDisplay: displayFontLoader.name.length > 0
        ? displayFontLoader.name : "Funnel Display"
    readonly property string fontBody: bodyFontLoader.name.length > 0
        ? bodyFontLoader.name : "Geist"
    readonly property string fontMono: monoFontLoader.name.length > 0
        ? monoFontLoader.name : "Fragment Mono"

    // Metacraft warm dark neutrals (shared.md & reproos-web-site tokens.nim)
    // Never pure #000000 or pure #ffffff.
    readonly property color canvas: "#1D1C1A"          // --ui-dark-page
    readonly property color sidebar: "#26241F"         // --ui-dark-tint
    readonly property color surface: "#2A2824"         // --ui-dark-card
    readonly property color surfaceRaised: "#3A3733"   // --ui-dark-raised
    readonly property color input: "#171614"           // recessed warm charcoal
    readonly property color border: "#414141"          // --ui-dark-line
    readonly property color borderStrong: "#5A564E"    // warm stone hairline

    // Ink roles on dark
    readonly property color text: "#F7F6F5"            // --ui-dark-ink
    readonly property color textSoft: "#EAE8E3"        // --ui-dark-ink-soft
    readonly property color muted: "#A9A7A4"           // --ui-dark-ink-muted (#F7F6F5A3 on #1D1C1A)
    readonly property color subtle: "#8B8780"          // warm muted label

    // Brand accent & warm-grey marks (brands/reproos.md)
    readonly property color accent: "#C8C2B5"          // --ui-accent / --ui-warm-grey
    readonly property color accentHover: "#D8D3C8"
    readonly property color accentPress: "#ADA79B"     // color-mix(#C8C2B5 84%, #1D1C1A)
    readonly property color accentSoft: "#33302B"      // warm raised selection surface
    readonly property color accentText: "#1D1C1A"      // --ui-on-accent / --ui-ink

    // Button fills on dark (shared.md section 7)
    readonly property color primaryFill: "#F7F6F5"     // --ui-dark-ink
    readonly property color primaryHover: "#C8C2B5"    // --ui-accent
    readonly property color primaryPress: "#ADA79B"    // --ui-accent-press
    readonly property color primaryText: "#1D1C1A"     // --ui-ink
    readonly property color secondaryFill: "#2C2A27"   // --ui-dark-fill (#F7F6F514 on #1D1C1A)
    readonly property color secondaryPress: "#3F3C38"  // --ui-dark-fill-press

    // Semantic warning & destructive states
    readonly property color warning: "#f1b85b"
    readonly property color warningSoft: "#352A18"
    readonly property color danger: "#ff7474"
    readonly property color dangerFill: "#C93838"
    readonly property color dangerHover: "#DC4747"
    readonly property color dangerPress: "#A92D2D"
    readonly property color dangerText: "#F7F6F5"
    readonly property color dangerSoft: "#362020"

    // Shared shapes (shared.md section 6)
    readonly property int radiusButton: 6
    readonly property int radiusInput: 6
    readonly property int radiusCard: 16
    readonly property int radiusHeroCard: 20
}
