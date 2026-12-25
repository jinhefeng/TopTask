import XCTest
@testable import TopTaskCore

final class TaskBookTests: XCTestCase {
    private func p(_ high: Bool, _ before: UUID? = nil) -> RankPlacement { .init(high: high, before: before) }

    func testTraySizingFitsContentAndDisplay() {
        let empty = TraySizing.ideal(.top)
        let ten = TraySizing.ideal(.top,count:10)
        XCTAssertEqual(empty.width,460)
        XCTAssertLessThan(empty.height,ten.height)
        XCTAssertEqual(ten,TraySizing.ideal(.top,count:100))
        XCTAssertGreaterThan(TraySizing.ideal(.quadrant).width,empty.width)
        XCTAssertGreaterThanOrEqual(TraySizing.ideal(.editor).width,TraySizing.ideal(.quadrant).width)
        XCTAssertEqual(TraySizing.fit(TraySizing.ideal(.editor),visible:TrayDimensions(width:560,height:490)),TrayDimensions(width:528,height:450))
        XCTAssertGreaterThan(TraySizing.ideal(.top,count:2,banner:true).height,TraySizing.ideal(.top,count:2).height)
    }

    func testQuadrantAdaptiveSpace() {
        let balanced = TraySizing.quadrantRowHeights(available:600,topCount:8,bottomCount:8)
        XCTAssertEqual(balanced.0,balanced.1)
        let skewed = TraySizing.quadrantRowHeights(available:600,topCount:18,bottomCount:0)
        XCTAssertGreaterThan(skewed.0,400)
        XCTAssertEqual(skewed.1,76)
        XCTAssertEqual(skewed.0+skewed.1,600,accuracy:0.001)
        let tiny = TraySizing.quadrantRowHeights(available:100,topCount:99,bottomCount:0)
        XCTAssertEqual(tiny.0,50); XCTAssertEqual(tiny.1,50)
        XCTAssertGreaterThan(TraySizing.ideal(.quadrant,count:20).height,TraySizing.ideal(.quadrant,count:4).height)
        XCTAssertEqual(TraySizing.ideal(.top,count:10),TraySizing.ideal(.top,count:100))
    }

    func testSparseQuadrantDoesNotClipThreeRows() {
        let ideal = TraySizing.ideal(.quadrant,count:3)
        // Conservative tray chrome allowance measured from the native layout.
        let available=ideal.height-150
        let heights=TraySizing.quadrantRowHeights(available:available,topCount:3,bottomCount:0)
        XCTAssertGreaterThanOrEqual(heights.0,76+3*32)
        XCTAssertEqual(heights.1,76)
        let reverse=TraySizing.quadrantRowHeights(available:available,topCount:0,bottomCount:3)
        XCTAssertEqual(reverse.0,76)
        XCTAssertGreaterThanOrEqual(reverse.1,76+3*32)
        let uneven=TraySizing.quadrantRowHeights(available:440,topCount:12,bottomCount:3)
        XCTAssertGreaterThanOrEqual(uneven.1,76+3*32)
    }

    func testRankPreviewSingleDraftAcrossRepeatedMoves() throws {
        var b = TaskBook()
        let a = try b.add(title:"A",detail:"",due:nil,important:p(true),urgent:p(false))
        let c = try b.add(title:"C",detail:"",due:nil,important:p(false),urgent:p(true))
        let order=b.ordered(.importance)
        XCTAssertEqual(RankPreview.rows(order:order,axis:.importance,placement:nil).map(\.taskID),[a,c])
        let first=RankPreview.rows(order:order,axis:.importance,placement:p(true,a))
        XCTAssertEqual(first.map(\.taskID),[nil,a,c]); XCTAssertEqual(first.map(\.rank),[1,2,3])
        let moved=RankPreview.rows(order:order,axis:.importance,placement:p(false))
        XCTAssertEqual(moved.map(\.taskID),[a,c,nil]); XCTAssertEqual(moved.filter{$0.taskID == nil}.count,1)
        XCTAssertEqual(moved.last?.high,false)
        XCTAssertNil(RankPreview.valid(p(true,c),order:order,axis:.importance))
        XCTAssertEqual(RankPreview.rows(order:[],axis:.importance,placement:p(false)).map(\.taskID),[nil])
        XCTAssertEqual(b.importance,[a,c]) // preview never persists
    }

