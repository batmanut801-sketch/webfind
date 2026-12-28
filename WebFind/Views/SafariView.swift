import SafariServices
import SwiftUI

/// Shows a page in the in-app browser (SFSafariViewController).
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    init(urlString: String) {
        self.url = URL(string: urlString) ?? URL(string: "about:blank")!
    }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.preferredControlTintColor = .systemIndigo
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
