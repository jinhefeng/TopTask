import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TopTaskCore

private extension TrayDimensions {
    var cgSize: CGSize { CGSize(width: width, height: height) }
    init(_ size: CGSize) { self.init(width: Double(size.width), height: Double(size.height)) }
}

@MainActor final class TaskStore: ObservableObject {
    @Published private(set) var book = TaskBook()
    @Published private(set) var message: String?
    @Published private(set) var failure: String?
    @Published private(set) var canUndo = false
    @Published private(set) var loadFailed = false
    @Published var quadrantAxis: PriorityAxis = .importance
    private var previous: TaskBook?
    private let persistence: BookPersistence

    init(url: URL? = nil) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let override = ProcessInfo.processInfo.environment["TOPTASK_DATA_PATH"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        persistence = BookPersistence(url: url ?? override ?? directory.appendingPathComponent("TopTask/tasks.json"))
        do { book = try persistence.load() }
        catch { loadFailed = true; failure = "无法读取任务数据。原文件未修改，请检查备份。\n\(error.localizedDescription)" }
    }
    @discardableResult func apply(_ text: String, _ mutate: (inout TaskBook) throws -> Void) -> Bool {
        guard !loadFailed else { return false }
        do {
            var next = book
            try mutate(&next)
            guard next != book else { return true }
            try persistence.save(next)
            previous = book; book = next; canUndo = true; message = text; failure = nil
            return true
        } catch {
            failure = "操作未保存，请重试。\n\(error.localizedDescription)"
            return false
        }
    }
    func undo() {
        guard !loadFailed, let old = previous else { return }
        do { try persistence.save(old); book = old; previous = nil; canUndo = false; message = "已撤销上一次操作"; failure = nil }
        catch { failure = "撤销未保存，请重试。" }
    }
    func finish(_ id: UUID, cancelled: Bool = false) { apply(cancelled ? "任务已撤销" : "任务已完成") { try $0.finish(id, cancelled: cancelled) } }
    func move(_ id: UUID, axis: PriorityAxis, placement: RankPlacement) { apply("排序已更新") { try $0.move(id, axis: axis, placement: placement) } }
    func moveQuadrant(_ id: UUID, important: Bool, urgent: Bool, before: UUID?) { apply("任务位置已更新") { try $0.moveToQuadrant(id, important: important, urgent: urgent, before: before, sortedBy: quadrantAxis) } }
    func dismissMessage() { message = nil }
    func dismissFailure() { if !loadFailed { failure = nil } }
}

