import SwiftUI

/// Where the fold of a half-folded iPhone Duo crosses the app, in ContentView's coordinates.
struct DisplayFold: Equatable {
    /// The strip to keep clear. It already includes the margin iOS asks for on either side.
    let frame: CGRect

    /// True when the phone is folded like a laptop: the fold runs across, with content above and
    /// below it. False when it's folded like a book, with content on either side.
    var runsAcross: Bool { frame.width > frame.height }
}

extension GeometryProxy {
    /// The fold, while the phone is half-folded and there's useful room on both sides of it. Nil
    /// when the phone is flat or closed, on every other device, and before iOS 27.1. Read it in the
    /// GeometryReader's own body, so it follows the phone as it folds and unfolds.
    fileprivate var displayFold: DisplayFold? {
#if os(iOS)
        guard #available(iOS 27.1, *),
              let region = reservedRegions(kind: .division).first else { return nil }
        let fold = DisplayFold(frame: region.frame)
        // Beside another app in Split View, the fold only touches this view's edge.
        let minimumSide: CGFloat = 200
        let before = fold.runsAcross ? fold.frame.minY : fold.frame.minX
        let after = fold.runsAcross ? size.height - fold.frame.maxY : size.width - fold.frame.maxX
        return min(before, after) >= minimumSide ? fold : nil
#else
        return nil
#endif
    }
}

extension EnvironmentValues {
    /// The fold to lay out around, or nil for the usual single column. Set by `readsDisplayFold()`.
    @Entry var displayFold: DisplayFold? = nil
}

extension View {
    /// Finds the fold and hands it to everything inside through `\.displayFold`.
    func readsDisplayFold() -> some View { modifier(DisplayFoldReader()) }
}

private struct DisplayFoldReader: ViewModifier {
    @State private var fold: DisplayFold?

    func body(content: Content) -> some View {
        content
            .environment(\.displayFold, fold)
            .background {
                GeometryReader { geo in
                    Color.clear.onChange(of: geo.displayFold, initial: true) { _, new in fold = new }
                }
                // With the keyboard up the half below the fold looks too small to use. Measured
                // without it, the layout stays put and the field being typed in keeps its focus.
                .ignoresSafeArea(.keyboard)
            }
    }
}

/// Two panes with the fold between them: above and below it when the phone is folded like a laptop,
/// side by side when it's folded like a book. Every screen puts what you read or type in the first
/// pane and what you tap in the second, so with the phone standing like a laptop the keyboard comes
/// up over the buttons, never over the text.
struct FoldSplit<First: View, Second: View>: View {
    let fold: DisplayFold
    @ViewBuilder let first: First
    @ViewBuilder let second: Second

    var body: some View {
        GeometryReader { geo in
            let across = fold.runsAcross
            // The keyboard shortens `geo`, so it takes its room from the lower pane.
            let firstSize = across
                ? CGSize(width: geo.size.width, height: min(fold.frame.minY, geo.size.height))
                : CGSize(width: fold.frame.minX, height: geo.size.height)
            let secondSize = across
                ? CGSize(width: geo.size.width, height: max(0, geo.size.height - fold.frame.maxY))
                : CGSize(width: max(0, geo.size.width - fold.frame.maxX), height: geo.size.height)
            ZStack(alignment: .topLeading) {
                first
                    .frame(width: firstSize.width, height: firstSize.height)
                second
                    .frame(width: secondSize.width, height: secondSize.height)
                    .offset(x: across ? 0 : fold.frame.maxX, y: across ? fold.frame.maxY : 0)
            }
        }
    }
}

/// One side of the fold: centered while its content fits, scrolling when it doesn't.
struct FoldPane<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: spacing) { content }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// The countdown ring filling its side of the fold.
struct FoldRing<Ring: View>: View {
    @ViewBuilder let ring: (CGFloat) -> Ring

    var body: some View {
        GeometryReader { geo in
            ring(max(120, min(360, geo.size.width - 48, geo.size.height - 48)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
