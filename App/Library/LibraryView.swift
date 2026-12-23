import EditorCore
import SwiftUI

/// A thumbnail from the library, or the pending render from a running bulk edit.
struct AssetThumbnail: View {
    let app: AppModel
    let asset: PhotoAsset
    let side: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    @State private var loadedAssetID: String?
    /// True while showing a low-resolution stand-in and waiting for the sharp tile.
    @State private var isDegraded = false

    var body: some View {
        // The color sets the size; the image fills it without ever growing the
        // view (and its hit area) past the cell.
        Theme.panelRaised
            .overlay {
                if let pending = app.pendingThumbnails[asset.id] {
                    Image(decorative: pending, scale: 1).resizable().scaledToFill()
                } else if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                }
            }
            .overlay {
                if app.pendingThumbnails[asset.id] == nil && isDegraded {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .padding(6)
                        .background(.black.opacity(0.45), in: Circle())
                        .accessibilityLabel("Loading sharp thumbnail")
                        .accessibilityIdentifier("thumbnail.loading")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if app.pendingThumbnails[asset.id] != nil {
                    ProgressView().controlSize(.small).padding(4)
                        .accessibilityLabel("Saving the new look")
                        .accessibilityIdentifier("thumbnail.pending")
                }
            }
            .clipped()
            .contentShape(Rectangle())
        // Keyed to the photo and its edit: a change to another photo, or a library
        // change that touched nothing here, never fetches this thumbnail again.
        .task(id: asset.thumbnailKey) {
            if loadedAssetID != asset.id {
                image = nil
                loadedAssetID = asset.id
            }
            isDegraded = false
            let pixels = side * displayScale
            let size = CGSize(width: pixels, height: pixels)
            for await update in app.library.thumbnails(for: asset, pixelSize: size) {
                image = update.image
                isDegraded = update.isDegraded
            }
        }
    }
}

/// The library grid with album switching, multi-select and bulk paste.
struct LibraryView: View {
    @Bindable var app: AppModel
    let onOpen: (PhotoAsset) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @Environment(\.interfaceTheme) private var interfaceTheme
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var pasting = false
    @State private var adjusting = false
    @State private var presetPicking = false
    @State private var importing = false
    @State private var addingFolder = false
    @State private var exporting = false
    @State private var showingDevices = false
    @State private var showingSettings = false