@main struct TopTaskApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = DesktopController()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// Native menu-bar lifecycle: one status item, one anchored nonmodal popover,
/// one main window. Both host the same store. AppKit owns nonanimated resizing.
@MainActor private final class DesktopController: NSObject, NSApplicationDelegate {
    private let store = TaskStore()
    private var item: NSStatusItem?
    private var popover: NSPopover?
    private var mainWindow: NSWindow?
    private var trayIdeal: CGSize?
    private lazy var contextMenu: NSMenu = {
        let menu = NSMenu()
        let show = NSMenuItem(title: "打开主窗口", action: #selector(showMainWindow), keyEquivalent: "")
        show.target = self; menu.addItem(show)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 TopTask", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self; menu.addItem(quit)
        return menu
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menuBar = NSMenu()
        let appItem = NSMenuItem(); menuBar.addItem(appItem)
        let appMenu = NSMenu(title: "TopTask")
        let quit = NSMenuItem(title: "退出 TopTask", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self; appMenu.addItem(quit); appItem.submenu = appMenu
        let editItem = NSMenuItem(); menuBar.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        let undo = NSMenuItem(title: "撤销上一次操作", action: #selector(undoLast), keyEquivalent: "z")
        undo.target = self; editMenu.addItem(undo); editMenu.addItem(.separator())
        for (title, selector, key) in [("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"), ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a")] {
            editMenu.addItem(withTitle: title, action: selector, keyEquivalent: key)
        }
        editItem.submenu = editMenu; NSApp.mainMenu = menuBar

        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        if let button = status.button {
            button.image = NSImage(systemSymbolName: "arrow.up.to.line.compact", accessibilityDescription: "TopTask")
            button.image?.isTemplate = true
            button.target = self; button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "TopTask · 左键查看任务，右键菜单"
        }
        #if TOPTASK_NATIVE_TEST
        if let path = ProcessInfo.processInfo.environment["TOPTASK_NATIVE_SMOKE_REPORT"],
           path.hasPrefix("/"), ProcessInfo.processInfo.environment["TOPTASK_DATA_PATH"]?.hasPrefix("/") == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.runNativeSmoke(report: URL(fileURLWithPath: path)) }
            return
        }
        #endif
        showMainWindow()
    }

    #if TOPTASK_NATIVE_TEST
    /// Only compiled into an isolated native test build; no production test switches.
    private func runNativeSmoke(report: URL) {
        var checks: [String: Bool] = [:]
        guard let button = item?.button else { NSApp.terminate(nil); return }
        func later(_ next: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: next) }
        checks["statusButtonHasWindow"] = button.window != nil
        statusClicked(button)
        later {
            checks["popoverVisible"] = self.popover?.isShown == true
            let firstSize = self.popover?.contentSize
            self.statusClicked(button)
            later {
                checks["leftClickCloses"] = self.popover?.isShown == false
                self.statusClicked(button)
                later {
                    checks["reopenSameSize"] = self.popover?.isShown == true && self.popover?.contentSize == firstSize
                    checks["rightMenuHasQuit"] = self.contextMenu.items.contains { $0.title == "退出 TopTask" && $0.action == #selector(self.quitApp) }
                    self.showMainWindow()
                    later {
                        checks["openMainClosesPopover"] = self.popover?.isShown == false && self.mainWindow?.isVisible == true
                        self.statusClicked(button)
                        later {
                            checks["popoverCanOpenAfterMain"] = self.popover?.isShown == true
                            let initial = self.popover?.contentSize ?? .zero
                            self.requestTrayResize(TraySizing.ideal(.quadrant,count:4).cgSize)
                            later {
                                let medium = self.popover?.contentSize ?? .zero
                                checks["quadrantExpands"] = medium.width > initial.width && medium.height > initial.height && self.popover?.isShown == true
                                self.requestTrayResize(TraySizing.ideal(.editor).cgSize)
                                later {
                                    let large = self.popover?.contentSize ?? .zero
                                    checks["editorExpands"] = large.width > medium.width && large.height > medium.height && self.popover?.isShown == true
                                    if let view = self.popover?.contentViewController?.view {
                                        checks["hostFillsPopover"] = abs(view.bounds.width-large.width) < 2 && abs(view.bounds.height-large.height) < 2
                                    }
                                    self.requestTrayResize(initial)
                                    later {
                                        checks["topRetracts"] = self.popover?.contentSize == initial && self.popover?.isShown == true
                                        self.popover?.close()
                                        let data = try? JSONSerialization.data(withJSONObject: checks, options: [.prettyPrinted,.sortedKeys])
                                        try? data?.write(to: report, options: .atomic)
                                        NSApp.terminate(nil)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow(); return true
    }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            popover?.close()
            NSMenu.popUpContextMenu(contextMenu, with: event, for: sender)
            return
        }
        if let popover, popover.isShown { popover.close(); return }
        // Reuse the native popover and its current SwiftUI state.
        let panel: NSPopover
        if let existing = popover {
            panel = existing
        } else {
            panel = NSPopover()
            panel.behavior = .transient; panel.animates = false
            let host = NSHostingController(rootView:
                WorkspaceView(compact: true, showMain: { [weak self] in self?.showMainWindow() },
                              resizeTray: { [weak self] ideal in self?.requestTrayResize(ideal) })
                    .environmentObject(store)
                    .background(Color(nsColor: .windowBackgroundColor)).clipped())
            // No preferred/intrinsic size propagation to the enclosing AppKit window.
            host.sizingOptions = []
            panel.contentViewController = host
            popover = panel
        }
        let size = trayIdeal ?? TraySizing.ideal(.top, count: store.book.topTen.count,
                                                 banner: store.message != nil || store.failure != nil).cgSize
        resizePopover(size)
        panel.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        panel.contentViewController?.view.window?.makeKey()
    }

    private func requestTrayResize(_ ideal: CGSize) {
        trayIdeal = ideal
        // Schedule after the current SwiftUI update, coalescing redundant sizes.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.trayIdeal == ideal else { return }
            self.resizePopover(ideal)
        }
    }
    private func resizePopover(_ ideal: CGSize) {
        guard let panel = popover else { return }
        let area = item?.button?.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:800,height:800)
        let next = TraySizing.fit(TrayDimensions(ideal), visible: TrayDimensions(area.size)).cgSize
        guard panel.contentSize != next else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            panel.contentSize = next
            panel.contentViewController?.view.layoutSubtreeIfNeeded()
        }
    }

    @objc private func showMainWindow() {
        // Close before activation to avoid a leftover floating window or shadow.
        popover?.close()
        if mainWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "TopTask"
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 680, height: 480)
            window.contentViewController = NSHostingController(rootView:
                WorkspaceView(compact: false, showMain: {})
                    .environmentObject(store).frame(minWidth: 680, minHeight: 450))
            window.center()
            mainWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }
    @objc private func undoLast() { store.undo() }
    @objc private func quitApp() { popover?.close(); NSApp.terminate(nil) }
}

private enum ViewMode: String, CaseIterable { case top = "Top 10", quadrant = "四象限" }
private enum EditorKind: Identifiable {
    case create, edit(TaskRecord), reopen(TaskRecord)
    var id: String {
        switch self { case .create: return "new"; case .edit(let t): return "edit-"+t.id.uuidString; case .reopen(let t): return "reopen-"+t.id.uuidString }
    }
    var record: TaskRecord? {
        switch self { case .create: return nil; case .edit(let t), .reopen(let t): return t }
    }
    var title: String {
        switch self { case .create: return "新增任务"; case .edit: return "编辑任务"; case .reopen: return "恢复任务" }
    }
}

private struct WorkspaceView: View {
    @EnvironmentObject private var store: TaskStore
    let compact: Bool
    let showMain: () -> Void
    let resizeTray: ((CGSize) -> Void)?
    @State private var mode: ViewMode
    @State private var editor: EditorKind?
    @State private var selectedID: UUID?
    @State private var showHistory = false

    init(compact: Bool, showMain: @escaping () -> Void, resizeTray: ((CGSize) -> Void)? = nil) {
        self.compact = compact; self.showMain = showMain; self.resizeTray = resizeTray
        _mode = State(initialValue: compact ? .top : .quadrant)
    }
    private var idealTraySize: CGSize {
        let banner = store.message != nil || store.failure != nil
        if editor != nil { return TraySizing.ideal(.editor,banner:banner).cgSize }
        if showHistory { return TraySizing.ideal(.history,count:store.book.history.count,banner:banner).cgSize }
        if selectedID != nil { return TraySizing.ideal(.detail,banner:banner).cgSize }
        if mode == .quadrant {
            let b = store.book
            let rows = max(b.quadrant(important:true,urgent:true).count,b.quadrant(important:true,urgent:false).count)
                + max(b.quadrant(important:false,urgent:true).count,b.quadrant(important:false,urgent:false).count)
            return TraySizing.ideal(.quadrant,count:rows,banner:banner).cgSize
        }
        return TraySizing.ideal(.top,count:store.book.topTen.count,banner:banner).cgSize
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let kind = editor {
                TaskEditor(kind: kind, compact: compact, dismiss: { editor = nil })
                    .id(kind.id)
            } else if showHistory {
                historyView
            } else if let id = selectedID, let item = store.book.record(id), item.status == .open {
                DetailView(task: item, close: { selectedID = nil }, edit: { editor = .edit(item); selectedID = nil }, finish: { cancelled in store.finish(item.id,cancelled:cancelled); selectedID = nil })
                    .padding(compact ? 16 : 25)
            } else {
                if mode == .top { topList } else { quadrantGrid }
            }
            if let failure = store.failure {
                HStack(alignment:.firstTextBaseline) {
                    Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(failure).font(.caption).foregroundStyle(.primary)
                    Spacer()
                    if !store.loadFailed { Button("关闭") { store.dismissFailure() }.buttonStyle(.plain) }
                }.padding(10).background(Color.red.opacity(0.08))
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipped()
        .onAppear { if compact { resizeTray?(idealTraySize) } }
        .onChange(of: idealTraySize) { size in if compact { resizeTray?(size) } }
        .onChange(of: store.book) { new in
            if let id = selectedID, new.record(id)?.status != .open { selectedID = nil }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName:"arrow.up.to.line.compact").font(.system(size: 22, weight: .semibold)).foregroundStyle(.blue)
                Text(editor?.title ?? (showHistory ? "任务历史" : "TopTask")).font(.system(size:18,weight:.semibold))
                Spacer()
                if editor != nil || showHistory || selectedID != nil {
                    Button { editor=nil; showHistory=false; selectedID=nil } label: { Image(systemName:"xmark").font(.system(size:13,weight:.semibold)).padding(4) }.buttonStyle(.borderless).help("返回")
                } else {
                    if !compact { picker.frame(width:230) }
                    Spacer()
                    Button { showHistory=true } label: { Image(systemName:"clock.arrow.circlepath") }.buttonStyle(.borderless).help("任务历史")
                    Button { editor = .create } label: { Label("新增",systemImage:"plus") }.buttonStyle(.borderedProminent).keyboardShortcut("n").disabled(store.loadFailed)
                }
            }
            if compact && editor == nil && selectedID == nil && !showHistory { picker }
        }
        .padding(compact ? 13 : 16)
    }
    private var picker: some View {
        Picker("任务视图",selection:$mode) { ForEach(ViewMode.allCases,id:\.self){ Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented).labelsHidden()
    }
    private var footer: some View {
        VStack(spacing: 0) {
            if let text=store.message {
                HStack(spacing:6) {
                    Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                    Text(text).font(.caption).lineLimit(1)
                    Spacer()
                    if store.canUndo { Button("撤销") { store.undo() }.buttonStyle(.plain).foregroundStyle(Color.accentColor).keyboardShortcut("z") }
                    Button { store.dismissMessage() } label: { Image(systemName:"xmark").font(.caption2) }.buttonStyle(.plain).help("关闭提示")
                }.padding(9).background(Color.green.opacity(0.08))
            }
            Divider()
            HStack {
                Text("\(store.book.pending.count) 项待完成").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if compact {
                    Button("打开主窗口", action: showMain).buttonStyle(.plain).foregroundStyle(Color.accentColor).font(.caption)
                } else { Text("拖动任务调整排序 · ⌘N 新增").font(.caption).foregroundStyle(.secondary) }
            }.padding(.horizontal,13).padding(.vertical,9)
        }
    }
    private var topList: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                VStack(alignment:.leading,spacing:2) {
                    Text("Top 10").font(.system(size:compact ? 16 : 27,weight:.semibold))
                    Text("按重要性排序").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(store.book.topTen.count) / 10").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if store.book.topTen.isEmpty { emptyState }
            else {
                ScrollView {
                    LazyVStack(spacing:3) {
                        ForEach(Array(store.book.topTen.enumerated()),id:\.element.id) { index,task in
                            DropSlot(label:"",accept: { payload in
                                if let id=UUID(uuidString:payload), id != task.id { store.move(id,axis:.importance,placement:.init(high:task.important,before:task.id)) }
                            }) {
                                TaskRow(task:task, rank:index+1, dense:compact, open:{ selectedID=task.id }, complete:{ store.finish(task.id) }, cancel:{ store.finish(task.id,cancelled:true) })
                            }
                        }
                        if let last=store.book.topTen.last {
                            GapDrop(label:"拖至此处调整到本组末尾", accept:{ payload in
                                if let id=UUID(uuidString:payload) { 
                                    // Insert immediately after the last displayed task, not after hidden rows.
                                    let order=store.book.ordered(.importance)
                                    let next=order.dropFirst((order.firstIndex{ $0.id == last.id } ?? 0)+1).first{ $0.important == last.important && $0.id != id }
                                    store.move(id,axis:.importance,placement:.init(high:last.important,before:next?.id))
                                }
                            })
                        }
                    }
                }.scrollIndicators(.automatic)
            }
        }.padding(compact ? 12 : 22)
    }

    private var emptyState: some View {
        VStack(spacing:12) {
            Spacer(); Image(systemName:"checkmark.circle").font(.system(size:38,weight:.light)).foregroundStyle(.secondary)
            Text("还没有待完成的任务").font(.headline)
            Button("新增任务") { editor = .create }.buttonStyle(.borderedProminent).disabled(store.loadFailed)
            Spacer()
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var quadrantGrid: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                if !compact { Text("紧急重要矩阵").font(.system(size:27,weight:.semibold)) }
                else { Text("象限内排序").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Picker("象限内排序", selection: $store.quadrantAxis) {
                    Text("按重要性").tag(PriorityAxis.importance)
                    Text("按紧急性").tag(PriorityAxis.urgency)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 168)
            }
            if !compact { Text("拖动任务跨象限调整优先级").font(.caption).foregroundStyle(.secondary) }
            HStack(spacing:10) { Text("紧急").frame(maxWidth:.infinity); Text("不紧急").frame(maxWidth:.infinity) }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("重要").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing:10) {
                quadrant(important:true,urgent:true,title:"立即处理",color:.red)
                quadrant(important:true,urgent:false,title:"计划推进",color:.blue)
            }.frame(maxHeight:.infinity)
            Text("不重要").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing:10) {
                quadrant(important:false,urgent:true,title:"尽快处理",color:.orange)
                quadrant(important:false,urgent:false,title:"暂缓处理",color:.gray)
            }.frame(maxHeight:.infinity)
        }.padding(compact ? 12 : 22)
    }
    private func quadrant(important:Bool,urgent:Bool,title:String,color:Color) -> some View {
        let tasks=store.book.quadrant(important:important,urgent:urgent,sortedBy:store.quadrantAxis)
        return VStack(alignment:.leading,spacing:7) {
            HStack(spacing:6) {
                Circle().fill(color).frame(width:7,height:7)
                Text(title).font(.system(size:13,weight:.semibold))
                Spacer()
                Text("\(tasks.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing:4) {
                    ForEach(Array(tasks.enumerated()),id:\.element.id) { index, task in
                        DropSlot(label:"",accept:{ payload in
                            if let id=UUID(uuidString:payload), id != task.id { store.moveQuadrant(id,important:important,urgent:urgent,before:task.id) }
                        }) {
                            TaskRow(task:task,rank:store.book.rank(task.id,store.quadrantAxis),dense:true,open:{selectedID=task.id},complete:{store.finish(task.id)},cancel:{store.finish(task.id,cancelled:true)})
                        }
                        if index + 1 < tasks.count {
                            Rectangle().fill(Color.clear).frame(height:8)
                                .contentShape(Rectangle())
                                .modifier(InsertionGap { payload in
                                    if let id=UUID(uuidString:payload) {
                                        store.moveQuadrant(id,important:important,urgent:urgent,before:tasks[index+1].id)
                                    }
                                })
                        }
                    }
                    GapDrop(label:tasks.isEmpty ? "拖入任务" : "拖至末尾",accept:{ payload in
                        if let id=UUID(uuidString:payload) { store.moveQuadrant(id,important:important,urgent:urgent,before:nil) }
                    })
                }
            }
        }.padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(color.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(color.opacity(0.17)))
    }

