import AppKit
import CoreGraphics
import Foundation

/// Provides the official, high-contrast, dual-mode compatible ChatGPT brand icon.
/// Uses a crisp white rounded squircle badge with the pure-black OpenAI rosette.
public enum ChatGPTIconProvider {
    /// White badge background paired with a subtle border so it holds crisp shape in Light Appearance.
    private static let badgeFill = NSColor.white
    private static let badgeStroke = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10)
    private static let glyphInk = NSColor(srgbRed: 13.0 / 255.0, green: 13.0 / 255.0, blue: 13.0 / 255.0, alpha: 1.0)

    /// Generates a crisp 256x256 ChatGPT white-squircle favicon with the official black OpenAI rosette.
    public static func generatePNGData(size: CGFloat = 256) -> Data? {
        guard size > 0 else { return nil }
        let pixels = Int(size.rounded())
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        rep.size = NSSize(width: size, height: size)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high

        let strokeWidth = max(1.0, size * (2.0 / 256.0))
        let badgeRect = NSRect(x: 0, y: 0, width: size, height: size)
            .insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
        let cornerRadius = size * (56.0 / 256.0)
        let squircle = NSBezierPath(roundedRect: badgeRect, xRadius: cornerRadius, yRadius: cornerRadius)

        badgeFill.setFill()
        squircle.fill()

        badgeStroke.setStroke()
        squircle.lineWidth = strokeWidth
        squircle.stroke()

        // Scale the 180x180 official chatgpt.com favicon path symmetrically onto the badge.
        let rosetteScale = (size * 0.84) / 180.0
        let rosetteOrigin = (size - 180.0 * rosetteScale) / 2.0
        var transform = CGAffineTransform(
            a: rosetteScale, b: 0,
            c: 0, d: -rosetteScale,
            tx: rosetteOrigin, ty: size - rosetteOrigin
        )
        let rosette = parseSVGPath(rosettePathData)
        if let transformed = rosette.copy(using: &transform) {
            let cgContext = context.cgContext
            cgContext.saveGState()
            cgContext.setFillColor(glyphInk.cgColor)
            cgContext.addPath(transformed)
            cgContext.fillPath(using: .winding)
            cgContext.restoreGState()
        }

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // Official OpenAI rosette geometry from https://chatgpt.com favicon.svg (180x180 viewBox).
    private static let rosettePathData: String = [
        "M101.228 164.247C96.2776 164.247 91.5751 163.307 87.1201 161.426",
        "C82.6651 159.545 78.7051 156.921 75.2401 153.555",
        "C71.4781 154.842 67.5676 155.486 63.5086 155.486",
        "C56.8756 155.486 50.7376 153.852 45.0946 150.585",
        "C39.4516 147.318 34.8976 142.863 31.4326 137.22",
        "C28.0666 131.577 26.3836 125.291 26.3836 118.361",
        "C26.3836 115.49 26.7796 112.371 27.5716 109.005",
        "C23.6116 105.342 20.5426 101.135 18.3646 96.3828",
        "C16.1866 91.5318 15.0976 86.4828 15.0976 81.2358",
        "C15.0976 75.8898 16.2361 70.7418 18.5131 65.7918",
        "C20.7901 60.8418 23.9581 56.5848 28.0171 53.0208",
        "C32.1751 49.3578 36.9766 46.8333 42.4216 45.4473",
        "C43.5106 39.8043 45.7876 34.7553 49.2526 30.3003",
        "C52.8166 25.7463 57.1726 22.1823 62.3206 19.6083",
        "C67.4686 17.0343 72.9631 15.7473 78.8041 15.7473",
        "C83.7541 15.7473 88.4566 16.6878 92.9116 18.5688",
        "C97.3666 20.4498 101.327 23.0733 104.792 26.4393",
        "C108.554 25.1523 112.464 24.5088 116.523 24.5088",
        "C123.156 24.5088 129.294 26.1423 134.937 29.4093",
        "C140.58 32.6763 145.085 37.1313 148.451 42.7743",
        "C151.916 48.4173 153.648 54.7038 153.648 61.6338",
        "C153.648 64.5048 153.252 67.6233 152.46 70.9893",
        "C156.42 74.6523 159.489 78.9093 161.667 83.7603",
        "C163.845 88.5123 164.934 93.5118 164.934 98.7588",
        "C164.934 104.105 163.796 109.253 161.519 114.203",
        "C159.242 119.153 156.024 123.459 151.866 127.122",
        "C147.807 130.686 143.055 133.161 137.61 134.547",
        "C136.521 140.19 134.195 145.239 130.631 149.694",
        "C127.166 154.248 122.859 157.812 117.711 160.386",
        "C112.563 162.96 107.069 164.247 101.228 164.247Z",
        "M64.5481 145.685C69.4981 145.685 73.8046 144.645 77.4676 142.566",
        "L105.386 126.528C106.376 125.835 106.871 124.895 106.871 123.707",
        "V110.936L70.9336 131.577C68.7556 132.864 66.5776 132.864 64.3996 131.577",
        "L36.3331 115.391C36.3331 115.688 36.2836 116.034 36.1846 116.43",
        "C36.1846 116.826 36.1846 117.42 36.1846 118.212",
        "C36.1846 123.261 37.3726 127.914 39.7486 132.171",
        "C42.2236 136.329 45.6391 139.596 49.9951 141.972",
        "C54.3511 144.447 59.2021 145.685 64.5481 145.685Z",
        "M66.0331 121.479C66.6271 121.776 67.1716 121.925 67.6666 121.925",
        "C68.1616 121.925 68.6566 121.776 69.1516 121.479L80.2891 115.094",
        "L44.5006 94.3038C42.3226 93.0168 41.2336 91.0863 41.2336 88.5123",
        "V56.2878C36.2836 58.4658 32.3236 61.8318 29.3536 66.3858",
        "C26.3836 70.8408 24.8986 75.7908 24.8986 81.2358",
        "C24.8986 86.0868 26.1361 90.7398 28.6111 95.1948",
        "C31.0861 99.6498 34.3036 103.016 38.2636 105.293L66.0331 121.479Z",
        "M101.228 154.446C106.475 154.446 111.227 153.258 115.484 150.882",
        "C119.741 148.506 123.107 145.239 125.582 141.081",
        "C128.057 136.923 129.294 132.27 129.294 127.122V95.0463",
        "C129.294 93.8583 128.799 92.9673 127.809 92.3733L116.523 85.8393V127.271",
        "C116.523 129.845 115.434 131.775 113.256 133.062L85.1896 149.249",
        "C90.0406 152.714 95.3866 154.446 101.228 154.446Z",
        "M106.871 100.095V79.8993L90.09 70.3953L73.1611 79.8993V100.095",
        "L90.09 109.599L106.871 100.095Z",
        "M63.5086 52.7238C63.5086 50.1498 64.5976 48.2193 66.7756 46.9323",
        "L94.8421 30.7458C89.9911 27.2808 84.6451 25.5483 78.8041 25.5483",
        "C73.5571 25.5483 68.8051 26.7363 64.5481 29.1123",
        "C60.2911 31.4883 56.9251 34.7553 54.4501 38.9133",
        "C52.0741 43.0713 50.8861 47.7243 50.8861 52.8723V84.7998",
        "C50.8861 85.9878 51.3811 86.9283 52.3711 87.6213L63.5086 94.1553V52.7238Z",
        "M138.947 123.707C143.897 121.529 147.807 118.163 150.678 113.609",
        "C153.648 109.055 155.133 104.105 155.133 98.7588",
        "C155.133 93.9078 153.896 89.2548 151.421 84.7998",
        "C148.946 80.3448 145.728 76.9788 141.768 74.7018L113.999 58.6638",
        "C113.405 58.2678 112.86 58.1193 112.365 58.2183",
        "C111.87 58.2183 111.375 58.3668 110.88 58.6638L99.7426 64.9008",
        "L135.68 85.8393C136.769 86.4333 137.561 87.2253 138.056 88.2153",
        "C138.65 89.1063 138.947 90.1953 138.947 91.4823V123.707Z",
        "M109.098 48.2688C111.276 46.8828 113.454 46.8828 115.632 48.2688",
        "L143.847 64.7523C143.847 64.0593 143.847 63.1683 143.847 62.0793",
        "C143.847 57.3273 142.659 52.8228 140.283 48.5658",
        "C138.006 44.2098 134.69 40.7448 130.334 38.1708",
        "C126.077 35.5968 121.127 34.3098 115.484 34.3098",
        "C110.534 34.3098 106.227 35.3493 102.564 37.4283L74.6461 53.4663",
        "C73.6561 54.1593 73.1611 55.0998 73.1611 56.2878V69.0588L109.098 48.2688Z",
    ].joined()

    private static func parseSVGPath(_ data: String) -> CGPath {
        let path = CGMutablePath()
        let scanner = Scanner(string: data)
        let skipped = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        scanner.charactersToBeSkipped = skipped

        var current = CGPoint.zero
        while !scanner.isAtEnd {
            if let cmd = scanner.scanCharacters(from: CharacterSet(charactersIn: "MCVLZ")) {
                for ch in cmd {
                    switch ch {
                    case "M":
                        if let x = scanner.scanDouble(), let y = scanner.scanDouble() {
                            current = CGPoint(x: x, y: y)
                            path.move(to: current)
                        }
                    case "L":
                        if let x = scanner.scanDouble(), let y = scanner.scanDouble() {
                            current = CGPoint(x: x, y: y)
                            path.addLine(to: current)
                        }
                    case "V":
                        if let y = scanner.scanDouble() {
                            current = CGPoint(x: current.x, y: y)
                            path.addLine(to: current)
                        }
                    case "C":
                        if let x1 = scanner.scanDouble(), let y1 = scanner.scanDouble(),
                           let x2 = scanner.scanDouble(), let y2 = scanner.scanDouble(),
                           let x = scanner.scanDouble(), let y = scanner.scanDouble() {
                            current = CGPoint(x: x, y: y)
                            path.addCurve(
                                to: current,
                                control1: CGPoint(x: x1, y: y1),
                                control2: CGPoint(x: x2, y: y2)
                            )
                        }
                    case "Z":
                        path.closeSubpath()
                    default:
                        break
                    }
                }
            } else {
                // Advance past unexpected character to prevent an infinite loop.
                _ = scanner.scanCharacter()
            }
        }
        return path
    }
}
