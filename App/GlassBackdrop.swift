import SwiftUI

/// Glassy windows: a blurred copy of the wallpaper behind each translucent tile (upstream `decoration.blur`).
/// The blurred layer is masked to the tile rects, so the unblurred wallpaper still shows in the gaps.
struct GlassBackdrop: View {
    let theme: Theme
    let documents: URL
    let shellSize: CGSize
    let shellOrigin: CGPoint
    let radius: CGFloat
    let frames: [CGRect]

    var body: some View {
        GeometryReader { local in
            let origin = local.frame(in: .global).origin
            StockWallpaper(theme: theme, documents: documents)
                .frame(width: shellSize.width, height: shellSize.height)
                .blur(radius: radius, opaque: true)
                .offset(x: shellOrigin.x - origin.x, y: shellOrigin.y - origin.y)
                .frame(width: local.size.width, height: local.size.height, alignment: .topLeading)
                .mask(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        ForEach(frames.indices, id: \.self) { index in
                            Rectangle()
                                .frame(width: frames[index].width, height: frames[index].height)
                                .offset(x: frames[index].minX, y: frames[index].minY)
                        }
                    }
                    .frame(width: local.size.width, height: local.size.height, alignment: .topLeading)
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
