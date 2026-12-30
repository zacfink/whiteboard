// whiteboard: white, headerless pop-up windows Claude draws in to explain things to the user.
// The page is live HTML/SVG (buttons, sliders, animation all work) with a pen layer on top so the user can draw back.
//
//   whiteboard show FILE.html [--w 720] [--h 520] [--x X --y Y] [--free]   open a board (prints its id); no --x/--y = the emptiest spot on screen
//     --free: no white sheet or window buttons, only what the page draws is visible (any shape, any size)
//   whiteboard show https://site [--w --h]   a live website as a board
//   In a board page: wb.open("https://…") opens the browser, wb.open("app:Notes") opens an app (local boards only).
//   whiteboard windows [--w --h]                   what is on screen, and where a board that size would go
//   whiteboard page https://site                    new Safari tab, in the window that already has that site
//   whiteboard tidy                                 line every open board up (also happens by itself when one opens or closes)
//   whiteboard save FILE [--project NAME]           put a board in the library (show does this too)
//   whiteboard list | close ID|all
//   whiteboard say ID "text"                       Claude answers on the board as a speech bubble
//   whiteboard ink ID                               path of the PNG of what's on the board now (content + the user's ink)
//
// On the board: Apple's window buttons top-left, drag the top edge to move, hold D (or press P to toggle) to draw, E to erase ink, ⌘W closes.
// Every finished stroke saves ~/.local/share/whiteboard/<id>.png so Claude can look at what the user drew.
import AppKit
import WebKit

let dir = ProcessInfo.processInfo.environment["WB_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/whiteboard")   // WB_HOME: a separate folder for tests
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

struct Board: Codable { var id: String; var file: String; var pid: Int32; var w: Double?; var h: Double?; var auto: Bool? }   // auto: placed by us and not moved by hand, so tidying may move it
func age(_ u: URL) -> TimeInterval { ((try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate]) as? Date).map { Date().timeIntervalSince($0) } ?? .infinity }

func boards() -> [Board] {
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    var alive: [Board] = []
    var aliveIDs = Set<String>()
    for f in files where f.pathExtension == "json" {
        guard let b = try? JSONDecoder().decode(Board.self, from: Data(contentsOf: f)) else { continue }
        if kill(b.pid, 0) == 0 {
            alive.append(b)
            aliveIDs.insert(b.id)
        } else {
            try? FileManager.default.removeItem(at: f)   // board died
        }
    }
    for f in files where ["png", "txt", "say", "done"].contains(f.pathExtension) {
        if !aliveIDs.contains(f.deletingPathExtension().lastPathComponent), age(f) > 86400 {   // kept a day, so answers can still be read after a board closes itself
            try? FileManager.default.removeItem(at: f)
        }
    }
    return alive
}

// every board file keeps its own history: versions/<path with / as _>/<time>/{ink.png, board.png, answers.json}
func versionsDir(_ path: String) -> URL { dir.appendingPathComponent("versions/" + path.replacingOccurrences(of: "/", with: "_")) }

func flag(_ args: inout [String], _ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}

