import Foundation
import SwiftUI

/// What the window says when the library is slow to load at launch.
///
/// Every film keeps its data beside it, so loading the library reads from the films' drives. macOS
/// asks "Shot Review would like to access files on a removable volume" again for every new build,
/// and that read waits on the answer: the window used to say "No films yet" meanwhile, with nothing
/// about the question it was waiting on.
struct LibraryStartupNotice: Equatable {
    let title: String
    let message: String
    let symbol: String

    /// How long loading may take before the notice shows. A library that loads at once never shows it.
    static let delay: Duration = .milliseconds(800)

    /// - Parameter driveNames: the drives the library's films are on (`LibraryVolumes`); empty when
    ///   they are all on the Mac's own disk.
    init(driveNames: [String]) {
        switch driveNames.count {
        case 0:
            title = "Loading your films…"
            message = "If macOS is asking whether Shot\u{00A0}Review can access a folder, click Allow."
            symbol = "film.stack"
        case 1:
            title = "Waiting for \u{201C}\(driveNames[0])\u{201D}"
            message = "Your films are on this drive. If macOS is asking whether Shot\u{00A0}Review can access files on it, click Allow."
            symbol = "externaldrive"
        default:
            title = "Waiting for \(driveNames.count) drives"
            let list = ListFormatter.localizedString(byJoining: driveNames)
            message = "Your films are on \(list). If macOS is asking whether Shot\u{00A0}Review can access files on them, click Allow."
            symbol = "externaldrive"
        }
    }
}

/// The detail area while the library loads: empty at first, then what it is waiting on.
struct LibraryStartupView: View {
    /// `nil` for the first moment of loading, so a library that loads at once shows no message.
    let notice: LibraryStartupNotice?

    var body: some View {
        VStack(spacing: Brand.Space.s16) {
            if let notice {
                Image(systemName: notice.symbol)
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(Brand.Colors.text2)
                    .accessibilityHidden(true)

                Text(notice.title)
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)

                Text(notice.message)
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)

                ProgressView()
                    .controlSize(.small)
                    .padding(.top, Brand.Space.s4)
                    .accessibilityLabel("Loading films")
            }
        }
        .padding(Brand.Space.s32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
