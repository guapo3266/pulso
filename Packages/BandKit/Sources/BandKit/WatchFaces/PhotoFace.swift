import CoreGraphics
import CoreText
import Foundation

// A watch face made of a photo, with the time and the date on it. The band cannot put digits over a photo by itself: every
// digit is an opaque piece of the whole picture, another one for each place and number.
struct PhotoFace: Equatable {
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
    let screen: BandScreen
    // The part of the photo that fills the screen, in its own pixels
    var area: CGRect
    var layout = Layout.top
    var ink = Ink()
    // Monday first
    var weekdays = ["LUN", "MAR", "MIÉ", "JUE", "VIE", "SÁB", "DOM"]

    // MARK: - Where everything goes, in the band's pixels from the top left

    // It was drawn for the Band 10, 194 pixels wide: this is how many times bigger it is. On a round screen it leaves room
    // for the curve, and the two rows have to fit in the height.
    private var scale: CGFloat {
        let scale = CGFloat(screen.width) / 194 * (screen.isRound ? 0.7 : 1)
        return layout == .tall ? min(scale, CGFloat(screen.height) / 268) : scale
    }

    private var cells: [CGRect] {
        let size = digitFont.cell, isTall = layout == .tall, width = CGFloat(screen.width)
        let left = ((width - (isTall ? 128 : 172) * scale) / 2).rounded(), right = width - left
        let columns = isTall ? [left, right - size.width] : [left, left + size.width, right - 2 * size.width, right - size.width]
        let second = size.height + (8 * scale).rounded()
        let first = top(of: isTall ? second + size.height : size.height, from: left)
        return (isTall ? [first, first + second] : [first]).flatMap { y in columns.map { CGRect(origin: CGPoint(x: $0, y: y), size: size) } }
    }

    // Where digits of this height begin when their left side is at `left`
    private func top(of height: CGFloat, from left: CGFloat) -> CGFloat {
        guard screen.isRound else {
            let edge = ((layout == .bottom ? 32 : 42) * scale).rounded()
            return layout == .bottom ? CGFloat(screen.height) - edge - height : edge
        }
        let radius = CGFloat(screen.width) / 2
        // How far above or below the middle it can go without coming too close to the edge
        func reach(_ left: CGFloat) -> CGFloat {
            let most = radius * 0.92, half = radius - left
            return max(0, most * most - half * half).squareRoot()
        }
        if layout == .bottom { return (radius + reach(left) - height).rounded(.down) }
        let dateLeft = min(dateSpan.minX, 2 * radius - dateSpan.maxX)
        let highest = max(radius - reach(left), radius - reach(dateLeft) + date.rise + date.gap)
        return (layout == .tall ? max(highest, radius - height / 2) : highest).rounded(.up)
    }

    // The band writes the day in a font and a size of its own: the weekday goes by it, and not by the screen
    private struct DateStyle {
        // Of the weekday's letters
        var size: CGFloat
        // Of its piece above the baseline, with room for the accent of MIÉ, and below
        var rise: CGFloat, drop: CGFloat
        // From the baseline to the digits
        var gap: CGFloat
        // Of the day: its font, how it is aligned in its box and where the baseline is from the top of it
        var font: Int, align: Int, box: CGSize, baseline: CGFloat
        // From the weekday to the box, and to the end of two digits
        var space: CGFloat, reach: CGFloat

        // The band writes 23 pixels below the top of the box, in digits 15 high (measured on photos of a Band 10)
        static let small = DateStyle(size: 20, rise: 21, drop: 2, gap: 12, font: 146, align: 0, box: CGSize(width: 30, height: 22), baseline: 23, space: 4, reach: 28)
        // As in DataSport, a face for 466 x 466 (HuaSideload). Its picture has the baseline at 24, but the other font is
        // lower on a real band than in that picture.
        static let large = DateStyle(size: 28, rise: 30, drop: 3, gap: 17, font: 149, align: 1, box: CGSize(width: 46, height: 30), baseline: 26, space: 0, reach: 38)
    }

    private var date: DateStyle { screen.width >= 250 ? .large : .small }
    private var dateBaseline: CGFloat { cells[0].minY - date.gap }

    // From the weekday to the end of the day's box. The weekday ends where the day's number begins, and both are centred together.
    private var dateSpan: (minX: CGFloat, weekday: CGFloat, maxX: CGFloat) {
        let width = weekdays.map { Self.line($0, dateFont, ink.color).width }.max().map { $0.rounded(.up) } ?? 0
        let left = ((CGFloat(screen.width) - width - date.reach) / 2).rounded()
        return (left, width, left + width + date.space + date.box.width)
    }