// ---------- where the other windows are (all rects here: screen points from the top-left) ----------
struct Win { var app: String; var rect: CGRect; var weight: CGFloat; var pid: Int32 = 0 }
func windows() -> [Win] {   // front to back; the front window counts most, other boards even more
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var front = true
    return list.compactMap { w in
        guard let layer = w["kCGWindowLayer"] as? Int, layer == 0 || layer == 3, w["kCGWindowOwnerPID"] as? Int32 != getpid(), (w["kCGWindowAlpha"] as? Double ?? 1) > 0,
              let b = w["kCGWindowBounds"] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width > 80, r.height > 80 else { return nil }
        let weight: CGFloat = layer == 3 ? 5 : front ? 3 : 1
        if layer == 0 { front = false }
        return Win(app: w["kCGWindowOwnerName"] as? String ?? "?", rect: r, weight: weight, pid: w["kCGWindowOwnerPID"] as? Int32 ?? 0)
    }
}
// the spot that covers the least, nearest the middle when several are equal. ponytail: 20-point grid, tried exhaustively (~5 ms)
func place(_ size: CGSize, in area: CGRect, avoiding wins: [Win]) -> CGPoint { spot(size, in: area, avoiding: wins).0 }
func spot(_ size: CGSize, in area: CGRect, avoiding wins: [Win]) -> (CGPoint, CGFloat) {
    let maxX = max(area.minX, area.maxX - size.width), maxY = max(area.minY, area.maxY - size.height)
    var best = CGPoint(x: area.minX, y: area.minY), low = CGFloat.infinity
    for x in Array(stride(from: area.minX, through: maxX, by: 20)) + [maxX] {
        for y in Array(stride(from: area.minY, through: maxY, by: 20)) + [maxY] {
            let me = CGRect(origin: CGPoint(x: x, y: y), size: size)
            let cost = wins.reduce(0) { let o = me.intersection($1.rect); return $0 + (o.isNull ? 0 : o.width * o.height * $1.weight) }
                + hypot(me.midX - area.midX, me.midY - area.midY) / 10
            if cost < low { low = cost; best = me.origin }
        }
    }
    return (best, low)
}
// boards line up in rows, tops level, and the whole group goes to the emptiest spot. Tries every row length and keeps the one that covers least.
func lineUp(_ sizes: [CGSize], in area: CGRect, avoiding wins: [Win], gap: CGFloat = 14) -> [CGRect] {
    var best: [CGRect] = [], low = CGFloat.infinity
    for perRow in stride(from: sizes.count, to: 0, by: -1) {
        var rects: [CGRect] = [], y: CGFloat = 0
        for start in stride(from: 0, to: sizes.count, by: perRow) {
            var x: CGFloat = 0, tall: CGFloat = 0
            for z in sizes[start..<min(start + perRow, sizes.count)] { rects.append(CGRect(x: x, y: y, width: z.width, height: z.height)); x += z.width + gap; tall = max(tall, z.height) }
            y += tall + gap
        }
        let all = rects.reduce(CGRect.null) { $0.union($1) }
        guard all.width <= area.width, all.height <= area.height else { continue }
        let (at, cost) = spot(all.size, in: area, avoiding: wins)
        if cost < low * 0.95 { low = cost; best = rects.map { $0.offsetBy(dx: at.x, dy: at.y) } }
    }
    if !best.isEmpty || sizes.isEmpty { return best }
    return sizes.enumerated().map { i, z in   // too many to fit side by side: a neat stack, each one's top edge showing
        let d = CGFloat(i) * 32
        return CGRect(x: min(area.minX + d, max(area.minX, area.maxX - z.width)), y: min(area.minY + d, max(area.minY, area.maxY - z.height)), width: z.width, height: z.height)
    }
}
// one process works out the layout for every board, writes it down and tells the others to go there (SIGUSR2)
let layoutFile = dir.appendingPathComponent("layout")
func tidy(without gone: String? = nil, all: Bool = false) {
    let live = boards().filter { $0.id != gone && $0.w != nil }
    let busy = { (b: Board) in min(age(dir.appendingPathComponent("\(b.id).txt")), age(dir.appendingPathComponent("\(b.id).png"))) < 60 }   // never move a board he's typing or drawing on
    let movable = live.filter { ($0.auto == true || (all && $0.auto != nil)) && !busy($0) }.sorted { age(dir.appendingPathComponent("\($0.id).json")) > age(dir.appendingPathComponent("\($1.id).json")) }
    let pids = Set(movable.map(\.pid)), goner = boards().first { $0.id == gone }?.pid
    let rects = lineUp(movable.map { CGSize(width: $0.w!, height: $0.h!) }, in: usable(), avoiding: windows().filter { !pids.contains($0.pid) && $0.pid != goner })
    let plan = Dictionary(uniqueKeysWithValues: zip(movable.map(\.id), rects.map { [$0.minX, $0.minY, $0.width, $0.height] }))
    try? JSONEncoder().encode(plan).write(to: layoutFile, options: .atomic)
    for b in movable where b.pid != getpid() { kill(b.pid, SIGUSR2) }
}