    private var historyView: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("任务历史").font(.title2.bold())
            if store.book.history.isEmpty { Spacer(); Text("还没有已完成或已撤销的任务").foregroundStyle(.secondary).frame(maxWidth:.infinity); Spacer() }
            else {
                ScrollView { LazyVStack(spacing:7) { ForEach(store.book.history) { task in
                    HStack(spacing:8) {
                        Image(systemName:task.status == .completed ? "checkmark.circle.fill":"xmark.circle").foregroundStyle(task.status == .completed ? Color.green : Color.secondary)
                        VStack(alignment:.leading,spacing:3) {
                            Text(task.title).fontWeight(.medium)
                            Text((task.status == .completed ? "已完成" : "已撤销")+" · "+(task.finishedAt ?? task.cancelledAt ?? task.createdAt).formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("恢复"){ editor = .reopen(task); showHistory = false }.buttonStyle(.bordered).disabled(store.loadFailed)
                    }.padding(8).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:7))
                } } }
            }
        }.padding(15)
    }
}

private struct TaskRow: View {
    let task:TaskRecord
    let rank:Int?
    let dense:Bool
    let open:()->Void
    let complete:()->Void
    let cancel:()->Void
    @State private var hovering = false
    var body: some View {
        HStack(spacing:dense ? 6 : 10) {
            Image(systemName:"line.3.horizontal").font(.caption).foregroundStyle(.tertiary)
                .padding(.vertical,3)
                .help("拖拽调整顺序")
            if let rank { Text(String(format:"%02d",rank)).font(.system(size:dense ? 12 : 17,weight:.semibold,design:.monospaced)).foregroundStyle(rank<=3 ? Color.accentColor : .secondary).frame(width:dense ? 22 : 35,alignment:.leading) }
            Button(action:complete){Image(systemName:"circle").font(.system(size:17)).foregroundStyle(.secondary)}
                .buttonStyle(.plain).help("完成任务").accessibilityLabel("完成 \(task.title)")
            Button(action:open){ HStack {
                Text(task.title).font(.system(size:dense ? 12 : 14,weight:.medium)).lineLimit(1)
                Spacer(minLength:3)
                if let date=task.due { Text(dueLabel(date)).font(.caption2).foregroundStyle(date<Date() ? Color.red : .secondary).lineLimit(1).fixedSize() }
            }.contentShape(Rectangle()) }.buttonStyle(.plain)
            Menu {
                Button("完成任务",action:complete)
                Button("撤销任务",action:cancel)
                Button("查看详情",action:open)
            } label: { Image(systemName:"ellipsis").font(.caption).frame(width:14) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize().opacity(hovering ? 1 : 0.55).help("任务操作")
        }.onHover { hovering = $0 }.padding(.horizontal,dense ? 6 : 9).padding(.vertical,9)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(Color(nsColor:.separatorColor).opacity(0.5)))
            .contextMenu { Button("完成任务",action:complete); Button("撤销任务",action:cancel); Button("查看详情",action:open) }
            .onDrag { NSItemProvider(object:task.id.uuidString as NSString) }
    }
    private func dueLabel(_ date:Date) -> String {
        let cal=Calendar.current
        if cal.isDateInToday(date) { return "今天 "+date.formatted(date:.omitted,time:.shortened) }
        if cal.isDateInTomorrow(date) { return "明天 "+date.formatted(date:.omitted,time:.shortened) }
        let f=DateFormatter();f.dateFormat=cal.isDate(date,equalTo:Date(),toGranularity:.year) ? "M/d" : "yyyy/M/d";return f.string(from:date)
    }
}

