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
                updateAllKeys(in: &state)
                applyFilter(to: &state)
                updateSortedKeys(in: &state)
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
                if updateAllKeys(in: &state) {
                    updateSortedKeys(in: &state)
                }
                state.updatedAnnotationKeys = changedAnnotationKeys?.filter({ state.sortedKeys.contains($0) })
                state.changes = .annotations
                if selectionFromDocument, state.selectedAnnotationKey != selectedAnnotationKey {
                    updateSelection(
                        to: selectedAnnotationKey,
                        selectionFromDocument: true,
                        state: &state
                    )
                } else {
                    removeSelectionIfNeeded(state: &state, selectionFromDocument: selectionFromDocument, onlyIfRemoved: true)
                }
                if isInitialLoad, state.selectedAnnotationKey != nil {
                    state.focusOnSelectionIfNeeded = true
                }
                updateEditingSelectionIfNeeded(state: &state)

                // If sidebar editing is enabled and there are no results, disable it.
                if state.sidebarEditingEnabled, state.allKeys.isEmpty {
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
                if applyFilter(to: &state) {
                    updateSortedKeys(in: &state)
                }
                state.changes = [.annotations, .filter]
                removeSelectionIfNeeded(state: &state, selectionFromDocument: false, onlyIfRemoved: false)
                updateEditingSelectionIfNeeded(state: &state)
            }

        case .setFilter(let filter):
            guard filter != viewModel.state.filter else { return }
            update(viewModel: viewModel) { state in
                state.filter = filter
                if applyFilter(to: &state) {
                    updateSortedKeys(in: &state)
                }
                state.changes = [.annotations, .filter]
                removeSelectionIfNeeded(state: &state, selectionFromDocument: false, onlyIfRemoved: false)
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

    /// Rebuilds all keys from the annotations. Hidden keys are decided only by `applyFilter`, so changed annotations keep their visibility and new
    /// annotations are shown, as on desktop.
    /// - returns: `true` if the keys changed.
    @discardableResult
    private func updateAllKeys(in state: inout State) -> Bool {
        let (allKeys, isFilterAvailable) = state.source.allKeys(databaseAnnotations: state.databaseAnnotations)
        state.isFilterAvailable = isFilterAvailable
        guard allKeys != state.allKeys else { return false }
        state.allKeys = allKeys
        if !state.hiddenKeys.isEmpty {
            // Removed annotations are dropped, so that an annotation added again with the same key is shown. Filtering walks only the hidden keys,
            // while `formIntersection(allKeys)` would walk all of them, since `allKeys` isn't a `Set`.
            state.hiddenKeys = state.hiddenKeys.filter({ allKeys.contains($0) })
        }
        return true
    }

    /// Hides annotations which don't match the search and filter. Called when one of them changes, and when the sidebar is created.
    /// - returns: `true` if the hidden keys changed.
    @discardableResult
    private func applyFilter(to state: inout State) -> Bool {
        let hiddenKeys: Set<State.Key>
        if state.searchTerm == nil && state.filter == nil {
            hiddenKeys = []
        } else {
            hiddenKeys = Set(state.allKeys.filter({ key in
                guard let annotation = state.readerAnnotation(for: key) else { return true }
                return !annotation.matches(term: state.searchTerm, filter: state.filter, displayName: state.displayName, username: state.username)
            }))
        }
        guard hiddenKeys != state.hiddenKeys else { return false }
        state.hiddenKeys = hiddenKeys
        return true
    }

    /// Shows all keys except the hidden ones.
    private func updateSortedKeys(in state: inout State) {
        // Read once, instead of through the generic getter for every key.
        let hiddenKeys = state.hiddenKeys
        state.sortedKeys = hiddenKeys.isEmpty ? state.allKeys : state.allKeys.filter({ !hiddenKeys.contains($0) })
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

    /// Deselects the selected annotation if it's not listed. A search or filter change deselects annotations it hides. After annotations change, only a
    /// removed annotation is deselected (`onlyIfRemoved`), as an annotation hidden by the search or filter can still be selected in the document.
    private func removeSelectionIfNeeded(state: inout State, selectionFromDocument: Bool, onlyIfRemoved: Bool) {
        guard let selectedAnnotationKey = state.selectedAnnotationKey else { return }
        let isListed = onlyIfRemoved ? state.allKeys.contains(selectedAnnotationKey) : state.sortedKeys.contains(selectedAnnotationKey)
        guard !isListed else { return }
        updateSelection(
            to: nil,
            selectionFromDocument: selectionFromDocument,
            state: &state
        )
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