// ---------- the library: quick boards live in temp folders that get wiped, so keep a copy. Boards.app reads this. ----------
let library = dir.appendingPathComponent("library"), shown = dir.appendingPathComponent("shown.tsv")   // shown.tsv: project (or blank) <tab> path
func firstMatch(_ pattern: String, _ s: String) -> [String]? {
    guard let m = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
}
func save(_ path: String, project: String) -> String {   // returns where the board lives from now on
    let fm = FileManager.default, src = URL(fileURLWithPath: path)
    let real = src.resolvingSymlinksInPath().path, temps = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
    var keep = path
    if temps.contains(where: { path.hasPrefix($0) || real.hasPrefix($0) }), let page = try? String(contentsOf: src, encoding: .utf8) {
        let title = (firstMatch("<title>(.*?)</title>", page) ?? firstMatch("<h1[^>]*>(.*?)</h1>", page))?[1].replacingOccurrences(of: "<[^>]+>|&[a-z]+;", with: " ", options: .regularExpression) ?? ""
        var name = title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        if name.isEmpty { name = src.deletingPathExtension().lastPathComponent }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let to = library.appendingPathComponent("\(f.string(from: Date()))-\(name.prefix(60))"), copy = to.appendingPathComponent("board.html")
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        guard (try? page.write(to: copy, atomically: true, encoding: .utf8)) != nil else { return path }
        let ns = page as NSString   // pictures and other files next to the page come along
        for m in (try? NSRegularExpression(pattern: "(?:src|href)\\s*=\\s*[\"']?([^\"'\\s>:#?]+)|url\\([\"']?([^\"'):#?]+)"))?.matches(in: page, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let g = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2), ref = ns.substring(with: g).removingPercentEncoding ?? ""
            let from = src.deletingLastPathComponent().appendingPathComponent(ref), dst = to.appendingPathComponent(ref); var folder: ObjCBool = false
            guard !ref.isEmpty, !ref.hasPrefix("/"), !ref.contains(".."), fm.fileExists(atPath: from.path, isDirectory: &folder), !folder.boolValue else { continue }
            try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: dst); try? fm.copyItem(at: from, to: dst)
        }
        keep = copy.path
        let old = versionsDir(path)   // earlier answers and ink on the temp file move over too
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: versionsDir(keep).path) { try? fm.moveItem(at: old, to: versionsDir(keep)) }
    }
    let log = (try? String(contentsOf: shown, encoding: .utf8)) ?? ""
    if !project.isEmpty || !log.contains("\t\(keep)\n") { try? (log + "\(project)\t\(keep)\n").write(to: shown, atomically: true, encoding: .utf8) }
    return keep
}
// a spot given by hand still has to land on a screen (the user's changes: 2560 wide on the monitor, 1800 on the laptop)
func keepOn(_ r: CGRect, screens: [CGRect]) -> CGRect {
    guard let s = screens.first(where: { $0.contains(r.origin) }) ?? screens.first else { return r }
    let w = min(r.width, s.width), h = min(r.height, s.height)
    return CGRect(x: min(max(r.minX, s.minX), s.maxX - w), y: min(max(r.minY, s.minY), s.maxY - h), width: w, height: h)
}
func usable() -> CGRect {   // the main screen without the menu bar and Dock, plus a small margin
    guard let s = NSScreen.main ?? NSScreen.screens.first, let zero = NSScreen.screens.first else { return CGRect(x: 0, y: 30, width: 1440, height: 870) }
    let v = s.visibleFrame
    return CGRect(x: v.minX, y: zero.frame.maxY - v.maxY, width: v.width, height: v.height).insetBy(dx: 12, dy: 12)
}

// ---------- CLI ----------
var args = Array(CommandLine.arguments.dropFirst())
switch args.first ?? "" {
case "list":
    for b in boards() { print("\(b.id)  \(b.file)") }; exit(0)
case "close":
    let t = args.count > 1 ? args[1] : ""
    for b in boards() where t == "all" || b.id == t { kill(b.pid, SIGTERM) }; exit(0)
case "say":   // whiteboard say ID "text": a speech bubble from Claude on that board
    guard args.count >= 3, let b = boards().first(where: { $0.id == args[1] }) else { print("usage: whiteboard say ID \"text\""); exit(1) }
    try args[2...].joined(separator: " ").write(to: dir.appendingPathComponent("\(b.id).say"), atomically: true, encoding: .utf8)
    kill(b.pid, SIGUSR1); exit(0)
case "note":
    print((try? String(contentsOf: dir.appendingPathComponent("\(args.count > 1 ? args[1] : "").txt"), encoding: .utf8)) ?? ""); exit(0)
case "ink":
    print(dir.appendingPathComponent("\(args.count > 1 ? args[1] : "").png").path); exit(0)
case "wait":   // whiteboard wait ID: blocks until the user presses Done on the board, then prints his answers (JSON)
    let wid = args.count > 1 ? args[1] : "", done = dir.appendingPathComponent("\(wid).done")
    let note = { (try? String(contentsOf: dir.appendingPathComponent("\(wid).txt"), encoding: .utf8)) ?? "" }
    while true {
        if FileManager.default.fileExists(atPath: done.path) { try? FileManager.default.removeItem(at: done); print(note()); exit(0) }
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("\(wid).json")),
              let b = try? JSONDecoder().decode(Board.self, from: d), kill(b.pid, 0) == 0 else { print(note()); exit(1) }   // board closed
        usleep(500_000)
    }