private struct DetailView:View {
    @EnvironmentObject private var store:TaskStore
    let task:TaskRecord
    let close:()->Void
    let edit:()->Void
    let finish:(Bool)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Text(task.title).font(.title2.bold()).textSelection(.enabled)
            if !task.detail.isEmpty { ScrollView { Text(task.detail).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled) }.frame(maxHeight:160) }
            Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:9) {
                GridRow { Text("截止时间").foregroundStyle(.secondary); Text(task.due?.formatted(date:.abbreviated,time:.shortened) ?? "无截止时间") }
                GridRow { Text("重要性").foregroundStyle(.secondary); Text("\(task.important ? "重要":"不重要") · 第 \(store.book.rank(task.id,.importance) ?? 0) 名") }
                GridRow { Text("紧急性").foregroundStyle(.secondary); Text("\(task.urgent ? "紧急":"不紧急") · 第 \(store.book.rank(task.id,.urgency) ?? 0) 名") }
                GridRow { Text("创建时间").foregroundStyle(.secondary); Text(task.createdAt.formatted(date:.abbreviated,time:.shortened)) }
                GridRow { Text("执行人").foregroundStyle(.secondary); Text("自己") }
                GridRow { Text("完成时间").foregroundStyle(.secondary); Text("未完成") }
            }.font(.callout)
            Spacer()
            HStack { Button("完成任务"){ finish(false) }.buttonStyle(.borderedProminent); Button("编辑",action:edit).buttonStyle(.bordered); Spacer(); Button("撤销任务"){finish(true)}.foregroundStyle(.red).buttonStyle(.plain) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}

