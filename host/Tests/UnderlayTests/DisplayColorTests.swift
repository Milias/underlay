import CoreImage
import IOSurface
import Testing
@testable import Underlay

/// The SMPTE ST 2084 code of a luminance, in `0...1`.
private func pq(_ nits: Double) -> Double {
    let linear = pow(nits / 10_000, 0.1593017578125)
    return pow((0.8359375 + 18.8515625 * linear) / (1 + 18.6875 * linear), 78.84375)
}

/// A 10-bit surface of one gray level, tagged as the ring's surfaces are.
private func gray(_ level: Double, _ colorimetry: Proto.Colorimetry) throws -> IOSurface {
    let surface = try #require(IOSurface(properties: [.width: 1024, .height: 1024, .bytesPerElement: 4,
                                                      .pixelFormat: 0x6c31_3072]))
    let code = UInt32((level * 1023).rounded())
    surface.lock(options: [], seed: nil)
    defer { surface.unlock(options: [], seed: nil) }
    surface.baseAddress.assumingMemoryBound(to: UInt32.self)
        .update(repeating: 3 << 30 | code << 20 | code << 10 | code, count: surface.bytesPerRow / 4 * surface.height)
    colorimetry.tag(unsafeBitCast(surface, to: IOSurfaceRef.self))
    return surface
}

/// The image's first pixel's red, drawn into sRGB.
private func srgbRed(_ image: CGImage) -> Int {
    var pixel = [UInt8](repeating: 0, count: 4)
    pixel.withUnsafeMutableBytes {
        CGContext(data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                  space: DisplayChannel.colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return Int(pixel[0])
}

@Test @MainActor func onlyAPQScanoutsLayersShowAboveSDRWhite() throws {
    let tiles = Tiles()
    for colorimetry in [Proto.Colorimetry.bt2020PQ, .srgb] {
        let ring = try [gray(0.5, colorimetry), gray(0.5, colorimetry)]
        let headroom = IOSurfaceCopyValue(unsafeBitCast(ring[0], to: IOSurfaceRef.self), kIOSurfaceContentHeadroom)
        #expect((headroom != nil) == (colorimetry == .bt2020PQ))
        tiles.configure(width: 1024, height: 1024, colorimetry: colorimetry)
        let damage = CGRect(x: 0, y: 0, width: 10, height: 10)
        tiles.show(ring, index: 0, damage: damage)
        tiles.show(ring, index: 1, damage: damage)
        let layers = try #require(tiles.layer.sublayers)
        #expect(layers.count == 2)
        for layer in layers {
            #expect(layer.preferredDynamicRange == (colorimetry == .bt2020PQ ? .high : .standard))
            #expect(layer.toneMapMode == (colorimetry == .bt2020PQ ? .never : .automatic))
        }
    }
}

@Test func picturesOfAPQScanoutKeepSDRWhite() throws {
    for (level, colorimetry, expected) in [(pq(203), Proto.Colorimetry.bt2020PQ, 255), (pq(100), .bt2020PQ, 187),
                                           (1, .srgb, 255), (0.5, .srgb, 128)] {
        let image = CIImage.sdr(try gray(level, colorimetry))
        let picture = try #require(CIContext().createCGImage(image, from: image.extent))
        #expect(abs(srgbRed(picture) - expected) <= 2, "\(level) as \(colorimetry)")
    }
}

@Test func aPQCursorKeepsSDRWhite() throws {
    for (nits, expected) in [(203.0, 255), (100.0, 187)] {
        let code = UInt8((pq(nits) * 255).rounded())
        let drawn = try #require(CGImage(
            width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4, space: DisplayChannel.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: CGDataProvider(data: Data([code, code, code, 255]) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        #expect(abs(srgbRed(Proto.Colorimetry.bt2020PQ.sdr(drawn)) - expected) <= 2, "\(nits) nits")
    }
}
