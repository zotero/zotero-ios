//
//  AnnotationToolbarLayoutSpec.swift
//  ZoteroTests
//
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import Nimble
import Quick

final class AnnotationToolbarLayoutSpec: QuickSpec {
    override class func spec() {
        describe("annotation toolbar layout") {
            it("compacts spacing before moving tools into More and keeps the selected tool visible") {
                for layout in [AnnotationToolbarLayout.horizontal, .vertical] {
                    let regular = layout.requiredLength(toolCount: 7, undoRedo: true, playback: true, picker: true, compact: false)
                    let compact = layout.requiredLength(toolCount: 7, undoRedo: true, playback: true, picker: true, compact: true)
                    expect(fit(regular).isCompact).to(beFalse())
                    expect(fit(regular - 0.5).isCompact).to(beTrue())

                    let exact = fit(compact)
                    expect(exact.showsMore).to(beFalse())
                    expect(exact.visibleTools).to(equal(Array(0..<7)))

                    let smaller = fit(compact - 0.5)
                    expect(smaller.showsMore).to(beTrue())
                    expect(smaller.visibleTools).to(equal([0, 1, 2, 3, 6]))

                    func fit(_ length: CGFloat) -> AnnotationToolbarLayout.Fit {
                        return layout.fit(availableLength: length, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: true)
                    }
                }
            }

            it("moves Undo and Redo into More together to keep the selected tool accessible") {
                let layout = AnnotationToolbarLayout.vertical
                let length = layout.requiredLength(toolCount: 2, undoRedo: true, playback: false, picker: true, compact: true)
                let exact = layout.fit(availableLength: length, toolCount: 7, selectedIndex: 5, undoRedo: true, playback: false)
                expect(exact.undoRedoInMenu).to(beFalse())
                expect(exact.visibleTools).to(equal([5]))
                expect(exact.showsMore).to(beTrue())

                let smaller = layout.fit(availableLength: length - 0.5, toolCount: 7, selectedIndex: 5, undoRedo: true, playback: false)
                expect(smaller.undoRedoInMenu).to(beTrue())
                expect(smaller.visibleTools).to(equal([0, 5]))
                expect(smaller.showsMore).to(beTrue())
            }

            it("reclaims the picker space after deselection when Undo and Redo are unavailable") {
                let layout = AnnotationToolbarLayout.vertical
                let length = layout.requiredLength(toolCount: 3, undoRedo: false, playback: false, picker: false, compact: true)
                let selected = layout.fit(availableLength: length, toolCount: 3, selectedIndex: 2, undoRedo: false, playback: false)
                expect(selected.picker).to(equal(.button))
                expect(selected.visibleTools).to(equal([2]))
                expect(selected.showsMore).to(beTrue())

                let deselected = layout.fit(availableLength: length, toolCount: 3, selectedIndex: nil, undoRedo: false, playback: false)
                expect(deselected.picker).to(equal(.hidden))
                expect(deselected.showsMore).to(beFalse())
                expect(deselected.visibleTools).to(equal([0, 1, 2]))
            }

            if #available(iOS 26.0, *) {
                it("moves playback controls into More before the color picker") {
                    let layout = AnnotationToolbarLayout.horizontal
                    // Playback takes 150 points, followed by More, the picker, Close and the handle plus their gaps and insets.
                    let exact = layout.fit(availableLength: 379, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: true)
                    expect(exact.playbackInMenu).to(beFalse())
                    expect(exact.picker).to(equal(.button))
                    expect(exact.showsMore).to(beTrue())
                    expect(exact.visibleTools).to(beEmpty())

                    let smaller = layout.fit(availableLength: 378, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: true)
                    expect(smaller.playbackInMenu).to(beTrue())
                    expect(smaller.picker).to(equal(.button))
                    expect(smaller.visibleTools).to(equal([0, 1, 6]))
                }
            }

            it("keeps More, Close and the drag handle at the minimum length") {
                for layout in [AnnotationToolbarLayout.horizontal, .vertical] {
                    let minimum = layout.minimumLength
                    let fit = layout.fit(availableLength: minimum, toolCount: 7, selectedIndex: 3, undoRedo: true, playback: true)
                    expect(fit.visibleTools).to(beEmpty())
                    expect(fit.showsMore).to(beTrue())
                    expect(fit.undoRedoInMenu).to(beTrue())
                    expect(fit.playbackInMenu).to(beTrue())
                    expect(fit.picker).to(equal(.menu))

                    let withPicker = minimum + layout.buttonSize + layout.pickerToToolsGap(isCompact: true)
                    let larger = layout.fit(availableLength: withPicker, toolCount: 7, selectedIndex: 3, undoRedo: true, playback: true)
                    expect(larger.picker).to(equal(.button))
                    expect(larger.playbackInMenu).to(beTrue())
                }
            }
        }
    }
}
