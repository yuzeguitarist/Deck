// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Finds the model a person typed among the accounts' models.
nonisolated struct AIModelNameMatcher<Account: Hashable> {
    enum Match: Equatable {
        case found(Account, model: String)
        /// Several models fit equally well; their names.
        case ambiguous([String])
        case none
    }

    /// The accounts and what each offers, the one in use first.
    let accounts: [(account: Account, models: [AIModelInfo])]

    /// An exact id wins, then an exact name, then the only model whose id or name has every typed
    /// word in it. Upper and lower case are the same.
    func match(_ typed: String) -> Match {
        let wanted = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return .none }
        let all = accounts.flatMap { entry in entry.models.map { (entry.account, $0) } }
        if let exact = all.first(where: { $0.1.id.lowercased() == wanted }) ?? all.first(where: { $0.1.name.lowercased() == wanted }) {
            return .found(exact.0, model: exact.1.id)
        }
        let words = wanted.split { $0 == " " || $0 == "-" || $0 == "/" || $0 == "." }.map(String.init)
        let fitting = all.filter { _, model in
            let text = (model.id + " " + model.name).lowercased()
            return words.allSatisfy(text.contains)
        }
        // The account in use decides between accounts that offer the same.
        for entry in accounts {
            let here = fitting.filter { $0.0 == entry.account }
            if here.count == 1 { return .found(here[0].0, model: here[0].1.id) }
            if here.count > 1 { return .ambiguous(here.map(\.1.name)) }
        }
        return .none
    }
}
