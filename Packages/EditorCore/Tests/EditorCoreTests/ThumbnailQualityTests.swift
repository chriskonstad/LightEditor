import CoreGraphics
import Foundation
import Photos
import Synchronization
import Testing
@testable import EditorCore

@Suite struct ThumbnailQualityTests {
    private static func blankImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    @Test func rejectsLowResStandInsFor280And168Requests() {
        let bigAsset = CGSize(width: 4032, height: 3024)
        let req280 = CGSize(width: 280, height: 280)
        // Anthony Robinson's report: 68 px and 120 px stand-ins for a 280 px request.
        #expect(!ThumbnailQuality.isSharpEnough(imageSize: CGSize(width: 68, height: 90), requested: req280, assetSize: bigAsset, isDegraded: true))
        #expect(!ThumbnailQuality.isSharpEnough(imageSize: CGSize(width: 68, height: 90), requested: req280, assetSize: bigAsset, isDegraded: false))
        #expect(!ThumbnailQuality.isSharpEnough(imageSize: CGSize(width: 120, height: 160), requested: req280, assetSize: bigAsset, isDegraded: false))
        // Sergio Albano's report: 80/90/96 px stand-ins for a 168 px request.
        let req168 = CGSize(width: 168, height: 168)
        for px in [80, 90, 96] {
            #expect(!ThumbnailQuality.isSharpEnough(imageSize: CGSize(width: px, height: px * 3 / 2), requested: req168, assetSize: CGSize(width: 4000, height: 6000), isDegraded: false))
        }
    }

    @Test func acceptsSharpThumbnailsAndSmallOriginals() {
        let req280 = CGSize(width: 280, height: 280)
        let bigAsset = CGSize(width: 4032, height: 3024)
        // Sharp aspectFill tile (280 × 373) is accepted once not degraded.
        #expect(ThumbnailQuality.isSharpEnough(imageSize: CGSize(width: 280, height: 373), requested: req280, assetSize: bigAsset, isDegraded: false))
        // Even a 280 px image is NOT final if PhotoKit explicitly flags it as degraded.
        #expect(!ThumbnailQuality.isSharpEnough(imageSize: CGSize(width: 280, height: 373), requested: req280, assetSize: bigAsset, isDegraded: true))
        // A legitimately tiny 100×100 photo is sharp at 100×100.
        #expect(ThumbnailQuality.isSharpEnough(imageSize: CGSize(width: 100, height: 100), requested: req280, assetSize: CGSize(width: 100, height: 100), isDegraded: false))
    }

    @Test func retriesWhenPhotosStopsAtStandInUntilSharpArrives() async {
        let req = CGSize(width: 280, height: 280)
        let assetSize = CGSize(width: 4032, height: 3024)
        let standIn68 = Self.blankImage(width: 68, height: 90)
        let standIn120 = Self.blankImage(width: 120, height: 160)
        let sharp280 = Self.blankImage(width: 280, height: 373)

        let attempts = Mutex<[ThumbnailQuality.AttemptPlan.Mode]>([])
        let updates = Mutex<[(width: Int, degraded: Bool)]>([])
        let unresolved = Mutex(false)

        let result = await ThumbnailQuality.run(
            requested: req,
            assetSize: assetSize,
            plans: ThumbnailQuality.plan(for: req, maxAttempts: 4),
            sleep: { _ in },
            attempt: { plan in
                let count = attempts.withLock { list -> Int in
                    list.append(plan.mode)
                    return list.count
                }
                return AsyncStream { continuation in
                    switch count {
                    case 1:
                        // Photos sends 68 px degraded, then stops with nil + no error.
                        continuation.yield(.init(image: standIn68, degraded: true))
                        continuation.yield(.init(image: nil, degraded: false))
                    case 2:
                        // Second attempt returns an undersized 120 px image with degraded=false.
                        continuation.yield(.init(image: standIn120, degraded: false))
                    default:
                        // Oversized high-quality retry succeeds with a sharp image.
                        continuation.yield(.init(image: sharp280, degraded: false))
                    }
                    continuation.finish()
                }
            },
            onUpdate: { update in
                updates.withLock { $0.append((update.image.width, update.isDegraded)) }
            },
            onUnresolved: { _, _, _ in
                unresolved.withLock { $0 = true }
            }
        )

        #expect(result?.width == 280)
        #expect(attempts.withLock { $0 } == [.opportunistic, .highQualityExact, .highQualityOversized])
        let recorded = updates.withLock { $0 }
        #expect(recorded.count == 3)
        #expect(recorded[0].width == 68 && recorded[0].degraded == true)
        #expect(recorded[1].width == 120 && recorded[1].degraded == true)
        #expect(recorded[2].width == 280 && recorded[2].degraded == false)
        #expect(!unresolved.withLock { $0 })
    }

    @Test func neverAcceptsStandInAsFinalWhenAllRetriesStayBlurry() async {
        let req = CGSize(width: 280, height: 280)
        let standIn68 = Self.blankImage(width: 68, height: 90)
        let updates = Mutex<[(width: Int, degraded: Bool)]>([])
        let unresolvedWidth = Mutex<Int?>(nil)

        let result = await ThumbnailQuality.run(
            requested: req,
            assetSize: CGSize(width: 4032, height: 3024),
            plans: ThumbnailQuality.plan(for: req, maxAttempts: 3),
            sleep: { _ in },
            attempt: { _ in
                AsyncStream { continuation in
                    continuation.yield(.init(image: standIn68, degraded: false))
                    continuation.finish()
                }
            },
            onUpdate: { update in
                updates.withLock { $0.append((update.image.width, update.isDegraded)) }
            },
            onUnresolved: { bestWidth, _, _ in
                unresolvedWidth.withLock { $0 = bestWidth }
            }
        )

        #expect(result == nil, "a 68 px stand-in must never be returned as the final sharp tile")
        #expect(unresolvedWidth.withLock { $0 } == 68)
        let recorded = updates.withLock { $0 }
        #expect(recorded.count == 1)
        #expect(recorded[0].width == 68 && recorded[0].degraded == true, "stays in loading/degraded state")
    }

    @Test func photoKitRetryOptionsRequestHighQualityExact() {
        let first = PhotoKitLibrary.thumbnailOptions(for: .opportunistic)
        #expect(first.deliveryMode == .opportunistic)
        #expect(first.isNetworkAccessAllowed)

        let retry = PhotoKitLibrary.thumbnailOptions(for: .highQualityExact)
        #expect(retry.deliveryMode == .highQualityFormat)
        #expect(retry.resizeMode == .exact)
        #expect(retry.isNetworkAccessAllowed)
    }
}
