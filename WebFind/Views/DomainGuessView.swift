import SwiftUI
import WebFindCore

/// "Guess domains from words": builds likely domain names from typed words,
/// checks them with the AdGuard DoH resolver only, and crawls the ones that
/// look like real sites. No search engine or outside index is used.
struct DomainGuessView: View {
    @EnvironmentObject private var model: AppModel
    @State private var wordsInput = ""
    @State private var customEndingsDraft = ""
    @State private var endingsLoaded = false

    private var candidates: [DomainCandidate] {
        DomainGuesser.candidates(
            forWords: wordsInput,
            limit: model.settings.guessCandidateLimit,
            customTLDs: model.settings.customTLDs
        )
    }

    private var endingsText: String {
        DomainGuesser.effectiveTLDs(custom: model.settings.customTLDs)
            .map { "." + $0 }
            .joined(separator: ", ")
    }

    var body: some View {
        List {
            inputSection
            runSection
            resultsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Guess domains from words")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.settings.guessCandidateLimit) { _, newValue in
            let fixed = DomainGuesser.normalizedLimit(newValue)
            if fixed != newValue { model.settings.guessCandidateLimit = fixed }
        }
        .onAppear {
            if !endingsLoaded {
                customEndingsDraft = model.settings.customTLDs.map { "." + $0 }.joined(separator: ", ")
                endingsLoaded = true
            }
        }
    }

    // MARK: - Input

    private var inputSection: some View {
        Section {
            TextField("Words, for example utah solar", text: $wordsInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .disabled(model.isGuessing)
            HStack {
                Text("Candidate limit")
                Spacer()
                TextField("\(DomainGuesser.defaultCandidateLimit)", value: $model.settings.guessCandidateLimit, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .disabled(model.isGuessing)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Custom domain endings (optional)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("For example .ai, .app, .xyz, co.uk", text: $customEndingsDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .disabled(model.isGuessing)
            }
            Text("Endings used: \(endingsText) — \(DomainGuesser.effectiveTLDs(custom: model.settings.customTLDs).count) in all.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(countText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Words, endings and limit")
        } footer: {
            Text("WebFind builds likely domain names from your words: joined (utahsolar.com), hyphenated (utah-solar.com), reversed (solarutah.com), with “the” and “my” prefixes. It tries the built-in endings .com, .net, .org, .io, .co and .us, then any custom endings you add here (up to \(DomainGuesser.maximumCustomTLDs), for example .ai, .app or co.uk). A leading dot is optional. Each candidate is checked with the AdGuard DoH resolver only. No search engine or outside index is used. The candidate limit is 1 to \(DomainGuesser.maximumCandidateLimit); the default is \(DomainGuesser.defaultCandidateLimit).")
        }
        .onChange(of: customEndingsDraft) { _, newValue in
            let parsed = DomainGuesser.parseTLDList(newValue)
            if parsed != model.settings.customTLDs {
                model.settings.customTLDs = parsed
            }
        }
    }

    private var countText: String {
        let count = candidates.count
        if count == 0 {
            return "Type words to see how many domain names will be checked."
        }
        return "Will check \(count) \(count == 1 ? "domain name" : "domain names") with DoH."
    }

    // MARK: - Run

    private var runSection: some View {
        Section {
            if model.isGuessing {
                Button(role: .destructive) {
                    model.stopGuess()
                } label: {
                    Label("Stop guess", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button {
                    model.startGuess(wordsInput: wordsInput)
                } label: {
                    Label("Check domains and crawl real sites", systemImage: "magnifyingglass.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(candidates.isEmpty || model.isCrawling)
            }
            if model.isCrawling && !model.isGuessing {
                Text("A crawl is running. Stop it on the Crawl tab before you guess domains.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(model.guessStatus)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Run")
        } footer: {
            Text("When a candidate resolves to a real site (it has an HTML title and is not a parked or for-sale page), WebFind adds it as a seed and crawls it with your normal crawler rules: depth, page cap, delay, user agent and robots.txt. Parked or empty pages are not crawled.")
        }
    }

    // MARK: - Results

    private var resultsSection: some View {
        Section {
            if model.guessResults.isEmpty {
                Text("Results appear here as each candidate is checked: the domain name, whether DoH found an address, and whether the page looks like a real site (has an HTML title) or a parked or empty page.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.guessResults) { result in
                    GuessResultRow(result: result)
                }
            }
        } header: {
            HStack {
                Text("Results")
                Spacer()
                Text("\(model.guessResults.count)")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct GuessResultRow: View {
    let result: GuessResult

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.host)
                    .font(.subheadline.weight(.medium))
                Text(result.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
    }

    private var symbol: String {
        switch result.outcome {
        case .realSite: return "checkmark.circle.fill"
        case .parked: return "parkingsign.circle"
        case .emptyPage: return "questionmark.circle"
        case .noAddress: return "xmark.circle"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch result.outcome {
        case .realSite: return .green
        case .parked: return .orange
        case .emptyPage: return .orange
        case .noAddress: return .secondary
        case .failed: return .red
        }
    }
}
