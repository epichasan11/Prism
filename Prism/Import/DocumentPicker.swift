//
//  DocumentPicker.swift
//  Prism
//
//  Native Files.app import. The identifiers below must match
//  UTExportedTypeDeclarations in Info.plist.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    static let rom3DS = UTType(exportedAs: "com.prism.rom.3ds")
    static let romCIA = UTType(exportedAs: "com.prism.rom.cia")
    static let romNSP = UTType(exportedAs: "com.prism.rom.nsp")
    static let romXCI = UTType(exportedAs: "com.prism.rom.xci")
    static let romNDS = UTType(exportedAs: "com.prism.rom.nds")

    static let threeDSROMs: [UTType] = [.rom3DS, .romCIA]
    static let switchROMs: [UTType] = [.romNSP, .romXCI]
    static let dsROMs: [UTType] = [.romNDS]
    static let allROMTypes: [UTType] = [.rom3DS, .romCIA, .romNSP, .romXCI, .romNDS]
}

struct DocumentPicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    var allowsMultipleSelection: Bool = true
    let onResult: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // asCopy: false -> we get a security-scoped URL and copy it ourselves,
        // which lets us stream progress for multi-gigabyte Switch images.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onResult: onResult)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onResult: ([URL]) -> Void

        init(onResult: @escaping ([URL]) -> Void) {
            self.onResult = onResult
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onResult(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onResult([])
        }
    }
}
