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

            it("moves playback controls into More before the color picker") {
                let layout = AnnotationToolbarLayout.horizontal
                // Playback, the picker and More, with Undo and Redo already in More.
                let length = layout.requiredLength(toolCount: 1, undoRedo: false, playback: true, picker: true, compact: true)
                let exact = layout.fit(availableLength: length, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: true)
                expect(exact.undoRedoInMenu).to(beTrue())
                expect(exact.playbackInMenu).to(beFalse())
                expect(exact.picker).to(equal(.button))
                expect(exact.showsMore).to(beTrue())
                expect(exact.visibleTools).to(beEmpty())

                let smaller = layout.fit(availableLength: length - 0.5, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: true)
                expect(smaller.playbackInMenu).to(beTrue())
                expect(smaller.picker).to(equal(.button))
                expect(smaller.visibleTools.count).to(beGreaterThan(1))
                expect(smaller.visibleTools.last).to(equal(6))
            }

            it("moves Undo and Redo into More before playback and the picker when all compete") {
                for layout in [AnnotationToolbarLayout.horizontal, .vertical] {
                    // The selected tool, More, playback, the picker, Undo and Redo.
                    let length = layout.requiredLength(toolCount: 2, undoRedo: true, playback: true, picker: true, compact: true)
                    let exact = layout.fit(availableLength: length, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: true)
                    expect(exact.isCompact).to(beTrue())
                    expect(exact.undoRedoInMenu).to(beFalse())
                    expect(exact.playbackInMenu).to(beFalse())
                    expect(exact.picker).to(equal(.button))
                    expect(exact.showsMore).to(beTrue())
                    expect(exact.visibleTools).to(equal([6]))

                    let smaller = layout.fit(availableLength: length - 0.5, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: true)
                    expect(smaller.undoRedoInMenu).to(beTrue())
                    expect(smaller.playbackInMenu).to(beFalse())
                    expect(smaller.picker).to(equal(.button))
                    expect(smaller.visibleTools.last).to(equal(6))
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

        describe("horizontal annotation toolbar placement") {
            it("shares the status row when pinned and counts it once for Top") {
                let row = CGRect(x: 16, y: 24, width: 509, height: 54)
                for bottom: CGFloat? in [82, nil] {
                    let offsets = AnnotationToolbarHandler.topOffsets(safeTop: 82, navigationBottom: bottom, navigationHeight: 58, topBar: row)
                    expect(offsets.pinned + AnnotationToolbarLayout.horizontalBarPadding).to(equal(row.minY))
                    expect(offsets.sharedBar).to(equal(row))
                    expect(offsets.total).to(equal(82))
                }
            }

            it("keeps navigation below a separate status row even while leaving Pinned") {
                let row = CGRect(x: 18, y: 62, width: 366, height: 54)
                for bottom: CGFloat? in [116, nil] {
                    let offsets = AnnotationToolbarHandler.topOffsets(safeTop: 62, navigationBottom: bottom, navigationHeight: 54, topBar: row)
                    expect(offsets.pinned).to(equal(62))
                    expect(offsets.sharedBar).to(beNil())
                    expect(offsets.total).to(equal(116))
                }
            }
        }

        describe("annotation toolbar position") {
            typealias Position = AnnotationToolbarHandler.State.Position

            it("follows the navigation edge without changing the saved position") {
                let state = AnnotationToolbarHandler.State(position: .pinned, visible: true)
                expect(state.position.side(pinnedTo: nil)).to(beNil())
                expect(state.position.side(pinnedTo: .leading)).to(equal(.leading))
                expect(state.position.side(pinnedTo: .trailing)).to(equal(.trailing))
                expect(state.position.rawValue).to(equal(3))
                expect(Position.top.side(pinnedTo: .trailing)).to(beNil())
                expect(Position.leading.side(pinnedTo: .trailing)).to(equal(.leading))
                expect(Position.trailing.side(pinnedTo: .leading)).to(equal(.trailing))
            }
        }

        describe("annotation toolbar drag previews") {
            typealias Position = AnnotationToolbarHandler.State.Position
            let document = CGRect(x: 320, y: 0, width: 700, height: 900)
            let frames: [Position: CGRect] = [
                .pinned: CGRect(x: 20, y: 30, width: 980, height: 54),
                .top: CGRect(x: 340, y: 84, width: 660, height: 54),
                .leading: CGRect(x: 340, y: 100, width: 54, height: 500),
                .trailing: CGRect(x: 946, y: 100, width: 54, height: 450)
            ]

            it("separates the pinned strip from the adjacent side and Top on either edge") {
                let bounds = CGRect(x: 0, y: 0, width: 678, height: 466)
                for side in [Position.leading, .trailing] {
                    let leading = side == .leading
                    let targets: [Position: CGRect] = [
                        .pinned: CGRect(x: leading ? 21 : 603, y: 82, width: 54, height: 300),
                        side: CGRect(x: leading ? 96 : 528, y: 96, width: 54, height: 280),
                        .top: CGRect(x: leading ? 84 : 20, y: 24, width: 574, height: 54)
                    ]
                    expect(target(leading ? 50 : 626, 170)).to(equal(.pinned))
                    expect(target(leading ? 120 : 556, 170)).to(equal(side))
                    expect(target(leading ? 120 : 556, 50)).to(equal(.top))
                    expect(target(340, 50)).to(equal(.top))

                    func target(_ x: CGFloat, _ y: CGFloat) -> Position? {
                        return AnnotationToolbarHandler.dropPosition(at: CGPoint(x: x, y: y), swipe: nil, document: bounds, frames: targets, pinnedSide: side)
                    }
                }
            }

            it("fits each side to the space available for the selected tool and picker") {
                let layout = AnnotationToolbarLayout.vertical
                let full = layout.requiredLength(toolCount: 7, undoRedo: true, playback: false, picker: true, compact: false)
                let compact = layout.requiredLength(toolCount: 2, undoRedo: false, playback: false, picker: true, compact: true)
                expect(height(full + 100)).to(equal(full))
                expect(height(compact + 1)).to(equal(compact))
                expect(height(layout.minimumLength)).to(equal(layout.minimumLength))

                func height(_ available: CGFloat) -> CGFloat {
                    return layout.fittedLength(availableLength: available, toolCount: 7, selectedIndex: 6, undoRedo: true, playback: false)
                }
            }

            it("keeps the drop regions wider than the outlines and accounts for the sidebar") {
                expect(target(330, 10)).to(equal(.pinned))
                expect(target(330, 90)).to(equal(.top))
                expect(target(670, 200)).to(equal(.top))
                expect(target(560, 850)).to(equal(.leading))
                expect(target(800, 850)).to(equal(.trailing))

                func target(_ x: CGFloat, _ y: CGFloat) -> Position? {
                    return AnnotationToolbarHandler.dropPosition(at: CGPoint(x: x, y: y), swipe: nil, document: document, frames: frames)
                }
            }

            it("ignores unavailable destinations for both drops and swipes") {
                let available = frames.filter({ $0.key == .top || $0.key == .leading })
                let point = CGPoint(x: 990, y: 890)
                expect(target(.zero, swipe: nil)).to(equal(.top))
                expect(target(point, swipe: nil)).to(beNil())
                expect(target(point, swipe: CGPoint(x: 1600, y: 0))).to(beNil())
                expect(target(point, swipe: CGPoint(x: -1600, y: 0))).to(equal(.leading))
                expect(target(point, swipe: CGPoint(x: 0, y: -1600))).to(equal(.top))

                func target(_ point: CGPoint, swipe: CGPoint?) -> Position? {
                    return AnnotationToolbarHandler.dropPosition(at: point, swipe: swipe, document: document, frames: available)
                }
            }

            it("swipes to the document sides and Top, never to the pinned strip") {
                let bounds = CGRect(x: 0, y: 0, width: 678, height: 466)
                for side in [Position.leading, .trailing] {
                    let leading = side == .leading
                    let targets: [Position: CGRect] = [
                        .pinned: CGRect(x: leading ? 21 : 603, y: 82, width: 54, height: 300),
                        side: CGRect(x: leading ? 96 : 528, y: 96, width: 54, height: 280),
                        .top: CGRect(x: leading ? 84 : 20, y: 24, width: 574, height: 54)
                    ]
                    // Swipes ignore where they start, including over the pinned strip.
                    let point = CGPoint(x: leading ? 50 : 628, y: 170)
                    let outward: CGFloat = leading ? -1600 : 1600
                    expect(swipe(x: outward, y: 0)).to(equal(side))
                    expect(swipe(x: 0, y: -1600)).to(equal(.top))
                    expect(swipe(x: -outward, y: 0)).to(beNil())

                    func swipe(x: CGFloat, y: CGFloat) -> Position? {
                        return AnnotationToolbarHandler.dropPosition(at: point, swipe: CGPoint(x: x, y: y), document: bounds, frames: targets, pinnedSide: side)
                    }
                }
            }

            it("starts the side outlines below Top and ends a horizontal Pinned outline above it") {
                let outlines = AnnotationToolbarHandler.previewOutlines(for: frames, pinnedSide: nil)
                let top = frames[.top]!
                expect(outlines[.top]).to(equal(top))
                for side in [Position.leading, .trailing] {
                    let frame = frames[side]!
                    expect(outlines[side]?.minY).to(equal(top.maxY + AnnotationToolbarLayout.compactInset))
                    expect(outlines[side]?.maxY).to(equal(frame.maxY))
                    expect(outlines[side]?.minX).to(equal(frame.minX))
                    expect(outlines[side]?.width).to(equal(frame.width))
                }
                expect(outlines[.pinned]?.minY).to(equal(frames[.pinned]!.minY))
                expect(outlines[.pinned]?.maxY).to(equal(top.minY - AnnotationToolbarLayout.horizontalBarPadding))
            }

            it("starts the side outlines below a horizontal Pinned outline when Top is unavailable") {
                let pinned = CGRect(x: 20, y: 30, width: 980, height: 54)
                let leading = CGRect(x: 340, y: 60, width: 54, height: 500)
                let outlines = AnnotationToolbarHandler.previewOutlines(for: [.pinned: pinned, .leading: leading], pinnedSide: nil)
                expect(outlines[.pinned]).to(equal(pinned))
                expect(outlines[.leading]?.minY).to(equal(pinned.maxY + AnnotationToolbarLayout.compactInset))
                expect(outlines[.leading]?.maxY).to(equal(leading.maxY))
            }

            it("leaves a vertical Pinned outline and the sides unchanged without Top") {
                let targets: [Position: CGRect] = [
                    .pinned: CGRect(x: 21, y: 82, width: 54, height: 300),
                    .leading: CGRect(x: 96, y: 96, width: 54, height: 280)
                ]
                for side in [Position.leading, .trailing] {
                    expect(AnnotationToolbarHandler.previewOutlines(for: targets, pinnedSide: side)).to(equal(targets))
                }
            }

            it("keeps a vertical Pinned outline whole below Top and starts the adjacent side below Top") {
                for side in [Position.leading, .trailing] {
                    let leading = side == .leading
                    let top = CGRect(x: leading ? 84 : 20, y: 24, width: 574, height: 54)
                    let pinned = CGRect(x: leading ? 21 : 603, y: 82, width: 54, height: 300)
                    let adjacent = CGRect(x: leading ? 96 : 528, y: 60, width: 54, height: 320)
                    let outlines = AnnotationToolbarHandler.previewOutlines(for: [.pinned: pinned, side: adjacent, .top: top], pinnedSide: side)
                    expect(outlines[.pinned]).to(equal(pinned))
                    expect(outlines[.top]).to(equal(top))
                    expect(outlines[side]?.minY).to(equal(top.maxY + AnnotationToolbarLayout.compactInset))
                    expect(outlines[side]?.maxY).to(equal(adjacent.maxY))
                }
            }
        }
    }
}
