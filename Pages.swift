import SwiftUI
import LocalAuthentication
import Security
import UIKit

let fs = FileManager.default
let base = URL.applicationSupportDirectory.appendingPathComponent("Pages",isDirectory:true)
let accent = Color(red:0.41,green:0.96,blue:0.76)
func prepareDir(_ url:URL) throws {
    var u = url
    try fs.createDirectory(at:u,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
    var options = URLResourceValues()
    options.isExcludedFromBackup = true
    try u.setResourceValues(options)
}
func noteSecret(create:Bool) throws -> String {
    var q:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"ca.ghst.pages.notes.v1",kSecAttrAccount as String:"pages"]
    var get = q
    get[kSecReturnData as String] = true
    var result:CFTypeRef?
    let status = SecItemCopyMatching(get as CFDictionary,&result)
    if status == errSecSuccess,let data = result as? Data,let key = String(data:data,encoding:.utf8) { return key }
    try checked(create && status == errSecItemNotFound,.denied)
    let key = freshCode()
    q[kSecValueData as String] = bytes(key)
    q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    try checked(SecItemAdd(q as CFDictionary,nil) == errSecSuccess,.denied)
    return key
}
struct Page:Identifiable,Codable {
    var id = UUID()
    var text = ""
    var date = Date()
}
@MainActor final class Notebook:ObservableObject {
    @Published var pages:[Page] = []
    @Published var current:Page?
    @Published var entered = false
    @Published var intro = false
    var pendingIntro = false
    @Published var notice = ""
    private let file = base.appendingPathComponent("pages.bin")
    private var auth:LAContext?
    private var epoch = UUID()
    var available = true
    init() {
        do {
            try prepareDir(base)
            if fs.fileExists(atPath:file.path) {
                let clear = try Vault.unwrapNotes(Data(contentsOf:file),code:noteSecret(create:false))
                pages = try JSONDecoder().decode([Page].self,from:clear)
            }
        } catch { available = false; notice = "Notes locales inaccessibles. Aucune donnée remplacée." }
    }
    func save(_ list:[Page]) {
        guard available else { notice = "Notes en lecture seule."; return }
        do {
            let old = fs.fileExists(atPath:file.path) ? try Data(contentsOf:file) : nil
            let data = try Vault.wrapNotes(JSONEncoder().encode(list),code:noteSecret(create:old == nil),original:old)
            try data.write(to:file,options:[.atomic,.completeFileProtection])
            pages = list
        } catch { notice = "Échec de l’enregistrement des notes." }
    }
    func lock() {
        epoch = UUID()
        auth?.invalidate()
        auth = nil
        pendingIntro = false
        intro = false
        entered = false
        current = nil
    }
    func request() {
        guard intro, auth == nil, !entered else { return }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),ctx.biometryType == .faceID else {
            intro = false
            notice = "Face ID indisponible. Aucun accès accordé."
            return
        }
        let id = UUID()
        epoch = id
        auth = ctx
        Task {
            let ok = (try? await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,localizedReason:"Confirmer ton identité pour cette note.")) == true
            guard epoch == id else { return }
            ctx.invalidate()
            auth = nil
            withAnimation(.easeOut(duration:0.28)) {
                intro = false
                if ok { entered = true }
                else { notice = "Authentification annulée ou refusée." }
            }
        }
    }
}
struct Draft:View {
    let original:Page
    let isNew:Bool
    @ObservedObject var book:Notebook
    @State private var text = ""
    @FocusState private var focus:Bool
    var body:some View {
        NavigationStack {
            TextEditor(text:$text).font(.body).padding(.horizontal,15).focused($focus)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onAppear { text = original.text; focus = true }
                .onChange(of:text) { _,s in
                    if isNew && s == "dumpUNLOCK0715 " {
                        text = ""
                        focus = false
                        book.pendingIntro = true
                        book.current = nil
                    }
                }
                .navigationTitle(isNew ? "Nouvelle note" : "Modifier").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Annuler"){ book.current = nil } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("OK") {
                            if !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                                book.save([Page(id:original.id,text:text,date:Date())]+book.pages.filter{$0.id != original.id})
                            }
                            book.current = nil
                        }
                    }
                }
        }.interactiveDismissDisabled()
    }
}
struct Cover:View {
    @ObservedObject var book:Notebook
    @State private var query = ""
    var body:some View {
        NavigationStack {
            List {
                ForEach(book.pages.filter{query.isEmpty || $0.text.localizedCaseInsensitiveContains(query)}) { p in
                    Button { book.current = p } label:{
                        VStack(alignment:.leading,spacing:5) {
                            Text(p.text.components(separatedBy:.newlines).first ?? "").font(.headline).lineLimit(1)
                            Text(p.date.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(.secondary).font(.caption)
                        }.padding(.vertical,5)
                    }.tint(.primary)
                    .swipeActions { Button("Supprimer",role:.destructive){ book.save(book.pages.filter{$0.id != p.id}) } }
                }
            }.overlay {
                if book.pages.isEmpty { ContentUnavailableView("Aucune note",systemImage:"note.text",description:Text("Touche le crayon pour écrire.")) }
            }
            .navigationTitle("Notes").searchable(text:$query,prompt:"Rechercher")
            .toolbar {
                ToolbarItem(placement:.bottomBar){ Text("\(book.pages.count) notes").font(.caption) }
                ToolbarItem(placement:.bottomBar){ Button { book.current = Page() } label:{ Image(systemName:"square.and.pencil").font(.title2) } }
            }
        }.tint(.orange)
        .sheet(item:$book.current,onDismiss:{
            guard book.pendingIntro else { return }
            book.pendingIntro = false
            if UIApplication.shared.applicationState == .active {
                book.intro = true
            }
        }){ p in Draft(original:p,isNew:!book.pages.contains{$0.id == p.id},book:book) }
        .alert("Notes",isPresented:Binding(get:{ !book.notice.isEmpty },set:{ if !$0 { book.notice = "" } })){ Button("OK"){} } message:{ Text(book.notice) }
    }
}

@main struct PagesApp:App {
    @StateObject private var book = Notebook()
    @Environment(\.scenePhase) private var phase
    @State private var shield:UIWindow?
    var body:some Scene {
        WindowGroup {
            Group {
                if book.intro { VaultIntro(book:book).transition(.opacity) }
                else if book.entered { Safety(book:book).transition(.opacity.combined(with:.scale(scale:0.97))) }
                else { Cover(book:book) }
            }.onChange(of:phase) { _,p in
                if p == .active { shield?.isHidden = true; shield = nil }
                else {
                    if shield == nil,let scene = UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}).first {
                        let win = UIWindow(windowScene:scene)
                        win.windowLevel = .alert + 5
                        let vc = UIViewController()
                        vc.view.backgroundColor = .systemBackground
                        win.rootViewController = vc
                        win.isHidden = false
                        shield = win
                    }
                    if p == .background { book.lock() }
                }
            }
        }
    }
}