/// Shows a visible insertion indicator instead of opening another dialog.
private struct DropSlot<Content:View>: View {
    var label:String
    var accept:(String)->Void
    @ViewBuilder var content:()->Content
    @State private var targeted=false
    var body:some View {
        content().overlay(alignment:.top) {
            if targeted { Capsule().fill(Color.accentColor).frame(height:3).padding(.horizontal,2) }
        }
        .onDrop(of:[UTType.text],isTargeted:$targeted){providers in decodeDrop(providers,accept:accept)}
    }
}
private struct InsertionGap: ViewModifier {
    let accept: (String) -> Void
    @State private var active = false
    func body(content: Content) -> some View {
        content.overlay { if active { Capsule().fill(Color.accentColor).frame(height: 3) } }
            .onDrop(of: [UTType.text], isTargeted: $active) { decodeDrop($0, accept: accept) }
    }
}
private struct GapDrop:View {
    let label:String
    let accept:(String)->Void
    @State private var active=false
    var body:some View {
        Text(label).font(.caption2).foregroundStyle(active ? Color.accentColor : .secondary)
            .frame(maxWidth:.infinity,minHeight:25)
            .background(active ? Color.accentColor.opacity(0.10):Color.clear,in:RoundedRectangle(cornerRadius:5))
            .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(active ? Color.accentColor : Color.secondary.opacity(0.25),style:StrokeStyle(lineWidth:1,dash:[4,4])))
            .onDrop(of:[UTType.text],isTargeted:$active){ providers in decodeDrop(providers,accept:accept) }
    }
}

