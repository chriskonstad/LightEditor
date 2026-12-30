// Fills the white areas of a mask with the app's LaMa model, as Remove's LaMa engine
// does, for comparing against cloud fills. Throwaway spike tool.
//
//   swiftc -O lama.swift -o lama && ./lama <LaMa.mlmodelc> <crop.png> <mask.png> <out.png>
//
// The model runs at the package's "full" size, 1024×1024, as Remove's LaMa engine does;
// the output is 1024×1024.
import CoreML
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 5 else {
    FileHandle.standardError.write(Data("usage: lama.swift <LaMa.mlmodelc> <crop.png> <mask.png> <out.png>\n".utf8))
    exit(2)
}

func load(_ path: String) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("can't read \(path)") }
    return image
}

let modelURL = URL(fileURLWithPath: arguments[1])
let full = MLModelConfiguration()
full.functionName = "full"
// As in the app (`Inpainter.units`): the 1024 function returns noise on the Neural
// Engine, and on the Mac doesn't load with `.all` at all.
full.computeUnits = .cpuAndGPU
let model = try MLModel(contentsOf: modelURL, configuration: full)
let size = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint?.pixelsWide ?? 1024
let input = try MLDictionaryFeatureProvider(dictionary: [
    "image": try MLFeatureValue(cgImage: load(arguments[2]), pixelsWide: size, pixelsHigh: size, pixelFormatType: kCVPixelFormatType_32BGRA, options: nil),
    "mask": try MLFeatureValue(cgImage: load(arguments[3]), pixelsWide: size, pixelsHigh: size, pixelFormatType: kCVPixelFormatType_OneComponent8, options: nil),
])
guard let buffer = try model.prediction(from: input).featureValue(for: "output")?.imageBufferValue else { fatalError("no output") }

// Core ML leaves alpha at 0; render opaque through Core Image.
let image = CIImage(cvPixelBuffer: buffer).settingAlphaOne(in: CGRect(x: 0, y: 0, width: size, height: size))
let context = CIContext()
try context.writePNGRepresentation(of: image, to: URL(fileURLWithPath: arguments[4]), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
