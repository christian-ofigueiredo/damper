import AppKit
import CoreText
import SwiftUI

// The look Damper shares with Christian's other Mac apps: neutral grounds and tiles, ink at four strengths,
// one red for what needs attention, slightly rounded keys with capital labels.

enum Theme {
    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    /// Follows the appearance of the view it is drawn in.
    static func token(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    /// Ink at one strength, the same in both themes.
    static func ink(_ alpha: CGFloat) -> Color { token(rgb(0x040404, alpha), rgb(0xF1F1F1, alpha)) }

    static let ground = token(rgb(0xDEDEDE), rgb(0x040404))
    static let tile = token(rgb(0xF1F1F1), rgb(0x131314))
    static let menu = token(rgb(0xF1F1F1), rgb(0x232324))
    static let ink = ink(1)
    static let primary = ink(0.85), secondary = ink(0.5), tertiary = ink(0.26), disabled = ink(0.38)
    static let fill = ink(0.05), chosen = ink(0.09), quietKey = ink(0.14), line = ink(0.12)
    static let well = token(rgb(0x040404, 0.06), rgb(0x040404))
    static let inverse = token(rgb(0xF1F1F1), rgb(0x040404))
    static let accent = token(rgb(0xA00A00), rgb(0xD41101))
    static let onAccent = Color(nsColor: rgb(0xF1F1F1))
    /// The red for words and marks: lighter than the keys' in the dark, where the accent is too deep to read.
    static let attention = token(rgb(0xA00A00), rgb(0xDD3D3D))
    static let scroller = token(rgb(0x040404, 0.22), rgb(0xF1F1F1, 0.24))

    /// Memory pressure is a state with a colour of its own; Normal has none.
    static let warning = token(rgb(0xB05A00), rgb(0xF08A24))

    static let tileRadius: CGFloat = 16, tileInset: CGFloat = 20, tileGap: CGFloat = 10, rowRadius: CGFloat = 10

    // MARK: type

    /// Titles use Brakwell Smooth when the Mac (or the app bundle) has it. It is a licensed font and is not
    /// part of this repository; without it, titles are the system font in bold.
    @MainActor private static let titleDescriptor: CTFontDescriptor? = {
        if let url = Bundle.main.url(forResource: "BrakwellSmooth[wght]", withExtension: "ttf"),
           let found = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first {
            return found
        }
        let wanted = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: "Brakwell Smooth"] as CFDictionary)
        return (CTFontDescriptorCreateMatchingFontDescriptors(wanted, nil) as? [CTFontDescriptor])?.first
    }()

    @MainActor static func title(_ size: CGFloat) -> Font {
        guard let titleDescriptor else { return .system(size: size * 0.86, weight: .bold) }
        let weightAxis = NSNumber(value: 2_003_265_652) // 'wght'
        let bold = CTFontDescriptorCreateCopyWithAttributes(
            titleDescriptor, [kCTFontVariationAttribute: [weightAxis: 700]] as CFDictionary)
        return Font(CTFontCreateWithFontDescriptor(bold, size, nil))
    }
}

/// Distances between the letters themselves, as box spacings: a 13 pt line keeps 2.6 under its baseline and 1.3 over
/// its capitals, a 12 pt line 2.4 and 1.2.
enum Space {
    static let titleToCaption: CGFloat = 4.2 // 8
    static let labelToBar: CGFloat = 7.4 // 10
    static let barToCaption: CGFloat = 6.8 // 8
    static let captionToNext: CGFloat = 20.3 // 24
    static let ruleToHeading: CGFloat = 22.8 // 24
}

enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let quick = Animation.easeOut(duration: 0.12)
    static var move: Animation { reduced ? quick : .spring(duration: 0.35, bounce: 0) }
}

/// A line of text on a box as tall as its size, baseline 80 % down, so distances count from the letters
/// and not from the font's own extra room.
struct LetterBox: Layout {
    let size: CGFloat
    static let baseline: CGFloat = 0.8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let d = text.dimensions(in: ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: d.width, height: d[.lastTextBaseline] - d[.firstTextBaseline] + size)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        let d = text.dimensions(in: ProposedViewSize(width: proposal.width, height: nil))
        text.place(at: CGPoint(x: bounds.minX, y: bounds.minY + size * Self.baseline - d[.firstTextBaseline]),
                   proposal: ProposedViewSize(width: d.width, height: d.height))
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        switch guide {
        case .firstTextBaseline: bounds.minY + size * Self.baseline
        case .lastTextBaseline: bounds.maxY - size * (1 - Self.baseline)
        default: nil
        }
    }
}

