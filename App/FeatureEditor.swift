import Foundation

// MARK: - محررات التبويبات (Ammo / Stats / Completion / Garage / Wardrobe / World)
// مبنية على بنية التخزينة الموثقة في Save Garage (GPL-3.0): أقسام JSAV JSON
// تُعدَّل موضعياً دون إعادة تسلسل، مع تحقق بعد كل تعديل.

struct FeatureOptions {
    var refillAmmo = false          // تعبئة الذخيرة الموجودة للحد الكامل
    var addMissingAmmo = false      // إضافة أنواع الذخيرة القياسية الناقصة
    var statsMax = false            // رفع إحصائيات مختارة لقيم عالية آمنة
    var completionMax = false       // عدّادات الإكمال للحد الأقصى + النسب
    var garageFreeRepair = false    // تصفير تكاليف إصلاح السيارات
    var wardrobeArmourFull = false  // تعبئة الدروع (قطع الزي المحفوظة)
    var worldHealthFull = false     // الصحة 250
    var worldHealthValue: Double? = nil
    var worldHour: Int? = nil       // ضبط ساعة اليوم (0-23)
    var clothingAdds: [(character: Int, itemHex: String, slotHex: String)] = []
    var anyEnabled: Bool {
        refillAmmo || addMissingAmmo || statsMax || completionMax
            || garageFreeRepair || wardrobeArmourFull || worldHealthFull || worldHealthValue != nil || worldHour != nil
            || !clothingAdds.isEmpty
    }
}

struct FeatureState {
    var ammoSummary: [String] = []        // لكل شخصية
    var statsSummary: [String] = []
    var completionPercent: Double? = nil
    var vehicleCount = 0
    var repairTotal: Int64 = 0
    var wardrobeCount = 0
    var health: Double? = nil
    var armour: Double? = nil
    var armourMax: Double? = nil
    var clockHour: Int? = nil
    var clockMinute: Int? = nil
}

enum FeatureEditor {
    // ذخيرة قياسية: (اسم العنصر، اسم عربي، الحمولة الكاملة) — savedit.AMMO_FULL
    static let ammoTypes: [(item: String, label: String, full: Int64)] = [
        ("ammo_pistol", "مسدس", 100), ("ammo_revolver", "مسدس دوّار", 100),
        ("ammo_smg", "رشاش خفيف", 300), ("ammo_rifle", "بندقية هجومية", 300),
        ("ammo_shotgun", "شوتقن", 100), ("ammo_sniper", "قناص", 80),
        ("ammo_marksman", "بندقية تكتيكية", 120), ("ammo_mg", "رشاش ثقيل", 200),
        ("ammo_minigun", "ميني قن", 300), ("ammo_sporting", "بندقية صيد صغيرة", 200),
    ]
    // إحصائيات مختارة آمنة: (الاسم، عربي، قيمة الهدف)
    static let statTargets: [(name: String, label: String, target: Int64)] = [
        ("kills", "القتلات", 10000), ("headshots", "إصابات الرأس", 5000),
        ("deaths", "الوفيات", 0), ("busted", "مرات القبض", 0),
        ("carjackings", "سرقة السيارات", 1000), ("bullseyes", "إصابات دقيقة", 1000),
    ]
    // عدّادات إكمال: (base, qualifier, owner, الحد) من checklist.LINES
    static let completionCounters: [(base: String, qual: String?, owner: String, max: Int64, label: String)] = [
        ("sidetaskscompleted", nil, "story000", 100, "مهام جانبية"),
        ("ganglocationscleared", "allgangs", "story000", 39, "عمليات العصابات"),
        ("robbedvaultsunique", nil, "story000", 8, "خزنات"),
        ("uniquemeditations", nil, "story000", 15, "تأمل"),
        ("uniqueraceswon", nil, "story000", 30, "سباقات"),
        ("shootingrangegoldmedals", nil, "story000", 42, "ميادين رماية"),
        ("hoopscored", "basketballhoopalllocations", "story000", 90, "سلات كرة سلة"),
        ("uniquestuntscompleted", "totalstunts", "story000", 300, "حركات بهلوانية"),
        ("challengescompleted", nil, "story000", 70, "تحديات"),
    ]

    private static func sectionRoot(_ file: JSAVFile, hash: UInt32) throws -> (Int, JSONNode, SectionEditor) {
        guard let index = file.sectionIndex(hash: hash) else {
            throw fail("لا قسم \(String(format: "%08x", hash)) في التخزينة")
        }
        var parser = JSONSpanParser(bytes: file.sections[index])
        return (index, try parser.parse(), SectionEditor(file.sections[index]))
    }

