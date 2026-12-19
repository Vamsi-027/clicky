//
//  PrecisePointingSnapperTests.swift
//  leanring-buddyTests
//
//  Checks how precise pointing picks a control near the model's spot, with
//  made-up controls (no Accessibility calls).
//

import CoreGraphics
import Testing
@testable import leanring_buddy

@MainActor
struct PrecisePointingSnapperTests {

    private func control(_ role: String, _ nameText: String, _ frame: CGRect) -> PointingSnapCandidate {
        PointingSnapCandidate(role: role, nameText: nameText, frameInCoreGraphicsCoordinates: frame)
    }

    @Test func nearMissSnapsToCenterOfControl() {
        let saveButton = control("AXButton", "Save", CGRect(x: 100, y: 100, width: 60, height: 24))
        // 6 pt left of the button.
        let snapResult = PrecisePointingSnapper.chooseSnapTarget(among: [saveButton], modelPoint: CGPoint(x: 94, y: 110), modelLabel: "save button")
        #expect(snapResult?.snappedPointInCoreGraphicsCoordinates == CGPoint(x: 130, y: 112))
    }

    @Test func matchingNameWinsOverCloserControl() {
        let cancelButton = control("AXButton", "Cancel", CGRect(x: 100, y: 100, width: 60, height: 24))
        let saveButton = control("AXButton", "Save", CGRect(x: 170, y: 100, width: 60, height: 24))
        let snapResult = PrecisePointingSnapper.chooseSnapTarget(among: [cancelButton, saveButton], modelPoint: CGPoint(x: 150, y: 110), modelLabel: "save")
        #expect(snapResult?.chosenCandidate.nameText == "Save")
    }

    @Test func unrelatedControlFarAwayIsIgnored() {
        let cancelButton = control("AXButton", "Cancel", CGRect(x: 100, y: 100, width: 60, height: 24))
        // 30 pt away and the wrong name: keep the model's spot.
        let snapResult = PrecisePointingSnapper.chooseSnapTarget(among: [cancelButton], modelPoint: CGPoint(x: 190, y: 110), modelLabel: "export")
        #expect(snapResult == nil)
    }

    @Test func smallerControlInsideBiggerOneWins() {
        let toolbarRow = control("AXRow", "", CGRect(x: 0, y: 0, width: 500, height: 40))
        let colorInspectorButton = control("AXButton", "", CGRect(x: 300, y: 8, width: 24, height: 24))
        let snapResult = PrecisePointingSnapper.chooseSnapTarget(among: [toolbarRow, colorInspectorButton], modelPoint: CGPoint(x: 310, y: 20), modelLabel: "color inspector")
        #expect(snapResult?.chosenCandidate.role == "AXButton")
    }

    @Test func labelMatchIgnoresControlWords() {
        #expect(PrecisePointingSnapper.labelMatchScore(modelLabel: "the settings button", candidateName: "Setting") == 1)
        #expect(PrecisePointingSnapper.labelMatchScore(modelLabel: "source control", candidateName: "Source Control menu") == 1)
        #expect(PrecisePointingSnapper.labelMatchScore(modelLabel: "save button", candidateName: "Cancel") == 0)
        #expect(PrecisePointingSnapper.labelMatchScore(modelLabel: nil, candidateName: "Save") == 0)
    }

    @Test func distanceIsZeroInsideFrame() {
        let frame = CGRect(x: 10, y: 10, width: 20, height: 20)
        #expect(PrecisePointingSnapper.distanceFromPoint(CGPoint(x: 15, y: 15), to: frame) == 0)
        #expect(PrecisePointingSnapper.distanceFromPoint(CGPoint(x: 0, y: 15), to: frame) == 10)
    }

    @Test func windowSearchFindsAFarControlByItsName() {
        let cancelButton = control("AXButton", "Cancel", CGRect(x: 100, y: 100, width: 60, height: 24))
        let exportButton = control("AXButton", "Export", CGRect(x: 300, y: 220, width: 70, height: 24))
        let snapResult = PrecisePointingSnapper.chooseControlNamedByLabel(among: [cancelButton, exportButton], modelPoint: CGPoint(x: 130, y: 112), modelLabel: "export button")
        #expect(snapResult?.chosenCandidate.nameText == "Export")
        #expect(snapResult?.snappedPointInCoreGraphicsCoordinates == CGPoint(x: 335, y: 232))
    }

    @Test func windowSearchIgnoresWeakOrFarMatches() {
        let farExportButton = control("AXButton", "Export", CGRect(x: 900, y: 600, width: 70, height: 24))
        let unrelatedButton = control("AXButton", "Share", CGRect(x: 150, y: 100, width: 60, height: 24))
        let snapResult = PrecisePointingSnapper.chooseControlNamedByLabel(among: [farExportButton, unrelatedButton], modelPoint: CGPoint(x: 130, y: 112), modelLabel: "export")
        #expect(snapResult == nil)
    }

    @Test func windowSearchPrefersTheNearerOfTwoSameNames() {
        let nearSaveButton = control("AXButton", "Save", CGRect(x: 200, y: 100, width: 60, height: 24))
        let farSaveButton = control("AXButton", "Save", CGRect(x: 400, y: 100, width: 60, height: 24))
        let snapResult = PrecisePointingSnapper.chooseControlNamedByLabel(among: [farSaveButton, nearSaveButton], modelPoint: CGPoint(x: 100, y: 112), modelLabel: "save")
        #expect(snapResult?.chosenCandidate.frameInCoreGraphicsCoordinates.minX == 200)
    }
}
