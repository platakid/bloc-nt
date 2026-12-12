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
private func access<T>(_ dir:URL,_ body:() throws -> T) throws -> T {
    let scoped = dir.startAccessingSecurityScopedResource()
    defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
    let values = try dir.resourceValues(forKeys:[.isDirectoryKey,.isUbiquitousItemKey])
    try checked(dir.isFileURL && values.isDirectory == true && values.isUbiquitousItem != true,.folder)
    let path = dir.resolvingSymlinksInPath().path
    try checked(!path.hasPrefix(URL(fileURLWithPath:NSHomeDirectory()).resolvingSymlinksInPath().path + "/"),.folder)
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
                status = ok
                note = ""
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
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
        pass = ""; confirm = ""
        work({
            try access(dir) {
                let v = try new ? Vault.create(at:dir,home:path,code:code) : Vault.restore(at:dir,home:path,code:code)
                if let data = try? dir.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil) {
                    UserDefaults.standard.set(data,forKey:"folder")
                }
                return v
            }
        },new ? "Coffre créé · deux copies" : "Index authentifié · dossier ouvert")
    }
    private func resetEntry(_ mode:Step) {
        pass = ""
        confirm = ""
        dir = nil
        step = mode
    }
    private func selectFolder(_ url:URL, remembered:Bool = false) {
        do {
            let mode = try access(url) { () throws -> Step in
                let names = try fs.contentsOfDirectory(atPath:url.path)
                if names.contains("vault.ghst") && names.contains("index.ghst") {
                    return .opening
                }
                if names.allSatisfy({ $0 == ".DS_Store" }) { return .creation }
                throw VaultFault.missing
            }
            if remembered && mode != .opening { return }
            if !remembered && mode != step {
                if mode == .opening {
                    message = "Ce dossier contient déjà un coffre. Utilise Ouvrir ou restaurer pour le retrouver, ou choisis un dossier vide."
                } else {
                    message = "Ce dossier est vide. Pour utiliser ta clé pour la première fois, choisis Créer mon coffre."
                }
                return
            }
            pass = ""; confirm = ""
            step = mode
            dir = url
        } catch {
            if !remembered {
                message = create ? "Choisis un dossier vide dans Sur mon iPhone, hors des dossiers d’apps. Aucun fichier n’a été remplacé." : "Sélectionne le dossier de sauvegarde complet dans Sur mon iPhone."
            }
        }
    }
    private var entry:some View {
        VStack(alignment:.leading,spacing:20) {
            Label("Face ID validé",systemImage:"checkmark.shield.fill")
                .font(.subheadline.bold()).foregroundStyle(accent)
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
                Text(create ? "1. Choisis un dossier vide" : "Dossier de sauvegarde").font(.headline)
                Text(create ? "Dans Fichiers, ouvre Sur mon iPhone puis crée un nouveau dossier avec le menu •••. Sélectionne ce dossier vide." : "Choisis le dossier contenant vault.ghst et index.ghst.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button { choose = true } label:{
                    HStack {
                        Label(dir?.lastPathComponent ?? "Choisir dans Fichiers",systemImage:dir == nil ? "folder.badge.plus" : "folder.fill")
                        Spacer()
                        Image(systemName:dir == nil ? "chevron.right" : "checkmark.circle.fill")
                    }.padding()
                }.background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:18))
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
    private func library(_ v:Vault) -> some View {
        let items = v.catalog.items.filter { item in
            (search.isEmpty || item.title.localizedCaseInsensitiveContains(search)) &&
            (filter == "Tout" || item.kind == filter)
        }
        return VStack(alignment:.leading,spacing:18) {
            Text("Coffre").font(.largeTitle.bold())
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
            }.buttonStyle(.plain)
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
                    Button { deletion = item } label:{ Image(systemName:"trash").foregroundStyle(.secondary).padding(8) }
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
            if let d = UserDefaults.standard.data(forKey:"folder") {
                var stale = false
                if let u = try? URL(resolvingBookmarkData:d,options:[],relativeTo:nil,bookmarkDataIsStale:&stale), !stale { selectFolder(u,remembered:true) }
            }
        }
        .onDisappear { activity?.cancel(); pass = "";confirm = ""; store = nil; note = "" }
        .fileImporter(isPresented:$choose,allowedContentTypes:[.folder]) { result in
            if case .success(let u) = result { selectFolder(u) }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.movie,.image,.plainText]) { result in
            guard case .success(let u) = result,let v = store else {return}
            work({
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                return try imported(u,into:v)
            },"Ajout vérifié · deux copies")
        }
        .sheet(isPresented:$selecting) {
            PickMedia { provider in
                selecting = false
                guard let provider,let v = store else { return }
                let job = PhotoImport(provider)
                work({try await job.load(v)},"Ajout vérifié · deux copies")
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
                            },"Note vérifiée · deux copies")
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