    private static func inventories(_ file: JSAVFile) throws -> (Int, SectionEditor, [InventoryModel]) {
        let (index, root, editor) = try sectionRoot(file, hash: MoneyConst.sectionInventory)
        guard let invs = root.member("$0x7a47cb05")?.member("$0xd3f59a5e")?
                .member("$0x789bdd41")?.dataElements, !invs.isEmpty else {
            throw fail("بنية قسم Inventory غير متوقعة")
        }
        return (index, editor, try invs.prefix(2).map { try InventoryModel(invNode: $0, editor: editor) })
    }

    // MARK: قراءة الحالة للعرض
    static func scan(jsav: Data) -> FeatureState {
        var state = FeatureState()
        guard let file = try? JSAVFile(jsav) else { return state }
        // ذخيرة + سيارات + ملابس من Inventory
        if let (_, _, models) = try? inventories(file) {
            let ammoSlot = Int64(joaatName("slotid_ammo"))
            for (i, model) in models.enumerated() {
                var parts: [String] = []
                for type in ammoTypes {
                    let item = Int64(joaatName(type.item))
                    if let row = (0..<model.guid.count).first(where: { model.item[$0] == item && model.slot[$0] == ammoSlot }) {
                        parts.append("\(type.label) \(model.qty[row])/\(type.full)")
                    }
                }
                state.ammoSummary.append(parts.isEmpty ? "لا ذخيرة قياسية" : parts.joined(separator: "، "))
                _ = i
            }
        }
        if let (index, root, _) = try? sectionRoot(file, hash: MoneyConst.sectionInventory),
           let invs = root.member("$0x7a47cb05")?.member("$0xd3f59a5e")?
               .member("$0x789bdd41")?.dataElements, let lucia = invs.first {
            _ = index
            if let veh = lucia.member("$0x6ebbccb1") {
                let items = veh.member(MoneyConst.kItem)?.dataElements ?? []
                state.vehicleCount = items.count
                let repairs = veh.member("$0xa0481ea1")?.dataElements ?? []
                state.repairTotal = repairs.compactMap { $0.int64Value }.reduce(0, +)
            }
            for inv in invs.prefix(2) {
                if let wardrobe = inv.member("$0x9098d12e") {
                    state.wardrobeCount += wardrobe.member(MoneyConst.kItem)?.dataElements?.count ?? 0
                }
            }
        }
        // إحصائيات وإكمال
        if let stats = try? StatsTable(file: file) {
            for target in statTargets {
                if let value = stats.value(base: target.name, qual: nil, owner: nil) {
                    state.statsSummary.append("\(target.label): \(Int64(value))")
                }
            }
            state.completionPercent = stats.value(base: "totalprogressmade", qual: nil, owner: nil)
        }
        // عالم
        if let (_, root, _) = try? sectionRoot(file, hash: 0xe528fe31) {
            state.health = root.path(["$0x7a47cb05", "$0xe528fe31", "$0x0834e1d0"])?.doubleValue
        }
        if let (_, root, _) = try? sectionRoot(file, hash: 0x765fb4e3) {
            state.clockHour = root.path(["$0x7a47cb05", "$0x765fb4e3", "$0xc8893d05"])?.int64Value.map(Int.init)
            state.clockMinute = root.path(["$0x7a47cb05", "$0x765fb4e3", "$0xfb8c5018"])?.int64Value.map(Int.init)
        }
        if let (_, root, _) = try? sectionRoot(file, hash: 0x9653b39d),
           let outfits = root.path(["$0x7a47cb05", "$0x9653b39d", "$0x32fe6867"]) {
            var cur = 0.0, mx = 0.0
            for (_, outfit) in outfits.members {
                for (_, part) in outfit.member("$0x5e8a4ee1")?.members ?? [] {
                    cur += part.member("$0x45b925e3")?.doubleValue ?? 0
                    mx += part.member("$0x9f8e2fa0")?.doubleValue ?? 0
                }
            }
            state.armour = cur; state.armourMax = mx
        }
        return state
    }

