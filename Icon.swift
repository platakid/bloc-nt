import AppKit
for scale in [2,3] {
    let n = 60*scale, s = CGFloat(n)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
    NSColor(calibratedRed:0.99,green:0.98,blue:0.93,alpha:1).setFill()
    NSBezierPath(rect:NSRect(x:0,y:0,width:s,height:s)).fill()
    NSColor(calibratedRed:1,green:0.67,blue:0.18,alpha:1).setFill()
    NSBezierPath(rect:NSRect(x:0,y:s*0.72,width:s,height:s*0.28)).fill()
    for i in 0...2 {
        let line = NSBezierPath()
        let y = s*(0.56-CGFloat(i)*0.16)
        line.move(to:NSPoint(x:s*0.2,y:y))
        line.line(to:NSPoint(x:s*(i==2 ? 0.57 : 0.8),y:y))
        line.lineWidth = s*0.052
        line.lineCapStyle = .round
        NSColor(calibratedWhite:0.17,alpha:1).setStroke()
        line.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    let name = "AppIcon60x60@\(scale)x.png"
    try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent(name))
}
