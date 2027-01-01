// Opens a model file the way any Mac app would and saves a picture of it.
// Use: swift preview.swift MODEL PICTURE
import AppKit
import Metal
import SceneKit

let arguments = CommandLine.arguments
let scene = try SCNScene(url: URL(fileURLWithPath: arguments[1]))
var count = 0
scene.rootNode.enumerateHierarchy { node, _ in
    for element in node.geometry?.elements ?? [] { count += element.primitiveCount }
}
print("faces:", count)
guard count > 0 else { fatalError("The model is empty") }
let (low, high) = scene.rootNode.boundingBox
let middle = SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, (low.z + high.z) / 2)
let size = max(high.x - low.x, max(high.y - low.y, high.z - low.z))
print("size:", high.x - low.x, high.y - low.y, high.z - low.z)
let eye = SCNNode()
eye.camera = SCNCamera()
eye.camera!.zNear = Double(size) / 100
eye.camera!.zFar = Double(size) * 20
eye.position = SCNVector3(middle.x + size * 0.9, middle.y + size * 0.5, middle.z + size * 1.5)
eye.look(at: middle)
scene.rootNode.addChildNode(eye)
scene.background.contents = NSColor(white: 0.2, alpha: 1)
let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
renderer.scene = scene
renderer.pointOfView = eye
renderer.autoenablesDefaultLighting = true
let picture = renderer.snapshot(atTime: 0, with: CGSize(width: 800, height: 800), antialiasingMode: .multisampling4X)
let bitmap = NSBitmapImageRep(data: picture.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
