//
//  ScreenDrawingStoryboardTests.swift
//  leanring-buddyTests
//
//  Checks storyboard explainers: story(...) and beat(...) lines become the
//  board lines the conductor plays, with things in their template's slots,
//  links drawn by the template, one visual per beat, earlier notes dimmed,
//  a camera that pulls back by itself, predict beats with a pause, and
//  board pictures that can be clicked to ask about them.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingStoryboardTests {

    // MARK: - Templates

    @Test func readsTemplateNamesLoosely() {
        #expect(ScreenDrawingStoryTemplate.named("cause-effect") == .causeAndEffect)
        #expect(ScreenDrawingStoryTemplate.named("pipeline") == .process)
        #expect(ScreenDrawingStoryTemplate.named("timeline") == .process)
        #expect(ScreenDrawingStoryTemplate.named("Loop") == .cycle)
        #expect(ScreenDrawingStoryTemplate.named("anatomy") == .partsOfAThing)
        #expect(ScreenDrawingStoryTemplate.named("before and after") == .comparison)
        #expect(ScreenDrawingStoryTemplate.named("something new") == .causeAndEffect)
        #expect(ScreenDrawingStoryTemplate.named(nil) == .causeAndEffect)
    }

    @Test func causeAndEffectSitsInOneRowAndChainsLinks() {
        let template = ScreenDrawingStoryTemplate.causeAndEffect
        #expect(template.gridSize(forThingCount: 3) == (3, 1))
        #expect(template.slot(forThingIndex: 2, thingCount: 3) == (3, 1))
        #expect(template.automaticLinks(forThingCount: 3).map { [$0.fromIndex, $0.toIndex] } == [[0, 1], [1, 2]])
        // Six things wrap into two rows of three.
        #expect(template.gridSize(forThingCount: 6) == (3, 2))
        #expect(template.slot(forThingIndex: 4, thingCount: 6) == (2, 2))
    }

    @Test func cycleGoesClockwiseAndCloses() {
        let template = ScreenDrawingStoryTemplate.cycle
        #expect(template.gridSize(forThingCount: 4) == (2, 2))
        #expect(template.slot(forThingIndex: 2, thingCount: 4) == (2, 2))
        #expect(template.slot(forThingIndex: 3, thingCount: 4) == (1, 2))
        #expect(template.automaticLinks(forThingCount: 4).map { [$0.fromIndex, $0.toIndex] } == [[0, 1], [1, 2], [2, 3], [3, 0]])
    }

    @Test func partsPutTheWholeInTheMiddle() {
        let template = ScreenDrawingStoryTemplate.partsOfAThing
        #expect(template.slot(forThingIndex: 0, thingCount: 5) == (2, 1))
        #expect(template.slot(forThingIndex: 1, thingCount: 5) == (1, 1))
        #expect(template.automaticLinks(forThingCount: 3).map { [$0.fromIndex, $0.toIndex] } == [[0, 1], [0, 2]])
    }

    @Test func comparisonHasNoLinks() {
        #expect(ScreenDrawingStoryTemplate.comparison.automaticLinks(forThingCount: 2).isEmpty)
        #expect(ScreenDrawingStoryTemplate.comparison.gridSize(forThingCount: 2) == (2, 1))
    }

    // MARK: - Things and Beats

    @Test func readsAThingWithWordsPictureAndLook() {
        let thing = ScreenDrawingStoryThing.parse("lens [aperture] = f/11 (dim)")
        #expect(thing == ScreenDrawingStoryThing(name: "lens", words: "f/11", iconWord: "aperture", look: "dim"))
        #expect(ScreenDrawingStoryThing.parse("sun") == ScreenDrawingStoryThing(name: "sun", words: "sun", iconWord: "sun", look: nil))
        #expect(ScreenDrawingStoryThing.parse("  ") == nil)
    }

    @Test func readsABeatsOptions() {
        let beatLine = #"beat("open it wide", show: "lens, photo", flow: "sun > lens: light", change: "lens: f/2 (open); photo (bright)", note: "lens: the window; photo: too dark", point: "lens: wider", zoom: "lens", lit: "photo")"#
        guard let callParts = ScreenDrawingLineParser.splitCall(beatLine),
              let arguments = ScreenDrawingLineParser.splitArgumentsKeepingNames(callParts.argumentsText) else {
            Issue.record("beat line didn't split")
            return
        }
        let beat = ScreenDrawingStoryBeat.parse(arguments: arguments)
        #expect(beat.spokenText == "open it wide")
        #expect(beat.namesToShow == ["lens", "photo"])
        #expect(beat.flows.count == 1)
        #expect(beat.flows.first?.fromName == "sun")
        #expect(beat.flows.first?.toName == "lens")
        #expect(beat.flows.first?.label == "light")
        #expect(beat.changes.map { "\($0.name)|\($0.words ?? "")|\($0.look ?? "")" } == ["lens|f/2|open", "photo||bright"])
        #expect(beat.notes.map { "\($0.name)|\($0.words)" } == ["lens|the window", "photo|too dark"])
        #expect(beat.pointName?.name == "lens")
        #expect(beat.pointName?.label == "wider")
        #expect(beat.zoomName == "lens")
        #expect(beat.litName == "photo")
    }

    @Test func beatWordsShowInTheChatHistory() {
        #expect(ScreenDrawingStoryBeat.spokenText(ofScriptLine: #"beat("light comes in", show: "sun")"#) == "light comes in")
        #expect(ScreenDrawingStoryBeat.spokenText(ofScriptLine: #"say("hi")"#) == nil)
    }

    @Test func boardTitleDropsADanglingWord() {
        #expect(ScreenDrawingStoryboardText.boardTitle(fromGoal: "why a wider aperture makes a brighter photo") == "why a wider aperture")
    }

    // MARK: - Compiler

    @Test func compilesTheExposureStoryboard() {
        let compiler = ScreenDrawingStoryboardCompiler()
        #expect(compiler.expandedScriptLines(forScriptLine: #"story("why opening the lens makes a brighter photo", title: "exposure = light in", template: "cause", things: "sun = light, lens [aperture] = f/11, photo (dim)")"#)
            == [#"board("exposure = light in", cols: 3, rows: 1)"#])
        #expect(compiler.takeIconWordsOfNewThings() == ["sun", "aperture", "photo"])
        #expect(compiler.takeIconWordsOfNewThings().isEmpty)

        #expect(compiler.expandedScriptLines(forScriptLine: #"beat("let's follow the light", show: "sun", note: "sun: the light")"#) == [
            #"say("let's follow the light")"#,
            #"node("sun", "light", col: 1, row: 1, icon: "sun")"#,
            #"note("sun", "the light")"#,
        ])

        #expect(compiler.expandedScriptLines(forScriptLine: #"beat("it squeezes through a window", show: "lens")"#) == [
            #"say("it squeezes through a window")"#,
            "dimEarlierNotes()",
            #"node("lens", "f/11", col: 2, row: 1, icon: "aperture")"#,
            #"link("sun", "lens")"#,
        ])

        #expect(compiler.expandedScriptLines(forScriptLine: #"beat("open it wide", zoom: "lens", change: "lens: f/2", point: "lens: much wider")"#) == [
            #"say("open it wide")"#,
            "dimEarlierNotes()",
            #"zoom("lens")"#,
            #"change("lens", "f/2")"#,
            #"point("lens", "much wider")"#,
        ])

        // The camera pulls back by itself; the photo appears dim (with its
        // template link) and brightens.
        #expect(compiler.expandedScriptLines(forScriptLine: #"beat("the same scene comes out bright", change: "photo (bright)")"#) == [
            #"say("the same scene comes out bright")"#,
            "dimEarlierNotes()",
            "zoomOut()",
            #"node("photo", "photo", col: 3, row: 1, icon: "photo", look: "dim")"#,
            #"link("lens", "photo")"#,
            #"change("photo", look: "bright")"#,
        ])
    }

    @Test func aBeatWithNothingToSeeLightsWhatItMentions() {
        let compiler = ScreenDrawingStoryboardCompiler()
        _ = compiler.expandedScriptLines(forScriptLine: #"story("how dns works", template: "process", things: "browser, dns, server")"#)
        _ = compiler.expandedScriptLines(forScriptLine: #"beat("first your browser", show: "browser, dns")"#)
        let lines = compiler.expandedScriptLines(forScriptLine: #"beat("the browser only knows the name")"#)
        #expect(lines?.last == #"focus("browser")"#)
        #expect(compiler.fixNotes.contains { $0.contains("nothing to see") })
    }

    @Test func aFlowDrawsItsOwnLinkOnce() {
        let compiler = ScreenDrawingStoryboardCompiler()
        _ = compiler.expandedScriptLines(forScriptLine: #"story("how a page loads", template: "compare", things: "browser, server")"#)
        let lines = compiler.expandedScriptLines(forScriptLine: #"beat("it asks the server", flow: "browser > server: request")"#) ?? []
        #expect(lines.contains(#"flow("browser", "server", "request")"#))
        let laterLines = compiler.expandedScriptLines(forScriptLine: #"beat("again", link: "server > browser")"#) ?? []
        #expect(!laterLines.contains { $0.hasPrefix("link(") })
    }

    @Test func extraThingsJoinWithoutCellsAndTheBoardStopsAtSix() {
        let compiler = ScreenDrawingStoryboardCompiler()
        _ = compiler.expandedScriptLines(forScriptLine: #"story("x", things: "a, b, c, d, e, f, g")"#)
        #expect(compiler.things.count == 6)
        _ = compiler.expandedScriptLines(forScriptLine: #"beat("one", show: "a")"#)
        let fullBoardLines = compiler.expandedScriptLines(forScriptLine: #"beat("two", show: "zebra")"#) ?? []
        #expect(!fullBoardLines.contains { $0.contains("zebra") })

        let smallCompiler = ScreenDrawingStoryboardCompiler()
        _ = smallCompiler.expandedScriptLines(forScriptLine: #"story("y", things: "a, b")"#)
        let extraLines = smallCompiler.expandedScriptLines(forScriptLine: #"beat("three", show: "c")"#) ?? []
        #expect(extraLines.contains(#"node("c", "c", icon: "c")"#))
    }

    @Test func predictAsksPausesThenAnswers() {
        let compiler = ScreenDrawingStoryboardCompiler()
        _ = compiler.expandedScriptLines(forScriptLine: #"story("x", things: "lens")"#)
        _ = compiler.expandedScriptLines(forScriptLine: #"beat("here's the lens", show: "lens")"#)
        let lines = compiler.expandedScriptLines(forScriptLine: #"predict("what happens at f/22?", about: "lens", answer: "a darker photo", wait: 4)"#)
        #expect(lines == [
            #"say("what happens at f/22?")"#,
            "dimEarlierNotes()",
            #"ring("lens")"#,
            "pause(4)",
            #"say("a darker photo")"#,
        ])
    }

    @Test func otherLinesPassThrough() {
        let compiler = ScreenDrawingStoryboardCompiler()
        #expect(compiler.expandedScriptLines(forScriptLine: #"say("hello")"#) == nil)
        #expect(compiler.expandedScriptLines(forScriptLine: #"recap("a", "b")"#) == nil)
        #expect(compiler.expandedScriptLines(forScriptLine: "just words") == nil)
    }

    @Test func endStoryPullsBackAndClosesTheBoard() {
        let compiler = ScreenDrawingStoryboardCompiler()
        _ = compiler.expandedScriptLines(forScriptLine: #"story("x", things: "lens")"#)
        _ = compiler.expandedScriptLines(forScriptLine: #"beat("look", zoom: "lens")"#)
        #expect(compiler.expandedScriptLines(forScriptLine: "endStory()") == ["zoomOut()", "endBoard()"])
    }

    @Test func quotesInWordsAreEscaped() {
        #expect(ScreenDrawingStoryboardText.quoted(#"say "hi""#) == #""say \"hi\"""#)
    }

    // MARK: - New Script Commands

    @Test func parsesDimmingAndPauses() {
        #expect(ScreenDrawingLineParser.parse("dimEarlierNotes()") == .command(.dimEarlierNotes))
        #expect(ScreenDrawingLineParser.parse("pause(3)") == .command(.thinkingPause(seconds: 3)))
        #expect(ScreenDrawingLineParser.parse("pause(30)") == .command(.thinkingPause(seconds: 6)))
        #expect(ScreenDrawingLineParser.parse("pause()") == .command(.thinkingPause(seconds: 3)))
    }

    @Test func dimmedNotesEaseDownToFortyPercent() {
        let dimmingStartDate = Date()
        #expect(ScreenDrawingCanvas.dimmedOpacity(dimmingStartDate: nil, at: dimmingStartDate) == 1)
        #expect(ScreenDrawingCanvas.dimmedOpacity(dimmingStartDate: dimmingStartDate, at: dimmingStartDate) == 1)
        #expect(abs(ScreenDrawingCanvas.dimmedOpacity(dimmingStartDate: dimmingStartDate, at: dimmingStartDate.addingTimeInterval(2)) - 0.4) < 0.0001)
        #expect(ScreenDrawingCanvas.isNoteLikeMark(.styledText(origin: .zero, text: "x", style: ScreenDrawingTextStyle())))
        #expect(!ScreenDrawingCanvas.isNoteLikeMark(.node(rect: .zero, text: "sun")))
    }

    // MARK: - Click to Ask

    @Test func clickFindsTheTopmostPictureAndAsks() {
        let sunTarget = ScreenDrawingBoardClickTarget(frame: CGRect(x: 0, y: 0, width: 100, height: 100), thingText: "sun", boardTitle: "exposure")
        let lensTarget = ScreenDrawingBoardClickTarget(frame: CGRect(x: 50, y: 0, width: 100, height: 100), thingText: "f/2", boardTitle: nil)
        #expect(ScreenDrawingBoardClickRules.target(at: CGPoint(x: 75, y: 50), in: [sunTarget, lensTarget]) == lensTarget)
        #expect(ScreenDrawingBoardClickRules.target(at: CGPoint(x: 300, y: 50), in: [sunTarget, lensTarget]) == nil)
        #expect(ScreenDrawingBoardClickRules.question(for: sunTarget) == "what's the sun here, in exposure? zoom into it and explain it")
        #expect(ScreenDrawingBoardClickRules.question(for: lensTarget) == "what's the f/2 here? zoom into it and explain it")
    }
}