    private var columns: [GridItem] {
        #if os(iOS)
        if verticalSizeClass == .compact {
            return [GridItem(.adaptive(minimum: 110), spacing: 2)]
        }
        #endif
        if sizeClass == .compact {
            return Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)
        }
        return [GridItem(.adaptive(minimum: 150), spacing: 2)]
    }

    private var isCompactHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        ScrollView {
            RemoteBanner(remote: app.remote)
            if let clip = app.clipboard {
                HStack {
                    Label("Copied: \((clip.sourceName as NSString).deletingPathExtension)", systemImage: "doc.on.clipboard")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Theme.panelRaised, in: Capsule())
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityIdentifier("library.copiedChip")
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
            LazyVGrid(columns: columns, spacing: 2) {
                // Captured, so a grid cell built for the old list never indexes a new,
                // shorter one (e.g. after switching libraries).
                let assets = app.assets
                ForEach(0..<assets.count, id: \.self) { index in
                    let asset = assets[index]
                    tile(asset, index: index)
                }
            }
            if app.assets.count == 0 {
                ContentUnavailableView("No photos", systemImage: "photo.on.rectangle", description: Text(app.filesLibrary != nil
                    ? "Add RAW photos to “\(app.library.displayName)” in the Files app to edit them here."
                    : "Import RAW photos into \(app.library.displayName) to edit them here."))
                    .padding(.top, 80)
            }
        }
        .background(Theme.ground)
        .navigationTitle(selecting ? (selection.isEmpty ? "Select Photos" : "\(selection.count) Selected") : app.album.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { toolbar }
        .sheet(isPresented: $showingDevices) { DevicesSheet(remote: app.remote) }
        .sheet(isPresented: $showingSettings) { SettingsSheet() }
        .safeAreaInset(edge: .bottom) {
            if selecting { selectionBar }
        }
        .overlay(alignment: .bottom) { ToastView(message: app.toast).padding(.bottom, 80) }
        .animation(.default, value: app.toast)
        .sheet(isPresented: $pasting) {
            if let clip = app.clipboard {
                PasteSheet(clip: clip, count: selection.count) { groups, mode in
                    app.bulkApply(.paste(clip, groups: groups, mode: mode), to: selectedAssets, label: "Pasting edits to \(selection.count) photos")
                    endSelection()
                }
                .frame(minWidth: isCompactHeight ? nil : 420, minHeight: isCompactHeight ? nil : 480)
            }
        }
        .sheet(isPresented: $adjusting) {
            BulkAdjustSheet(count: selection.count) { values, mode in
                app.bulkApply(.values(values, mode: mode), to: selectedAssets, label: "Editing \(selection.count) photos")
                endSelection()
            }
            .frame(minWidth: isCompactHeight ? nil : 420, minHeight: isCompactHeight ? nil : 560)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty { app.importFiles(urls) }
        }
        .background {
            // A second importer, on its own view: SwiftUI honors one per view.
            Color.clear.fileImporter(isPresented: $addingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { app.addFolder(url) }
            }
        }
        .sheet(isPresented: $exporting) {
            BulkExportSheet(app: app, assets: selectedAssets) { endSelection() }
                .frame(minWidth: isCompactHeight ? nil : 420, minHeight: isCompactHeight ? nil : 520)
        }
        .onChange(of: app.addFolderRequested) { if app.addFolderRequested { app.addFolderRequested = false; addingFolder = true } }
        .confirmationDialog("Apply preset", isPresented: $presetPicking) {
            Button("Each photo’s camera look") {
                app.bulkApply(.cameraLook(amount: 1), to: selectedAssets, label: "Applying camera looks to \(selection.count) photos")
                endSelection()
            }
            ForEach(app.presets) { preset in
                Button(preset.name) {
                    app.bulkApply(.preset(preset, amount: 1), to: selectedAssets, label: "Applying “\(preset.name)” to \(selection.count) photos")
                    endSelection()
                }
            }
        }
    }

    private var selectedAssets: [PhotoAsset] {
        let assets = app.assets
        return (0..<assets.count).map { assets[$0] }.filter { selection.contains($0.id) }
    }

    private func endSelection() {
        selecting = false
        selection = []
    }

    private func tile(_ asset: PhotoAsset, index: Int) -> some View {
        let selected = selection.contains(asset.id)
        return Button {
            if selecting {
                if selected { selection.remove(asset.id) } else { selection.insert(asset.id) }
            } else {
                onOpen(asset)
            }
        } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { AssetThumbnail(app: app, asset: asset, side: 140) }
                .clipped()
                .contentShape(Rectangle())
                .overlay(alignment: .bottomTrailing) {
                    if selecting {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(selected ? Theme.onAccent : .white, selected ? Theme.accent : .clear)
                            .shadow(radius: 2)
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if asset.hasAdjustments && !selecting {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption2)
                            .padding(4)
                            .background(.black.opacity(0.45), in: Circle())
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                }
                .opacity(selecting && !selected ? 0.85 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Photo \(index + 1)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("library.photo.\(index)")
        .contextMenu {
            Button("Open", systemImage: "slider.horizontal.3") { onOpen(asset) }
            if let clip = app.clipboard {
                Button("Paste edits", systemImage: "doc.on.clipboard") {
                    app.bulkApply(.paste(clip, groups: PasteGroup.defaultSelection, mode: .set), to: [asset], label: "Pasting edits")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { endSelection() }
                    .accessibilityIdentifier("library.cancelSelect")
            }
            ToolbarItem(placement: .primaryAction) {
                Button(selection.count == app.assets.count ? "Deselect All" : "Select All") {
                    if selection.count == app.assets.count {
                        selection = []
                    } else {
                        let assets = app.assets
                        selection = Set((0..<assets.count).map { assets[$0].id })
                    }
                }
                .accessibilityIdentifier("library.selectAll")
            }
        } else {
            #if os(iOS)
            ToolbarItem(placement: .topBarLeading) { albumMenu }
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") { showingSettings = true }
                    .accessibilityIdentifier("library.settings")
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                JobTrayPill(jobs: app.jobs)
                    .environment(\.interfaceTheme, interfaceTheme)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Devices", systemImage: "ipad.and.iphone") { showingDevices = true }
                    .accessibilityIdentifier("library.devices")
            }
            ToolbarItem(placement: .primaryAction) {
                // Folders are managed in Files; nothing is copied into them.
                Button("Import", systemImage: "square.and.arrow.down.on.square") { importing = true }
                    .disabled(app.remoteLibrary != nil || app.filesLibrary != nil)
                    .accessibilityIdentifier("library.import")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Select") { selecting = true }
                    .disabled(app.assets.count == 0)
                    .accessibilityIdentifier("library.select")
            }
        }
    }

    private var albumMenu: some View {
        Menu {
            Picker("Album", selection: $app.album) {
                ForEach(app.albums) { album in
                    Label(album.title, systemImage: album.systemImage).tag(album)
                }
            }
            if app.remoteLibrary == nil {
                Section("Libraries") {
                    LibraryChoices(app: app) { addingFolder = true }
                }
            }
        } label: {
            Label("Albums", systemImage: "rectangle.stack")
        }
        .accessibilityIdentifier("library.albums")
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Button("Paste", systemImage: "doc.on.clipboard") { pasting = true }
                .disabled(selection.isEmpty || app.clipboard == nil)
                .accessibilityIdentifier("library.paste")
            Button("Adjust", systemImage: "slider.horizontal.3") { adjusting = true }
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("library.adjust")
            Button("Preset", systemImage: "camera.filters") { presetPicking = true }
                .disabled(selection.isEmpty)
            Button("Export", systemImage: "square.and.arrow.up") { exporting = true }
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("library.export")
            Spacer()
            Button("Reset", systemImage: "arrow.counterclockwise", role: .destructive) {
                app.bulkApply(.reset, to: selectedAssets, label: "Resetting \(selection.count) photos")
                endSelection()
            }
            .themedDestructive()
            .disabled(selection.isEmpty)
        }
        .labelStyle(.titleAndIcon)
        .padding()
        .themedBarBackground()
    }
}

/// First-run access request.
struct AccessView: View {
    let app: AppModel
    @State private var showingDevices = false
    @State private var showingSettings = false
    @State private var addingFolder = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 56))
                        .foregroundStyle(Theme.accent)
                    Text("LightEditor").font(.largeTitle.bold())
                    Text("Your photos stay in \(app.library.displayName). Edits are saved non-destructively alongside the originals, and iCloud Photos syncs them to your other devices.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: 420)
                    if app.authorization == .denied {
                        Text("Access is turned off. Allow it in Settings › Privacy › Photos.")
                            .themedDestructive()
                    } else {
                        Button("Allow Photos Access") { Task { await app.requestAccess() } }
                            .buttonStyle(AccentButtonStyle())
                            .accessibilityIdentifier("access.allow")
                    }
                    Button("Edit Photos on Another Device…", systemImage: "ipad.and.iphone") { showingDevices = true }
                        .accessibilityIdentifier("access.devices")
                    Button("Edit RAWs in a Folder…", systemImage: "folder") { addingFolder = true }
                        .accessibilityIdentifier("access.addFolder")
                    ForEach(app.locations) { location in
                        Button("Open “\(location.name)”", systemImage: "folder") { app.open(location) }
                    }
                    Button("About and Licenses") { showingSettings = true }
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("access.settings")
                }
                .padding()
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .sheet(isPresented: $showingDevices) { DevicesSheet(remote: app.remote) }
        .sheet(isPresented: $showingSettings) { SettingsSheet() }
        .fileImporter(isPresented: $addingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { app.addFolder(url) }
        }
        .background(Theme.ground)
    }
}

