import CoreGraphics
import CoreText
import Foundation

// A watch face made of a photo, with the time and the date on it. The band cannot put digits over a photo by itself: every
// digit is an opaque piece of the whole picture, another one for each place and number.
struct PhotoFace: Equatable {
    static let width = 194, height = 368

    enum Layout: String, CaseIterable, Identifiable {
        case top, bottom, tall
        var id: Self { self }
    }

    struct Ink: Equatable {
        var red: UInt8 = 255, green: UInt8 = 255, blue: UInt8 = 255

        var bytes: [UInt8] { [red, green, blue] }
        var isDark: Bool { 0.299 * Double(red) + 0.587 * Double(green) + 0.114 * Double(blue) < 110 }
        var color: CGColor { CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1) }
    }

    struct Moment {
        var hour = 10, minute = 8
        // 1 is Monday
        var weekday = 1
        var day = 24

        var digits: [Int] { [hour / 10, hour % 10, minute / 10, minute % 10] }
    }

    let photo: CGImage
    // The part of the photo that fills the screen, in its own pixels
    var area: CGRect
    var layout = Layout.top
    var ink = Ink()
    // Monday first
    var weekdays = ["LUN", "MAR", "MIÉ", "JUE", "VIE", "SÁB", "DOM"]

    // MARK: - Where everything goes, in the band's pixels from the top left

    private var cells: [CGRect] {
        let size = digitFont.cell
        let second = 50 + size.height, low = 336 - size.height
        let places: [CGPoint] = switch layout {
        case .top: [11, 52, 101, 142].map { CGPoint(x: $0, y: 42) }
        case .bottom: [11, 52, 101, 142].map { CGPoint(x: $0, y: low) }
        case .tall: [CGPoint(x: 33, y: 42), CGPoint(x: 97, y: 42), CGPoint(x: 33, y: second), CGPoint(x: 97, y: second)]
        }
        return places.map { CGRect(origin: $0, size: size) }
    }

    private var dateBaseline: CGFloat { layout == .bottom ? cells[0].minY - 12 : 30 }

    // The weekday ends where the day's number begins, and both are centred together
    private var weekdayCell: CGRect {
        let width = weekdays.map { Self.line($0, Self.dateFont, ink.color).width }.max().map { $0.rounded(.up) } ?? 0
        let left = ((CGFloat(Self.width) - width - 4 - 24) / 2).rounded()
        // Room for the accent of MIÉ
        return CGRect(x: left, y: dateBaseline - 21, width: width, height: 23)
    }

    // The band writes 23 pixels below the top of the box, in digits 15 high (measured on photos of a Band 10)
    private var dayBox: CGRect { CGRect(x: weekdayCell.maxX + 4, y: dateBaseline - 23, width: 30, height: 22) }

    // As wide as its cell allows
    private var digitFont: (font: CTFont, thin: CTFont, cell: CGSize) {
        let width: CGFloat = layout == .tall ? 64 : 41
        let sample = CTFontCreateWithName(Self.bold as CFString, 100, nil)
        let widest = (0...9).map { Self.line("\($0)", sample, ink.color).width }.max() ?? 50
        let size = min(118, 100 * width / widest)
        let font = CTFontCreateWithName(Self.bold as CFString, size, nil)
        return (font, CTFontCreateWithName(Self.light as CFString, size, nil), CGSize(width: width, height: CTFontGetCapHeight(font).rounded(.up) + 4))
    }

    private static let bold = "AvenirNextCondensed-DemiBold"
    private static let light = "AvenirNextCondensed-Regular"
    private static let dateFont = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 20, nil)

    // MARK: - Drawing

    private static func line(_ text: String, _ font: CTFont, _ color: CGColor) -> (line: CTLine, width: CGFloat) {
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        return (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    // A part of the screen, in the screen's own coordinates
    private static func canvas(_ part: CGRect, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGContext {
        let context = CGContext(data: nil, width: Int(part.width * scale), height: Int(part.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.setShouldSmoothFonts(false)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -part.minX, y: -part.maxY)
        draw(context)
        return context
    }

    private static func picture(_ context: CGContext) -> FaceFile.Picture {
        let row = context.width * 4
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        var pixels: [UInt8] = []
        pixels.reserveCapacity(row * context.height)
        for y in 0..<context.height { pixels += UnsafeBufferPointer(start: bytes + y * context.bytesPerRow, count: row) }
        return FaceFile.Picture(width: context.width, height: context.height, pixels: pixels)
    }

    private static let screen = CGRect(x: 0, y: 0, width: width, height: height)

    private func drawPhoto(_ context: CGContext) {
        let shown = Self.screen
        // The whole photo, so placed that its chosen area falls on the screen
        let scale = CGSize(width: shown.width / area.width, height: shown.height / area.height)
        let whole = CGRect(x: -area.minX * scale.width, y: -area.minY * scale.height,
                           width: CGFloat(photo.width) * scale.width, height: CGFloat(photo.height) * scale.height)
        context.saveGState()
        context.translateBy(x: whole.minX, y: whole.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(photo, in: CGRect(origin: .zero, size: whole.size))
        context.restoreGState()
        // Behind the digits, so that they are read on any photo
        let shade: CGFloat = ink.isDark ? 1 : 0
        let colors = [0.5, 0.5, 0].map { CGColor(srgbRed: shade, green: shade, blue: shade, alpha: $0) }
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: [0, 0.45, 1])!
        let depth = layout == .tall ? cells[3].maxY + 60 : cells[0].height + 110
        let isBottom = layout == .bottom
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: isBottom ? shown.maxY : 0),
                                   end: CGPoint(x: 0, y: isBottom ? shown.maxY - depth : depth), options: [])
    }

    private func draw(_ digit: Int, in cell: CGRect, _ font: CTFont, _ color: CGColor, _ context: CGContext) {
        let text = Self.line("\(digit)", font, color)
        write(text.line, x: cell.midX - text.width / 2, baseline: cell.maxY - 2, context)
    }

    private func drawWeekday(_ weekday: Int, _ context: CGContext) {
        let text = Self.line(weekdays[weekday - 1], Self.dateFont, ink.color)
        write(text.line, x: weekdayCell.maxX - text.width, baseline: dateBaseline, context)
    }

    private func write(_ line: CTLine, x: CGFloat, baseline: CGFloat, _ context: CGContext) {
        // The canvas is upside down for text
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
    }

    // The face as it will be seen
    func preview(_ moment: Moment = Moment(), scale: CGFloat = 1) -> CGImage {
        let font = digitFont.font
        return Self.canvas(Self.screen, scale: scale) { context in
            drawPhoto(context)
            for (digit, cell) in zip(moment.digits, cells) { draw(digit, in: cell, font, ink.color, context) }
            drawWeekday(moment.weekday, context)
            write(Self.line("\(moment.day)", Self.dateFont, ink.color).line, x: dayBox.minX, baseline: dateBaseline, context)
        }.makeImage()!
    }

    // MARK: - The file for the band

    func file(title: String) -> [UInt8] {
        let (font, thin, _) = digitFont
        let counts = [3, 10, 6, 10]
        var pictures: [FaceFile.Picture] = []
        func add(_ picture: FaceFile.Picture) -> Int {
            pictures.append(picture)
            return pictures.count
        }

        // 001 is the one in the band's list of faces
        let small = preview()
        _ = add(Self.picture(Self.canvas(CGRect(x: 0, y: 0, width: 126, height: 238), scale: 1) { context in
            context.translateBy(x: 0, y: 238)
            context.scaleBy(x: 1, y: -1)
            context.draw(small, in: CGRect(x: 0, y: 0, width: 126, height: 238))
        }))
        let ground = Self.canvas(Self.screen, scale: 1, drawPhoto)
        let background = add(Self.picture(ground))
        let groundImage = ground.makeImage()!
        // Pixel by pixel what is in the background, so that no piece stands out
        func drawGround(_ context: CGContext) {
            context.saveGState()
            context.interpolationQuality = .none
            context.translateBy(x: 0, y: Self.screen.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(groundImage, in: Self.screen)
            context.restoreGState()
        }

        var time: [FaceFile.Message] = []
        for (i, cell) in cells.enumerated() {
            let cuts = (0..<counts[i]).map { digit in
                add(Self.picture(Self.canvas(cell, scale: 1) { context in
                    drawGround(context)
                    draw(digit, in: cell, font, ink.color, context)
                }))
            }
            time.append(FaceFile.choice(i, cuts, x: Int(cell.minX), y: Int(cell.minY), value: FaceFile.Value.time[i], mode: .normal))
        }
        // Always on: only the time, thin on black, the same digits in every place
        let glow = ink.isDark ? Ink().color : ink.color
        let still = (0..<10).map { digit in
            add(Self.picture(Self.canvas(cells[0], scale: 1) { draw(digit, in: cells[0], thin, glow, $0) }))
        }
        for (i, cell) in cells.enumerated() {
            time.append(FaceFile.choice(4 + i, Array(still.prefix(counts[i])), x: Int(cell.minX), y: Int(cell.minY), value: FaceFile.Value.time[i], mode: .alwaysOn))
        }

        let names = (1...7).map { weekday in
            add(Self.picture(Self.canvas(weekdayCell, scale: 1) { context in
                drawGround(context)
                drawWeekday(weekday, context)
            }))
        }
        let box = dayBox
        let day = FaceFile.text(0, x: Int(box.minX), y: Int(box.minY), width: Int(box.width), height: Int(box.height), value: FaceFile.Value.day,
                                color: ink.bytes, mode: .normal)
        return FaceFile.make(title: title, elements: [
            FaceFile.element(0, layers: [FaceFile.still(0, background, mode: .normal)]),
            FaceFile.element(3, containers: [FaceFile.container(0, x: Int(box.minX), y: Int(box.minY), width: Int(box.width), height: Int(box.height),
                                                                layers: [day], kind: 10)]),
            // The first one twice, as in Huawei's own faces: the band counts the days from 1
            FaceFile.element(2, layers: [FaceFile.choice(0, [names[0]] + names, x: Int(weekdayCell.minX), y: Int(weekdayCell.minY),
                                                         value: FaceFile.Value.weekday, mode: .normal)]),
            FaceFile.element(1, layers: time),
        ], pictures: pictures)
    }
}
