//
//  LibraryView.swift
//  Prism
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: GameLibrary
    @EnvironmentObject private var keys: KeyStore
    @ObservedObject private var importer = ImportService.shared

    @State private var path = NavigationPath()
    @State private var picker: PickerKind?
    @State private var renaming: GameTitle?
    @State private var renameText = ""
    @State private var pendingDeletion: GameTitle?

    private let columns = [GridItem(.adaptive(minimum: 168, maximum: 240), spacing: 18)]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header

                    if importer.isImporting {
                        importProgress
                    }

                    if library.games.isEmpty {
                        emptyState
                    } else {
                        grid
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 32)
            }
            .refreshable {
                await library.rescan()
            }
            .background(background)
            .navigationTitle("Library")
            .toolbar { toolbarContent }
            .navigationDestination(for: GameTitle.self) { game in
                EmulatorView(game: game)
            }
            .sheet(item: $picker) { kind in
                switch kind {
                case .keys:
                    DocumentPicker(contentTypes: [.plainText, .data]) { urls in
                        Task { await keys.importKeys(from: urls) }
                    }
                default:
                    DocumentPicker(contentTypes: kind.contentTypes) { urls in
                        Task { await ImportService.shared.importGames(from: urls, into: library) }
                    }
                }
            }
            .alert("Rename Game", isPresented: Binding(
                get: { renaming != nil },
                set: { newValue in if !newValue { renaming = nil } }
            )) {
                TextField("Title", text: $renameText)
                Button("Save") {
                    if let game = renaming { library.rename(game, to: renameText) }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
            .alert("Import problem", isPresented: Binding(
                get: { importError != nil },
                set: { newValue in
                    if !newValue {
                        importer.lastError = nil
                        library.lastError = nil
                    }
                }
            )) {
                Button("OK", role: .cancel) {
                    importer.lastError = nil
                    library.lastError = nil
                }
            } message: {
                Text(importError ?? "")
            }
            .confirmationDialog("Delete this game?",
                                isPresented: Binding(
                                    get: { pendingDeletion != nil },
                                    set: { newValue in if !newValue { pendingDeletion = nil } }
                                ),
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let game = pendingDeletion { library.delete(game) }
                    pendingDeletion = nil
                }
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
            } message: {
                Text("The ROM file, its save data and its artwork will be removed from this device.")
            }
        }
    }

    private var importError: String? {
        importer.lastError ?? library.lastError
    }

    // MARK: - Sections

    private var background: some View {
        LinearGradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.09),
                                Color(red: 0.02, green: 0.02, blue: 0.04)],
                       startPoint: .top,
                       endPoint: .bottom)
            .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 12) {
            statPill(title: "\(library.games.count)", caption: "games")
            statPill(title: ByteCountFormatter.string(fromByteCount: library.totalStorageUsed(),
                                                      countStyle: .file),
                     caption: "on device")
            Spacer()
            keysBadge
        }
        .padding(.top, 8)
    }

    private func statPill(title: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(.headline, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.06)))
    }

    private var keysBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: keys.files.isEmpty ? "key.slash" : "key.fill")
                .font(.caption.weight(.bold))
            Text(keys.files.isEmpty ? "No keys" : "\(keys.files.count) keys")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .foregroundStyle(keys.files.isEmpty ? Color.orange : Color.green)
        .onTapGesture { picker = .keys }
    }

    private var importProgress: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(importer.statusText)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
            ProgressView(value: importer.progress)
                .tint(.cyan)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(0.06)))
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(library.sortedGames) { game in
                NavigationLink(value: game) {
                    GameCard(game: game)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        path.append(game)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    Button {
                        renameText = game.title
                        renaming = game
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        pendingDeletion = game
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.white.opacity(0.45))
            Text("No games yet")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Import your own .3ds, .cia, .nsp, .xci or .nds files from the Files app, or copy them into On My iPhone › Prism › Games — Prism picks them up automatically. It never downloads titles.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: 320)
            Button {
                picker = .allGames
            } label: {
                Label("Import Games", systemImage: "plus.circle.fill")
                    .font(.callout.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            Menu {
                Button {
                    picker = .threeDS
                } label: {
                    Label("Import 3DS Games", systemImage: "rectangle.split.2x1")
                }
                Button {
                    picker = .dsGames
                } label: {
                    Label("Import DS Games", systemImage: "rectangle.split.2x1")
                }
                Button {
                    picker = .switchGames
                } label: {
                    Label("Import Switch Games", systemImage: "gamecontroller")
                }
                Button {
                    picker = .allGames
                } label: {
                    Label("Import Any Game File", systemImage: "square.and.arrow.down")
                }
                Button {
                    library.rescanDisk()
                } label: {
                    Label("Scan Games Folder", systemImage: "arrow.clockwise")
                }
                Divider()
                Button {
                    picker = .keys
                } label: {
                    Label("Import Keys", systemImage: "key")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.bold))
            }
        }
    }
}

// MARK: - Picker kinds

extension LibraryView {
    enum PickerKind: String, Identifiable {
        case threeDS, dsGames, switchGames, allGames, keys

        var id: String { rawValue }

        var contentTypes: [UTType] {
            switch self {
            case .threeDS: return UTType.threeDSROMs
            case .dsGames: return UTType.dsROMs
            case .switchGames: return UTType.switchROMs
            case .allGames: return UTType.allROMTypes
            case .keys: return [.plainText, .data]
            }
        }
    }
}

// MARK: - Card

struct GameCard: View {
    let game: GameTitle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                artwork
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 1))

                platformBadge
                    .padding(10)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(game.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text("\(game.formattedSize) · \(game.formattedPlayTime)")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let image = GameArtwork.cachedImage(for: game) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                LinearGradient(colors: [game.platform.accentColor.opacity(0.65), .black],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                Text(String(game.title.prefix(2)).uppercased())
                    .font(.system(size: 44, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    private var platformBadge: some View {
        Text(game.platform.rawValue)
            .font(.caption2.weight(.heavy))
            .foregroundStyle(.black)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(game.platform.badgeColor))
    }
}
