import CoreTransferable
import SwiftUI

/// The original file from Photos, keeping its name (IMG_1234.MOV).
struct OriginalMovie: Transferable {
    let url: URL
    let filename: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let name = received.file.lastPathComponent
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let dst = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return OriginalMovie(url: dst, filename: name)
        }
    }
}