/// Photos and the folders added from Files, to switch the library, plus Add Folder.
/// Used in the iPhone and iPad album menu and the Mac sidebar.
struct LibraryChoices: View {
    let app: AppModel
    let addFolder: () -> Void

    var body: some View {
        Button {
            if app.filesLibrary != nil { app.useLocalLibrary() }
        } label: {
            Label(app.photosLibrary.displayName, systemImage: app.filesLibrary == nil ? "checkmark" : "photo.on.rectangle")
        }
        .accessibilityIdentifier("library.usePhotos")
        ForEach(app.locations) { location in
            Button {
                if app.currentLocationID != location.id { app.open(location) }
            } label: {
                Label(location.name, systemImage: app.currentLocationID == location.id ? "checkmark" : "folder")
            }
            .contextMenu {
                Button("Remove Folder", systemImage: "folder.badge.minus", role: .destructive) { app.remove(location) }
            }
            .accessibilityIdentifier("library.folder.\(location.name)")
        }
        if let current = app.locations.first(where: { $0.id == app.currentLocationID }) {
            Button("Remove “\(current.name)”", systemImage: "folder.badge.minus", role: .destructive) { app.remove(current) }
        }
        Button("Add Folder…", systemImage: "folder.badge.plus", action: addFolder)
            .accessibilityIdentifier("library.addFolder")
    }
}

