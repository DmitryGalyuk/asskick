import CoreTransferable
import Foundation
import UniformTypeIdentifiers

extension Int64: @retroactive Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(
            exporting: { String($0) },
            importing: { rawValue in
                guard let parsed = Int64(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return parsed
            }
        )
    }
}