extension View {
    func text(_ size: CGFloat, _ weight: Font.Weight = .regular, _ color: Color = Theme.primary) -> some View {
        LetterBox(size: size) { font(.system(size: size, weight: weight)).monospacedDigit().foregroundStyle(color) }
    }

    func titleText(_ size: CGFloat, _ color: Color = Theme.ink) -> some View {
        LetterBox(size: size) { font(Theme.title(size)).foregroundStyle(color) }
    }

    /// Small capitals above a group.
    func overline(_ color: Color = Theme.secondary) -> some View {
        LetterBox(size: 12) {
            font(.system(size: 12, weight: .bold)).tracking(0.72).textCase(.uppercase).foregroundStyle(color)
        }
    }

    /// Moves a label from its box's middle to its capitals' middle.
    func capsCentred(_ size: CGFloat) -> some View { offset(y: size * 0.05) }

    func box(_ radius: CGFloat = Theme.rowRadius, _ fill: Color = Theme.fill) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
    }

    /// Keyboard focus: ink, 2 thick, 2 outside the shape.
    func focusRing(_ on: Bool, radius: CGFloat) -> some View {
        overlay {
            if on {
                RoundedRectangle(cornerRadius: radius + 3, style: .continuous).stroke(Theme.ink, lineWidth: 2).padding(-3)
            }
        }
    }
}

// MARK: - Keys

/// A key: capitals, centred, sinks 1 pt when pressed.
struct Key: ButtonStyle {
    enum Kind { case quiet, ink, accent }
    var kind: Kind = .quiet
    var height: CGFloat = 28
    var width: CGFloat?
    var radius: CGFloat?

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: Key
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false

        var body: some View {
            let solid = style.kind != .quiet
            let size: CGFloat = style.height <= 30 ? 11 : 12
            let radius = style.radius ?? max(6, (style.height * 0.28).rounded())
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let ground: Color = switch style.kind {
            case .quiet: Theme.quietKey
            case .ink: Theme.ink
            case .accent: Theme.accent
            }
            let label: Color = switch style.kind {
            case .quiet: Theme.ink
            case .ink: Theme.inverse
            case .accent: Theme.onAccent
            }
            let veil = configuration.isPressed ? (solid ? 0.05 : 0.10) : (hovered && enabled ? (solid ? 0.10 : 0.06) : 0)

            LetterBox(size: size) {
                configuration.label
                    .font(.system(size: size, weight: .bold))
                    .tracking(0.5)
                    .textCase(.uppercase)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .capsCentred(size)
            .offset(x: 0.25) // the last letter's tracking is not part of the word
            .foregroundStyle(label)
            .fixedSize()
            .padding(.horizontal, style.width == nil ? style.height / 2 : 0)
            .offset(y: configuration.isPressed ? 1 : 0)
            .frame(width: style.width, height: style.height)
            .background(shape.fill(ground).overlay(shape.fill((solid ? Theme.tile : Theme.ink).opacity(veil))))
            .contentShape(shape)
            .focusRing(focused, radius: radius)
            .opacity(enabled ? 1 : 0.38)
            .onHover { hovered = $0 }
            .animation(Motion.quick, value: hovered)
        }
    }
}

/// An icon where a key's label would be, on the key's middle.
struct KeyIcon: View {
    let name: String
    var size: CGFloat = 12
    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
            .offset(x: -0.25, y: -0.45)
            .alignmentGuide(.firstTextBaseline) { $0.height / 2 + 3.85 }
            .alignmentGuide(.lastTextBaseline) { $0.height / 2 + 3.85 }
    }
}

/// Two-step key: the first click asks, the second within a few seconds acts.
struct ConfirmKey: View {
    @Bindable var model: DamperMonitorModel
    let title: String
    var confirm = "Confirm"
    let id: String
    let action: () -> Void

    var body: some View {
        let armed = model.pendingConfirmation == id
        Button(armed ? confirm : title) { model.confirm(id, then: action) }
            .buttonStyle(Key(kind: armed ? .accent : .quiet))
    }
}

// MARK: - Segmented, switch, slider, field

