import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import AVKit

private struct PickMedia:UIViewControllerRepresentable {
    let picked:(NSItemProvider?)->Void
    func makeCoordinator()->Coordinator { Coordinator(picked) }
    func makeUIViewController(context:Context)->PHPickerViewController {
        var cfg = PHPickerConfiguration()
        cfg.selectionLimit = 1
        cfg.filter = .any(of:[.images,.videos])
        cfg.preferredAssetRepresentationMode = .current
        let vc = PHPickerViewController(configuration:cfg)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc:PHPickerViewController,context:Context) {}
    final class Coordinator:NSObject,PHPickerViewControllerDelegate {
        let callback:(NSItemProvider?)->Void
        init(_ callback:@escaping (NSItemProvider?)->Void) { self.callback = callback }
        func picker(_ picker:PHPickerViewController,didFinishPicking results:[PHPickerResult]) {
            callback(results.first?.itemProvider)
        }
    }
}
private final class PhotoImport:@unchecked Sendable {
    let provider:NSItemProvider
    private let lock = NSLock()
    private var stopped = false
    init(_ p:NSItemProvider){provider = p}
    func cancel(){lock.lock();stopped = true;lock.unlock()}
    func isStopped()->Bool {lock.lock();defer{lock.unlock()};return stopped}
    func load(_ vault:Vault) async throws -> Vault {
        let type = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) ? UTType.movie : UTType.image
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { (reply:CheckedContinuation<Vault,Error>) in
                provider.loadFileRepresentation(forTypeIdentifier:type.identifier) { url,error in
                    do {
                        if let error { throw error }
                        guard let url,!self.isStopped() else { throw VaultFault.format }
                        let result = try imported(url,into:vault)
                        reply.resume(returning:result)
                    } catch { reply.resume(throwing:error) }
                }
            }
        },onCancel:{self.cancel()})
    }
}
private final class MovieReader:NSObject,AVAssetResourceLoaderDelegate {
    let item:Item
    let store:Vault
    let queue = DispatchQueue(label:"local.pages.movie")
    init(_ s:Vault,_ i:Item) { store = s; item = i }
    func resourceLoader(_ loader:AVAssetResourceLoader,shouldWaitForLoadingOfRequestedResource req:AVAssetResourceLoadingRequest)->Bool {
        if let info = req.contentInformationRequest {
            info.contentLength = item.size
            info.isByteRangeAccessSupported = true
            info.contentType = (UTType(filenameExtension:item.ext) ?? .mpeg4Movie).identifier
        }
        do {
            if let data = req.dataRequest {
                var start = max(data.currentOffset,data.requestedOffset)
                let end = data.requestsAllDataToEndOfResource ? item.size : min(item.size,data.requestedOffset+Int64(data.requestedLength))
                while start < end && !req.isCancelled {
                    let n = Int(min(Int64(1048576),end-start))
                    let d = try store.read(item,start:start,count:n)
                    try checked(d.count == n)
                    data.respond(with:d)
                    start += Int64(n)
                }
            }
            if !req.isCancelled { req.finishLoading() }
        } catch { req.finishLoading(with:error) }
        return true
    }
}
struct MediaView:View {
    let store:Vault
    let item:Item
    @Environment(\.dismiss) private var dismiss
    @State private var reader:MovieReader?
    @State private var player:AVPlayer?
    @State private var content:Data?
    @State private var failure = ""
    var body:some View {
        NavigationStack {
            Group {
                if !failure.isEmpty { Text(failure).padding() }
                else if let player { VideoPlayer(player:player) }
                else if let d = content {
                    if item.kind == "note" {
                        ScrollView { Text(String(decoding:d,as:UTF8.self)).frame(maxWidth:.infinity,alignment:.leading).padding() }
                    } else if let pic = UIImage(data:d) {
                        Image(uiImage:pic).resizable().scaledToFit()
                    } else { Text("Format non pris en charge.") }
                } else { ProgressView() }
            }.navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fermer"){ dismiss() } }
            .task {
                if item.kind == "film" {
                    let r = MovieReader(store,item)
                    reader = r
                    var parts = URLComponents()
                    parts.scheme = "ghstmedia"
                    parts.host = "local"
                    parts.path = "/" + item.file + "." + item.ext
                    guard let url = parts.url else { failure = "Vidéo illisible.";return }
                    let asset = AVURLAsset(url:url)
                    asset.resourceLoader.setDelegate(r,queue:r.queue)
                    player = AVPlayer(playerItem:AVPlayerItem(asset:asset))
                    player?.allowsExternalPlayback = false
                } else {
                    do {
                        try checked(item.size <= 100_000_000,.format)
                        content = try await Task.detached { [store,item] in
                            try store.read(item,start:0,count:Int(item.size))
                        }.value
                    } catch { failure = error.localizedDescription }
                }
            }.onDisappear { player?.pause(); player?.replaceCurrentItem(with:nil); reader = nil }
        }.preferredColorScheme(.dark).tint(accent)
    }
}
private struct FolderPicker: UIViewControllerRepresentable {
    let result: (URL?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(result) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private var callback: ((URL?) -> Void)?
        init(_ result: @escaping (URL?) -> Void) { callback = result }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            callback?(urls.first)
            callback = nil
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            callback?(nil)
            callback = nil
        }
    }
}
private func isInDocuments(_ u: URL) -> Bool {
    let root = URL.documentsDirectory.resolvingSymlinksInPath().standardizedFileURL.path
    let path = u.resolvingSymlinksInPath().standardizedFileURL.path
    return path == root || path.hasPrefix(root + "/")
}
private func access<T>(_ dir:URL,_ body:() throws -> T) throws -> T {
    let scoped = dir.startAccessingSecurityScopedResource()
    defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
    let values = try dir.resourceValues(forKeys:[.isDirectoryKey,.isUbiquitousItemKey])
    try checked(dir.isFileURL && values.isDirectory == true && values.isUbiquitousItem != true,.folder)
    let path = dir.resolvingSymlinksInPath().path
    try checked(isInDocuments(dir) || !path.hasPrefix(URL(fileURLWithPath:NSHomeDirectory()).resolvingSymlinksInPath().path + "/"),.folder)
    return try body()
}
private func imported(_ input:URL, into original:Vault) throws -> Vault {
    let ext = input.pathExtension.lowercased()
    guard let type = UTType(filenameExtension:ext) else { throw VaultFault.format }
    let kind:String
    if type.conforms(to:.image) { kind = "photo" }
    else if type.conforms(to:.movie) { kind = "film" }
    else if type.conforms(to:.plainText) { kind = "note" }
    else { throw VaultFault.format }
    var v = original
    try access(v.external) { try v.add(input,title:input.lastPathComponent,kind:kind,ext:ext) }
    return v
}
struct Safety:View {
    @ObservedObject var book:Notebook
    @State private var dir:URL?
    @State private var store:Vault?
    private enum Step { case welcome, creation, opening }
    @State private var step:Step = .welcome
    @State private var started = false
    private var create:Bool { step == .creation }
    private var valid:Bool { length == 64 && normalized(pass).allSatisfy { $0.isASCII && $0.isHexDigit } }
    private var match:Bool { valid && normalized(pass) == normalized(confirm) }
    @State private var pass = ""
    @State private var confirm = ""
    @State private var choose = false
    @State private var grant: FolderGrant?
    @State private var folderNotice = ""
    @State private var localMode = false
    @State private var child = ""
    @State private var receivedFolder = false
    @State private var localFolders:[String] = []
    @State private var importing = false
    @State private var busy = false
    @State private var activity:Task<Void,Never>?
    @State private var selecting = false
    @State private var preview:Item?
    @State private var deletion:Item?
    @State private var message = ""
    @State private var note = ""
    @State private var editing = false
    @State private var search = ""
    @State private var status = ""
    @State private var filter = "Tout"
    private var length:Int { normalized(pass).count }
    private var home:URL { base.appendingPathComponent("copies",isDirectory:true) }
    private func work(_ block:@escaping @Sendable () async throws -> Vault,_ ok:String) {
        guard !busy else { return }
        busy = true
        status = ""
        let job = Task.detached(priority:.userInitiated){ try await block() }
        activity = Task { @MainActor in
            defer { busy = false }
            do {
                let v = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{job.cancel()})
                guard !Task.isCancelled && book.entered else { return }
                store = v
                localMode = isInDocuments(v.external)
                grant = v.grant
                status = localMode ? "Lecture seule · sauvegarde à configurer" : ok
                note = ""
            } catch {
                guard !Task.isCancelled else { return }
                message = store == nil ? error.localizedDescription : "Opération non confirmée. Conserve tes originaux. Vérifie le dossier avant de réessayer. " + error.localizedDescription
            }
        }
    }
    private func unlock() {
        guard let dir else { return }
        let code = normalized(pass)
        guard (try? recovery(code)) != nil, !create || normalized(confirm) == code else {
            message = "Vérifie les 64 caractères et la confirmation.";return
        }
        let new = create
        let path = home
        let permission = grant
        let name = child
        let own = localMode
        pass = ""; confirm = ""
        work({
            try access(dir) {
                if new && isInDocuments(dir) { throw VaultFault.folder }
                let bookmark:Data?
                if own { bookmark = nil }
                else { bookmark = try dir.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil) }
                let target = try Vault.destination(in:dir, child:name, creating:new)
                var v = try new ? Vault.create(at:target,home:path,code:code) : Vault.restore(at:target,home:path,code:code)
                v.grant = permission
                let defaults = UserDefaults.standard
                defaults.removeObject(forKey:"folder")
                if own {
                    if target.deletingLastPathComponent().standardizedFileURL.path == URL.documentsDirectory.standardizedFileURL.path {
                        defaults.set(["local":true,"name":target.lastPathComponent] as [String:Any],forKey:"savedFolder12")
                    }
                } else if let data = bookmark {
                    defaults.set(["bookmark":data,"name":name] as [String:Any],forKey:"savedFolder12")
                }
                return v
            }
        },new ? "Coffre créé · deux copies" : "Index authentifié · dossier ouvert")
    }
    private func resetEntry(_ mode:Step) {
        pass = ""; confirm = ""; dir = nil; grant = nil
        folderNotice = ""; child = ""; localMode = false
        localFolders = []
        if mode == .opening {
            let docs = URL.documentsDirectory
            let children = (try? fs.contentsOfDirectory(atPath:docs.path)) ?? []
            localFolders = children.filter { name in
                name.hasPrefix("Bloc-") && (try? Vault.destination(in:docs,child:name,creating:false)) != nil
            }.sorted()
        }
        step = mode
    }
    private func selectFolder(_ url:URL, remembered:Bool = false, subdir:String = "") {
        let creating = !remembered && create
        let lease = FolderGrant(url)
        do {
            let name = try access(url) { () throws -> String in
                if creating {
                    try checked(!isInDocuments(url),.folder)
                    let existing = try fs.contentsOfDirectory(atPath:url.path)
                    if existing.contains("vault.ghst") || existing.contains("index.ghst") { throw VaultFault.collision }
                    return "Bloc-" + String(UUID().uuidString.prefix(8))
                }
                _ = try Vault.destination(in:url,child:subdir,creating:false)
                return subdir
            }
            pass = ""; confirm = ""
            grant = lease
            child = name
            localMode = isInDocuments(url)
            step = creating ? .creation : .opening
            dir = url
            folderNotice = creating ? "Dossier choisi. Bloc créera « " + name + " » à cet emplacement." : "Dossier du coffre reconnu."
        } catch {
            resetEntry(remembered ? .welcome : step)
            if creating && isInDocuments(url) {
                folderNotice = "Sélectionne un dossier hors de Bloc dans Sur mon iPhone. Une copie dans Bloc disparaîtrait avec l’app."
            } else if let fault = error as? VaultFault, fault == .collision {
                folderNotice = "Un coffre existe déjà ici. Choisis Ouvrir ou restaurer, ou sélectionne un autre emplacement."
            } else {
                let ns = error as NSError
                folderNotice = "Dossier inaccessible ou incomplet. " + error.localizedDescription + " (" + ns.domain + " " + String(ns.code) + ")"
            }
        }
    }
    private func resumeFolder() {
        let defaults = UserDefaults.standard
        let info = defaults.dictionary(forKey:"savedFolder12")
        let name = info?["name"] as? String ?? ""
        if info?["local"] as? Bool == true {
            selectFolder(URL.documentsDirectory,remembered:true,subdir:name)
            return
        }
        guard let data = (info?["bookmark"] as? Data) ?? defaults.data(forKey:"folder") else { return }
        var stale = false
        if let u = try? URL(resolvingBookmarkData:data,options:[],relativeTo:nil,bookmarkDataIsStale:&stale), !stale {
            selectFolder(u,remembered:true,subdir:name)
        } else { folderNotice = "Sélectionne à nouveau le dossier de sauvegarde." }
    }
    private var entry:some View {
        VStack(alignment:.leading,spacing:20) {
            Label("Face ID validé",systemImage:"checkmark.shield.fill")
                .font(.subheadline.bold()).foregroundStyle(accent)
            if !folderNotice.isEmpty {
                Text(folderNotice).font(.subheadline).foregroundStyle(dir == nil ? Color.orange : accent).fixedSize(horizontal:false,vertical:true)
            }
            if step == .welcome {
                Text("Ton coffre privé").font(.largeTitle.bold())
                Text("Tu as généré ta clé sur ton ordinateur et tu n’as encore rien enregistré ? Crée ton coffre avec cette clé.")
                    .foregroundStyle(.secondary)
                Button { resetEntry(.creation) } label:{
                    Label("Créer mon coffre",systemImage:"plus.circle.fill").font(.headline)
                        .frame(maxWidth:.infinity).padding(.vertical,12)
                }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                Text("Tu as déjà un dossier de sauvegarde ?").font(.subheadline).foregroundStyle(.secondary)
                Button { resetEntry(.opening) } label:{
                    Label("Ouvrir ou restaurer",systemImage:"folder").font(.headline)
                        .frame(maxWidth:.infinity).padding(.vertical,12)
                }.buttonStyle(.bordered)
            } else {
                Button { resetEntry(.welcome) } label:{ Label("Retour",systemImage:"chevron.left") }
                Text(create ? "Créer mon coffre" : "Ouvrir mon coffre").font(.largeTitle.bold())
                Text(create ? "1. Choisis un emplacement" : "Dossier de sauvegarde").font(.headline)
                Text(create ? "Une seule fois, ouvre un dossier de Sur mon iPhone hors de Bloc puis touche Ouvrir. Chaque ajout y sera sauvegardé automatiquement." : "Choisis le dossier contenant vault.ghst et index.ghst.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    receivedFolder = false
                    folderNotice = ""
                    choose = true
                } label:{
                    HStack {
                        Label(localMode ? "Sur mon iPhone / Bloc" : (dir?.lastPathComponent ?? "Choisir dans Fichiers"),systemImage:dir == nil ? "folder.badge.plus" : "folder.fill")
                        Spacer()
                        Image(systemName:dir == nil ? "chevron.right" : "checkmark.circle.fill")
                    }.padding()
                }.background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:18))
                if !create && !localFolders.isEmpty {
                    Text("Coffres dans Bloc").font(.subheadline.bold())
                    ForEach(localFolders,id: \.self) { name in
                        Button { selectFolder(URL.documentsDirectory,subdir:name) } label: {
                            Label(name,systemImage:"lock.fill")
                        }.buttonStyle(.bordered)
                    }
                }
                if localMode {
                    Text("Ancien coffre local. Déverrouille-le pour activer la sauvegarde automatique sans recopier toi-même les fichiers.").foregroundStyle(.orange).font(.footnote)
                }
                if dir != nil {
                    Text(create ? "2. Entre ta clé générée hors ligne" : "Entre ta clé de récupération").font(.headline)
                    SecureField("Clé de 64 caractères",text:$pass).keyboardType(.asciiCapable)
                        .padding().background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:18))
                    Text("\(length) / 64 · chiffres 0 à 9 et lettres A à F").font(.caption.monospaced()).foregroundStyle(.secondary)
                    if length >= 64 && !valid { Text("Format de clé invalide.").foregroundStyle(.orange) }
                    if create {
                        SecureField("Confirme la même clé",text:$confirm).keyboardType(.asciiCapable)
                            .padding().background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:18))
                        Text("\(normalized(confirm).count) / 64").font(.caption.monospaced()).foregroundStyle(.secondary)
                        if valid && !confirm.isEmpty {
                            if match { Label("Les deux clés correspondent",systemImage:"checkmark.circle").foregroundStyle(accent) }
                            else if normalized(confirm).count >= 64 { Text("Les deux saisies sont différentes.").foregroundStyle(.orange) }
                        }
                        Text("Garde ta clé hors du dossier. Sans elle, tu ne pourras pas récupérer le contenu.").foregroundStyle(.orange).font(.footnote)
                    }
                    Button(action:unlock){ Text(create ? "Créer et chiffrer" : "Déchiffrer").bold().frame(maxWidth:.infinity).padding(9) }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(!valid || (create && !match))
                }
                if !create {
                    Button("Première utilisation ? Créer mon coffre"){ resetEntry(.creation) }
                }
            }
            Text("ML-KEM-768   /   AES-256-GCM").font(.caption.monospaced()).foregroundStyle(.secondary)
        }.textInputAutocapitalization(.never).autocorrectionDisabled().padding(22)
    }
    private func migrate(_ original:Vault, to parent:URL) {
        let permission = FolderGrant(parent)
        let name = "Bloc-" + String(UUID().uuidString.prefix(8))
        work({
            try access(parent) {
                try checked(!isInDocuments(parent),.folder)
                let names = try fs.contentsOfDirectory(atPath:parent.path)
                try checked(!names.contains("vault.ghst") && !names.contains("index.ghst"),.collision)
                let data = try parent.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
                let updated = try original.attachBackup(in:parent,child:name,permission:permission)
                UserDefaults.standard.set(["bookmark":data,"name":name] as [String:Any],forKey:"savedFolder12")
                return updated
            }
        },"Sauvegarde activée · contenu vérifié")
    }
    private func library(_ v:Vault) -> some View {
        let items = v.catalog.items.filter { item in
            (search.isEmpty || item.title.localizedCaseInsensitiveContains(search)) &&
            (filter == "Tout" || item.kind == filter)
        }
        return VStack(alignment:.leading,spacing:18) {
            Text("Coffre").font(.largeTitle.bold())
            if localMode {
                VStack(alignment:.leading,spacing:12) {
                    Label("Active la sauvegarde automatique",systemImage:"externaldrive.badge.plus").font(.headline)
                    Text("Choisis une seule fois un dossier indépendant dans Sur mon iPhone, hors de Bloc. Le contenu actuel y sera copié et vérifié, puis chaque nouvel ajout sera sauvegardé.").font(.subheadline)
                    Button("Choisir le dossier de sauvegarde") { receivedFolder = false; choose = true }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black)
                }.padding().background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:20))
            } else {
                Label("Sauvegarde automatique",systemImage:"checkmark.shield.fill").foregroundStyle(accent)
            }
            VStack(alignment:.leading,spacing:10) {
                HStack { Image(systemName:"externaldrive.badge.checkmark");Text(v.external.lastPathComponent).lineLimit(1);Spacer();Text("v\(v.catalog.generation)").monospacedDigit() }
                Text("\(v.catalog.items.count) éléments").font(.title.bold())
                Text(status).font(.footnote)
                Button("Vérifier les deux copies") { work({try access(v.external){ try v.audit() };return v},"Intégrité des deux copies vérifiée") }.font(.subheadline.bold()).tint(.black)
            }.padding(20).frame(maxWidth:.infinity,alignment:.leading).foregroundStyle(.black).background(accent,in:RoundedRectangle(cornerRadius:24))
            HStack(spacing:12) {
                Button { selecting = true } label:{ tile("photo.stack","Photos") }
                Button{ importing = true } label:{ tile("folder","Fichiers") }
                Button{ editing = true } label:{ tile("square.and.pencil","Texte") }
            }.buttonStyle(.plain).disabled(localMode)
            Text("Les originaux restent dans Photos ou Fichiers.").foregroundStyle(.secondary).font(.caption)
            TextField("Rechercher",text:$search).padding(12).background(.white.opacity(0.07),in:Capsule())
            Picker("",selection:$filter) {
                Text("Tout").tag("Tout"); Text("Photos").tag("photo"); Text("Vidéos").tag("film"); Text("Notes").tag("note")
            }.pickerStyle(.segmented)
            if items.isEmpty { Text("Aucun élément").foregroundStyle(.secondary).padding() }
            ForEach(items) { item in
                HStack(spacing:14) {
                    Button { preview = item } label:{
                        HStack(spacing:14){
                            Image(systemName:item.kind == "film" ? "play.rectangle" : item.kind == "photo" ? "photo" : "doc.text").font(.title2).foregroundStyle(accent)
                            VStack(alignment:.leading,spacing:5) {
                                Text(item.title).font(.headline).lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount:item.size,countStyle:.file)+" · "+item.date.formatted(date:.numeric,time:.omitted)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if !localMode { Button { deletion = item } label:{ Image(systemName:"trash").foregroundStyle(.secondary).padding(8) } }
                }
                Divider()
            }
        }.padding(20)
    }
    private func tile(_ symbol:String,_ text:String)->some View {
        VStack(spacing:10){ Image(systemName:symbol).font(.title2);Text(text).font(.caption.bold()) }
            .frame(maxWidth:.infinity).padding(.vertical,18).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:18))
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                if let v = store { library(v) } else { entry }
            }.disabled(busy)
            .overlay { if busy { ProgressView("Vérification et écriture…").padding(26).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:24)) } }
            .toolbar {
                ToolbarItem(placement:.topBarLeading){ Text("GHST   /   01").font(.caption.monospaced().bold()).tracking(2) }
                ToolbarItem(placement:.topBarTrailing){ Button { book.lock() } label:{ Image(systemName:"lock.fill") } }
            }
        }.preferredColorScheme(.dark).tint(accent)
        .onAppear {
            guard !started else { return }
            started = true
            resumeFolder()
        }
        .onDisappear {
            if !book.entered { activity?.cancel(); pass = "";confirm = ""; store = nil; note = ""; grant = nil }
        }
        .sheet(isPresented:$choose,onDismiss:{
            if !receivedFolder {
                if store == nil { folderNotice = "Aucun dossier reçu. Sélectionne un dossier indépendant de Bloc." }
                else { status = "Dossier non choisi · ajout désactivé" }
            }
        }) {
            FolderPicker { u in
                if let u {
                    receivedFolder = true
                    if let v = store, localMode { migrate(v,to:u) }
                    else { selectFolder(u) }
                }
                choose = false
            }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.movie,.image,.plainText]) { result in
            guard case .success(let u) = result,let v = store else {return}
            work({
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                return try imported(u,into:v)
            },"Ajout sauvegardé et vérifié")
        }
        .sheet(isPresented:$selecting) {
            PickMedia { provider in
                selecting = false
                guard let provider,let v = store else { return }
                let job = PhotoImport(provider)
                work({try await job.load(v)},"Ajout sauvegardé et vérifié")
            }
        }
        .sheet(item:$preview){ item in if let v = store { MediaView(store:v,item:item) } }
        .sheet(isPresented:$editing) {
            NavigationStack {
                TextEditor(text:$note).padding().autocorrectionDisabled().navigationTitle("Texte privé")
                    .toolbar {
                        ToolbarItem(placement:.cancellationAction){Button("Annuler"){ editing = false;note = "" }}
                        ToolbarItem(placement:.confirmationAction){ Button("Chiffrer") {
                            guard let old = store else {return}
                            let text = note
                            editing = false
                            work({
                                var v = old
                                try access(v.external){ try v.add(v.local,title:String(text.prefix(42)),kind:"note",ext:"txt",inline:bytes(text)) }
                                return v
                            },"Note sauvegardée et vérifiée")
                        }.disabled(note.isEmpty) }
                    }
            }.interactiveDismissDisabled().preferredColorScheme(.dark)
        }
        .confirmationDialog("Supprimer des deux copies ?",isPresented:Binding(get:{deletion != nil},set:{ if !$0 { deletion = nil } }),titleVisibility:.visible,presenting:deletion){ item in
            Button("Supprimer définitivement",role:.destructive){
                guard let old = store else {return}
                work({ var v = old; try access(v.external){try v.remove(item)};return v },"Suppression effectuée")
            }
        }
        .alert("Opération interrompue",isPresented:Binding(get:{!message.isEmpty},set:{if !$0 {message = ""}})){ Button("OK"){} } message:{Text(message)}
    }
}
