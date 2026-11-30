//
//  HtmlEpubAnnotationsActionHandler.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 30/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import OrderedCollections
import RealmSwift

final class HtmlEpubAnnotationsActionHandler: ViewModelActionHandler {
    typealias State = HtmlEpubAnnotationsState
    typealias Action = HtmlEpubAnnotationsAction

    func process(action: HtmlEpubAnnotationsAction, in viewModel: ViewModel<HtmlEpubAnnotationsActionHandler>) {
        switch action {
        case .initializeSortedKeys:
            update(viewModel: viewModel) { state in
                updateSortedKeys(in: &state)
                applyFilter(to: &state)
                state.changes = .annotations
            }

        case .setAnnotations(let changedAnnotationKeys, let selectedAnnotationKey, let selectionFromDocument, let databaseAnnotations):
            update(viewModel: viewModel) { state in
                state.databaseAnnotations = databaseAnnotations
                updateSortedKeys(in: &state)
                applyFilter(to: &state)
                state.updatedAnnotationKeys = changedAnnotationKeys?.filter({ state.sortedKeys.contains($0) })
                state.changes = .annotations
                if selectionFromDocument, state.selectedAnnotationKey != selectedAnnotationKey {
                    updateSelection(
                        to: selectedAnnotationKey,
                        selectionFromDocument: true,
                        state: &state
                    )
                } else {
                    removeSelectionIfNeeded(state: &state, selectionFromDocument: selectionFromDocument)
                }
                updateEditingSelectionIfNeeded(state: &state)

                // If sidebar editing is enabled and there are no results, disable it.
                if state.sidebarEditingEnabled, state.unfilteredKeys.isEmpty {
                    state.sidebarEditingEnabled = false
                    state.selectedAnnotationsDuringEditing = []
                    state.deletionEnabled = false
                    state.changes.insert(.sidebarEditing)
                }
            }

        case .setSelection(let selectedAnnotationKey, let selectionFromDocument):
            update(viewModel: viewModel) { state in
                updateSelection(
                    to: selectedAnnotationKey,
                    selectionFromDocument: selectionFromDocument,
                    state: &state
                )
            }

        case .setCommentActive(let isActive):
            update(viewModel: viewModel) { state in
                state.selectedAnnotationCommentActive = isActive
                state.changes = .activeComment
            }

        case .setSidebarEditingEnabled(let enabled):
            update(viewModel: viewModel) { state in
                state.sidebarEditingEnabled = enabled
                if !enabled {
                    state.selectedAnnotationsDuringEditing = []
                    state.deletionEnabled = false
                } else if let selectedAnnotationKey = state.selectedAnnotationKey {
                    state.selectedAnnotationKey = nil
                    state.updatedAnnotationKeys = [selectedAnnotationKey]
                    state.changes.insert(.selection)
                    if state.selectedAnnotationCommentActive {
                        state.selectedAnnotationCommentActive = false
                        state.changes.insert(.activeComment)
                    }
                }
                state.changes.insert(.sidebarEditing)
            }

        case .selectAnnotationDuringEditing(let key):
            selectDuringEditing(key: key, in: viewModel)

        case .deselectAnnotationDuringEditing(let key):
            deselectDuringEditing(key: key, in: viewModel)

        case .removeSelectedAnnotations:
            guard viewModel.state.deletionEnabled else { return }
            update(viewModel: viewModel) { state in
                state.outgoingAction = .removeAnnotations(state.selectedAnnotationsDuringEditing)
                state.deletionEnabled = false
                state.selectedAnnotationsDuringEditing = []
                state.changes = .sidebarEditingSelection
            }

        case .setSearchTerm(let term):
            let trimmedTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedTerm = trimmedTerm.isEmpty ? nil : trimmedTerm
            guard normalizedTerm != viewModel.state.searchTerm else { return }
            update(viewModel: viewModel) { state in
                state.searchTerm = normalizedTerm
                applyFilter(to: &state)
                state.changes = [.annotations, .filter]
                removeSelectionIfNeeded(state: &state, selectionFromDocument: false)
                updateEditingSelectionIfNeeded(state: &state)
            }

        case .setFilter(let filter):
            guard filter != viewModel.state.filter else { return }
            update(viewModel: viewModel) { state in
                state.filter = filter
                applyFilter(to: &state)
                state.changes = [.annotations, .filter]
                removeSelectionIfNeeded(state: &state, selectionFromDocument: false)
                updateEditingSelectionIfNeeded(state: &state)
            }

        case .setLibrary(let library):
            update(viewModel: viewModel) { state in
                state.library = library
                state.changes = .library
            }

        case .setAppearance(let settings, let interfaceStyle):
            update(viewModel: viewModel) { state in
                state.settings = settings
                state.interfaceStyle = interfaceStyle
                state.changes = .appearance
            }

        case .setSettings(let settings):
            update(viewModel: viewModel) { state in
                state.settings = settings
            }

        case .send(let outgoingAction):
            update(viewModel: viewModel) { state in
                state.outgoingAction = outgoingAction
            }
        }
    }