struct Segments<Value: Hashable>: View {
    let items: [(value: Value, label: String)]
    @Binding var value: Value
    /// Nil fills the width it is given.
    var segmentWidth: CGFloat?
    @Environment(\.isFocused) private var focused
    @State private var hovered: Value?

    var body: some View {
        if let segmentWidth {
            track(segmentWidth)
        } else {
            GeometryReader { geo in track((geo.size.width - 4) / CGFloat(items.count)) }.frame(height: 30)
        }
    }

    private func track(_ segmentWidth: CGFloat) -> some View {
        let index = CGFloat(items.firstIndex { $0.value == value } ?? 0)
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.ink)
                .frame(width: segmentWidth, height: 26)
                .offset(x: index * segmentWidth)
                .animation(Motion.move, value: value)
            HStack(spacing: 0) {
                ForEach(items, id: \.value) { item in
                    let on = item.value == value
                    Button { value = item.value } label: {
                        Text(item.label)
                            .text(13, on ? .semibold : .medium, on ? Theme.inverse : Theme.secondary)
                            .lineLimit(1)
                            .capsCentred(13)
                            .frame(width: segmentWidth, height: 26)
                            .box(6, Theme.ink.opacity(hovered == item.value && !on ? 0.06 : 0))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered = $0 ? item.value : nil }
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(2)
        .box(8, Theme.chosen)
        .focusRing(focused, radius: 8)
    }
}

struct FamilySwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { EmptyView() }
            .buttonStyle(Track(on: configuration.isOn))
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }

    private struct Track: ButtonStyle {
        let on: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            // Disabled keeps the track and draws the knob in the disabled tone, so it still reads as a switch.
            let track = on ? (enabled ? Theme.ink : Theme.disabled) : Theme.quietKey
            let knob = enabled || on ? Theme.tile : Theme.disabled
            let veil = configuration.isPressed ? 0.10 : (hovered && enabled ? 0.06 : 0)
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(track)
                Capsule().fill((on ? Theme.tile : Theme.ink).opacity(veil))
                Circle().fill(knob).frame(width: 20, height: 20).padding(2)
            }
            .frame(width: 40, height: 24)
            .contentShape(Capsule())
            .focusRing(focused, radius: 12)
            .onHover { hovered = $0 }
            .animation(Motion.move, value: on)
            .animation(Motion.quick, value: hovered)
        }
    }
}

/// Words on the left, a control at the right end. Rows touch.
struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    var dimmed = false
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: detail == nil ? 12 : 20) {
            VStack(alignment: .leading, spacing: Space.titleToCaption) {
                Text(title).text(13, .regular, dimmed ? Theme.disabled : Theme.primary).capsCentred(detail == nil ? 13 : 0)
                if let detail { Text(detail).text(12, .regular, Theme.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            control.fixedSize()
        }
        .frame(minHeight: 36)
    }
}

struct FamilySlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 12, run = geo.size.width - knob
            let share = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.quietKey).frame(height: 4)
                Capsule().fill(Theme.ink).frame(width: knob / 2 + run * share, height: 4)
                Circle().fill(Theme.ink).frame(width: knob, height: knob).offset(x: run * share)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let at = min(1, max(0, (drag.location.x - knob / 2) / run))
                value = (range.lowerBound + at * (range.upperBound - range.lowerBound)).rounded()
            })
        }
        .frame(width: 150, height: 28)
        .accessibilityRepresentation { Slider(value: $value, in: range, step: 1) { Text(label) } }
    }
}

// MARK: - Bars, rules, badges

/// Shares of a whole in one 6 pt bar; the last share is the quiet remainder.
struct ShareBar: View {
    let shares: [(share: Double, color: Color)]

    var body: some View {
        let shown = shares.filter { $0.share > 0.004 }
        GeometryReader { geo in
            let width = geo.size.width - CGFloat(max(0, shown.count - 1))
            HStack(spacing: 1) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, part in
                    Rectangle().fill(part.color).frame(width: max(2, width * min(1, part.share)))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .background(Theme.fill)
            .clipShape(Capsule())
        }
        .frame(height: 6)
    }
}

/// What a colour in the bar stands for.
struct Legend: View {
    let color: Color
    let label: String
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).offset(y: -0.7)
            Text(label).text(12, .regular, Theme.secondary).lineLimit(1).fixedSize()
        }
    }
}

