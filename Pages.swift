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
        entered = false
        current = nil
    }
    func request() {
        guard auth == nil else { return }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),ctx.biometryType == .faceID else {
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
            if ok { entered = true }
            else { notice = "Authentification annulée ou refusée." }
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
                        book.current = nil
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) {
                            if UIApplication.shared.applicationState == .active { book.request() }
                        }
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
        .sheet(item:$book.current){ p in Draft(original:p,isNew:!book.pages.contains{$0.id == p.id},book:book) }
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
                if book.entered { Safety(book:book) }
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