private func decodeDrop(_ providers:[NSItemProvider],accept:@escaping(String)->Void) -> Bool {
    guard let first=providers.first(where:{$0.canLoadObject(ofClass:NSString.self)}) else { return false }
    _=first.loadObject(ofClass:NSString.self){ object,_ in
        guard let value=object as? String else{return}
        DispatchQueue.main.async{accept(value)}
    }
    return true
}

private struct TaskEditor:View {
    @EnvironmentObject private var store:TaskStore
    let kind:EditorKind
    let compact:Bool
    let dismiss:()->Void
    @State private var title:String
    @State private var detail:String
    @State private var hasDue:Bool
    @State private var due:Date
    @State private var importance:RankPlacement?
    @State private var urgency:RankPlacement?
    @State private var token=UUID().uuidString
    @State private var initialized=false

    init(kind:EditorKind,compact:Bool,dismiss:@escaping()->Void) {
        self.kind=kind; self.compact=compact; self.dismiss=dismiss
        _title=State(initialValue:kind.record?.title ?? "")
        _detail=State(initialValue:kind.record?.detail ?? "")
        _hasDue=State(initialValue:kind.record?.due != nil)
        _due=State(initialValue:kind.record?.due ?? Date())
    }
    private var ready:Bool { !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && importance != nil && urgency != nil && !store.loadFailed }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text("标题 *").font(.caption.weight(.semibold))
                    TextField("要完成什么？",text:$title).textFieldStyle(.roundedBorder)
                }
                VStack(alignment:.leading,spacing:5) {
                    Toggle("截止时间",isOn:$hasDue).toggleStyle(.switch).controlSize(.small)
                    if hasDue { DatePicker("",selection:$due,displayedComponents:[.date,.hourAndMinute]).labelsHidden() }
                    else { Text("无截止时间").font(.caption).foregroundStyle(.secondary).frame(height:23) }
                }
            }
            Text("详情").font(.caption.weight(.semibold))
            TextEditor(text:$detail).font(.body).scrollContentBackground(.hidden).background(Color(nsColor:.textBackgroundColor)).frame(height:45)
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Color(nsColor:.separatorColor)))
            HStack {
                Text("拖拽排序").font(.headline)
                Text("两个维度的插入位置都必须确认。").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing:12) {
                rankPane(.importance,placement:$importance)
                rankPane(.urgency,placement:$urgency)
            }.frame(maxHeight:.infinity)
            if let a=importance,let b=urgency {
                Text("将归入：\(a.high ? "重要":"不重要") · \(b.high ? "紧急":"不紧急")").font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
            } else { Text("先把新任务拖入两条排序列表").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Text("\((importance == nil ? 0:1)+(urgency == nil ? 0:1)) / 2 项排序确认").font(.caption).foregroundStyle(ready ? Color.green : .secondary)
                Spacer()
                Button("取消",action:dismiss).keyboardShortcut(.cancelAction)
                Button(kind.record == nil ? "保存任务" : "保存") { save() }.buttonStyle(.borderedProminent).disabled(!ready)
            }
        }.padding(compact ? 14 : 20)
            .onAppear {
                guard !initialized else{return}; initialized=true
                if case .edit(let rec)=kind {
                    importance=store.book.placementForCurrent(rec.id,.importance)
                    urgency=store.book.placementForCurrent(rec.id,.urgency)
                }
            }
    }
    private func rankPane(_ axis:PriorityAxis,placement:Binding<RankPlacement?>)->some View {
        let order=store.book.ordered(axis).filter{$0.id != kind.record?.id}
        let expectedToken="toptask-draft-"+token+"-"+axis.rawValue
        let axisName=axis == .importance ? "重要性":"紧急性"
        let highName=axis == .importance ? "重要":"紧急"
        let lowName=axis == .importance ? "不重要":"不紧急"
        let current=placement.wrappedValue
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Text((axis == .importance ? "① ":"② ")+axisName).font(.headline)
                Spacer()
                Text(current == nil ? "待排序":"已选位置").font(.caption).foregroundStyle(current == nil ? Color.secondary : Color.accentColor)
            }
            HStack(spacing:7) {
                Image(systemName:"line.3.horizontal").foregroundStyle(Color.accentColor)
                Text(title.isEmpty ? "新任务":title).lineLimit(1).fontWeight(.medium)
                Spacer()
                Image(systemName:"arrow.down").font(.caption)
            }.font(.caption).padding(8).foregroundStyle(Color.accentColor)
                .background(Color.accentColor.opacity(0.10),in:RoundedRectangle(cornerRadius:6))
                .onDrag { NSItemProvider(object:expectedToken as NSString) }
                .accessibilityLabel("拖动新任务到\(axisName)排序列表")
            ScrollView {
                VStack(spacing:3) {
                    ForEach([true,false],id:\.self){ high in
                        Text(high ? highName : lowName).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,5)
                        ForEach(order.filter{$0.high(axis)==high}){ row in
                            let candidate=RankPlacement(high:high,before:row.id)
                            if current == candidate { insertedDraft(axis:axis, rank: order.firstIndex(where:{$0.id==row.id}).map{$0+1}) }
                            RankTarget(name:row.title,rank:previewRank(row.id, axis:axis, order:order, placement:current), selected:current == candidate,choose:{ placement.wrappedValue=candidate },accept:{ payload in
                                if payload==expectedToken { placement.wrappedValue=candidate }
                            })
                        }
                        let tail=RankPlacement(high:high,before:nil)
                        if current == tail {
                            insertedDraft(axis:axis, rank: high ? order.filter{$0.high(axis)}.count+1 : order.count+1)
                        }
                        RankTarget(name:"置于\(high ? highName : lowName)末尾",rank:nil,selected:current == tail,choose:{placement.wrappedValue=tail},accept:{ payload in
                            if payload==expectedToken { placement.wrappedValue=tail }
                        })
                        if high { Divider().padding(.vertical,4) }
                    }
                }
            }
            Text("拖到插入位置，也可点击选择。").font(.caption2).foregroundStyle(.secondary)
        }.padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(Color.primary.opacity(0.035),in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Color.primary.opacity(0.09)))
    }
    private func previewRank(_ id: UUID, axis: PriorityAxis, order: [TaskRecord], placement: RankPlacement?) -> Int? {
        guard let index = order.firstIndex(where: {$0.id == id}) else { return nil }
        guard let placement else { return index+1 }
        let insertion = placement.before.flatMap { before in order.firstIndex(where: {$0.id == before}) }
            ?? (placement.high ? order.firstIndex(where: {!$0.high(axis)}) ?? order.count : order.count)
        return index + 1 + (index >= insertion ? 1 : 0)
    }
    private func insertedDraft(axis: PriorityAxis, rank: Int?) -> some View {
        HStack(spacing: 6) {
            Image(systemName:"checkmark.circle.fill")
            if let rank { Text("\(rank)").monospacedDigit() }
            Text(title.isEmpty ? "新任务" : title).lineLimit(1)
            Spacer()
        }.font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
            .padding(7).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.accentColor.opacity(0.13),in:RoundedRectangle(cornerRadius:5))
            .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(Color.accentColor.opacity(0.65)))
    }
    private func save() {
        guard let imp=importance,let urg=urgency else{return}
        let value=hasDue ? due : nil
        let ok=store.apply(kind.record == nil ? "任务已新增":"任务已保存"){ book in
            switch kind {
            case .create: _ = try book.add(title:title,detail:detail,due:value,important:imp,urgent:urg)
            case .edit(let rec): try book.edit(rec.id,title:title,detail:detail,due:value,importance:imp,urgency:urg)
            case .reopen(let rec):
                try book.reopen(rec.id,importance:imp,urgency:urg)
                try book.edit(rec.id,title:title,detail:detail,due:value,importance:imp,urgency:urg)
            }
        }
        if ok { dismiss() }
    }
}
private struct RankTarget:View {
    let name:String
    let rank:Int?
    let selected:Bool
    let choose:()->Void
    let accept:(String)->Void
    var body:some View {
        DropSlot(label:"",accept:accept) {
            Button(action:choose) {
                HStack(spacing:5) {
                    if selected { Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                    else { Image(systemName:"arrow.turn.down.right").foregroundStyle(.tertiary) }
                    if let rank { Text("\(rank)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                    Text(name).font(.caption).lineLimit(1)
                    Spacer()
                    if rank != nil { Text("前方").font(.caption2).foregroundStyle(.secondary) }
                }.padding(7).frame(maxWidth:.infinity,alignment:.leading)
                    .background(selected ? Color.accentColor.opacity(0.12):Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:5))
                    .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(selected ? Color.accentColor.opacity(0.55):Color(nsColor:.separatorColor).opacity(0.3)))
            }.buttonStyle(.plain)
                .help(rank==nil ? name : "将任务插入\(name)前")
        }
    }
}