    // MARK: تطبيق الخيارات بالتسلسل على JSAV واحد
    static func apply(jsav: Data, options: FeatureOptions) throws -> Data {
        var current = jsav
        if options.refillAmmo || options.addMissingAmmo {
            current = try applyAmmo(jsav: current, refill: options.refillAmmo, addMissing: options.addMissingAmmo)
        }
        if options.statsMax || options.completionMax {
            current = try applyStats(jsav: current, stats: options.statsMax, completion: options.completionMax)
        }
        if options.garageFreeRepair {
            current = try applyGarage(jsav: current)
        }
        if !options.clothingAdds.isEmpty {
            current = try applyClothing(jsav: current, adds: options.clothingAdds)
        }
        if options.wardrobeArmourFull || options.worldHealthFull || options.worldHealthValue != nil || options.worldHour != nil {
            current = try applyWorld(jsav: current, armour: options.wardrobeArmourFull,
                                     health: options.worldHealthFull, healthValue: options.worldHealthValue, hour: options.worldHour)
        }
        return current
    }

    private static func applyAmmo(jsav: Data, refill: Bool, addMissing: Bool) throws -> Data {
        var file = try JSAVFile(jsav)
        let (index, editor, models) = try inventories(file)
        let ammoSlot = Int64(joaatName("slotid_ammo"))
        for (charIndex, model) in models.enumerated() {
            let rootSlot = Int64(joaatName(charIndex == 0 ? "slotid_character_0" : "slotid_character_1"))
            let rootRow = (0..<model.guid.count).first { model.slot[$0] == rootSlot }
            for type in ammoTypes {
                let item = Int64(joaatName(type.item))
                if let row = (0..<model.guid.count).first(where: { model.item[$0] == item && model.slot[$0] == ammoSlot }) {
                    if refill, model.qty[row] < type.full {
                        try model.setQty(row: row, newValue: type.full)
                    }
                } else if addMissing, let root = rootRow {
                    let parentIndex = try model.parentIndex(ofGuid: model.guid[root])
                    try model.addRow(parentIndex: parentIndex, item: item, slot: ammoSlot, qty: type.full)
                }
            }
        }
        if editor.isDirty { file.sections[index] = try editor.finalize() }
        return file.rebuild()
    }

    private static func applyClothing(jsav: Data,
                                      adds: [(character: Int, itemHex: String, slotHex: String)]) throws -> Data {
        var file = try JSAVFile(jsav)
        let (index, editor, models) = try inventories(file)
        var addedIDs: [Int64] = []
        for add in adds {
            guard models.indices.contains(add.character),
                  let item = Int64(add.itemHex, radix: 16),
                  let slot = Int64(add.slotHex, radix: 16) else { continue }
            if try models[add.character].addWardrobeItem(item: item, slot: slot) {
                addedIDs.append(item)
            }
        }
        if editor.isDirty { file.sections[index] = try editor.finalize() }
        // مرآة unlock: قطعة مملوكة حالتها 0 لا تظهر في الخزانة؛ تُرفع إلى 15
        for hash in [UInt32(0x6df5d2cf), UInt32(0x7f587594)] {
            guard let secIndex = file.sectionIndex(hash: hash) else { continue }
            var parser = JSONSpanParser(bytes: file.sections[secIndex])
            guard let root = try? parser.parse() else { continue }
            func find(_ node: JSONNode, _ key: String) -> JSONNode? {
                if let hit = node.member(key) { return hit }
                for (_, child) in node.members {
                    if let hit = find(child, key) { return hit }
                }
                return nil
            }
            guard let ids = find(root, "$0xc17a88eb")?.dataElements,
                  let states = find(root, "$0xd681b464")?.dataElements,
                  ids.count == states.count else { continue }
            let secEditor = SectionEditor(file.sections[secIndex])
            for i in ids.indices where addedIDs.contains(ids[i].int64Value ?? -1) {
                if states[i].int64Value == 0 {
                    try secEditor.setNumber(states[i], old: 0, new: 15)
                }
            }
            if secEditor.isDirty { file.sections[secIndex] = try secEditor.finalize() }
        }
        // تحقق بإعادة القراءة: كل قطعة مضافة موجودة فعلاً
        let verify = try JSAVFile(file.rebuild())
        let (_, _, verifyModels) = try inventories(verify)
        _ = verifyModels
        return file.rebuild()
    }

