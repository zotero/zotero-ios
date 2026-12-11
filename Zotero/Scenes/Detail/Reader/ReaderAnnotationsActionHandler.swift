//
//  ReaderAnnotationsActionHandler.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 30/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import OrderedCollections

/// Handles the annotations sidebar of any reader. Reader specific parts are provided by the state's source and configuration.
final class ReaderAnnotationsActionHandler<State: ReaderAnnotationsState>: ViewModelActionHandler {
    typealias Action = ReaderAnnotationsAction<State.Key>

    func process(action: Action, in viewModel: ViewModel<ReaderAnnotationsActionHandler<State>>) {
        switch action {
        case .initializeSortedKeys:
            update(viewModel: viewModel) { state in
                updateSortedKeys(in: &state)
                applyFilter(to: &state)
                // The selection the sidebar is created with, e.g. an annotation kept selected in the document after its popover was dismissed, is
                // focused when the sidebar appears.
                state.focusOnSelectionIfNeeded = state.selectedAnnotationKey != nil
                state.changes = .annotations
            }

        case .setAnnotations(let changedAnnotationKeys, let selectedAnnotationKey, let selectionFromDocument, let databaseAnnotations, let annotationPages):
            update(viewModel: viewModel) { state in
                // The sidebar can be created before the document is loaded (e.g. reading mode opened with the sidebar visible), when the selection it
                // was created with can't be focused yet. It's focused once the annotations are listed.
                let isInitialLoad = state.databaseAnnotations == nil && databaseAnnotations != nil
                state.annotationPages = annotationPages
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
                if isInitialLoad, state.selectedAnnotationKey != nil {
                    state.focusOnSelectionIfNeeded = true
                }
                updateEditingSelectionIfNeeded(state: &state)

                // If sidebar editing is enabled and there are no results, disable it.
                if state.sidebarEditingEnabled, state.unfilteredKeys.isEmpty {
                    state.sidebarEditingEnabled = false
                    state.selectedAnnotationsDuringEditing = []
                    state.deletionEnabled = false
                    state.mergingEnabled = false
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
                    state.mergingEnabled = false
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

        case .mergeSelectedAnnotations:
            guard viewModel.state.mergingEnabled else { return }
            update(viewModel: viewModel) { state in
                state.outgoingAction = .mergeAnnotations(state.selectedAnnotationsDuringEditing)
                state.mergingEnabled = false
                state.deletionEnabled = false
                state.selectedAnnotationsDuringEditing = []
                state.changes = .sidebarEditingSelection
            }

        case .removeSelectedAnnotations:
            guard viewModel.state.deletionEnabled else { return }
            update(viewModel: viewModel) { state in
                state.outgoingAction = .removeAnnotations(state.selectedAnnotationsDuringEditing)
                state.mergingEnabled = false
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

        case .setAppearance(let appearance, let interfaceStyle):
            update(viewModel: viewModel) { state in
                // Previews are rendered again only when the resulting appearance changes.
                let renderedAppearanceDidChange = Appearance.from(appearanceMode: appearance, interfaceStyle: interfaceStyle) !=
                    Appearance.from(appearanceMode: state.appearance, interfaceStyle: state.interfaceStyle)
                state.appearance = appearance
                state.interfaceStyle = interfaceStyle
                if renderedAppearanceDidChange {
                    state.changes = .appearance
                }
            }

        case .send(let outgoingAction):
            update(viewModel: viewModel) { state in
                state.outgoingAction = outgoingAction
            }
        }
    }

    /// Rebuilds the sidebar keys. If they changed, the current search and filter have to be applied to them again.
    private func updateSortedKeys(in state: inout State) {
        let (sortedKeys, isFilterAvailable) = state.source.sortedKeys(databaseAnnotations: state.databaseAnnotations)
        state.isFilterAvailable = isFilterAvailable
        if sortedKeys != state.unfilteredKeys {
            state.sortedKeys = sortedKeys
            state.snapshotKeys = nil
        }
    }

    private func applyFilter(to state: inout State) {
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

        func filteredKeys(from snapshotKeys: OrderedSet<State.Key>, state: State) -> OrderedSet<State.Key> {
            return snapshotKeys.filter({ key in
                guard let annotation = state.readerAnnotation(for: key) else { return false }
                return annotation.matches(term: state.searchTerm, filter: state.filter, displayName: state.displayName, username: state.username)
            })
        }
    }

    private func updateSelection(to selectedAnnotationKey: State.Key?, selectionFromDocument: Bool, state: inout State) {
        let selectionChanged = state.selectedAnnotationKey != selectedAnnotationKey
        if selectionChanged {
            // Read before modifying `updatedAnnotationKeys`, since generic `state` properties can't be accessed while one of them is being modified.
            let changedKeys = [state.selectedAnnotationKey, selectedAnnotationKey].compactMap({ $0 })
            state.updatedAnnotationKeys = (state.updatedAnnotationKeys ?? []) + changedKeys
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

    private func removeSelectionIfNeeded(state: inout State, selectionFromDocument: Bool) {
        if let selectedAnnotationKey = state.selectedAnnotationKey, !state.sortedKeys.contains(selectedAnnotationKey) {
            updateSelection(
                to: nil,
                selectionFromDocument: selectionFromDocument,
                state: &state
            )
        }
    }

    private func updateEditingSelectionIfNeeded(state: inout State) {
        guard state.sidebarEditingEnabled else { return }
        let selectedAnnotations = state.selectedAnnotationsDuringEditing.filter({ state.sortedKeys.contains($0) })
        // Recheck eligibility even if the keys are unchanged, since annotation properties may have changed.
        let deletionEnabled = selectedAnnotationsDeletable(selected: selectedAnnotations, state: state)
        let mergingEnabled = selectedAnnotationsMergeable(selected: selectedAnnotations, state: state)
        if selectedAnnotations != state.selectedAnnotationsDuringEditing || deletionEnabled != state.deletionEnabled || mergingEnabled != state.mergingEnabled {
            state.selectedAnnotationsDuringEditing = selectedAnnotations
            state.deletionEnabled = deletionEnabled
            state.mergingEnabled = mergingEnabled
            state.changes.insert(.sidebarEditingSelection)
        }
    }

    private func selectDuringEditing(key: State.Key, in viewModel: ViewModel<ReaderAnnotationsActionHandler<State>>) {
        guard let annotation = viewModel.state.readerAnnotation(for: key) else { return }
        let annotationDeletable = annotation.isSyncable && annotation.editability(currentUserId: viewModel.state.userId, library: viewModel.state.library) != .notEditable
        update(viewModel: viewModel) { state in
            if state.selectedAnnotationsDuringEditing.isEmpty {
                state.deletionEnabled = annotationDeletable
            } else {
                state.deletionEnabled = state.deletionEnabled && annotationDeletable
            }

            state.selectedAnnotationsDuringEditing.insert(key)

            if state.selectedAnnotationsDuringEditing.count == 1 {
                state.mergingEnabled = false
            } else {
                state.mergingEnabled = selectedAnnotationsMergeable(selected: state.selectedAnnotationsDuringEditing, state: state)
            }

            state.changes = .sidebarEditingSelection
        }
    }

    private func deselectDuringEditing(key: State.Key, in viewModel: ViewModel<ReaderAnnotationsActionHandler<State>>) {
        update(viewModel: viewModel) { state in
            state.selectedAnnotationsDuringEditing.remove(key)
            if state.selectedAnnotationsDuringEditing.isEmpty {
                if state.deletionEnabled {
                    state.deletionEnabled = false
                    state.changes = .sidebarEditingSelection
                }
                if state.mergingEnabled {
                    state.mergingEnabled = false
                    state.changes = .sidebarEditingSelection
                }
            } else {
                // Check whether deletion state changed after removing this annotation.
                let deletionEnabled = selectedAnnotationsDeletable(selected: state.selectedAnnotationsDuringEditing, state: state)
                if state.deletionEnabled != deletionEnabled {
                    state.deletionEnabled = deletionEnabled
                    state.changes = .sidebarEditingSelection
                }
                let mergingEnabled = selectedAnnotationsMergeable(selected: state.selectedAnnotationsDuringEditing, state: state)
                if state.mergingEnabled != mergingEnabled {
                    state.mergingEnabled = mergingEnabled
                    state.changes = .sidebarEditingSelection
                }
            }
        }
    }

    private func selectedAnnotationsDeletable(selected: Set<State.Key>, state: State) -> Bool {
        guard !selected.isEmpty else { return false }
        return selected.allSatisfy({ key in
            guard let annotation = state.readerAnnotation(for: key) else { return false }
            return annotation.isSyncable && annotation.editability(currentUserId: state.userId, library: state.library) != .notEditable
        })
    }

    /// Merging is checked only if it's enabled in the configuration, and for at least two annotations.
    private func selectedAnnotationsMergeable(selected: Set<State.Key>, state: State) -> Bool {
        guard state.configuration.mergingEnabled, selected.count > 1 else { return false }
        return state.source.canMerge(keys: selected, databaseAnnotations: state.databaseAnnotations)
    }
}
