import Foundation
@main struct Verification {
    static func mustFail(_ work:() throws -> Void) throws {
        do { try work() } catch { return }
        throw VaultFault.damaged
    }
    static func main() throws {
        let f = FileManager.default
        let root = f.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let ext = root.appendingPathComponent("backup",isDirectory:true)
        let home = root.appendingPathComponent("first",isDirectory:true)
        let clean = root.appendingPathComponent("reinstall",isDirectory:true)
        try f.createDirectory(at:ext,withIntermediateDirectories:true)
        defer { try? f.removeItem(at:root) }
        let key = freshCode()
        let notes = bytes("Exemple privé 🔒")
        let encrypted = try Vault.wrapNotes(notes,code:key,original:nil)
        try checked(try Vault.unwrapNotes(encrypted,code:key) == notes)
        try mustFail { _ = try Vault.unwrapNotes(encrypted,code:freshCode()) }
        let raw = root.appendingPathComponent("simulated.mov")
        var media = Data(repeating:0xB7,count:2*1024*1024+13)
        media[1048576] = 0x35
        try media.write(to:raw)
        do {
            var v = try Vault.create(at:ext,home:home,code:key)
            try v.add(raw,title:"film test",kind:"film",ext:"mov")
            try v.add(raw,title:"texte test",kind:"note",ext:"txt",inline:notes)
            try v.audit()
            try mustFail { _ = try Vault.create(at:ext,home:home,code:freshCode()) }
            try v.audit()
        }
        try f.removeItem(at:home)
        try f.removeItem(at:raw)
        try mustFail { _ = try Vault.restore(at:ext,home:clean,code:freshCode()) }
        var v = try Vault.restore(at:ext,home:clean,code:key)
        try checked(v.catalog.items.count == 2)
        let video = v.catalog.items[1]
        let note = v.catalog.items[0]
        try checked(try v.read(note,start:0,count:notes.count) == notes)
        try checked(try v.read(video,start:1048571,count:30) == media.subdata(in:1048571..<1048601))
        try v.extract(video,to:raw)
        try checked(try Data(contentsOf:raw) == media)
        let u = ext.appendingPathComponent(video.file)
        let intact = try Data(contentsOf:u)
        var broken = intact
        broken[100] ^= 1
        try broken.write(to:u)
        try mustFail { try v.audit() }
        try intact.dropLast().write(to:u)
        try mustFail { try v.audit() }
        try intact.write(to:u)
        try v.remove(note)
        try v.audit()
        try checked(v.catalog.items.count == 1)
        print("PASS ML-KEM-768, AES-GCM, notes, chunk boundaries, clean restore, wrong key, tampering, truncation and removal")
    }
}