    /// Rebuilds the sidebar keys from `databaseAnnotations`. If they changed, the current search and filter have to be applied to them again.
    private func updateSortedKeys(in state: inout HtmlEpubAnnotationsState) {
        let (sortedKeys, isFilterAvailable) = createSortedKeys(fromDatabaseAnnotations: state.databaseAnnotations, kind: state.kind)
        state.isFilterAvailable = isFilterAvailable
        if sortedKeys != state.unfilteredKeys {
            state.sortedKeys = sortedKeys
            state.snapshotKeys = nil
        }

        /// Returns the sorted keys, and whether they are at least two and have tags or differ in color.
        func createSortedKeys(fromDatabaseAnnotations databaseAnnotations: Results<RItem>?, kind: HtmlEpubReaderState.Kind) -> (OrderedSet<String>, Bool) {
            var keys: OrderedSet<String> = []
            var colors: Set<String> = []
            var hasTags = false
            if let databaseAnnotations {
                for item in databaseAnnotations {
                    guard let annotation = HtmlEpubDatabaseAnnotation(item: item), isValid(annotation: annotation, kind: kind) else { continue }
                    keys.append(item.key)
                    // Colors and tags are read only until one tag or two colors are found.
                    if !hasTags && colors.count < 2 {
                        hasTags = !annotation.tags.isEmpty
                        colors.insert(annotation.color)
                    }
                }
            }
            return (keys, keys.count > 1 && (hasTags || colors.count > 1))
        }

        /// Annotations which the reader can't anchor, or can't show, are not listed.
        func isValid(annotation: HtmlEpubDatabaseAnnotation, kind: HtmlEpubReaderState.Kind) -> Bool {
            guard kind.supports(annotationType: annotation.type), !annotation.sortIndex.isEmpty else { return false }
            return !annotation.item.rects.isEmpty || annotation.item.fields.contains(where: { $0.baseKey == FieldKeys.Item.Annotation.position })
        }
    }

    private func applyFilter(to state: inout HtmlEpubAnnotationsState) {
        guard state.searchTerm != nil || state.filter != nil else {
            if let snapshotKeys = state.snapshotKeys {
                state.sortedKeys = snapshotKeys
                state.snapshotKeys = nil
            }
            return
        }

        let snapshotKeys = state.unfilteredKeys
        if state.snapshotKeys == nil {
            state.snapshotKeys = snapshotKeys
        }
        state.sortedKeys = filteredKeys(from: snapshotKeys, state: state)

        func filteredKeys(from snapshotKeys: OrderedSet<String>, state: HtmlEpubAnnotationsState) -> OrderedSet<String> {
            return snapshotKeys.filter({ key in
                guard let annotation = state.annotation(for: key) else { return false }
                return annotation.matches(term: state.searchTerm, filter: state.filter, displayName: state.displayName, username: state.username)
            })
        }
    }