struct Badge: View {
    let label: String
    var color: Color = Theme.secondary
    var body: some View {
        Text(label).text(11, .medium, color).capsCentred(11)
            .padding(.horizontal, 6).frame(height: 16)
            .background(Capsule().fill(Theme.chosen))
            .fixedSize()
    }
}

struct Rule: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

/// A tile on the ground. The title's capitals start 20 from the top; the controls beside it end 8 above the first box.
struct Tile<Trailing: View, Content: View>: View {
    /// Where the content starts: right under the controls for boxes, a little lower for text, higher for tall rows,
    /// so that in every case 24 separate the title's letters from the first ones below.
    enum Start: CGFloat { case boxes = 54.5, text = 57.5, rows = 46 }

    let title: String
    var start: Start = .boxes
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.top, start.rawValue)
            .padding(.horizontal, Theme.tileInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .topLeading) {
                Text(title).textCase(.uppercase).titleText(21).lineLimit(1).fixedSize()
                    .padding(.leading, Theme.tileInset).padding(.top, 17.9)
                    .accessibilityAddTraits(.isHeader)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 8) { trailing }.padding(.trailing, Theme.tileInset).padding(.top, 16.5)
            }
            .box(Theme.tileRadius, Theme.tile)
    }
}

extension Tile where Trailing == EmptyView {
    init(title: String, start: Start = .boxes, @ViewBuilder content: () -> Content) {
        self.init(title: title, start: start, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Lists

/// A list row: the grey highlight sits on the column, the text 12 inside it.
struct RowStyle: ButtonStyle {
    var chosen = false
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .box(Theme.rowRadius, configuration.isPressed ? Theme.chosen : (hovered && !chosen ? Theme.ink.opacity(0.06) : .clear))
            .onHover { hovered = $0 }
            .animation(Motion.quick, value: hovered)
    }
}

/// A list with the family's thin scroll bar in the side margin: there while the list moves, then gone. Rows
/// fade into the edge where there is more.
struct FamilyScroll<Content: View>: View {
    /// From the list's right edge to the middle of the margin beside it.
    var out: CGFloat = 10
    @ViewBuilder let content: Content

    private struct Place: Equatable { var y: CGFloat = 0, seen: CGFloat = 0, all: CGFloat = 0 }
    @State private var place = Place()
    @State private var shown = false
    @State private var hovered = false
    @State private var hide: Task<Void, Never>?
    @State private var position = ScrollPosition()
    @State private var heldFrom: CGFloat?

    var body: some View {
        let more = place.all > place.seen + 1
        ScrollView(.vertical) { content }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Place.self) { g in
                Place(y: g.contentOffset.y, seen: g.containerSize.height, all: g.contentSize.height)
            } action: { old, new in
                place = new
                if abs(old.y - new.y) > 0.5 { appear() }
            }
            .mask {
                VStack(spacing: 0) {
                    fade(more && place.y > 4, from: .top)
                    Rectangle()
                    fade(more && place.y + place.seen < place.all - 4, from: .bottom)
                }
            }
            .overlay(alignment: .topTrailing) { if more { bar.offset(x: out + 10) } }
    }

    private var bar: some View {
        let length = max(32, place.seen * place.seen / place.all)
        let run = place.seen - length, reach = place.all - place.seen
        return Capsule().fill(Theme.scroller)
            .frame(width: hovered || heldFrom != nil ? 6 : 4, height: length)
            .frame(width: 20)
            .contentShape(Rectangle())
            .offset(y: run * min(1, max(0, place.y / reach)))
            .opacity(shown || hovered || heldFrom != nil ? 1 : 0)
            .onHover { hovered = $0; if !$0 { appear() } }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let from = heldFrom ?? place.y
                    heldFrom = from
                    position.scrollTo(y: min(reach, max(0, from + drag.translation.height / run * reach)))
                }
                .onEnded { _ in heldFrom = nil; appear() })
            .animation(Motion.quick, value: hovered)
            .animation(Motion.quick, value: shown)
            .accessibilityHidden(true)
    }

    private func appear() {
        shown = true
        hide?.cancel()
        hide = Task { try? await Task.sleep(for: .seconds(0.8)); if !Task.isCancelled { shown = false } }
    }

    private func fade(_ on: Bool, from edge: UnitPoint) -> some View {
        LinearGradient(colors: [.black.opacity(on ? 0 : 1), .black], startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .frame(height: 18)
    }
}