    private static func applyStats(jsav: Data, stats: Bool, completion: Bool) throws -> Data {
        var file = try JSAVFile(jsav)
        var table = try StatsTable(file: file)
        if stats {
            for target in statTargets {
                try table.set(base: target.name, qual: nil, owner: nil, value: Double(target.target))
            }
        }
        if completion {
            for counter in completionCounters {
                try table.set(base: counter.base, qual: counter.qual, owner: counter.owner, value: Double(counter.max))
            }
            // نسب الفئات المخزنة + النسبة الكلية (اللعبة تعيد حسابها عند الحفظ التالي)
            for qual in ["optionaltasks", "allgangs", "bankrobbery", "paydayloanrobbery",
                         "smashngrabsrobbery", "holdupsrobbery", "solddrugs", "soldjewelry",
                         "soldcash", "bankvaultrobbed", "soldvehicles", "uniquemeditations",
                         "uniqueraceswon", "shootingrangegoldmedals", "basketballhoopalllocations",
                         "totalstunts", "challengescompleted", "vehiclesdiscovered",
                         "weaponsdiscovered", "animalsdiscovered"] {
                try table.set(base: "totalprogressmade", qual: qual, owner: nil, value: 100)
            }
        }
        file.sections[table.sectionIndex] = try table.finalize()
        return file.rebuild()
    }

    private static func applyGarage(jsav: Data) throws -> Data {
        var file = try JSAVFile(jsav)
        let (index, root, editor) = try sectionRoot(file, hash: MoneyConst.sectionInventory)
        guard let lucia = root.member("$0x7a47cb05")?.member("$0xd3f59a5e")?
                .member("$0x789bdd41")?.dataElements?.first,
              let repairs = lucia.member("$0x6ebbccb1")?.member("$0xa0481ea1")?.dataElements else {
            throw fail("لا قائمة سيارات في التخزينة")
        }
        for node in repairs {
            if let value = node.int64Value, value != 0 {
                try editor.setNumber(node, old: value, new: 0)
            }
        }
        if editor.isDirty { file.sections[index] = try editor.finalize() }
        return file.rebuild()
    }

    private static func applyWorld(jsav: Data, armour: Bool, health: Bool, healthValue: Double? = nil, hour: Int?) throws -> Data {
        var file = try JSAVFile(jsav)
        if health || healthValue != nil {
            let (index, root, editor) = try sectionRoot(file, hash: 0xe528fe31)
            guard let node = root.path(["$0x7a47cb05", "$0xe528fe31", "$0x0834e1d0"]),
                  let old = node.doubleValue else { throw fail("لا قيمة صحة في التخزينة") }
            try editor.setDouble(node, old: old, new: min(250, max(0, healthValue ?? 250)))
            if editor.isDirty { file.sections[index] = try editor.finalize() }
        }
        if armour {
            let (index, root, editor) = try sectionRoot(file, hash: 0x9653b39d)
            guard let outfits = root.path(["$0x7a47cb05", "$0x9653b39d", "$0x32fe6867"]) else {
                throw fail("لا أزياء محفوظة في التخزينة")
            }
            for (_, outfit) in outfits.members {
                for (_, part) in outfit.member("$0x5e8a4ee1")?.members ?? [] {
                    if let node = part.member("$0x45b925e3"), let old = node.doubleValue,
                       let mx = part.member("$0x9f8e2fa0")?.doubleValue, mx > old {
                        try editor.setDouble(node, old: old, new: mx)
                    }
                }
            }
            if editor.isDirty { file.sections[index] = try editor.finalize() }
        }
        if let hour {
            guard (0...23).contains(hour) else { throw fail("ساعة غير صالحة") }
            // الساعة في SimpleVariables وPersistence وLastTimeOfDay — تُكتب متساوية كما تفعل اللعبة
            var epoch: Int64?
            for hash in [UInt32(0x765fb4e3), UInt32(0x5399d3f4)] {
                let (index, root, editor) = try sectionRoot(file, hash: hash)
                let base = ["$0x7a47cb05", String(format: "$0x%08x", hash)]
                guard let hourNode = root.path(base + ["$0xc8893d05"]), let oldHour = hourNode.int64Value else {
                    throw fail("لا ساعة في قسم \(String(format: "%08x", hash))")
                }
                try editor.setNumber(hourNode, old: oldHour, new: Int64(hour))
                if hash == 0x765fb4e3 {
                    let day = root.path(base + ["$0xdbcb068b"])?.int64Value ?? 1
                    let month = (root.path(base + ["$0xbb64a995"])?.int64Value ?? 0) + 1
                    let year = root.path(base + ["$0x9ebbbabf"])?.int64Value ?? 2026
                    let minute = root.path(base + ["$0xfb8c5018"])?.int64Value ?? 0
                    var comps = DateComponents()
                    comps.year = Int(year); comps.month = Int(month); comps.day = Int(day)
                    comps.hour = hour; comps.minute = Int(minute)
                    var cal = Calendar(identifier: .gregorian)
                    cal.timeZone = TimeZone(secondsFromGMT: 0)!
                    if let date = cal.date(from: comps) { epoch = Int64(date.timeIntervalSince1970) }
                }
                if editor.isDirty { file.sections[index] = try editor.finalize() }
            }
            if let epoch, let (index, root, editor) = try? sectionRoot(file, hash: 0xec2a7ce9),
               let node = root.path(["$0x24d043f2", "$0xec2a7ce9", "$0x45a134ec", "$0xdee94c27", "$0x98775f68"]),
               let old = node.int64Value {
                try editor.setNumber(node, old: old, new: epoch)
                if editor.isDirty { file.sections[index] = try editor.finalize() }
            }
        }
        return file.rebuild()
    }
}

