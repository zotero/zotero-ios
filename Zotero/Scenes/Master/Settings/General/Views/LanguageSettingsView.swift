//
//  LanguageSettingsView.swift
//  Zotero
//
//  Created by Michal Rentka on 09.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI

// TODO: - Delete when iOS 16 support is dropped, see `AppLanguage.isSystemPickerAvailable`.
struct LanguageSettingsView: View {
    @EnvironmentObject var viewModel: ViewModel<GeneralSettingsActionHandler>
    @State private var showRestartAlert = false

    var body: some View {
        Form {
            Section(footer: Text(L10n.Settings.General.languageFooter)) {
                row(title: L10n.Settings.General.languageSystemDefault, subtitle: nil, language: nil)
            }

            Section {
                ForEach(AppLanguage.available, id: \.self) { language in
                    row(title: AppLanguage.nativeName(for: language), subtitle: AppLanguage.localizedName(for: language), language: language)
                }
            }
        }
        .navigationBarTitle(L10n.Settings.General.language)
        .alert(L10n.Settings.General.languageRestartTitle, isPresented: $showRestartAlert) {
            Button(L10n.ok, role: .cancel) {}
        } message: {
            Text(L10n.Settings.General.languageRestartMessage)
        }
    }

    private func row(title: String, subtitle: String?, language: String?) -> some View {
        Button {
            guard viewModel.state.language != language else { return }
            viewModel.process(action: .setLanguage(language))
            showRestartAlert = viewModel.state.isLanguageRestartPending
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundColor(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if viewModel.state.language == language {
                    Image(systemName: "checkmark")
                        .foregroundColor(Asset.Colors.zoteroBlueWithDarkMode.swiftUIColor)
                        .font(.body.weight(.semibold))
                }
            }
        }
    }
}
