import Foundation
import CryptoKit

enum VaultFault: String, LocalizedError {
    case folder = "Choisis un dossier local accessible dans Sur mon iPhone."
    case denied = "Dossier inaccessible. Dans Fichiers, sélectionne de nouveau le dossier du coffre."
    case damaged = "Clé incorrecte ou données altérées. Aucune réinitialisation effectuée."
    case missing = "Sauvegarde incomplète. Vérifie le dossier choisi et conserve les deux copies."
    case changed = "Une copie a changé. Verrouille le coffre puis vérifie le dossier avant de continuer."
    case format = "Format inconnu ou fichier vide."
    case collision = "Une copie interne différente existe. Conserve-la et vérifie les versions avant de continuer."
    var errorDescription: String? { rawValue }
}

struct Item: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let kind: String
    let ext: String
    let size: Int64
    let date: Date
    var file: String { id.uuidString + ".box" }
}
struct Catalog: Codable, Sendable {
    var items: [Item] = []
    var generation: UInt64 = 0
}
private struct Envelope: Codable {
    let version: Int
    let id: UUID
    let encapsulated: Data
    let wrapped: Data
}
func checked(_ ok: Bool, _ err: VaultFault = .damaged) throws {
    if !ok { throw err }
}
func bytes(_ text: String) -> Data { Data(text.utf8) }
func freshCode() -> String {
    SymmetricKey(size:.bits256).withUnsafeBytes { buf in
        buf.map { String(format:"%02X", $0) }.joined()
    }
}
func normalized(_ s: String) -> String {
    s.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
}
func recovery(_ s: String) throws -> SymmetricKey {
    let text = normalized(s)
    try checked(text.utf8.count == 64 && text.allSatisfy { $0.isASCII && $0.isHexDigit })
    var d = Data()
    var i = text.startIndex
    for _ in 0..<32 {
        let j = text.index(i,offsetBy:2)
        guard let b = UInt8(text[i..<j],radix:16) else { throw VaultFault.damaged }
        d.append(b)
        i = j
    }
    return SymmetricKey(data:d)
}
private func derive(_ key:SymmetricKey, _ purpose:String) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(inputKeyMaterial:key,salt:bytes("GHST-VAULT/v1"),info:bytes(purpose),outputByteCount:32)
}
private func seal(_ d:Data, _ key:SymmetricKey, _ aad:Data) throws -> Data {
    guard let result = try AES.GCM.seal(d,using:key,authenticating:aad).combined else { throw VaultFault.damaged }
    return result
}
private func openBox(_ d:Data, _ key:SymmetricKey, _ aad:Data) throws -> Data {
    do { return try AES.GCM.open(AES.GCM.SealedBox(combined:d),using:key,authenticating:aad) }
    catch { throw VaultFault.damaged }
}
private func limited(_ u:URL, _ max:Int = 16777216) throws -> Data {
    let fh = try FileHandle(forReadingFrom:u)
    defer { try? fh.close() }
    let d = try fh.read(upToCount:max+1) ?? Data()
    try checked(!d.isEmpty && d.count <= max)
    return d
}
private func store(_ d:Data, _ u:URL) throws {
    try d.write(to:u,options:.atomic)
    try checked(try limited(u,max(1,d.count)) == d)
}
private let fm = FileManager.default
private let header = "vault.ghst"
private let indexName = "index.ghst"
private let block = 1024*1024
private func process(_ item: Item, master:SymmetricKey, input:URL, output:URL?, encrypt:Bool, inline:Data? = nil) throws -> Data {
    try checked(item.size > 0 && item.size < 1_099_511_627_776)
    let key = derive(master,"object/"+item.id.uuidString)
    let src:FileHandle? = inline == nil ? try FileHandle(forReadingFrom:input) : nil
    defer { try? src?.close() }
    var dest:FileHandle?
    if let output {
        try checked(!fm.fileExists(atPath:output.path),.collision)
        try Data().write(to:output,options:.withoutOverwriting)
        dest = try FileHandle(forWritingTo:output)
    }
    defer { try? dest?.close() }
    var digest = SHA256()
    var offset:Int64 = 0
    while offset < item.size {
        try Task.checkCancellation()
        let n = Int(min(Int64(block),item.size-offset))
        let required = n + (encrypt ? 0 : 28)
        let aad = bytes("GHST1/\(item.id.uuidString)/\(item.size)/\(offset)")
        try autoreleasepool {
            var data = inline?.subdata(in:Int(offset)..<(Int(offset)+required)) ?? Data()
            while data.count < required {
                guard let part = try src?.read(upToCount:required-data.count), !part.isEmpty else { throw VaultFault.damaged }
                data.append(part)
            }
            let result = encrypt ? try seal(data,key,aad) : try openBox(data,key,aad)
            digest.update(data:encrypt ? data : result)
            try dest?.write(contentsOf:result)
        }
        offset += Int64(n)
    }
    try checked((try src?.read(upToCount:1) ?? Data()).isEmpty)
    try dest?.synchronize()
    return Data(digest.finalize())
}

