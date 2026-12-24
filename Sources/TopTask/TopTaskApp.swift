import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TopTaskCore

@MainActor final class TaskStore: ObservableObject {
    @Published private(set) var book = TaskBook()
    @Published private(set) var message: String?
    @Published private(set) var failure: String?
    @Published private(set) var canUndo = false
    @Published private(set) var loadFailed = false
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
    func moveQuadrant(_ id: UUID, important: Bool, urgent: Bool, before: UUID?) { apply("任务位置已更新") { try $0.moveToQuadrant(id, important: important, urgent: urgent, before: before) } }
    func dismissMessage() { message = nil }
    func dismissFailure() { if !loadFailed { failure = nil } }
}

@main struct TopTaskApp: App {
    @StateObject private var store = TaskStore()
    var body: some Scene {
        Window("TopTask", id: "main") {
            WorkspaceView(compact: false)
                .environmentObject(store)
                .frame(minWidth: 680, minHeight: 480)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .undoRedo) { Button("撤销上一次操作") { store.undo() }.keyboardShortcut("z").disabled(!store.canUndo) }
        }
        MenuBarExtra {
            WorkspaceView(compact: true)
                .environmentObject(store)
        } label: {
            Image(systemName: "arrow.up.to.line.compact")
                .accessibilityLabel("TopTask")
        }
        .menuBarExtraStyle(.window)
    }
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
    @Environment(\.openWindow) private var openWindow
    let compact: Bool
    @State private var mode: ViewMode
    @State private var editor: EditorKind?
    @State private var selectedID: UUID?
    @State private var showHistory = false

    init(compact: Bool) { self.compact = compact; _mode = State(initialValue: compact ? .top : .quadrant) }
    private var trayWidth: CGFloat {
        editor != nil ? 660 : selectedID != nil || showHistory ? 460 : mode == .top ? 420 : 620
    }
    private var trayHeight: CGFloat { editor != nil ? 650 : 640 }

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
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: compact ? trayWidth : nil, height: compact ? trayHeight : nil)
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
                    Button("打开主窗口") { NSApp.activate(ignoringOtherApps:true); openWindow(id:"main") }.buttonStyle(.plain).foregroundStyle(Color.accentColor).font(.caption)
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
            if !compact { Text("紧急重要矩阵").font(.system(size:27,weight:.semibold)); Text("拖动任务跨象限调整优先级").font(.caption).foregroundStyle(.secondary) }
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
        let tasks=store.book.quadrant(important:important,urgent:urgent)
        return VStack(alignment:.leading,spacing:7) {
            HStack(spacing:6) {
                Circle().fill(color).frame(width:7,height:7)
                Text(title).font(.system(size:13,weight:.semibold))
                Spacer()
                Text("\(tasks.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing:4) {
                    ForEach(tasks) { task in
                        DropSlot(label:"",accept:{ payload in
                            if let id=UUID(uuidString:payload), id != task.id { store.moveQuadrant(id,important:important,urgent:urgent,before:task.id) }
                        }) {
                            TaskRow(task:task,rank:nil,dense:true,open:{selectedID=task.id},complete:{store.finish(task.id)},cancel:{store.finish(task.id,cancelled:true)})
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
                .padding(.vertical,3).onDrag { NSItemProvider(object:task.id.uuidString as NSString) }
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
            TextEditor(text:$detail).font(.body).frame(height:45)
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
                            RankTarget(name:row.title,rank:order.firstIndex(where:{$0.id==row.id}).map{$0+1}, selected:current == candidate,choose:{ placement.wrappedValue=candidate },accept:{ payload in
                                if payload==expectedToken { placement.wrappedValue=candidate }
                            })
                        }
                        let tail=RankPlacement(high:high,before:nil)
                        RankTarget(name:"置于\(high ? highName : lowName)末尾",rank:nil,selected:current == tail,choose:{placement.wrappedValue=tail},accept:{ payload in
                            if payload==expectedToken { placement.wrappedValue=tail }
                        })
                        if high { Divider().padding(.vertical,4) }
                    }
                }
            }
            Text("拖到插入位置，也可点击选择。").font(.caption2).foregroundStyle(.secondary)
        }.padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(Color(nsColor:.underPageBackgroundColor),in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Color(nsColor:.separatorColor).opacity(0.65)))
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
