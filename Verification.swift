import Foundation
@main struct Verification {
    static func mustFail(_ work:() throws -> Void) throws {
        do { try work() } catch { return }
        throw VaultFault.damaged
    }
    static func main() throws {
        let f = FileManager.default
        let root = f.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let parent = root.appendingPathComponent("backup",isDirectory:true)
        let home = root.appendingPathComponent("first",isDirectory:true)
        let clean = root.appendingPathComponent("reinstall",isDirectory:true)
        try f.createDirectory(at:parent,withIntermediateDirectories:true)
        defer { try? f.removeItem(at:root) }
        let other = parent.appendingPathComponent("untouched.txt")
        try bytes("intact").write(to:other)
        let ext = try Vault.destination(in:parent,child:"Bloc-00112233",creating:true)
        try mustFail { _ = try Vault.destination(in:parent,child:"Bloc-00112233",creating:true) }
        try mustFail { _ = try Vault.destination(in:parent,child:"../outside",creating:true) }
        try mustFail { _ = try Vault.destination(in:parent,child:"Bloc-00112233",creating:false) }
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
        let remembered = try Vault.destination(in:parent,child:"Bloc-00112233",creating:false)
        let selected = try Vault.destination(in:ext,child:"",creating:false)
        try checked(remembered.path == selected.path)
        try checked(try Data(contentsOf:other) == bytes("intact"))
        var v = try Vault.restore(at:remembered,home:clean,code:key)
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
        let outside = root.appendingPathComponent("independent",isDirectory:true)
        try f.createDirectory(at:outside,withIntermediateDirectories:true)
        var migrated = try v.attachBackup(in:outside,child:"Bloc-98765432",permission:nil)
        try migrated.audit()
        let backup = migrated.external
        try mustFail { _ = try v.attachBackup(in:outside,child:"Bloc-98765432",permission:nil) }
        try migrated.add(raw,title:"photo de test",kind:"photo",ext:"jpg",inline:Data([1,2,3,4]))
        let photo = migrated.catalog.items[0]
        try checked(f.fileExists(atPath:backup.appendingPathComponent(photo.file).path))
        try migrated.add(raw,title:"nouveau texte",kind:"note",ext:"txt",inline:notes)
        try migrated.add(raw,title:"nouvelle vidéo",kind:"film",ext:"mov")
        try migrated.audit()
        let offline = outside.appendingPathComponent("offline")
        try f.moveItem(at:backup,to:offline)
        try mustFail { try migrated.add(raw,title:"doit échouer",kind:"note",ext:"txt",inline:notes) }
        try checked(migrated.catalog.items.count == 4)
        try f.moveItem(at:offline,to:backup)
        try f.removeItem(at:clean)
        try f.removeItem(at:parent)
        let last = try Vault.restore(at:backup,home:home,code:key)
        try last.audit()
        try checked(last.catalog.items.count == 4)
        try checked(try last.read(photo,start:0,count:4) == Data([1,2,3,4]))
        try checked(try last.read(last.catalog.items[1],start:0,count:notes.count) == notes)
        try checked(try last.read(last.catalog.items[0],start:0,count:media.count) == media)
        print("PASS automatic backup, migration, missing folder, restore from independent copy")
        print("PASS ML-KEM-768, AES-GCM, notes, chunk boundaries, clean restore, wrong key, tampering, truncation and removal")
    }
}
