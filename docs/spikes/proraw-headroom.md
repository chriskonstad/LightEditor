# ProRAW and highlight headroom

The question (M0.2 in `docs/MILESTONES.md`): can Apple's RAWs keep what's past white the way Sony and Fujifilm RAWs do (`HighlightHeadroom`)? For those cameras, `CIRAWFilter`'s plain decode is one per-channel curve of its extended-range decode (`extendedDynamicRangeAmount = 1`), so the app decodes with extended range and applies that curve. ProRAW and iPhone DNGs have used the plain decode until now.

**Answer, 2026-12-29: no.** With RAW 8 and RAW 9, the decoders the app uses for ProRAW, the plain decode includes a local tone map, and no per-pixel curve of the extended decode matches it. iPhone Bayer DNGs come close but don't match well enough either. Apple's RAWs keep the plain decode.

## What was measured

- **ProRAW:** an iPhone 16 Pro 48 MP ProRAW (DNG 1.6, linear, "Apple Embedded Color Profile"), a sunset with the sun in frame.
- **iPhone Bayer DNGs** (the kind third-party camera apps save): one from an iPhone 16 Pro (bright clouds), plus four from discuss.pixls.us: two from an iPhone 11, one from an iPhone 12 Pro and one from an iPhone 13 Pro Max.

The two iPhone 16 Pro photos are from the maintainer's library and aren't in the repo.

Each RAW was decoded at full size and downscaled to a 1200 px long edge, as `RawDecoder` does for ProRAW. That was done with every decoder version it supports, plain and with extended range. The comparison runs in linear Display P3 on the pixels the plain decode doesn't clip. Sony and Fujifilm pass `HighlightHeadroomTests` at a mean difference below 0.0025 with 99% of pixels within 0.015.

| RAW | Decoder | Mean | 99th percentile |
| --- | --- | --- | --- |
| ProRAW | 6.dng, 7.dng | 0.0001 | 0.0015 |
| ProRAW | 8.dng, 9.dng | 0.037 | 0.14 |
| ProRAW, local tone map off | 9.dng | 0.0011 | 0.025 |
| iPhone 16 Pro DNG | 9.dng | 0.0017 | 0.023 |
| iPhone 13 Pro Max DNG | 9.dng | 0.0012 | 0.022 |
| iPhone 12 Pro DNG | 9.dng | 0.0023 | 0.035 |
| iPhone 11 DNGs | 9.dng | 0.006–0.009 | 0.11–0.14 |

## Why ProRAW doesn't match

With RAW 8 and 9, a ProRAW has `isLocalToneMapSupported` on, with `localToneMapAmount` at 1 by default. RAW 6 and 7 don't support it, and with those the shoulder matches ProRAW as closely as it does Sony.

The local tone map is most of the look:

- With it turned off, the sunset's median luminance is 0.0012 instead of 0.108.
- It lifts the deepest shadows about 75 times, mid-tones 2 to 5 times, and near-white tones by 4%.
- At a given brightness, the lift varies by about 30% across the frame.

With extended range on, the decoder tone-maps differently: shadows come out 0.75 times as bright as in the plain decode, and highlights reach 2.2. Neither decode is a per-pixel function of the other, so one decode can't give both the plain look and the headroom.

With the local tone map off, the shoulder nearly fits (mean 0.0011). That rendering isn't what anyone expects from ProRAW, though.

The plain decode doesn't lose much here either. Apple's tone map already keeps most highlights under white: the sunset clips 0.34% of its pixels, all on the sun's disk, and the extended decode is flat there too (2.17 to 2.19), so there's nothing to recover.

## Why the Bayer DNGs don't

The iPhone Bayer DNGs have no local tone map, but each one's shoulder differs a little. At 0.9 in, the plain decode gives:

| iPhone 16 Pro | iPhone 13 Pro Max | iPhone 12 Pro | The curve, from Sony and Fujifilm |
| --- | --- | --- | --- |
| 0.852 | 0.862 | 0.833 | 0.866 |

In the iPhone 11 files, whole regions differ by more than 0.05, which isn't a misalignment: the best pixel shift is zero. Those regions are 4–7% of the frame.

The iPhone 16 Pro DNG would gain. Its plain decode clips 2.6% of the photo (the brightest clouds), and the extended decode holds 1.7 to 3.0 there, with detail. A shared curve would still shift the brightest unclipped tones by up to about 0.02 to 0.035 (2 to 5 steps of 8-bit near white), and much more in the iPhone 11 files. So the rule stays as it is: any RAW whose Make is Apple keeps the plain decode.

## If it's revisited

- **Two decodes.** Render the plain decode for the look and the extended decode for what's past white, then blend near white. This works for any RAW, but it costs about 1.7 times the decode. That was ruled out for every RAW in the 2026-12-29 Decisions log entry, and ProRAW's 48 MP decode is already the slowest.
- **A curve per Bayer DNG.** Fit the shoulder for each photo from its own two decodes. That needs both decodes once per photo, and it doesn't explain the iPhone 11 regions.
- **The measurement.** It's a scratch test, not in the repo: two `CIRAWFilter` decodes per decoder version, `HighlightHeadroom.apply` on the extended one, then the statistics above. To repeat it, copy `HighlightHeadroomTests.matchesThePlainDecode` and force `extendedDynamicRangeAmount = 1` on a second filter. `RawDecoder` skips the headroom for Apple RAWs, so that test alone compares the plain decode with itself.