/// Exports edited copies of a selection: to Photos, to a folder, or to share; for a
/// folder in Files also into Photos as editable photos. Never the RAWs or their edits.
struct BulkExportSheet: View {
    let app: AppModel
    let assets: [PhotoAsset]
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportFormat") private var format: ExportFormat = .jpeg
    @AppStorage("exportMegapixels") private var megapixels: Double = 0
    @AppStorage("exportQuality") private var quality: Double = 0.9
    @State private var choosingFolder = false
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var options: ExportOptions {
        ExportOptions(format: format, maxMegapixels: megapixels == 0 ? nil : megapixels, quality: quality)
    }
    private var assetIDs: [String] { assets.map(\.id) }
    private var activeShare: AppModel.BatchShare? {
        guard let share = app.batchShare, share.assetIDs == assetIDs, share.options == options else { return nil }
        return share
    }
    private var shared: [URL] { activeShare?.urls ?? [] }
    private var working: Bool { activeShare?.isWorking ?? false }
    private var errorMessage: String? { activeShare?.errorMessage }
    private var noun: String { assets.count == 1 ? "1 Photo" : "\(assets.count) Photos" }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Picker("Format", selection: $format) {
                        ForEach(ExportFormat.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Size", selection: $megapixels) {
                        Text("Full size").tag(0.0)
                        ForEach(ExportSizing.megapixelPresets, id: \.self) { Text("Up to \(Int($0)) MP").tag($0) }
                    }
                    HStack {
                        Text("Quality")
                        Slider(value: $quality, in: 0.5...1, step: 0.05)
                        Text("\(Int((quality * 100).rounded()))%").monospacedDigit().foregroundStyle(Theme.textSecondary)
                    }
                    Section {
                        Button("Save \(noun) to \(app.remoteLibrary?.displayName ?? app.photosLibrary.displayName)", systemImage: "photo.badge.plus") {
                            app.export(assets, options: options, to: .photos)
                            finish()
                        }
                        .accessibilityIdentifier("bulkExport.photos")
                        if app.remoteLibrary == nil {
                            Button("Save \(noun) to a Folder…", systemImage: "folder") { choosingFolder = true }
                                .accessibilityIdentifier("bulkExport.folder")
                        }
                        if !shared.isEmpty {
                            ShareLink(items: shared) { Label("Share \(noun)", systemImage: "square.and.arrow.up") }
                                .accessibilityIdentifier("bulkExport.shareNow")
                        } else {
                            Button {
                                share()
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Label(working ? (activeShare?.detail ?? "Rendering…") : "Export to Share…", systemImage: "square.and.arrow.up")
                                        Spacer()
                                        if working { ProgressView() }
                                    }
                                    if working, let progress = activeShare?.progress, progress > 0 {
                                        ProgressView(value: progress).tint(Theme.accent)
                                    }
                                }
                            }
                            .disabled(working)
                            .accessibilityIdentifier("bulkExport.share")
                        }
                    } footer: {
                        Text("Only the edited photos are exported, never the RAWs or their edits.")
                    }
                    if app.filesLibrary != nil, app.photosLibrary is any EditablePhotoImport {
                        Section {
                            Button("Add \(noun) to \(app.photosLibrary.displayName), Editable", systemImage: "plus.rectangle.on.rectangle") {
                                app.export(assets, options: options, to: .editableInPhotos)
                                finish()
                            }
                            .accessibilityIdentifier("bulkExport.editable")
                        } footer: {
                            Text("Adds the RAWs with their edits to \(app.photosLibrary.displayName), where you can keep editing them. The files here stay as they are.")
                        }
                    }
                    if let errorMessage { Text(errorMessage).themedDestructive() }
                }
                .themedListRows()
            }
            .themedSheetList()
            .navigationTitle("Export \(noun)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    app.export(assets, options: options, to: .folder(url))
                    finish()
                }
            }
            .onChange(of: options) {
                if app.batchShare?.isWorking == false { app.batchShare = nil }
            }
        }
        .themedSheetSurface()
        .presentationDetents(detents)
    }

    private var detents: Set<PresentationDetent> {
        #if os(iOS)
        verticalSizeClass == .compact ? [.large] : [.medium, .large]
        #else
        [.medium, .large]
        #endif
    }

    private func finish() {
        onDone()
        dismiss()
    }

    private func share() {
        _ = app.export(assets, options: options, to: .share)
    }
}