// Decorative transition only. The authentication result is the sole entry gate.
private struct VaultIntro: View {
    @ObservedObject var book: Notebook
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var start = Date()
    @State private var ready = false
    private let mint = Color(red:0.43,green:1,blue:0.78)
    private func smooth(_ t:Double) -> Double {
        let x = min(1.0,max(0.0,t))
        return x*x*(3-2*x)
    }
    private func dial(_ c:inout GraphicsContext,_ size:CGSize,_ t:Double) {
        let r = min(size.width,size.height)*0.39
        let spin = smooth(t/1.24)
        let converge = smooth((t-0.10)/0.9)
        let flash = sin(Double.pi*smooth((t-0.96)/0.42))
        c.translateBy(x:size.width/2,y:size.height/2)
        for i in 0..<72 {
            let f = Double(i)/72.0
            let a = f*2*Double.pi + spin*Double.pi/3
            let fade = smooth((t-0.50*f)/0.36)
            let inner = r * CGFloat(1.08 + (1-converge)*0.18)
            let tip = inner + r*(i%6 == 0 ? 0.092 : 0.028)
            let x = CGFloat(cos(a)), y = CGFloat(sin(a))
            var p = Path()
            p.move(to:CGPoint(x:x*inner,y:y*inner))
            p.addLine(to:CGPoint(x:x*tip,y:y*tip))
            c.stroke(p,with:.color(mint.opacity(fade*(i%6 == 0 ? 0.92 : 0.36))),lineWidth:i%6 == 0 ? 2 : 1)
        }
        for i in 0..<3 {
            let direction:Double = i == 1 ? -1 : 1
            let progress = smooth((t-Double(i)*0.11)/0.96)
            let radius = r * CGFloat(0.94-Double(i)*0.15+(1-progress)*0.27)
            let rect = CGRect(x:-radius,y:-radius,width:2*radius,height:2*radius)
            c.stroke(Path(ellipseIn:rect),with:.color(mint.opacity(0.11*progress)),lineWidth:1)
            for j in 0..<3 {
                let a = Double(j)*120 + direction*(1-progress)*205 - 90
                var arc = Path()
                arc.addArc(center:.zero,radius:radius,startAngle:.degrees(a),endAngle:.degrees(a+progress*(i == 1 ? 36 : 96)),clockwise:false)
                c.stroke(arc,with:.color(mint.opacity(progress*(0.5+flash*0.35))),style:StrokeStyle(lineWidth:i == 1 ? 3 : 1.5,lineCap:.round))
            }
        }
        if flash > 0 {
            let radius = r * CGFloat(0.42+smooth((t-0.96)/0.42)*0.8)
            c.stroke(Path(ellipseIn:CGRect(x:-radius,y:-radius,width:radius*2,height:radius*2)),with:.color(mint.opacity(flash*0.65)),lineWidth:2)
        }
    }
    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors:[mint.opacity(0.13),.clear],center:.center,startRadius:0,endRadius:220)
            if !reduce {
                TimelineView(.animation(minimumInterval:1.0/60,paused:ready)){ frame in
                    Canvas { ctx,size in
                        let t = ready ? 1.5 : max(0,frame.date.timeIntervalSince(start))
                        dial(&ctx,size,t)
                    }.frame(width:308,height:308)
                }.accessibilityHidden(true)
            }
            Image(systemName:"faceid").font(.system(size:58,weight:.light))
                .foregroundStyle(mint).shadow(color:mint.opacity(0.5),radius:16)
                .scaleEffect(ready || reduce ? 1 : 0.78)
                .accessibilityLabel("Identification Face ID")
            VStack(spacing:9) {
                Text("G H S T").font(.system(size:18,weight:.semibold,design:.monospaced)).tracking(5)
                Text("IDENTIFICATION").font(.system(size:11,weight:.medium,design:.monospaced)).tracking(3).foregroundStyle(mint)
            }.foregroundStyle(.white).offset(y:183)
        }
        .task {
            start = Date()
            do { try await Task.sleep(nanoseconds:reduce ? 160_000_000 : 1_360_000_000) }
            catch { return }
            guard !Task.isCancelled, book.intro else { return }
            guard UIApplication.shared.applicationState == .active else { book.lock();return }
            if reduce { ready = true }
            else {
                withAnimation(.easeOut(duration:0.16)){ ready = true }
                UIImpactFeedbackGenerator(style:.light).impactOccurred()
            }
            book.request()
        }
    }
}
