import AppKit

// One-off asset preparation: crop the official artwork around the planet and
// convert its luminance to alpha so the mark can be template-tinted for light
// and dark appearance. The result is committed as macos/brandmark.png.
let source = NSImage(contentsOfFile: "macos/logo.png")!
var rect = CGRect(origin: .zero, size: source.size)
let cg = source.cgImage(forProposedRect: &rect, context: nil, hints: nil)!
let cropWidth = 640, cropHeight = 340
let x = (cg.width - cropWidth) / 2, y = (cg.height - cropHeight) / 2
let cropped = cg.cropping(to: CGRect(x: x, y: y, width: cropWidth, height: cropHeight))!
let width = cropped.width, height = cropped.height
var pixels = [UInt8](repeating: 0, count: width * height * 4)
let space = CGColorSpaceCreateDeviceRGB()
let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
for i in stride(from: 0, to: pixels.count, by: 4) {
    let luminance = max(pixels[i], max(pixels[i + 1], pixels[i + 2]))
    pixels[i] = 255
    pixels[i + 1] = 255
    pixels[i + 2] = 255
    pixels[i + 3] = luminance
}
let output = context.makeImage()!
let rep = NSBitmapImageRep(cgImage: output)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "macos/brandmark.png"))
print("wrote macos/brandmark.png \(width)x\(height)")