    func testTopTenStrictImportanceAndCompletion() throws {
        var book = TaskBook()
        let ids = try (0..<15).map { n in try book.add(title: "Task \(n)", detail: "", due: nil, important: p(true), urgent: p(n % 2 == 0)) }
        XCTAssertEqual(book.topTen.map(\.id), Array(ids.prefix(10)))
        try book.finish(ids[0], now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(book.topTen.map(\.id), Array(ids[1...10]))
        XCTAssertEqual(book.record(ids[0])?.finishedAt, Date(timeIntervalSince1970: 100))
        XCTAssertNil(book.rank(ids[0], .importance))
        try book.validate()
    }

    func testTwoIndependentRanksAndInsertion() throws {
        var b = TaskBook(); let a = try b.add(title:"A",detail:"",due:nil,important:p(true),urgent:p(false))
        let c = try b.add(title:"C",detail:"",due:nil,important:p(false),urgent:p(true))
        let d = try b.add(title:"D",detail:"",due:nil,important:p(true,a),urgent:p(false,a))
        XCTAssertEqual(b.importance,[d,a,c]); XCTAssertEqual(b.urgency,[c,d,a])
        try b.move(a,axis:.importance,placement:p(false,c))
        XCTAssertEqual(b.importance,[d,a,c]); XCTAssertEqual(b.urgency,[c,d,a])
        XCTAssertFalse(b.record(a)!.important)
        try b.validate()
    }

    func testQuadrantMoveOnlyChangesUrgencyWhenCrossingPartition() throws {
        var b = TaskBook()
        let a = try b.add(title:"A",detail:"",due:nil,important:p(true),urgent:p(false))
        let c = try b.add(title:"C",detail:"",due:nil,important:p(true),urgent:p(true))
        try b.moveToQuadrant(a,important:true,urgent:true,before:c)
        XCTAssertEqual(b.importance,[a,c]); XCTAssertEqual(b.urgency,[a,c])
        XCTAssertEqual(b.quadrant(important:true,urgent:true).count,2)
        try b.moveToQuadrant(c,important:true,urgent:true,before:a)
        XCTAssertEqual(b.importance,[c,a]); XCTAssertEqual(b.urgency,[a,c])
        try b.validate()
    }
    func testEmptyHorizontalQuadrantPreservesTopTen() throws {
        var b = TaskBook()
        let ids = try (0..<11).map { n in try b.add(title:"Task \(n)", detail:"", due:nil, important:p(true), urgent:p(true)) }
        let original = b.topTen.map(\.id)
        try b.moveToQuadrant(ids[9], important:true, urgent:false, before:nil)
        XCTAssertEqual(b.topTen.map(\.id), original)
        XCTAssertEqual(b.quadrant(important:true,urgent:false).map(\.id), [ids[9]])
        XCTAssertEqual(b.rank(ids[9],.importance),10)
        try b.validate()
    }
    func testUrgencyOrderingUpdatesQuadrantButNotTop() throws {
        var b = TaskBook()
        let a = try b.add(title:"A",detail:"",due:nil,important:p(true),urgent:p(true))
        let c = try b.add(title:"C",detail:"",due:nil,important:p(true),urgent:p(true))
        try b.moveToQuadrant(c,important:true,urgent:true,before:a,sortedBy:.urgency)
        XCTAssertEqual(b.quadrant(important:true,urgent:true,sortedBy:.urgency).map(\.id),[c,a])
        XCTAssertEqual(b.topTen.map(\.id),[a,c])
        try b.validate()
    }
    func testTailDropOnlyMovesToEndOfTargetQuadrant() throws {
        var b = TaskBook()
        let a = try b.add(title:"A",detail:"",due:nil,important:p(true),urgent:p(true))
        let c = try b.add(title:"C",detail:"",due:nil,important:p(true),urgent:p(true))
        let d = try b.add(title:"D",detail:"",due:nil,important:p(true),urgent:p(false))
        try b.moveToQuadrant(a,important:true,urgent:true,before:nil)
        XCTAssertEqual(b.importance,[c,a,d])
        XCTAssertEqual(b.urgency,[a,c,d])
        try b.validate()
    }
    func testCancellationAndReopeningRestoreWithoutDeletion() throws {
        var b = TaskBook()
        let a = try b.add(title:"A",detail:"detail",due:nil,important:p(true),urgent:p(false))
        let c = try b.add(title:"C",detail:"",due:nil,important:p(true),urgent:p(true))
        let imp = b.placementForCurrent(a,.importance)!, urg = b.placementForCurrent(a,.urgency)!
        try b.finish(a,cancelled:true,now:Date(timeIntervalSince1970:200))
        XCTAssertEqual(b.record(a)?.status,.cancelled)
        XCTAssertNil(b.record(a)?.finishedAt); XCTAssertNotNil(b.record(a)?.cancelledAt)
        try b.reopen(a,importance:imp,urgency:urg)
        XCTAssertEqual(b.importance,[a,c]); XCTAssertEqual(b.urgency,[c,a]); XCTAssertEqual(b.record(a)?.detail,"detail")
    }

    func testInvalidInsertionIsAtomicAndEmptyTitleRejected() throws {
        var b = TaskBook()
        let a = try b.add(title:"A",detail:"",due:nil,important:p(true),urgent:p(false))
        let old = b
        XCTAssertThrowsError(try b.add(title:"Bad",detail:"",due:nil,important:p(false,a),urgent:p(true)))
        XCTAssertEqual(b,old)
        XCTAssertThrowsError(try b.add(title:" \n ",detail:"",due:nil,important:p(true),urgent:p(true)))
        XCTAssertEqual(b,old)
    }

    func testPersistAndLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let p = BookPersistence(url:dir.appendingPathComponent("book.json"))
        var b = try p.load()
        _ = try b.add(title:"A",detail:"test",due:Date(timeIntervalSince1970:42),important:self.p(true),urgent:self.p(false))
        try p.save(b)
        XCTAssertEqual(try p.load(),b)
        try Data("invalid".utf8).write(to:p.url)
        XCTAssertThrowsError(try p.load())
    }
    func testCompletedRowsDoNotChangePendingRanksAndIgnoreCancelled() throws {
        var book = TaskBook()
        let old = try book.add(title:"old",detail:"",due:nil,important:p(true),urgent:p(true))
        let other = try book.add(title:"other",detail:"",due:nil,important:p(false),urgent:p(true))
        let cancelled = try book.add(title:"cancelled",detail:"",due:nil,important:p(true),urgent:p(true))
        let pending = try book.add(title:"pending",detail:"",due:nil,important:p(true),urgent:p(false))
        try book.finish(old,now:Date(timeIntervalSince1970:10))
        try book.finish(other,now:Date(timeIntervalSince1970:20))
        try book.finish(cancelled,cancelled:true,now:Date(timeIntervalSince1970:30))
        XCTAssertEqual(book.completed.map(\.id),[other,old])
        XCTAssertEqual(book.completedQuadrant(important:true,urgent:true).map(\.id),[old])
        XCTAssertEqual(book.completedQuadrant(important:false,urgent:true).map(\.id),[other])
        XCTAssertEqual(book.topTen.map(\.id),[pending])
        XCTAssertNil(book.rank(old,.importance))
        try book.reopen(old,importance:p(true),urgency:p(true))
        XCTAssertEqual(book.completed.map(\.id),[other])
        XCTAssertTrue(book.topTen.contains(where:{$0.id==old}))
        try book.validate()
    }

