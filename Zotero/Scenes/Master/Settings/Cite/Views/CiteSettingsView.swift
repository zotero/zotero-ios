//
//  CiteSettingsView.swift
//  Zotero
//
//  Created by Michal Rentka on 18.05.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import SwiftUI

struct CiteSettingsView: View {
    @EnvironmentObject var viewModel: ViewModel<CiteActionHandler>

    weak var coordinatorDelegate: SettingsCoordinatorDelegate?

    var body: some View {
        Form {
            if !self.viewModel.state.styles.isEmpty {
                Section(header: Text(L10n.Settings.Cite.stylesTitle)) {
                    ForEach(self.viewModel.state.styles) { style in
                        StyleRow(style: style)
                    }
                    .onDelete(perform: self.delete)
                }
            }

            Section {
                Button {
                    self.coordinatorDelegate?.showCitationStyleManagement(viewModel: self.viewModel)
                } label: {
                    HStack {
                        Text(L10n.Settings.Cite.getMoreStyles)

                        Spacer()

                        Image(systemName: "chevron.right")
                            .imageScale(.medium)
                    }
                    .foregroundColor(Asset.Colors.zoteroBlueWithDarkMode.swiftUiColor)
                }

                Button {
                    self.coordinatorDelegate?.showCustomStyleImport(viewModel: self.viewModel)
                } label: {
                    Text(L10n.Settings.Cite.addCustomStyle)
                        .foregroundColor(Asset.Colors.zoteroBlueWithDarkMode.swiftUiColor)
                }
            }
        }
        .listStyle(GroupedListStyle())
        .navigationBarTitle(L10n.Settings.Cite.title)
        .onAppear {
            self.viewModel.process(action: .load)
        }
    }

    private func delete(at indexSet: IndexSet) {
        guard let index = indexSet.first else { return }
        self.viewModel.process(action: .remove(index))
    }
}

struct StyleRow: View {
    let style: Style

    var body: some View {
        HStack {
            Text(self.style.title)

            if self.style.isCustom {
                Spacer()

                Text(L10n.Settings.Cite.customStyle)
                    .foregroundColor(.secondary)
            }
        }
    }
}

struct CitationSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        CiteSettingsView()
    }
}
