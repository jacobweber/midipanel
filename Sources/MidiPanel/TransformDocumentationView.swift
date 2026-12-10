import AppKit
import SwiftUI
import WebKit

struct TransformDocumentationView: View {
    let onDone: () -> Void

    @State private var html: String?
    @State private var loadingError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Transform Documentation")
                        .font(.system(size: 15, weight: .semibold))
                    Text("MIDI TRANSFORM GUIDE")
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onDone) {
                    Label("Done", systemImage: "xmark")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done with transform documentation")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            Group {
                if let html {
                    TransformHTMLView(html: html)
                } else if let loadingError {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                        Text("Unable to load transform documentation")
                            .font(.headline)
                        Text(loadingError)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                } else {
                    ProgressView("Loading documentation…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.regularMaterial)
        .task {
            loadDocumentation()
        }
    }

    private func loadDocumentation() {
        do {
            #if SWIFT_PACKAGE
            let resourceBundle = Bundle.module
            #else
            let resourceBundle = Bundle.main
            #endif
            guard let url = resourceBundle.url(forResource: "TransformDocumentation", withExtension: "html") else {
                throw TransformDocumentationError.missingResource
            }
            html = try String(contentsOf: url, encoding: .utf8)
        } catch {
            loadingError = error.localizedDescription
            NSLog("MidiPanel: unable to load transform documentation: %@", error.localizedDescription)
        }
    }
}

private struct TransformHTMLView: NSViewRepresentable {
    let html: String

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.underPageBackgroundColor = .windowBackgroundColor
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}

private enum TransformDocumentationError: LocalizedError {
    case missingResource

    var errorDescription: String? {
        "The documentation file is missing from the app resources."
    }
}