final class FolderGrant: @unchecked Sendable {
    private let url: URL
    private let granted: Bool
    init(_ u: URL) { url = u; granted = u.startAccessingSecurityScopedResource() }
    deinit { if granted { url.stopAccessingSecurityScopedResource() } }
}
struct Vault {
    var grant: FolderGrant? = nil
    static func destination(in parent: URL, child: String, creating: Bool) throws -> URL {
        let target: URL
        if child.isEmpty {
            try checked(!creating,.folder)
            target = parent
        } else {
            try checked(!child.contains("/") && child != "." && child != "..",.folder)
            target = parent.appendingPathComponent(child,isDirectory:true)
            if creating {
                try checked(!fm.fileExists(atPath:target.path),.collision)
                try fm.createDirectory(at:target,withIntermediateDirectories:false)
            }
            try checked(target.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path == parent.resolvingSymlinksInPath().standardizedFileURL.path,.folder)
        }
        if !creating {
            try checked(fm.fileExists(atPath:target.appendingPathComponent(header).path) && fm.fileExists(atPath:target.appendingPathComponent(indexName).path),.missing)
        }
        return target
    }
    private(set) var external: URL
    let local: URL
    let id: UUID
    private let master: SymmetricKey
    private let envelope: Data
    private var snapshot: Data
    private(set) var catalog: Catalog
    private var indexKey:SymmetricKey { derive(master,"catalog") }
    static func unlocked(_ data:Data, code:String) throws -> (UUID,SymmetricKey) {
        let h = try JSONDecoder().decode(Envelope.self,from:data)
        try checked(h.version == 1 && h.encapsulated.count == 1088)
        let root = try recovery(code)
        let key = derive(root,"wrap/"+h.id.uuidString)
        let seed = try openBox(h.wrapped,key,bytes("GHST1/"+h.id.uuidString)+h.encapsulated)
        let sk = try MLKEM768.PrivateKey(integrityCheckedRepresentation:seed)
        let shared = try sk.decapsulate(h.encapsulated)
        let master = HKDF<SHA256>.deriveKey(inputKeyMaterial:shared,salt:root.withUnsafeBytes { Data($0) },info:bytes("GHST1/master/"+h.id.uuidString),outputByteCount:32)
        return (h.id,master)
    }
    static func create(at dir:URL, home:URL, code:String) throws -> Vault {
        try checked(try fm.contentsOfDirectory(atPath:dir.path).allSatisfy{$0 == ".DS_Store"},.folder)
        let uuid = UUID()
        let sk = try MLKEM768.PrivateKey()
        let kem = try sk.publicKey.encapsulate()
        let key = derive(try recovery(code),"wrap/"+uuid.uuidString)
        let wrapped = try seal(sk.integrityCheckedRepresentation,key,bytes("GHST1/"+uuid.uuidString)+kem.encapsulated)
        let data = try JSONEncoder().encode(Envelope(version:1,id:uuid,encapsulated:kem.encapsulated,wrapped:wrapped))
        let (_,master) = try unlocked(data,code:code)
        let expected = HKDF<SHA256>.deriveKey(inputKeyMaterial:kem.sharedSecret,salt:try recovery(code).withUnsafeBytes { Data($0) },info:bytes("GHST1/master/"+uuid.uuidString),outputByteCount:32)
        try checked(master == expected)
        let idx = try seal(JSONEncoder().encode(Catalog()),derive(master,"catalog"),data)
        try store(data,dir.appendingPathComponent(header))
        try store(idx,dir.appendingPathComponent(indexName))
        return try restore(at:dir,home:home,code:code)
    }
    static func restore(at dir:URL,home:URL,code:String) throws -> Vault {
        let env = try limited(dir.appendingPathComponent(header),8192)
        let (uuid,key) = try unlocked(env,code:code)
        let snap = try limited(dir.appendingPathComponent(indexName))
        let plain = try openBox(snap,derive(key,"catalog"),env)
        let cat = try JSONDecoder().decode(Catalog.self,from:plain)
        let local = home.appendingPathComponent(uuid.uuidString,isDirectory:true)
        try checked(local.standardizedFileURL != dir.standardizedFileURL,.folder)
        try fm.createDirectory(at:local,withIntermediateDirectories:true)
        let old = local.appendingPathComponent(indexName)
        let head = local.appendingPathComponent(header)
        if fm.fileExists(atPath:head.path) { try checked(try limited(head,8192) == env,.collision) }
        if fm.fileExists(atPath:old.path) {
            let previous = try limited(old)
            if previous != snap {
                let decoded = try JSONDecoder().decode(Catalog.self,from:openBox(previous,derive(key,"catalog"),env))
                try checked(decoded.generation < cat.generation,.collision)
            }
        }
        let v = Vault(external:dir,local:local,id:uuid,master:key,envelope:env,snapshot:snap,catalog:cat)
        for item in cat.items {
            let dst = local.appendingPathComponent(item.file)
            let src = dir.appendingPathComponent(item.file)
            try checked(fm.fileExists(atPath:src.path),.missing)
            if !fm.fileExists(atPath:dst.path) {
                let temp = local.appendingPathComponent(UUID().uuidString+".part")
                defer { try? fm.removeItem(at:temp) }
                try fm.copyItem(at:src,to:temp)
                _ = try process(item,master:key,input:temp,output:nil,encrypt:false)
                try fm.moveItem(at:temp,to:dst)
            }
        }
        try store(env,head)
        try store(snap,old)
        if let source = Bundle.main.url(forResource:"GHST-Source-1-3",withExtension:"zip") {
            let file = dir.appendingPathComponent("GHST-Source-1-3.zip")
            if !fm.fileExists(atPath:file.path) { try fm.copyItem(at:source,to:file) }
        }
        return v
    }
    // Copy an existing 1.2 vault without exporting cleartext. Commit the index last.
    func attachBackup(in parent:URL,child:String,permission:FolderGrant?) throws -> Vault {
        try current()
        let target = try Self.destination(in:parent,child:child,creating:true)
        try store(envelope,target.appendingPathComponent(header))
        for item in catalog.items {
            try Task.checkCancellation()
            let output = target.appendingPathComponent(item.file)
            try fm.copyItem(at:local.appendingPathComponent(item.file),to:output)
            _ = try process(item,master:master,input:output,output:nil,encrypt:false)
        }
        if let source = Bundle.main.url(forResource:"GHST-Source-1-3",withExtension:"zip") {
            try fm.copyItem(at:source,to:target.appendingPathComponent("GHST-Source-1-3.zip"))
        }
        try current()
        try store(snapshot,target.appendingPathComponent(indexName))
        var result = self
        result.external = target
        result.grant = permission
        try result.audit()
        return result
    }
    private func requireIndependentDestination() throws {
        #if os(iOS)
        let output = external.resolvingSymlinksInPath().standardizedFileURL.path
        let container = URL(fileURLWithPath:NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path
        try checked(!output.hasPrefix(container + "/") && output != container,.folder)
        #endif
    }
    private func current() throws {
        for folder in [local,external] {
            try checked(try limited(folder.appendingPathComponent(header),8192) == envelope,.changed)
            try checked(try limited(folder.appendingPathComponent(indexName)) == snapshot,.changed)
        }
    }
    private mutating func commit(_ next:Catalog) throws {
        let d = try seal(JSONEncoder().encode(next),indexKey,envelope)
        try checked(d.count <= 16777216)
        try current()
        try store(d,external.appendingPathComponent(indexName))
        try store(d,local.appendingPathComponent(indexName))
        snapshot = d
        catalog = next
        try current()
    }
    mutating func add(_ src:URL,title:String,kind:String,ext:String, inline:Data? = nil) throws {
        try requireIndependentDestination()
        try current()
        let length:Int64
        if let inline { length = Int64(inline.count) } else { length = (try fm.attributesOfItem(atPath:src.path)[.size] as? NSNumber)?.int64Value ?? 0 }
        try checked(length > 0,.format)
        let item = Item(id:UUID(),title:String(title.prefix(180)),kind:kind,ext:ext,size:length,date:Date())
        let a = local.appendingPathComponent(item.file)
        let b = external.appendingPathComponent(item.file)
        let tmp = external.appendingPathComponent(UUID().uuidString+".part")
        defer { try? fm.removeItem(at:tmp) }
        let hash = try process(item,master:master,input:src,output:a,encrypt:true,inline:inline)
        try fm.copyItem(at:a,to:tmp)
        try fm.moveItem(at:tmp,to:b)
        let check = try process(item,master:master,input:b,output:nil,encrypt:false)
        try checked(hash == check)
        try Task.checkCancellation()
        var next = catalog
        next.items.insert(item,at:0)
        next.generation += 1
        try commit(next)
    }
    func extract(_ item:Item, to out:URL) throws {
        do { _ = try process(item,master:master,input:local.appendingPathComponent(item.file),output:out,encrypt:false) }
        catch {
            try? fm.removeItem(at:out)
            _ = try process(item,master:master,input:external.appendingPathComponent(item.file),output:out,encrypt:false)
        }
    }
    func audit() throws {
        try current()
        for item in catalog.items {
            for dir in [external,local] {
                _ = try process(item,master:master,input:dir.appendingPathComponent(item.file),output:nil,encrypt:false)
            }
        }
    }
    mutating func remove(_ item:Item) throws {
        try requireIndependentDestination()
        var next = catalog
        next.items.removeAll { $0.id == item.id }
        next.generation += 1
        try commit(next)
        for folder in [local,external] { try fm.removeItem(at:folder.appendingPathComponent(item.file)) }
    }
}

extension Vault {
    static func wrapNotes(_ data:Data, code:String, original:Data?) throws -> Data {
        let env:Data
        if let original {
            let pair = try JSONDecoder().decode([Data].self,from:original)
            try checked(pair.count == 2)
            env = pair[0]
        } else {
            let uuid = UUID()
            let sk = try MLKEM768.PrivateKey()
            let kem = try sk.publicKey.encapsulate()
            let key = derive(try recovery(code),"wrap/"+uuid.uuidString)
            let wrapped = try seal(sk.integrityCheckedRepresentation,key,bytes("GHST1/"+uuid.uuidString)+kem.encapsulated)
            env = try JSONEncoder().encode(Envelope(version:1,id:uuid,encapsulated:kem.encapsulated,wrapped:wrapped))
        }
        let (_,master) = try unlocked(env,code:code)
        return try JSONEncoder().encode([env,seal(data,derive(master,"notepad"),env)])
    }
    static func unwrapNotes(_ data:Data, code:String) throws -> Data {
        let pair = try JSONDecoder().decode([Data].self,from:data)
        try checked(pair.count == 2)
        let (_,master) = try unlocked(pair[0],code:code)
        return try openBox(pair[1],derive(master,"notepad"),pair[0])
    }
    func read(_ item:Item, start:Int64, count:Int) throws -> Data {
        try checked(start >= 0 && start <= item.size && count >= 0)
        let src = try FileHandle(forReadingFrom:local.appendingPathComponent(item.file))
        defer { try? src.close() }
        let key = derive(master,"object/"+item.id.uuidString)
        let end = min(item.size,start+Int64(count))
        var pos = start
        var out = Data()
        while pos < end {
            let page = pos / Int64(block)
            let offset = page * Int64(block)
            let length = Int(min(Int64(block),item.size-offset))
            try src.seek(toOffset:UInt64(page)*UInt64(block+28))
            let d = try src.read(upToCount:length+28) ?? Data()
            try checked(d.count == length+28)
            let clear = try openBox(d,key,bytes("GHST1/\(item.id.uuidString)/\(item.size)/\(offset)"))
            let high = min(offset+Int64(length),end)
            out.append(clear.subdata(in:Int(pos-offset)..<Int(high-offset)))
            pos = high
        }
        return out
    }
}