case "versions":   // whiteboard versions FILE: saved versions of the user's ink + answers on that board, oldest first
    guard args.count > 1 else { print("usage: whiteboard versions FILE.html"); exit(1) }
    let vdir = versionsDir(URL(fileURLWithPath: args[1]).standardizedFileURL.path)
    for v in ((try? FileManager.default.contentsOfDirectory(atPath: vdir.path)) ?? []).sorted() {
        let has = ((try? FileManager.default.contentsOfDirectory(atPath: vdir.appendingPathComponent(v).path)) ?? []).sorted()
        print("\(v)  \(has.joined(separator: " "))  \(vdir.appendingPathComponent(v).path)")
    }
    exit(0)
case "windows":   // what's on screen, and where a board of this size would go
    let size = CGSize(width: Double(flag(&args, "--w") ?? "") ?? 720, height: Double(flag(&args, "--h") ?? "") ?? 520)
    let wins = windows()
    let a = usable(); print("screen \(Int(a.width + 24))x\(Int(a.height + 24))")
    for w in wins { print("\(w.app)  x \(Int(w.rect.minX)) y \(Int(w.rect.minY)) w \(Int(w.rect.width)) h \(Int(w.rect.height))") }
    let spot = place(size, in: usable(), avoiding: wins)
    print("board \(Int(size.width))x\(Int(size.height)) would go at x \(Int(spot.x)) y \(Int(spot.y))"); exit(0)
