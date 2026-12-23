import Accelerate

/// Gives a picture another number of pixels.
nonisolated enum PictureResampler {

    /// `pixels` in another size, in a bitmap that can still be changed. Core Graphics mixes the
    /// outermost pixels with the nothing around the picture, which leaves a dark or see-through
    /// line along the edges of the result. Here the picture goes on past its edges instead.
    static func resample(_ pixels: CGImage, to size: PictureSize) -> CGContext? {
        guard let source = bitmap(PictureSize(width: pixels.width, height: pixels.height), like: pixels),
              let target = bitmap(size, like: pixels) else { return nil }
        source.interpolationQuality = .none
        source.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        guard var from = buffer(of: source), var to = buffer(of: target),
              vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              // Sharpening can leave a color brighter than its alpha allows.
              vImageClipToAlpha_RGBA8888(&to, &to, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
        return target
    }

    static func bitmap(_ size: PictureSize, like pixels: CGImage) -> CGContext? {
        CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: pixels.rgbaContextColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func buffer(of context: CGContext) -> vImage_Buffer? {
        context.data.map {
            vImage_Buffer(data: $0, height: vImagePixelCount(context.height), width: vImagePixelCount(context.width),
                          rowBytes: context.bytesPerRow)
        }
    }
}