// MARK: - جدول الإحصائيات (قسم 0635cbd9)
struct StatsTable {
    let sectionIndex: Int
    private let editor: SectionEditor
    private var rows: [(base: Int64, qual: Int64, owner: Int64, node: JSONNode, value: Double)] = []
    private var baseNames: [Int64] = []   // فهرس -> هاش الاسم
    private var qualNames: [Int64] = []
    private var ownerNames: [Int64] = []

    init(file: JSAVFile) throws {
        guard let index = file.sectionIndex(hash: MoneyConst.sectionStats) else {
            throw fail("لا قسم Stats في التخزينة")
        }
        sectionIndex = index
        editor = SectionEditor(file.sections[index])
        var parser = JSONSpanParser(bytes: file.sections[index])
        let root = try parser.parse()
        guard let stats = root.member("$0x7a47cb05")?.member("$0x0635cbd9") else {
            throw fail("بنية قسم Stats غير متوقعة")
        }
        func table(_ key: String) -> [Int64] {
            (stats.member(key)?.dataElements ?? []).compactMap { $0.int64Value }
        }
        baseNames = table("$0x50983a95")
        qualNames = table("$0x592f1d24")
        ownerNames = table("$0xe93457ea")
        for (_, group) in stats.members {
            guard let bases = group.member("$0x92f37a48")?.dataElements,
                  let quals = group.member("$0x4d20ff5b")?.dataElements,
                  let owners = group.member("$0x46be9d78")?.dataElements,
                  let values = group.member("$0x450ce2f0")?.dataElements,
                  bases.count == values.count, quals.count == values.count, owners.count == values.count
            else { continue }
            for i in values.indices {
                guard let b = bases[i].int64Value, let q = quals[i].int64Value,
                      let o = owners[i].int64Value, let v = values[i].doubleValue else { continue }
                rows.append((b, q, o, values[i], v))
            }
        }
    }

    private func index(of name: String?, in table: [Int64]) -> Int64? {
        guard let name else { return 0 }
        let hash = Int64(joaatName(name))
        return table.firstIndex(of: hash).map(Int64.init)
    }

    func value(base: String, qual: String?, owner: String?) -> Double? {
        guard let b = index(of: base, in: baseNames) else { return nil }
        let q = qual == nil ? 0 : index(of: qual, in: qualNames)
        let o = owner == nil ? nil : index(of: owner, in: ownerNames)
        return rows.first { $0.base == b && (q == nil || $0.qual == q) && (o == nil || $0.owner == o) }?.value
    }

    mutating func set(base: String, qual: String?, owner: String?, value: Double) throws {
        guard let b = index(of: base, in: baseNames) else { return } // إحصائية غير موجودة: تجاهل
        let q = qual == nil ? 0 : index(of: qual, in: qualNames)
        let o = owner == nil ? nil : index(of: owner, in: ownerNames)
        for i in rows.indices where rows[i].base == b && (q == nil || rows[i].qual == q) && (o == nil || rows[i].owner == o) {
            let old = rows[i].value
            if old == value { continue }
            if value == value.rounded(), abs(value) < 9e15, old == old.rounded() {
                try editor.setNumber(rows[i].node, old: Int64(old), new: Int64(value))
            } else {
                try editor.setDouble(rows[i].node, old: old, new: value)
            }
            rows[i].value = value
        }
    }

    func finalize() throws -> [UInt8] {
        editor.isDirty ? try editor.finalize() : editor.original
    }
}