case "page":   // a new Safari tab in the window that already has this site (same sign-in), else the front window
    guard args.count == 2, args[1].hasPrefix("http"), let host = URL(string: args[1])?.host else { print("usage: whiteboard page https://…"); exit(1) }
    let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", """
        on run {u, site}
        tell application "Safari"
        activate
        if (count of windows) is 0 then
        make new document with properties {URL:u}
        return "new window"
        end if
        set target to missing value
        repeat with w in windows
        repeat with t in tabs of w
        set a to ""
        try
        set a to URL of t
        end try
        if target is missing value and (a contains ("//" & site) or a contains ("//www." & site)) then set target to w
        end repeat
        end repeat
        set how to "same-site window"
        if target is missing value then
        set target to front window
        set how to "front window"
        end if
        set index of target to 1
        tell front window to set current tab to (make new tab with properties {URL:u})
        return how
        end tell
        end run
        """, args[1], site]
    try p.run(); p.waitUntilExit(); exit(p.terminationStatus)
case "tidy":   // line every board up again, including ones moved by hand
    tidy(all: true); exit(0)
case "save":   // whiteboard save FILE [--project NAME]: into the library without opening it
    let project = flag(&args, "--project") ?? ""
    guard args.count == 2, FileManager.default.fileExists(atPath: args[1]) else { print("usage: whiteboard save FILE.html [--project NAME]"); exit(1) }
    print(save(URL(fileURLWithPath: args[1]).standardizedFileURL.path, project: project)); exit(0)
case "selftest":
    let area = CGRect(x: 0, y: 0, width: 1000, height: 600), size = CGSize(width: 300, height: 300)
    let left = Win(app: "a", rect: CGRect(x: 0, y: 0, width: 600, height: 600), weight: 3)
    precondition(place(size, in: area, avoiding: [left]).x >= 600, "covers a window when there is room beside it")
    precondition(place(size, in: area, avoiding: []) .x == 340 || place(size, in: area, avoiding: []).x == 360, "not centred on an empty screen")
    let back = Win(app: "b", rect: CGRect(x: 600, y: 0, width: 400, height: 600), weight: 1)
    precondition(place(size, in: area, avoiding: [left, back]).x >= 600, "covers the front window instead of the back one")
    precondition(place(CGSize(width: 2000, height: 2000), in: area, avoiding: [left]) == .zero, "too-big board not at the corner")
    let laptop = [CGRect(x: 0, y: 30, width: 1800, height: 1100)]
    precondition(keepOn(CGRect(x: 2110, y: 140, width: 420, height: 780), screens: laptop) == CGRect(x: 1380, y: 140, width: 420, height: 780), "board left off screen")
    precondition(keepOn(CGRect(x: 100, y: 100, width: 300, height: 300), screens: laptop).origin == CGPoint(x: 100, y: 100), "moved a board that already fit")
    let three = lineUp(Array(repeating: CGSize(width: 180, height: 200), count: 3), in: area, avoiding: [])
    precondition(three.count == 3 && Set(three.map(\.minY)).count == 1 && three[0].maxX < three[1].minX && three[1].maxX < three[2].minX, "three small boards not in one row")
    let column = lineUp(Array(repeating: CGSize(width: 300, height: 250), count: 2), in: area, avoiding: [left])
    precondition(column.allSatisfy { $0.minX >= 600 } && column[0].minX == column[1].minX, "two boards should stack beside the window")
    precondition(lineUp(Array(repeating: CGSize(width: 900, height: 500), count: 3), in: area, avoiding: []).count == 3, "lost a board when they don't fit")
    print("ok"); exit(0)
case "show":
    let ver = flag(&args, "--version") ?? "-"   // default: reopen with the latest version; "none" = blank; or a version name/prefix
    let w = flag(&args, "--w") ?? "720", h = flag(&args, "--h") ?? "520", x = flag(&args, "--x") ?? "-", y = flag(&args, "--y") ?? "-"
    let free = args.contains("--over") ? "over" : args.contains("--free") ? "free" : "sheet"; let stay = args.contains("--stay"), keep = !args.contains("--no-save"), project = flag(&args, "--project") ?? ""   // --stay: Done doesn't close it (drills Claude marks on the board)
    args.removeAll { ["--free", "--over", "--stay", "--no-save"].contains($0) }
    guard args.count >= 2 else { print("usage: whiteboard show FILE.html [--w W] [--h H]"); exit(1) }
    let web = args[1].hasPrefix("http://") || args[1].hasPrefix("https://")   // a board can be a live website
    let path = web ? args[1] : URL(fileURLWithPath: args[1]).standardizedFileURL.path
    if web { guard URL(string: path) != nil else { print("invalid url: \(path)"); exit(1) } }
    else { guard FileManager.default.fileExists(atPath: path) else { print("no such file: \(path)"); exit(1) } }
    let home = web || !keep ? path : save(path, project: project)
    for b in boards() where !b.file.hasPrefix("http") && ["json", "txt", "png"].allSatisfy({ age(dir.appendingPathComponent("\(b.id).\($0)")) > 43200 }) { kill(b.pid, SIGTERM) }   // untouched for 12 h: close it (it's in the library)
    let p = Process()
    p.executableURL = Bundle.main.executableURL!.resolvingSymlinksInPath()   // argv[0] is just "whiteboard" when run from PATH
    p.arguments = ["--run", path, w, h, free, x, y, ver, home, stay ? "stay" : "close"]
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run()
    print(p.processIdentifier); exit(0)
case "--run" where args.count == 10: break
case "" where Bundle.main.url(forResource: "welcome", withExtension: "html") != nil:   // double-clicked in Finder: show what this is
    let p = Process(); p.executableURL = Bundle.main.executableURL!.resolvingSymlinksInPath()
    p.arguments = ["show", Bundle.main.url(forResource: "welcome", withExtension: "html")!.path, "--w", "760", "--h", "600", "--no-save", "--stay", "--version", "none"]
    try p.run(); p.waitUntilExit(); exit(p.terminationStatus)
default:
    print("usage: whiteboard show FILE.html [--w W] [--h H] [--version V|none] [--project NAME] [--stay] [--no-save] | windows | tidy | save FILE | page URL | list | close ID|all | ink ID | note ID | wait ID | versions FILE"); exit(1)
}

// ---------- the board ----------
let path = args[1]; var W = Double(args[2]) ?? 720, H = Double(args[3]) ?? 520
let free = args[4] == "free" || args[4] == "over", over = args[4] == "over", X = Double(args[5]), Y = Double(args[6])   // free: no sheet, only what the page draws shows
let id = String(getpid())
let meta = dir.appendingPathComponent("\(id).json"), ink = dir.appendingPathComponent("\(id).png")
for ext in ["txt", "say", "done", "png"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).\(ext)")) }   // left by an older board that had this process number
var me = Board(id: id, file: path, pid: getpid(), w: nil, h: nil, auto: nil)
func register() { try? JSONEncoder().encode(me).write(to: meta, options: .atomic) }
register()

// versions: like commits. Each close (and each Done, and before an erase) saves the ink layer + answers if they changed.
let vdir = versionsDir(args[8])   // the library copy, so answers outlive the temp file
var layer: Data? = nil, answers: String? = nil, dirty = false
func commit() {
    guard dirty, !path.hasPrefix("http") else { return }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
    let v = vdir.appendingPathComponent(f.string(from: Date()))
    try? FileManager.default.createDirectory(at: v, withIntermediateDirectories: true)
    if let layer { try? layer.write(to: v.appendingPathComponent("ink.png")) }
    try? FileManager.default.removeItem(at: v.appendingPathComponent("board.png"))
    try? FileManager.default.copyItem(at: ink, to: v.appendingPathComponent("board.png"))
    if let answers { try? answers.write(to: v.appendingPathComponent("answers.json"), atomically: true, encoding: .utf8) }
    dirty = false
}
var restore = "null"   // reopening a board brings back its latest version (or --version V, or none)
let saved = ((try? FileManager.default.contentsOfDirectory(atPath: vdir.path)) ?? []).sorted()
if let v = args[7] == "none" ? nil : args[7] == "-" ? saved.last : saved.last(where: { $0.hasPrefix(args[7]) }) {
    layer = try? Data(contentsOf: vdir.appendingPathComponent("\(v)/ink.png"))
    answers = try? String(contentsOf: vdir.appendingPathComponent("\(v)/answers.json"), encoding: .utf8)
    if let answers { try? answers.write(to: dir.appendingPathComponent("\(id).txt"), atomically: true, encoding: .utf8) }
    restore = "{ink: \(layer.map { "'data:image/png;base64,\($0.base64EncodedString())'" } ?? "null"), answers: \(answers ?? "null")}"
}
func quit() -> Never { commit(); tidy(without: id); try? FileManager.default.removeItem(at: meta); exit(0) }
var staying = args[9] == "stay"
signal(SIGTERM, SIG_IGN)
let terminator = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminator.setEventHandler { quit() }
terminator.resume()

// injected into every board: base look, move strip, close ✕, pen layer
let chrome = """
(() => {
  const css = document.createElement('style');
  css.textContent = `html,body{background:\(free ? "transparent" : "#fff")!important;margin:0}
  body{font-family:'Space Grotesk',-apple-system,system-ui,sans-serif;color:#17171c}
  #wb-move{position:fixed;left:\(free ? 0 : 80)px;right:0;top:0;height:\(free ? 14 : 28)px;z-index:2147483646;cursor:grab}
  #wb-ink{position:fixed;inset:0;z-index:2147483645;pointer-events:none}
  body.wb-pen #wb-ink{pointer-events:auto;cursor:crosshair}
  #wb-mode{position:fixed;left:10px;bottom:8px;font:600 11px system-ui;color:#ff4fb6;opacity:0;transition:opacity .15s;z-index:2147483647}
  body.wb-pen #wb-mode{opacity:1}
  #wb-say{position:fixed;left:16px;right:16px;bottom:16px;background:#17171c;color:#fff;border-radius:16px 16px 16px 4px;padding:12px 16px;font:500 15px/1.4 'Space Grotesk',system-ui;
    z-index:2147483647;transform:translateY(20px);opacity:0;transition:all .25s;pointer-events:none;cursor:pointer}
  #wb-say.on{transform:none;opacity:1;pointer-events:auto}
  #wb-say i{display:inline-block;width:8px;height:8px;border-radius:50%;background:#ff4fb6;margin-right:8px}
  #wb-done{position:fixed;right:16px;bottom:16px;z-index:2147483646;font:600 16px 'Space Grotesk',system-ui;color:#fff;background:#17171c;border:0;border-radius:12px;padding:10px 18px;cursor:pointer}`;
  document.head.appendChild(css);
  const post = (m) => window.webkit.messageHandlers.wb.postMessage(m);
  const bub = Object.assign(document.createElement('div'), { id: 'wb-say' });
  document.body.append(bub);
  window.wbSay = (t) => { bub.innerHTML = '<i></i>' + t.replace(/[&<>]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' })[c]); bub.classList.add('on'); };
  bub.onclick = () => bub.classList.remove('on');
  window.wb = { open: (target) => post('open:' + target), note: (text) => post('note:' + text) };   // wb.note() -> whiteboard note ID   // wb.open('https://…') or wb.open('app:Notes')
  const move = Object.assign(document.createElement('div'), { id: 'wb-move' });
  move.addEventListener('mousedown', () => post('drag'));
  const mode = Object.assign(document.createElement('div'), { id: 'wb-mode', textContent: '✎ drawing · P to stop · E to erase' });
  const cv = Object.assign(document.createElement('canvas'), { id: 'wb-ink' });
  document.body.append(cv, move, mode);
  const g = cv.getContext('2d');
  const fit = () => { const d = devicePixelRatio, im = cv.width ? g.getImageData(0, 0, cv.width, cv.height) : null;
    cv.width = innerWidth * d; cv.height = innerHeight * d; g.setTransform(d, 0, 0, d, 0, 0); if (im) g.putImageData(im, 0, 0); };
  fit(); addEventListener('resize', fit);
  let held = false, sticky = false, down = false;
  const pen = () => document.body.classList.toggle('wb-pen', held || sticky);
  addEventListener('keydown', (e) => {
    if (e.target?.closest?.('input,textarea,[contenteditable]')) return;
    if (e.key === 'd' && !e.repeat) { held = true; pen(); }
    if (e.key === 'p') { sticky = !sticky; pen(); }
    if (e.key === 'Escape') post('close');
    if (e.key === 'e') { post('commit'); g.clearRect(0, 0, cv.width, cv.height); post('drew:' + cv.toDataURL()); }   // erase is undoable: the ink before it is saved as a version
  });
  addEventListener('keyup', (e) => { if (e.key === 'd') { held = false; pen(); } });
  cv.addEventListener('pointerdown', (e) => { down = true; g.beginPath(); g.moveTo(e.clientX, e.clientY);
    g.lineCap = g.lineJoin = 'round'; g.lineWidth = 3; g.strokeStyle = '#ff4fb6'; });
  cv.addEventListener('pointermove', (e) => { if (down) { g.lineTo(e.clientX, e.clientY); g.stroke(); } });
  addEventListener('pointerup', () => { if (down) { down = false; post('drew:' + cv.toDataURL()); } });
  // answer boxes: any element with data-answer="a" (textarea/input). Typing saves; Done pings Claude (whiteboard wait ID).
  const boxes = document.querySelectorAll('[data-answer]');
  const answers = () => { const o = {}; boxes.forEach((el) => { o[el.dataset.answer] = el.value ?? el.textContent; }); return JSON.stringify(o); };
  if (boxes.length) {
    addEventListener('input', (e) => { if (e.target.closest?.('[data-answer]')) post('answers:' + answers()); });
    const done = Object.assign(document.createElement('button'), { id: 'wb-done', textContent: 'Done ✓' });
    done.onclick = () => { post('done:' + answers()); done.textContent = 'Sent ✓'; setTimeout(() => { done.textContent = 'Done ✓'; }, 2000); };
    document.body.append(done);
  }
  const r = window.__wbRestore;
  if (r?.answers) boxes.forEach((el) => { const v = r.answers[el.dataset.answer]; if (v != null) el.value = v; });
  if (r?.ink) { const im = new Image(); im.onload = () => g.drawImage(im, 0, 0, im.width / devicePixelRatio, im.height / devicePixelRatio); im.src = r.ink; }
})();
"""

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "w" { quit() }
        // no Edit menu in an accessory app, so route the editing shortcuts to the web view by hand
        let edit: [String: Selector] = ["c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)),
            "x": #selector(NSText.cut(_:)), "a": #selector(NSText.selectAll(_:)),
            "z": e.modifierFlags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))]
        if e.modifierFlags.contains(.command), let k = e.charactersIgnoringModifiers?.lowercased(), let s = edit[k],
           NSApp.sendAction(s, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: e)
    }
}

final class Bridge: NSObject, WKScriptMessageHandler {
    weak var web: WKWebView?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        switch m.body as? String {
        case "close": quit()
        case let s? where s.hasPrefix("note:"):
            guard web?.url?.isFileURL == true else { return }
            try? String(s.dropFirst(5)).write(to: dir.appendingPathComponent("\(id).txt"), atomically: true, encoding: .utf8)
        case let s? where s.hasPrefix("open:"):
            // only Claude's own local boards may open things; a website loaded in a board can't launch apps
            guard web?.url?.isFileURL == true else { return }
            let t = String(s.dropFirst(5)), p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            if t.hasPrefix("app:") { p.arguments = ["-a", String(t.dropFirst(4))] }
            else if t.hasPrefix("http://") || t.hasPrefix("https://") { p.arguments = [t] }   // their default browser
            else if t.hasPrefix("mailto:") { p.arguments = [t] }
            else { return }
            try? p.run()
        case "drag": if let e = NSApp.currentEvent { web?.window?.performDrag(with: e) }
        case "commit": commit()
        case let s? where s.hasPrefix("answers:") || s.hasPrefix("done:"):
            guard web?.url?.isFileURL == true else { return }
            let isDone = s.hasPrefix("done:")
            answers = String(s.drop(while: { $0 != ":" }).dropFirst()); dirty = true
            try? answers!.write(to: dir.appendingPathComponent("\(id).txt"), atomically: true, encoding: .utf8)
            if isDone { commit(); FileManager.default.createFile(atPath: dir.appendingPathComponent("\(id).done").path, contents: nil); NSSound(named: "Tink")?.play()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if !staying { quit() } }   // finished: close, unless Claude answered on the board meanwhile
            }
        case let s? where s.hasPrefix("drew"):
            guard web?.url?.isFileURL == true else { return }
            if let comma = s.firstIndex(of: ",") { layer = Data(base64Encoded: String(s[s.index(after: comma)...])); dirty = true }
            web?.takeSnapshot(with: nil) { img, _ in
                guard let img, let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) else { return }
                try? png.write(to: ink)
            }
        default: break
        }
    }
}

// whiteboard say: SIGUSR1 means "read <id>.say and show it as a bubble"
signal(SIGUSR1, SIG_IGN)
let sayer = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
sayer.setEventHandler {
    guard let t = try? String(contentsOf: dir.appendingPathComponent("\(id).say"), encoding: .utf8),
          let js = try? String(data: JSONEncoder().encode([t]), encoding: .utf8) else { return }
    staying = true
    web.evaluateJavaScript("wbSay(\(js)[0])")
    NSSound(named: "Tink")?.play()
}
sayer.resume()

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let bridge = Bridge()
let conf = WKWebViewConfiguration()
conf.userContentController.add(bridge, name: "wb")
conf.userContentController.addUserScript(WKUserScript(source: "window.__wbRestore = \(restore);\n" + chrome, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
let web = WKWebView(frame: .zero, configuration: conf)
bridge.web = web
if path.hasPrefix("http") {
    guard let url = URL(string: path) else { quit() }
    web.load(URLRequest(url: url))
} else { let f = URL(fileURLWithPath: path); web.loadFileURL(f, allowingReadAccessTo: ProcessInfo.processInfo.environment["WB_ROOT"].map { URL(fileURLWithPath: $0) } ?? f.deletingLastPathComponent()) }   // WB_ROOT: wider read access, e.g. the boards gallery

// no --x/--y: the emptiest spot, so a board doesn't cover the window the user is using or another board
let area = usable(), top = NSScreen.screens.first?.frame.maxY ?? 900
var spot = CGPoint(x: X ?? 0, y: Y ?? 0)
let auto = (X == nil || Y == nil) && !free
if X == nil || Y == nil {
    W = min(W, area.width); H = min(H, area.height)
    spot = place(CGSize(width: W, height: H), in: area, avoiding: windows())
} else if !over {   // --over boards may cover the menu bar on purpose
    let r = keepOn(CGRect(x: X!, y: Y!, width: W, height: H), screens: NSScreen.screens.map { CGRect(x: $0.visibleFrame.minX, y: top - $0.visibleFrame.maxY, width: $0.visibleFrame.width, height: $0.visibleFrame.height) })
    spot = r.origin; W = r.width; H = r.height
}
let origin = NSPoint(x: spot.x, y: top - spot.y - H)
let win = Panel(contentRect: NSRect(origin: origin, size: NSSize(width: W, height: H)),
                styleMask: free ? [.borderless, .resizable, .nonactivatingPanel]
                                : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
win.titlebarAppearsTransparent = true; win.titleVisibility = .hidden   // Apple's close/minimise/zoom buttons, no visible header
win.isMovableByWindowBackground = true
var tidying = false
final class Closer: NSObject, NSWindowDelegate {
    func windowWillClose(_ n: Notification) { quit() }
    func windowDidMove(_ n: Notification) { byHand() }
    func windowDidResize(_ n: Notification) { byHand() }
    func byHand() {   // the user moved it: leave it where he put it
        guard !tidying, me.auto != nil else { return }
        me.auto = false; me.w = win.frame.width; me.h = win.frame.height; register()
    }
}
let closer = Closer(); win.delegate = closer
win.standardWindowButton(.miniaturizeButton)?.isEnabled = false   // only red works: boards close, they don't minimise or go full screen
win.standardWindowButton(.zoomButton)?.isEnabled = false
win.level = over ? .screenSaver : .floating   // --over: above the menu bar too
win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
if free { win.isOpaque = false; win.backgroundColor = .clear; web.setValue(false, forKey: "drawsBackground") }   // shadow follows the drawn shape
else { win.backgroundColor = .white }
win.contentView = web
func goToSpot() {
    guard let d = try? Data(contentsOf: layoutFile), let r = (try? JSONDecoder().decode([String: [Double]].self, from: d))?[id], r.count == 4 else { return }
    tidying = true
    win.setFrame(NSRect(x: r[0], y: (NSScreen.screens.first?.frame.maxY ?? 900) - r[1] - r[3], width: r[2], height: r[3]), display: true)
    tidying = false; me.auto = true
}
signal(SIGUSR2, SIG_IGN)
let tidier = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
tidier.setEventHandler { goToSpot() }
tidier.resume()
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in   // monitor plugged in or out
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { tidy(all: true); if me.auto != nil { goToSpot() } }
}
if auto { me.w = W; me.h = H; me.auto = true; register(); tidy(); goToSpot() }
win.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
