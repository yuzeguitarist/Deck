import AppIntents

struct RuntimeBoundIntent: AppIntent {
    static var title: LocalizedStringResource = "Metadata probe"

    @Parameter(title: "Parameter", default: 11)
    var retainedParameter: Int

    func perform() async throws -> some IntentResult {
        .result()
    }
}
