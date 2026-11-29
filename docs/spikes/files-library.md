# Spike: RAWs in Files to Photos (M5.0)

**Question.** Can a photo edited in a folder in Files go into Photos as a new asset with our edit already attached, in one change request, so Photos shows the edit and LightEditor reopens it? Does that work for a RAW+JPEG pair?

**How.** `-FilesToPhotosSpike <folder>` (Debug builds, `App/Shared/FilesToPhotosSpike.swift`) copies `DSC04921.ARW` and `DSCF2030.raf` from `Fixtures/` into a temporary folder, writes a JPEG from the RAF's preview to make a pair, and opens the folder as a `FilesLibrary`. For each photo it renders an edit (exposure +0.7, a border), calls `PhotoKitLibrary.addEditablePhoto`, then reads the asset back through PhotoKit and `PhotoKitLibrary.beginEditing`. Finally it adds an edited copy with `addPhoto`. Run on a throwaway iPhone 18 Pro simulator (iOS 27.0), with Photos access granted through `simctl privacy`, on 2026-11-29.

**Results.**

- `PHContentEditingOutput(placeholderForCreatedAsset:)` set as the creation request's `contentEditingOutput` works in one `performChanges`. Each new asset is edited (`hasAdjustments`), with resources `.photo`, `.adjustmentData`, `.fullSizePhoto` (our HEIC) and, for the pair, `.alternatePhoto`:
  - ARW alone: `1:DSC04921.ARW, 7:Adjustments.plist, 5:FullSizeRender.heic`
  - RAF + JPEG: `1:DSCF2030.JPG, 7:Adjustments.plist, 5:FullSizeRender.heic, 4:DSCF2030.RAF`
- LightEditor reopens both with the identical recipe (output settings included), editing the RAW (`DSCF2030.RAF` for the pair).
- The edited copy arrives through `addPhoto`.
- The folder is unchanged: the only files in it are the photos.

**Still open (needs hardware).** Whether a bookmark to an SD card or USB drive on iPadOS resolves after replugging; coordinated sidecar writes on Dropbox and SMB; how the add-only Photos prompt reads on a device (the spike pre-granted full access); `NSIsRelatedItemType` for M5.5.
