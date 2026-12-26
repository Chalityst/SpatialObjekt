import SwiftUI

/// Tints the parts of the picture that still need photos.
struct CoverageOverlay: View {
    let grid: CoverageGrid

    var body: some View {
        Canvas { context, size in
            let cell = CGSize(
                width: size.width / CGFloat(CoverageGrid.columns),
                height: size.height / CGFloat(CoverageGrid.rows)
            )
            var missing = Path()
            for (index, covered) in grid.covered.enumerated() where !covered {
                missing.addRect(CGRect(
                    x: CGFloat(index % CoverageGrid.columns) * cell.width,
                    y: CGFloat(index / CoverageGrid.columns) * cell.height,
                    width: cell.width, height: cell.height
                ))
            }
            context.fill(missing, with: .color(Color(red: 0.12, green: 0.22, blue: 0.9)))
        }
        .opacity(0.45)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
