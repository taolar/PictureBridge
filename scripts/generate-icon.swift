import AppKit
let directory=URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
func rounded(_ rect:NSRect,_ radius:CGFloat,_ color:NSColor){color.setFill();NSBezierPath(roundedRect:rect,xRadius:radius,yRadius:radius).fill()}
func draw(_ size:Int)->Data{
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
    let scale=NSAffineTransform();scale.scale(by:CGFloat(size)/1024);scale.concat()
    let teal=NSColor(calibratedRed:0.12,green:0.48,blue:0.49,alpha:1)
    rounded(NSRect(x:50,y:50,width:924,height:924),210,NSColor(calibratedRed:0.94,green:0.97,blue:0.96,alpha:1))
    rounded(NSRect(x:198,y:260,width:540,height:455),70,teal.withAlphaComponent(0.30))
    rounded(NSRect(x:275,y:337,width:550,height:430),70,teal)
    rounded(NSRect(x:311,y:373,width:478,height:358),42,.white)
    let mountain=NSBezierPath();mountain.move(to:NSPoint(x:335,y:400));mountain.line(to:NSPoint(x:475,y:576));mountain.line(to:NSPoint(x:564,y:470));mountain.line(to:NSPoint(x:633,y:555));mountain.line(to:NSPoint(x:766,y:400));mountain.close();teal.withAlphaComponent(0.68).setFill();mountain.fill()
    NSColor(calibratedRed:0.93,green:0.70,blue:0.33,alpha:1).setFill();NSBezierPath(ovalIn:NSRect(x:659,y:610,width:69,height:69)).fill()
    let cloud=NSBezierPath(roundedRect:NSRect(x:472,y:190,width:328,height:146),xRadius:73,yRadius:73)
    cloud.appendOval(in:NSRect(x:505,y:248,width:152,height:152));cloud.appendOval(in:NSRect(x:603,y:228,width:143,height:143))
    NSColor.white.setFill();cloud.fill()
    let arrow=NSBezierPath();arrow.lineWidth=28;arrow.lineCapStyle = .round;arrow.lineJoinStyle = .round
    arrow.move(to:NSPoint(x:631,y:224));arrow.line(to:NSPoint(x:631,y:326));arrow.move(to:NSPoint(x:586,y:284));arrow.line(to:NSPoint(x:631,y:330));arrow.line(to:NSPoint(x:676,y:284));teal.setStroke();arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using:.png,properties:[:])!
}
for base in [16,32,128,256,512]{for factor in [1,2]{let name="icon_\(base)x\(base)"+(factor==2 ? "@2x":"")+".png";try draw(base*factor).write(to:directory.appendingPathComponent(name))}}