    private func updateSelection(to selectedAnnotationKey: String?, selectionFromDocument: Bool, state: inout HtmlEpubAnnotationsState) {
        let selectionChanged = state.selectedAnnotationKey != selectedAnnotationKey
        if selectionChanged {
            state.updatedAnnotationKeys = state.updatedAnnotationKeys ?? []
            state.updatedAnnotationKeys?.append(contentsOf: [state.selectedAnnotationKey, selectedAnnotationKey].compactMap({ $0 }))
        }
        state.selectedAnnotationKey = selectedAnnotationKey
        state.focusOnSelectionIfNeeded = selectionFromDocument && (selectedAnnotationKey != nil)
        state.selectionFromSidebar = !selectionFromDocument
        state.changes.insert(.selection)
        if selectionChanged && state.selectedAnnotationCommentActive {
            state.selectedAnnotationCommentActive = false
            state.changes.insert(.activeComment)
        }
    }

    private func removeSelectionIfNeeded(state: inout HtmlEpubAnnotationsState, selectionFromDocument: Bool) {
        if let selectedAnnotationKey = state.selectedAnnotationKey, !state.sortedKeys.contains(selectedAnnotationKey) {
            updateSelection(
                to: nil,
                selectionFromDocument: selectionFromDocument,
                state: &state
            )
        }
    }

    private func updateEditingSelectionIfNeeded(state: inout HtmlEpubAnnotationsState) {
        guard state.sidebarEditingEnabled else { return }
        let selectedAnnotations = state.selectedAnnotationsDuringEditing.filter({ state.sortedKeys.contains($0) })
        // Recheck eligibility even if the keys are unchanged, since annotation properties may have changed.
        let deletionEnabled = selectedAnnotationsDeletable(selected: selectedAnnotations, state: state)
        if selectedAnnotations != state.selectedAnnotationsDuringEditing || deletionEnabled != state.deletionEnabled {
            state.selectedAnnotationsDuringEditing = selectedAnnotations
            state.deletionEnabled = deletionEnabled
            state.changes.insert(.sidebarEditingSelection)
        }
    }

    private func selectDuringEditing(key: String, in viewModel: ViewModel<HtmlEpubAnnotationsActionHandler>) {
        guard let annotation = viewModel.state.annotation(for: key) else { return }
        let annotationDeletable = annotation.isSyncable && annotation.editability(currentUserId: viewModel.state.userId, library: viewModel.state.library) != .notEditable
        update(viewModel: viewModel) { state in
            if state.selectedAnnotationsDuringEditing.isEmpty {
                state.deletionEnabled = annotationDeletable
            } else {
                state.deletionEnabled = state.deletionEnabled && annotationDeletable
            }

            state.selectedAnnotationsDuringEditing.insert(key)
            state.changes = .sidebarEditingSelection
        }
    }

    private func deselectDuringEditing(key: String, in viewModel: ViewModel<HtmlEpubAnnotationsActionHandler>) {
        update(viewModel: viewModel) { state in
            state.selectedAnnotationsDuringEditing.remove(key)
            if state.selectedAnnotationsDuringEditing.isEmpty {
                if state.deletionEnabled {
                    state.deletionEnabled = false
                    state.changes = .sidebarEditingSelection
                }
            } else {
                // Check whether deletion state changed after removing this annotation.
                let deletionEnabled = selectedAnnotationsDeletable(selected: state.selectedAnnotationsDuringEditing, state: state)
                if state.deletionEnabled != deletionEnabled {
                    state.deletionEnabled = deletionEnabled
                    state.changes = .sidebarEditingSelection
                }
            }
        }
    }

    private func selectedAnnotationsDeletable(selected: Set<String>, state: HtmlEpubAnnotationsState) -> Bool {
        guard !selected.isEmpty else { return false }
        return selected.allSatisfy({ key in
            guard let annotation = state.annotation(for: key) else { return false }
            return annotation.isSyncable && annotation.editability(currentUserId: state.userId, library: state.library) != .notEditable
        })
    }
}