    private var weekdayCell: CGRect {
        CGRect(x: dateSpan.minX, y: dateBaseline - date.rise, width: dateSpan.weekday, height: date.rise + date.drop)
    }

    private var dayBox: CGRect { CGRect(origin: CGPoint(x: weekdayCell.maxX + date.space, y: dateBaseline - date.baseline), size: date.box) }

    // Below the baseline and above a flat digit: the round ones go a little over
    private var margin: CGFloat { (2 * scale).rounded(.up) }

    // As wide as its cell allows
    private var digitFont: (font: CTFont, thin: CTFont, cell: CGSize) {
        let width = ((layout == .tall ? 64 : 41) * scale).rounded()
        let sample = CTFontCreateWithName(Self.bold as CFString, 100, nil)
        let widest = (0...9).map { Self.line("\($0)", sample, ink.color).width }.max() ?? 50
        let size = min(118 * scale, 100 * width / widest)
        let font = CTFontCreateWithName(Self.bold as CFString, size, nil)
        return (font, CTFontCreateWithName(Self.light as CFString, size, nil), CGSize(width: width, height: CTFontGetCapHeight(font).rounded(.up) + 2 * margin))
    }

    private static let bold = "AvenirNextCondensed-DemiBold"
    private static let light = "AvenirNextCondensed-Regular"
    private var dateFont: CTFont { CTFontCreateWithName("HelveticaNeue-Medium" as CFString, date.size, nil) }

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

    private var bounds: CGRect { CGRect(x: 0, y: 0, width: screen.width, height: screen.height) }

    private func drawPhoto(_ context: CGContext) {
        let shown = bounds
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
        let isBottom = layout == .bottom
        let digits: CGFloat = isBottom ? shown.maxY - cells[0].minY : cells[cells.count - 1].maxY
        let beyond: CGFloat = isBottom ? 78 : layout == .tall ? 60 : 68
        let depth = digits + beyond * self.scale
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: isBottom ? shown.maxY : 0),
                                   end: CGPoint(x: 0, y: isBottom ? shown.maxY - depth : depth), options: [])
    }

    private func draw(_ digit: Int, in cell: CGRect, _ font: CTFont, _ color: CGColor, _ context: CGContext) {
        let text = Self.line("\(digit)", font, color)
        write(text.line, x: cell.midX - text.width / 2, baseline: cell.maxY - margin, context)
    }

    private func drawWeekday(_ weekday: Int, _ context: CGContext) {
        let text = Self.line(weekdays[weekday - 1], dateFont, ink.color)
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
        return Self.canvas(bounds, scale: scale) { context in
            drawPhoto(context)
            for (digit, cell) in zip(moment.digits, cells) { draw(digit, in: cell, font, ink.color, context) }
            drawWeekday(moment.weekday, context)
            let day = Self.line("\(moment.day)", dateFont, ink.color)
            write(day.line, x: date.align == 0 ? dayBox.minX : dayBox.midX - day.width / 2, baseline: dateBaseline, context)
        }.makeImage()!
    }

    // MARK: - The file for the band

    // The picture in its list of faces: 126 x 238 on a Band 10, 250 x 250 in faces for 466 x 466
    private var thumbnail: CGRect {
        let part = screen.isRound ? CGSize(width: 250.0 / 466, height: 250.0 / 466) : CGSize(width: 126.0 / 194, height: 238.0 / 368)
        return CGRect(x: 0, y: 0, width: (bounds.width * part.width).rounded(), height: (bounds.height * part.height).rounded())
    }

    func file(title: String) -> [UInt8] {
        let (font, thin, _) = digitFont
        let counts = [3, 10, 6, 10]
        var pictures: [FaceFile.Picture] = []
        func add(_ picture: FaceFile.Picture) -> Int {
            pictures.append(picture)
            return pictures.count
        }

        // 001 is the one in the band's list of faces
        let small = preview(), list = thumbnail
        _ = add(Self.picture(Self.canvas(list, scale: 1) { context in
            context.translateBy(x: 0, y: list.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(small, in: list)
        }))
        let ground = Self.canvas(bounds, scale: 1, drawPhoto)
        let background = add(Self.picture(ground))
        let groundImage = ground.makeImage()!
        // Pixel by pixel what is in the background, so that no piece stands out
        func drawGround(_ context: CGContext) {
            context.saveGState()
            context.interpolationQuality = .none
            context.translateBy(x: 0, y: bounds.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(groundImage, in: bounds)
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
        let day = FaceFile.text(0, x: Int(box.minX), y: Int(box.minY), width: Int(box.width), height: Int(box.height), font: date.font, align: date.align,
                                value: FaceFile.Value.day, color: ink.bytes, mode: .normal)
        return FaceFile.make(title: title, screen: screen.code ?? "", elements: [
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