    func testTopCompletedCapacityStrictTenAndExactFit() {
        let panel=CompletionPanel.top
        let active=panel.activeHeight(3)
        XCTAssertEqual(panel.completedCount(available:active-1,activeCount:3,historyCount:99),0)
        XCTAssertEqual(panel.completedCount(available:active+3+23,activeCount:3,historyCount:99),0)
        XCTAssertEqual(panel.completedCount(available:active+3+24,activeCount:3,historyCount:99),1)
        XCTAssertEqual(panel.completedCount(available:1000,activeCount:3,historyCount:99),7)
        XCTAssertEqual(panel.completedCount(available:1000,activeCount:10,historyCount:99),0)
        XCTAssertEqual(panel.completedCount(available:24,activeCount:0,historyCount:99),1)
        XCTAssertEqual(panel.completedCount(available:1000,activeCount:0,historyCount:2),2)
    }

    func testQuadrantCompletedCapacityNeverConsumesActiveAndTail() {
        let panel=CompletionPanel.quadrant
        let active=panel.activeHeight(3)
        XCTAssertEqual(panel.completedCount(available:active-1,activeCount:3,historyCount:99),0)
        XCTAssertEqual(panel.completedCount(available:active+4+23,activeCount:3,historyCount:99),0)
        XCTAssertEqual(panel.completedCount(available:active+4+24,activeCount:3,historyCount:99),1)
        XCTAssertEqual(panel.completedCount(available:active+4+24+2+24,activeCount:3,historyCount:99),2)
        XCTAssertEqual(panel.completedCount(available:20+4+24,activeCount:0,historyCount:99),1)
        XCTAssertEqual(panel.completedCount(available:20,activeCount:0,historyCount:99),0)
        XCTAssertEqual(panel.completedCount(available:0,activeCount:999,historyCount:99),0)
    }

    func testCompletedOnlyQuadrantIsStillEmptyForPendingDrop() throws {
        var book=TaskBook()
        let active=try book.add(title:"active",detail:"",due:nil,important:p(true),urgent:p(true))
        let historical=try book.add(title:"historical",detail:"",due:nil,important:p(true),urgent:p(false))
        try book.finish(historical)
        XCTAssertTrue(book.quadrant(important:true,urgent:false).isEmpty)
        XCTAssertEqual(book.completedQuadrant(important:true,urgent:false).map(\.id),[historical])
        try book.moveToQuadrant(active,important:true,urgent:false,before:nil)
        XCTAssertEqual(book.quadrant(important:true,urgent:false).map(\.id),[active])
        XCTAssertEqual(book.completedQuadrant(important:true,urgent:false).map(\.id),[historical])
        XCTAssertThrowsError(try book.moveToQuadrant(active,important:true,urgent:false,before:historical))
        try book.validate()
    }

}
