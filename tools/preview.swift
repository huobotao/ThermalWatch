// 渲染柱图预览 PNG（放大版，含标签）
import AppKit

func heat(_ c: Double) -> NSColor {
    switch c { case ..<50: return .systemGreen; case ..<70: return NSColor(calibratedRed:0.55,green:0.78,blue:0.2,alpha:1)
    case ..<80: return .systemYellow; case ..<90: return .systemOrange; default: return .systemRed }
}

// 样本：CPU 43% / GPU 5% / 温度 80° / 风扇 71%
let temp = 80.0
let tempNorm = max(0, min(1, (temp - 30)/65))
let bars: [(Double, NSColor, String)] = [
    (0.43, .systemBlue,  "CPU"),
    (0.05, .systemGreen, "GPU"),
    (tempNorm, heat(temp), "温"),
    (0.71, .systemTeal,  "扇"),
]

let scale: CGFloat = 14
let barW: CGFloat = 3.5*scale, gap: CGFloat = 2.0*scale, h: CGFloat = 15*scale
let labelH: CGFloat = 40
let w = CGFloat(bars.count)*barW + CGFloat(bars.count-1)*gap
let pad: CGFloat = 40
let img = NSImage(size: NSSize(width: w+pad*2, height: h+labelH+pad*2))
img.lockFocus()
// 背景模拟菜单栏深色
NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
NSBezierPath(rect: CGRect(x:0,y:0,width:img.size.width,height:img.size.height)).fill()
let font = NSFont.systemFont(ofSize: 26, weight: .medium)
for (i,b) in bars.enumerated() {
    let x = pad + CGFloat(i)*(barW+gap)
    let y = pad + labelH
    NSColor.tertiaryLabelColor.withAlphaComponent(0.3).setFill()
    NSBezierPath(roundedRect: CGRect(x:x,y:y,width:barW,height:h), xRadius:1.2*scale, yRadius:1.2*scale).fill()
    let v = max(0.06, min(1, b.0))
    b.1.setFill()
    NSBezierPath(roundedRect: CGRect(x:x,y:y,width:barW,height:h*CGFloat(v)), xRadius:1.2*scale, yRadius:1.2*scale).fill()
    // 标签
    let attr: [NSAttributedString.Key:Any] = [.font:font, .foregroundColor:NSColor.secondaryLabelColor]
    let str = NSAttributedString(string: b.2, attributes: attr)
    let sz = str.size()
    str.draw(at: NSPoint(x: x + barW/2 - sz.width/2, y: pad - 4))
}
img.unlockFocus()

let tiff = img.tiffRepresentation!
let rep = NSBitmapImageRep(data: tiff)!
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: "/tmp/柱图预览.png"))
print("ok")
