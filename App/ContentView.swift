import SwiftUI
import UIKit
import CryptoKit
import Security
import SafariServices

// MARK: - الألوان (قيم لونية من Save Garage)

private extension Color {
    static let sgBackground = Color(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0E / 255) // #0a0a0e
    static let sgCard = Color(red: 0x13 / 255, green: 0x13 / 255, blue: 0x19 / 255)       // #131319
    static let sgText = Color(red: 0xF8 / 255, green: 0xF0 / 255, blue: 0xE8 / 255)       // #f8f0e8
    static let sgMagenta = Color(red: 0xFA / 255, green: 0x28 / 255, blue: 0x89 / 255)    // #fa2889
    static let sgCoral = Color(red: 0xFD / 255, green: 0x5D / 255, blue: 0x62 / 255)      // #fd5d62
    static let sgTangerine = Color(red: 0xFF / 255, green: 0x94 / 255, blue: 0x3C / 255)  // #ff943c
    static let sgCash = Color(red: 0x6B / 255, green: 0xE4 / 255, blue: 0x9C / 255)       // #6be49c
    static let sgLucia = Color(red: 0xC7 / 255, green: 0x97 / 255, blue: 0xFD / 255)      // #c797fd
    static let sgJason = Color(red: 0x46 / 255, green: 0xDE / 255, blue: 0xD6 / 255)      // #46ded6

    static var sgGradient: LinearGradient {
        LinearGradient(colors: [.sgMagenta, .sgCoral, .sgTangerine],
                       startPoint: .leading, endPoint: .trailing)
    }
}

// MARK: - تبويبات المحرر (نفس أسماء نسخة البي سي)

private enum EditorTab: String, CaseIterable, Identifiable {
    case money = "Money"
    case guns = "Guns and ammo"
    case consumables = "Consumables"
    case wardrobe = "Wardrobe and gear"
    case npcSwap = "NPC swap"
    case body = "Body sliders"
    case garage = "Garage"
    case stats = "Stats"
    case completion = "Completion"
    case missions = "Missions"
    case world = "World"
    case teleport = "Teleport"
    case allStats = "All stats"
    case saveData = "Save data"
    case trophies = "Trophies"
    case fix = "Fix a problem"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .money: return "banknote.fill"
        case .guns: return "scope"
        case .consumables: return "cross.case.fill"
        case .wardrobe: return "tshirt.fill"
        case .npcSwap: return "person.2.fill"
        case .body: return "figure.stand"
        case .garage: return "car.fill"
        case .stats: return "chart.bar.fill"
        case .completion: return "checkmark.seal.fill"
        case .missions: return "flag.fill"
        case .world: return "globe.americas.fill"
        case .teleport: return "mappin.and.ellipse"
        case .allStats: return "list.bullet.rectangle.fill"
        case .saveData: return "externaldrive.fill"
        case .trophies: return "trophy.fill"
        case .fix: return "wrench.and.screwdriver.fill"
        }
    }
    var badge: String {
        switch self {
        case .money, .guns, .wardrobe, .garage, .stats, .completion, .missions, .world, .body: return "مفعّل"
        case .consumables, .allStats, .saveData, .fix: return "بيانات/أدوات"
        case .npcSwap, .teleport, .trophies: return "تجريبي"
        }
    }
}

// MARK: - الشاشة الرئيسية

@MainActor
struct ContentView: View {
    @StateObject private var xbox = XboxClient()
    @StateObject private var diag = DiagLog.shared
    @StateObject private var catalog = CatalogStore()
    @State private var catalogQuery = ""
    @State private var catalogKind = "ملابس"
    @State private var catalogCharacter = 0
    @State private var catalogCategory = "الكل"
    @State private var catalogVisible = 40
    @State private var selectedCarID: String?
    @State private var selectedPlaceID: String?
    @State private var healthSlider = 250.0

    // مفاتيح الفك
    @State private var keys: SaveKeys?
    @State private var preparingKeys = false

    // التخزينات
    @State private var containers: [SaveContainer] = []
    @State private var selectedContainerIndex: Int?
    @State private var downloaded: DownloadedSave?
    @State private var backupFolderName: String?

    // التخزينة المفكوكة
    @State private var originalASAV: Data?
    @State private var jsav: Data?
    @State private var originalMoney: MoneyState?
    @State private var targetMoney: MoneyState?
    @State private var featureOptions = FeatureOptions()
    @State private var featureState: FeatureState?
    @State private var saveTitle: String?
    @State private var saveDate: Date?

    // حالة الواجهة
    @State private var selectedTab: EditorTab = .money
    @State private var working = false            // عمليات محلية (تنزيل/فك/رفع)
    @State private var workingText = ""
    @State private var errorText: String?
    @State private var successText: String?
    @State private var infoText: String?
    @State private var showUploadConfirm = false
    @State private var showCloudWindows = false
    @State private var cloudText = ""
    @State private var exportURL: URL?
    @State private var selfTestResults: [String] = []

    // سيرفر Companion الاختياري: معطّل افتراضيًا، ولا يُستخدم إلا بضغطة صريحة.
    @AppStorage("companionServer.enabled") private var companionServerEnabled = false
    @AppStorage("companionServer.baseURL") private var companionServerBaseURL = ""
    @State private var companionServerWorking = false
    @State private var companionServerStatus: String?
    @State private var companionServerStatusIsError = false
    @State private var companionAPIKey = CompanionKeychain.load() ?? ""
    @State private var companionPendingAction: CompanionUploadAction?
    @State private var companionResultURL: URL?

    private var busy: Bool { xbox.busy || working || preparingKeys }
    private var isSignedIn: Bool { xbox.session != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let errorText { errorCard(errorText) }
                if let successText { successCard(successText) }
                if let infoText { infoCard(infoText) }
                if preparingKeys { preparingKeysCard }
                signInCard
                if isSignedIn { containersCard }
                if downloaded != nil { editorCard }
                if downloaded != nil && targetMoney != nil { uploadCard }
                companionServerCard
                diagnosticsCard
                attribution
            }
            .padding(16)
        }
        .background(Color.sgBackground.ignoresSafeArea())
        .foregroundStyle(Color.sgText)
        .task { await prepareKeys() }
        .confirmationDialog(
            "رفع نسخة JSAV إلى السيرفر؟",
            isPresented: Binding(
                get: { companionPendingAction != nil },
                set: { if !$0 { companionPendingAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = companionPendingAction {
                Button(action.confirmTitle) {
                    companionPendingAction = nil
                    Task { await runCompanionAction(action) }
                }
            }
            Button("إلغاء", role: .cancel) { companionPendingAction = nil }
        } message: {
            Text("سيُرسل التطبيق نسخة من JSAV المفكوك حاليًا إلى عنوان السيرفر الذي أدخلته فقط. لن يُستبدل الأصل المحلي، وأي نتيجة معدّلة ستُحفظ كنسخة منفصلة بعد التحقق من SHA-256.")
        }
        .sheet(isPresented: $showCloudWindows) {
            if let url = URL(string: "https://app.apponfly.com/trial") {
                CloudWindowsView(url: url)
                    .ignoresSafeArea()
            }
        }
        .alert("الرفع السحابي غير مدعوم", isPresented: $showUploadConfirm) {
            Button("حسناً", role: .cancel) {}
        } message: {
            Text("الرفع السحابي غير مدعوم حاليًا بسبب قيود صلاحيات Xbox Connected Storage.\n\nلا يرسل التطبيق أي طلبات كتابة أو قفل إلى Xbox. يمكنك استخدام التصدير المحلي لحفظ أو مشاركة ملف ZIP المعدّل بشكل مستقل عن Xbox، دون حذف النسخة الأصلية أو النسخة الاحتياطية.")
        }
    }

    // MARK: الرأس

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("MOATH Save Editor")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(Color.sgGradient)
            HStack(spacing: 8) {
                Circle()
                    .fill(isSignedIn ? Color.sgCash : Color.sgCoral)
                    .frame(width: 10, height: 10)
                if let session = xbox.session {
                    Text("متصل — \(session.gamertag)")
                        .font(.subheadline.weight(.semibold))
                } else {
                    Text("غير متصل بحساب Xbox")
                        .font(.subheadline)
                        .foregroundStyle(Color.sgText.opacity(0.7))
                }
                Spacer()
                if isSignedIn {
                    Button("تسجيل الخروج") {
                        Task { @MainActor in xbox.signOut() }
                        resetSaveState()
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.sgCoral)
                    .disabled(busy)
                }
            }
            if !xbox.statusText.isEmpty {
                Text(xbox.statusText)
                    .font(.footnote)
                    .foregroundStyle(Color.sgText.opacity(0.7))
            }
            if working {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(workingText).font(.footnote)
                }
            }
        }
    }

    // MARK: بطاقات الرسائل

    private func messageCard(_ text: String, color: Color, icon: String,
                             dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text)
                .font(.subheadline)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Color.sgText.opacity(0.5))
            }
            .accessibilityLabel("إغلاق")
        }
        .padding(14)
        .background(Color.sgCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(color.opacity(0.6), lineWidth: 1))
    }

    private func errorCard(_ text: String) -> some View {
        messageCard(text, color: .sgCoral, icon: "exclamationmark.triangle.fill") { errorText = nil }
    }

    private func successCard(_ text: String) -> some View {
        messageCard(text, color: .sgCash, icon: "checkmark.circle.fill") { successText = nil }
    }

    private func infoCard(_ text: String) -> some View {
        messageCard(text, color: .sgJason, icon: "info.circle.fill") { infoText = nil }
    }

    private var preparingKeysCard: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("جارٍ تجهيز مفاتيح الفك…").font(.subheadline)
            Spacer()
        }
        .padding(14)
        .background(Color.sgCard, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: تسجيل الدخول

    private var signInCard: some View {
        card(title: "حساب Xbox", icon: "xbox.logo") {
            if isSignedIn {
                Text("أنت مسجل الدخول. نزّل تخزينتك من الأسفل لبدء التعديل.")
                    .font(.subheadline)
                    .foregroundStyle(Color.sgText.opacity(0.8))
            } else if let code = xbox.userCode {
                VStack(alignment: .leading, spacing: 12) {
                    Text("ادخل الرمز في صفحة مايكروسوفت")
                        .font(.subheadline.weight(.semibold))
                    Text(code)
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .tracking(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 10)
                        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                    HStack(spacing: 10) {
                        Button {
                            UIPasteboard.general.string = code
                            infoText = "تم نسخ الرمز: \(code)"
                        } label: {
                            Label("نسخ الرمز", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryButtonStyle())

                        if let url = xbox.verificationURL {
                            Link(destination: url) {
                                Label("فتح رابط التحقق", systemImage: "safari")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("بانتظار إتمام تسجيل الدخول في المتصفح…")
                            .font(.footnote)
                            .foregroundStyle(Color.sgText.opacity(0.7))
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("سجّل الدخول بنافذة مايكروسوفت الرسمية داخل التطبيق (تدفق SISU كامل) — بدون كلمة مرور داخل التطبيق نفسه.")
                        .font(.subheadline)
                        .foregroundStyle(Color.sgText.opacity(0.8))
                    Button {
                        Task { await signIn() }
                    } label: {
                        HStack {
                            if xbox.busy { ProgressView().tint(.white) }
                            Text(xbox.busy ? "جارٍ بدء تسجيل الدخول…" : "تسجيل الدخول بحساب Xbox")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(xbox.busy || working)
                }
            }
        }
    }

    // MARK: قائمة التخزينات

    private var containersCard: some View {
        card(title: "تخزيناتي على Xbox", icon: "externaldrive.fill") {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    Task { await loadContainers() }
                } label: {
                    HStack {
                        if working { ProgressView().tint(.white) }
                        Text("تنزيل تخزيناتي")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy)

                if containers.isEmpty {
                    Text("اضغط «تنزيل تخزيناتي» لجلب قائمة خانات الحفظ من حسابك.")
                        .font(.footnote)
                        .foregroundStyle(Color.sgText.opacity(0.7))
                } else {
                    ForEach(Array(containers.enumerated()), id: \.offset) { index, container in
                        Button {
                            selectedContainerIndex = index
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selectedContainerIndex == index
                                      ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(selectedContainerIndex == index
                                                     ? Color.sgMagenta : Color.sgText.opacity(0.4))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(container.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.sgText)
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(container.size),
                                                                   countStyle: .file)
                                         + (container.clientFileTime.map { " — \($0)" } ?? ""))
                                        .font(.caption)
                                        .foregroundStyle(Color.sgText.opacity(0.6))
                                }
                                Spacer()
                            }
                            .padding(12)
                            .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(selectedContainerIndex == index
                                            ? Color.sgMagenta : Color.clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }

                    Button {
                        Task { await downloadSelected() }
                    } label: {
                        HStack {
                            if working { ProgressView().tint(.white) }
                            Text("تنزيل التخزينة المختارة وفكّها")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy || selectedContainerIndex == nil)
                }

                if let backupFolderName {
                    Label("تم حفظ نسخة احتياطية في Documents/Backups/\(backupFolderName)",
                          systemImage: "checkmark.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(Color.sgCash)
                }
            }
        }
    }

    // MARK: المحرر + التبويبات

    private var editorCard: some View {
        card(title: "تعديل التخزينة", icon: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 14) {
                // تعريف التخزينة الحالية من بياناتها الفعلية
                VStack(alignment: .leading, spacing: 4) {
                    Label(saveTitle ?? "اسم التخزينة غير موجود في بياناتها",
                          systemImage: "doc.text.fill")
                        .font(.headline)
                    if let pct = featureState?.completionPercent {
                        Label("نسبة الإكمال: \(String(format: "%.2f", pct))%",
                              systemImage: "chart.pie.fill")
                            .font(.subheadline)
                    } else {
                        Label("نسبة الإكمال غير موجودة في بيانات التخزينة",
                              systemImage: "chart.pie.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.sgText.opacity(0.65))
                    }
                    if let saveDate {
                        Label("آخر حفظ: \(saveDate.formatted(date: .abbreviated, time: .shortened))",
                              systemImage: "clock.fill")
                            .font(.subheadline)
                    } else {
                        Label("وقت آخر حفظ غير موجود في بيانات التخزينة",
                              systemImage: "clock.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.sgText.opacity(0.65))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(EditorTab.allCases) { tab in
                        Button { selectedTab = tab } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: tab.icon).foregroundStyle(Color.sgTangerine)
                                    Spacer()
                                    Text(tab.badge).font(.caption2.weight(.bold))
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(Color.sgBackground, in: Capsule())
                                }
                                Text(tab.rawValue).font(.subheadline.weight(.bold))
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(selectedTab == tab ? Color.sgMagenta.opacity(0.22) : Color.sgBackground,
                                        in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .stroke(selectedTab == tab ? Color.sgMagenta : Color.white.opacity(0.08), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(EditorTab.allCases) { tab in
                            Button(tab.rawValue) { selectedTab = tab }
                                .font(.subheadline.weight(selectedTab == tab ? .bold : .regular))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .foregroundStyle(selectedTab == tab ? Color.white : Color.sgText.opacity(0.75))
                                .background {
                                    if selectedTab == tab {
                                        Capsule().fill(Color.sgGradient)
                                    } else {
                                        Capsule().fill(Color.sgBackground)
                                    }
                                }
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                }

                switch selectedTab {
                case .money: moneyTab
                case .guns: gunsTab
                case .consumables: consumablesTab
                case .wardrobe: wardrobeTab
                case .npcSwap: npcTab
                case .body: bodyTab
                case .garage: garageTab
                case .stats: statsTab
                case .completion: completionTab
                case .missions: missionsTab
                case .world: worldTab
                case .teleport: teleportTab
                case .allStats: allStatsTab
                case .saveData: saveDataTab
                case .trophies: trophiesTab
                case .fix: fixTab
                }
            }
        }
    }

    private func featureToggle(_ title: String, _ subtitle: String,
                               _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(Color.sgText.opacity(0.65))
            }
        }
        .disabled(busy)
        .padding(12)
        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    private func featureInfo(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(lines, id: \.self) { line in
                Text(line).font(.footnote).foregroundStyle(Color.sgText.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
    }


    private func wardrobeLines(_ state: FeatureState) -> [String] {
        var lines = ["قطع ملابس في الخزانة: \(state.wardrobeCount)"]
        if let armour = state.armour, let mx = state.armourMax {
            lines.append("الدروع: \(Int(armour))/\(Int(mx))")
        }
        return lines
    }

    private func worldLines(_ state: FeatureState) -> [String] {
        var lines: [String] = []
        if let health = state.health { lines.append("الصحة الحالية: \(Int(health))") }
        if let h = state.clockHour, let m = state.clockMinute {
            lines.append(String(format: "وقت اللعبة: %02d:%02d", h, m))
        }
        return lines
    }

    // MARK: كتالوجات البطاقات

    private func swatch(_ seed: String) -> Color {
        let palette: [Color] = [.sgMagenta, .sgCoral, .sgTangerine, .sgCash, .sgLucia, .sgJason, .blue, .teal]
        let value = seed.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(value) % palette.count]
    }

    private func catalogHeader(kind: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(catalog.status).font(.caption).foregroundStyle(Color.sgText.opacity(0.7))
            if catalog.items.isEmpty {
                Button(catalog.loading ? "جارٍ التحميل…" : "تحميل الكتالوجات عند الطلب") {
                    Task { await catalog.load() }
                }.buttonStyle(PrimaryButtonStyle()).disabled(catalog.loading)
            } else {
                Picker("الشخصية", selection: $catalogCharacter) {
                    Text("Lucia").tag(0); Text("Jason").tag(1)
                }.pickerStyle(.segmented)
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("بحث شامل بالاسم أو الفئة", text: $catalogQuery)
                        .textFieldStyle(.plain)
                }
                .padding(11)
                .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                Text(kind).font(.caption.weight(.bold)).foregroundStyle(Color.sgTangerine)
            }
        }
    }

    private func categoryChips(_ categories: [(String, Int)]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories, id: \.0) { name, count in
                    Button("\(name) (\(count))") {
                        catalogCategory = name; catalogVisible = 40
                    }
                    .font(.caption.weight(catalogCategory == name ? .bold : .regular))
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .foregroundStyle(catalogCategory == name ? .white : Color.sgText.opacity(0.8))
                    .background(catalogCategory == name ? Color.sgMagenta : Color.sgBackground, in: Capsule())
                }
            }
        }
    }

    private func itemGrid(list: Int, icon: String, selectable: Bool) -> some View {
        let who = catalogCharacter == 0 ? "L" : "J"
        let all = catalog.items.filter {
            $0.list == list && ($0.who.isEmpty || $0.who.contains(who)) && $0.tags.contains("game")
        }
        let cats = Dictionary(grouping: all, by: \.category).map { ($0.key, $0.value.count) }
            .sorted { $0.1 > $1.1 }
        let rows = all.filter {
            (catalogCategory == "الكل" || $0.category == catalogCategory)
                && (catalogQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(catalogQuery)
                    || $0.category.localizedCaseInsensitiveContains(catalogQuery))
        }
        return VStack(alignment: .leading, spacing: 12) {
            categoryChips([("الكل", all.count)] + cats)
            Text("النتائج: \(rows.count) — مختار للإضافة: \(featureOptions.clothingAdds.count)")
                .font(.caption.weight(.semibold))
            if selectable {
                HStack {
                    Button("Add all الظاهرة") {
                        for item in rows.prefix(catalogVisible) where !featureOptions.clothingAdds.contains(where: {
                            $0.character == catalogCharacter && $0.itemHex == item.id
                        }) {
                            featureOptions.clothingAdds.append((character: catalogCharacter, itemHex: item.id, slotHex: item.slot))
                        }
                    }.buttonStyle(SecondaryButtonStyle())
                    Button("Clear") { featureOptions.clothingAdds.removeAll() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(Array(rows.prefix(catalogVisible))) { item in
                    let chosen = featureOptions.clothingAdds.contains {
                        $0.character == catalogCharacter && $0.itemHex == item.id
                    }
                    Button {
                        guard selectable else { return }
                        if chosen {
                            featureOptions.clothingAdds.removeAll {
                                $0.character == catalogCharacter && $0.itemHex == item.id
                            }
                        } else {
                            featureOptions.clothingAdds.append(
                                (character: catalogCharacter, itemHex: item.id, slotHex: item.slot))
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12).fill(swatch(item.id).opacity(0.25))
                                    Image(systemName: icon).font(.title2).foregroundStyle(swatch(item.id))
                                }.frame(height: 64)
                                Image(systemName: chosen ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(chosen ? Color.sgCash : Color.sgText.opacity(0.5))
                            }
                            HStack(spacing: 4) {
                                ForEach(0..<3, id: \.self) { i in
                                    Circle().fill(swatch(item.id + "\(i)")).frame(width: 12, height: 12)
                                }
                                Spacer()
                                Text(selectable ? (chosen ? "مختارة" : "إضافة فعلية") : "تصفح")
                                    .font(.caption2.weight(.bold))
                            }
                            Text(item.title).font(.subheadline.weight(.semibold))
                                .lineLimit(2).multilineTextAlignment(.leading)
                            Text(item.category).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(11)
                        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14)
                            .stroke(chosen ? Color.sgCash : Color.white.opacity(0.08), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            if rows.count > catalogVisible {
                Button("Show more (\(rows.count - catalogVisible))") { catalogVisible += 40 }
                    .buttonStyle(SecondaryButtonStyle())
            }
            Text("أيقونات وعينات ألوان مولّدة محلياً؛ لا صور أو أصول Rockstar. البيانات: Save Garage GPL-3.0.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var gunsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            ammoTab
            catalogHeader(kind: "أسلحة — اختيار بصري وبحث")
            if !catalog.items.isEmpty { itemGrid(list: 3, icon: "scope", selectable: false) }
            Text("إضافة سلاح جديد غير مفعّلة بأمان: تحتاج صفوف kit وقطع ومرايا compendium وOwnedWeaponsHistory؛ النقل الناقص قد يفسد التخزينة. الذخيرة أعلاه مفعّلة فعلياً.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var consumablesTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            catalogHeader(kind: "Gear / Consumables")
            if !catalog.items.isEmpty { itemGrid(list: 1, icon: "cross.case.fill", selectable: false) }
            Text("الكتالوج يعرض معدات list 1 للبحث والاختيار البصري. تعديل كميات المستهلكات غير مفعّل: لا خريطة موثقة آمنة لأسماء عناصر المستهلكات وحدودها ومراياها في محركنا الحالي، فلا نكتب قيماً تخمينية.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var npcTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach([(0, "Lucia", Color.sgLucia), (1, "Jason", Color.sgJason)], id: \.0) { idx, name, color in
                    Button { catalogCharacter = idx } label: {
                        VStack(spacing: 10) {
                            ZStack {
                                Circle().fill(color.opacity(0.25)).frame(width: 84, height: 84)
                                Image(systemName: "person.fill").font(.largeTitle).foregroundStyle(color)
                            }
                            Text(name).font(.headline)
                            Text(catalogCharacter == idx ? "مختارة للكتالوجات" : "Select")
                                .font(.caption.weight(.bold))
                        }
                        .frame(maxWidth: .infinity).padding(14)
                        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16)
                            .stroke(catalogCharacter == idx ? color : Color.white.opacity(0.08), lineWidth: 1))
                    }.buttonStyle(.plain)
                }
            }
            Text("تبديل نموذج NPC نفسه غير مفعّل: لا خريطة موثقة آمنة لمعرّفات النماذج ومرايا الشخصية/الأزياء/الصوت في محركنا؛ الاختيار هنا يحدد الشخصية للملابس والكتالوجات فعلياً.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var bodyTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = featureState, !worldLines(state).isEmpty { featureInfo(worldLines(state)) }
            Text("الصحة المستهدفة: \(Int(healthSlider)) / 250").font(.subheadline.weight(.semibold))
            Slider(value: $healthSlider, in: 0...250, step: 5) {
                Text("الصحة")
            } onEditingChanged: { editing in
                if !editing { featureOptions.worldHealthValue = healthSlider }
            }
            Button("تطبيق قيمة الصحة مع التصدير/الرفع") {
                featureOptions.worldHealthValue = healthSlider
                infoText = "ستُكتب الصحة \(Int(healthSlider)) عند تجهيز الحزمة أو تجربة الرفع."
            }.buttonStyle(PrimaryButtonStyle())
            featureToggle("تعبئة الدروع للحد الأقصى", "دروع الأزياء المحفوظة", $featureOptions.wardrobeArmourFull)
            Text("منزلقات شكل الجسم غير مفعّلة: لا إزاحات/حدود موثقة آمنة لقيم morph في محركنا الحالي.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var missionsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            featureInfo(FeatureEditor.completionCounters.map { "\($0.label): حتى \($0.max)" })
            featureToggle("إكمال عدّادات المهام والأنشطة", "المهام الجانبية والعصابات والخزنات والسباقات والتحديات وغيرها", $featureOptions.completionMax)
            Text("فتح/إنهاء مهمة قصة بعينها غير مفعّل: يحتاج خريطة عقد مهام ومرايا تقدم موثقة؛ العدّادات أعلاه مفعّلة فعلياً وقد تعيد اللعبة حساب بعضها.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var teleportTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            catalogHeader(kind: "نقاط الخريطة — اختيار بصري")
            if !catalog.places.isEmpty {
                let rows = catalog.places.filter {
                    catalogQuery.isEmpty || $0.category.localizedCaseInsensitiveContains(catalogQuery)
                        || $0.name.localizedCaseInsensitiveContains(catalogQuery)
                }
                Text("النقاط: \(rows.count)").font(.caption.weight(.semibold))
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(Array(rows.prefix(catalogVisible))) { place in
                        Button { selectedPlaceID = place.id } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Image(systemName: "mappin.circle.fill").font(.title2)
                                    .foregroundStyle(swatch(place.category))
                                Text(place.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text("\(place.category)\nx \(Int(place.x))، y \(Int(place.y))")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(selectedPlaceID == place.id ? "مختارة" : "Select")
                                    .font(.caption2.weight(.bold))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(11)
                            .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .stroke(selectedPlaceID == place.id ? Color.sgCash : Color.white.opacity(0.08), lineWidth: 1))
                        }.buttonStyle(.plain)
                    }
                }
                if rows.count > catalogVisible {
                    Button("Show more") { catalogVisible += 40 }.buttonStyle(SecondaryButtonStyle())
                }
            }
            Text("الانتقال الفعلي غير مفعّل: لا حقول موضع لاعب/مركبة ومرايا منطقة موثقة آمنة في محركنا؛ الاختيار والإحداثيات للبحث فقط. Map data: GTAVIMap by jeanropke.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var allStatsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            statsTab
            completionTab
            featureInfo(FeatureEditor.completionCounters.map { "\($0.label): حد \($0.max)" })
        }
    }

    private var saveDataTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            featureInfo([
                "الاسم: \(saveTitle ?? "غير موجود")",
                "آخر حفظ: \(saveDate?.formatted(date: .abbreviated, time: .shortened) ?? "غير موجود")",
                "الإكمال: \(featureState?.completionPercent.map { String(format: "%.2f%%", $0) } ?? "غير موجود")",
                "الحاوية: \(downloaded?.container.id ?? "—")",
                "النسخة الاحتياطية: \(backupFolderName ?? "—")",
                "Atoms: \(downloaded?.atoms.keys.sorted().joined(separator: "، ") ?? "—")"
            ])
            Text("استخدم بطاقة الإرسال أسفل المحرر لتجهيز ZIP المعدل مع manifest وبصمات SHA256.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var trophiesTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            completionTab
            Text("منح جوائز/إنجازات Xbox نفسه غير مفعّل: خدمة الإنجازات خارج Connected Storage وتحتاج هوية عنوان/منصة موثوقة؛ عدّادات الإكمال داخل التخزينة مفعّلة أعلاه.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var fixTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            featureInfo([
                "2016 مثبت: SISU نجح ووصل TitleToken، ومع ذلك رُفض lock موقّعاً وغير موقّع بسياسة منصة.",
                "وثائق Microsoft: Connected Storage يُقرأ من أي جهاز، ويُكتب من Xbox أو Windows 10 موثوق؛ لا API رسمي لاستبدال تخزينة مستخدم من الجوال.",
                "البدائل مرتبة: Windows عند قريب/صديق مع Xbox app، ثم Windows سحابي موثوق تتحكم فيه، ثم تصدير ZIP من هنا للإرسال من Windows. وضع المطور ونقل الشبكة وCloud Gaming لا يمنحون استبدال تخزينة GTA.",
                "احتفظ بالنسخة الاحتياطية الأصلية ولا تستبدل حاوية مختلفة."
            ])
            Button("تشغيل الفحص الذاتي") { runSelfTest() }.buttonStyle(PrimaryButtonStyle())
            if !selfTestResults.isEmpty { featureInfo(selfTestResults) }
        }
    }

    private var ammoTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = featureState, !state.ammoSummary.isEmpty {
                featureInfo(state.ammoSummary.enumerated().map {
                    "\($0.offset == 0 ? "Lucia" : "Jason"): \($0.element)"
                })
            }
            featureToggle("تعبئة الذخيرة للحد الكامل",
                          "كل أنواع الذخيرة القياسية اللي تحملها الشخصيتان",
                          $featureOptions.refillAmmo)
            featureToggle("إضافة الذخيرة الناقصة",
                          "إضافة الأنواع القياسية غير الموجودة بحمولة كاملة",
                          $featureOptions.addMissingAmmo)
            Text("إضافة أسلحة جديدة غير مفعّلة: تحتاج كتالوج الأسلحة الكامل وبناء صفوفها، ولسه ما نُقل بأمان.")
                .font(.caption).foregroundStyle(Color.sgText.opacity(0.6))
        }
    }

    private var statsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = featureState, !state.statsSummary.isEmpty {
                featureInfo(state.statsSummary)
            }
            featureToggle("رفع الإحصائيات المختارة",
                          "القتلات 10,000 — إصابات الرأس 5,000 — الوفيات والقبض 0 — سرقة السيارات 1,000",
                          $featureOptions.statsMax)
        }
    }

    private var completionTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let pct = featureState?.completionPercent {
                featureInfo(["نسبة الإكمال الحالية: \(String(format: "%.2f", pct))%"])
            }
            featureToggle("إكمال العدّادات للحد الأقصى",
                          "مهام جانبية، عصابات، خزنات، سباقات، تحديات وغيرها + نسب الفئات 100%",
                          $featureOptions.completionMax)
            Text("تنبيه: اللعبة قد تعيد حساب بعض العدّادات من سجلاتها عند الحفظ التالي، فبعض النسب قد ترجع.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var garageTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = featureState {
                featureInfo(["سيارات في القائمة: \(state.vehicleCount)",
                             "مجموع تكاليف الإصلاح الحالية: \(state.repairTotal.formatted())"])
            }
            featureToggle("إصلاح مجاني لكل السيارات",
                          "تصفير تكلفة إصلاح كل سيارة في القائمة",
                          $featureOptions.garageFreeRepair)
            catalogHeader(kind: "Add a car — اختيار بصري")
            if !catalog.cars.isEmpty {
                let cats = Dictionary(grouping: catalog.cars, by: \.cls).map { ($0.key, $0.value.count) }
                    .sorted { $0.1 > $1.1 }
                categoryChips([("الكل", catalog.cars.count)] + cats)
                let rows = catalog.cars.filter {
                    (catalogCategory == "الكل" || $0.cls == catalogCategory)
                        && (catalogQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(catalogQuery)
                            || $0.cls.localizedCaseInsensitiveContains(catalogQuery))
                }
                Text("السيارات: \(rows.count)").font(.caption.weight(.semibold))
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(Array(rows.prefix(catalogVisible))) { car in
                        Button { selectedCarID = car.id } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12).fill(swatch(car.id).opacity(0.22))
                                    Image(systemName: "car.fill").font(.title).foregroundStyle(swatch(car.id))
                                }.frame(height: 64)
                                HStack(spacing: 4) {
                                    ForEach(0..<3, id: \.self) { i in
                                        Circle().fill(swatch(car.id + "\(i)")).frame(width: 12, height: 12)
                                    }
                                    Spacer()
                                    Text(selectedCarID == car.id ? "مختارة" : "+Add").font(.caption2.weight(.bold))
                                }
                                Text(car.name.isEmpty ? car.id : car.name)
                                    .font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text("\(car.cls) — \(car.tag)").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(11)
                            .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .stroke(selectedCarID == car.id ? Color.sgCash : Color.white.opacity(0.08), lineWidth: 1))
                        }.buttonStyle(.plain)
                    }
                }
                if rows.count > catalogVisible {
                    Button("Show more") { catalogVisible += 40 }.buttonStyle(SecondaryButtonStyle())
                }
            }
            Text("إضافة سيارة جديدة غير مفعّلة بأمان: تحتاج سجل donor كاملاً ومكان كراج حر ومرايا compendium؛ الاختيار بصري، وإصلاح سياراتك الحالية أعلاه مفعّل فعلياً.")
                .font(.caption).foregroundStyle(Color.sgTangerine)
        }
    }

    private var wardrobeTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = featureState {
                featureInfo(wardrobeLines(state))
            }
            featureToggle("تعبئة الدروع للحد الأقصى",
                          "كل قطع دروع الأزياء المحفوظة للشخصيتين",
                          $featureOptions.wardrobeArmourFull)
            catalogHeader(kind: "Wardrobe — اختيار سكنات بصري وإضافة فعلية")
            if !catalog.items.isEmpty { itemGrid(list: 4, icon: "tshirt.fill", selectable: true) }
            Text("القطع المختارة تُضاف فعلياً لخزانة الشخصية مع مرآة unlock وتُتحقق بإعادة القراءة عند تجهيز الحزمة/الرفع. لبس قطعة مباشرة على الزي الحالي غير مفعّل.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var worldTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = featureState, !worldLines(state).isEmpty {
                featureInfo(worldLines(state))
            }
            featureToggle("صحة كاملة (250)", "صحة الشخصية اللي حُفظت بها اللعبة",
                          $featureOptions.worldHealthFull)
            HStack {
                Text("ضبط الساعة").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("الساعة", selection: $featureOptions.worldHour) {
                    Text("بدون تغيير").tag(nil as Int?)
                    ForEach(0..<24, id: \.self) { h in
                        Text(String(format: "%02d:00", h)).tag(h as Int?)
                    }
                }
                .pickerStyle(.menu)
                .disabled(busy)
            }
            .padding(12)
            .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private var moneyTab: some View {
        if let original = originalMoney, let target = targetMoney {
            VStack(alignment: .leading, spacing: 16) {
                characterSection(title: "Lucia", color: .sgLucia) {
                    moneyRow(title: "الكاش (Cash)",
                             current: original.luciaCash, new: target.luciaCash,
                             limit: 20_000, available: original.luciaCashAvailable,
                             binding: moneyBinding(\.luciaCash, limit: 20_000),
                             color: .sgLucia)
                    moneyRow(title: "BuckMe",
                             current: original.luciaBank, new: target.luciaBank,
                             limit: original.bankCapacity, available: original.luciaBankAvailable,
                             binding: moneyBinding(\.luciaBank, limit: original.bankCapacity),
                             color: .sgLucia)
                    moneyRow(title: "Family Savings",
                             current: original.luciaSavings, new: target.luciaSavings,
                             limit: original.savingsCapacity, available: original.luciaSavingsAvailable,
                             binding: moneyBinding(\.luciaSavings, limit: original.savingsCapacity),
                             color: .sgLucia)
                }

                characterSection(title: "Jason", color: .sgJason) {
                    moneyRow(title: "الكاش (Cash)",
                             current: original.jasonCash, new: target.jasonCash,
                             limit: 20_000, available: original.jasonCashAvailable,
                             binding: moneyBinding(\.jasonCash, limit: 20_000),
                             color: .sgJason)
                    moneyRow(title: "BuckMe",
                             current: original.jasonBank, new: target.jasonBank,
                             limit: original.bankCapacity, available: original.jasonBankAvailable,
                             binding: moneyBinding(\.jasonBank, limit: original.bankCapacity),
                             color: .sgJason)
                    moneyRow(title: "Family Savings",
                             current: original.jasonSavings, new: target.jasonSavings,
                             limit: original.savingsCapacity, available: original.jasonSavingsAvailable,
                             binding: moneyBinding(\.jasonSavings, limit: original.savingsCapacity),
                             color: .sgJason)
                }

                HStack(spacing: 10) {
                    Button("الحد الأقصى للكل") { setAllToMax() }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(busy)
                    Button("إعادة القيم الأصلية") { targetMoney = originalMoney }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(busy)
                }

                Text("سعة BuckMe: \(original.bankCapacity.formatted()) — سعة Family Savings: \(original.savingsCapacity.formatted()) — حد الكاش: 20,000")
                    .font(.caption)
                    .foregroundStyle(Color.sgText.opacity(0.6))
            }
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("جارٍ فك التخزينة وقراءة الأموال…").font(.subheadline)
            }
        }
    }

    private func characterSection<Content: View>(title: String, color: Color,
                                                 @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(color)
                .environment(\.layoutDirection, .leftToRight)
            content()
        }
        .padding(14)
        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(color.opacity(0.35), lineWidth: 1))
    }

    private func moneyRow(title: String, current: Int, new: Int, limit: Int, available: Bool = true,
                          binding: Binding<Int>, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text("الحد: \(max(0, limit).formatted())")
                    .font(.caption)
                    .foregroundStyle(Color.sgText.opacity(0.6))
            }
            if !available {
                Text("غير موجود في هذه التخزينة بعد (الشخصية/الحساب لم يُفتح) — لا يمكن تعديله هنا.")
                    .font(.caption).foregroundStyle(Color.sgTangerine)
            }
            HStack(spacing: 10) {
                TextField("0", value: binding, format: .number)
                    .keyboardType(.numberPad)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Color.sgCash)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 8)
                    .background(Color.sgCard, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.4), lineWidth: 1))
                    .disabled(busy || !available)
                Button("الحد الأقصى") { binding.wrappedValue = max(0, limit) }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .foregroundStyle(color)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    .disabled(busy || !available)
            }
            HStack(spacing: 6) {
                Text("الحالي:").foregroundStyle(Color.sgText.opacity(0.6))
                Text(current.formatted()).foregroundStyle(Color.sgCash)
                Image(systemName: "arrow.left")
                    .font(.caption)
                    .foregroundStyle(Color.sgText.opacity(0.5))
                Text("الجديد:").foregroundStyle(Color.sgText.opacity(0.6))
                Text(new.formatted())
                    .fontWeight(new == current ? .regular : .bold)
                    .foregroundStyle(new == current ? Color.sgText.opacity(0.8) : Color.sgTangerine)
            }
            .font(.footnote)
        }
    }

    // MARK: الرفع

    private var uploadCard: some View {
        card(title: "التصدير المحلي والرفع السحابي", icon: "archivebox.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text("القراءة والتنزيل والتحرير المحلي وتصدير ZIP تعمل بشكل مستقل عن Xbox، دون حذف النسخة الأصلية أو النسخة الاحتياطية.")
                    .font(.subheadline)
                    .foregroundStyle(Color.sgText.opacity(0.85))
                Button {
                    Task { await exportModified() }
                } label: {
                    HStack {
                        if working { ProgressView().tint(.white) }
                        Text("تصدير حزمة ZIP محليًا")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy)
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("حفظ أو مشاركة ملف ZIP المعدّل", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Text("محفوظ محليًا في Documents/Exports. هذه العملية لا ترفع التخزينة إلى Xbox، والنسخة الأصلية والاحتياطية محفوظتان.")
                        .font(.footnote)
                        .foregroundStyle(Color.sgText.opacity(0.7))
                }
                TextField("اكتب هنا بلوحة الآيباد ثم انسخ والصق في السحابي", text: $cloudText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(Color.sgCard)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                Button {
                    UIPasteboard.general.string = cloudText
                    diag.log("CloudWindows", "تم نسخ نص المستخدم للصقه في Windows السحابي.")
                } label: {
                    Label("نسخ النص للسحابي", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(cloudText.isEmpty)
                Button {
                    UIPasteboard.general.string = "irm https://raw.githubusercontent.com/tmoath07-svg/MOATH-Save-Editor/integration/companion-server/scripts/setup-xbox-cloud.ps1 | iex"
                    diag.log("CloudWindows", "تم نسخ أمر تجهيز Xbox السحابي وفتح AppOnFly.")
                    showCloudWindows = true
                } label: {
                    Label("فتح Windows السحابي ونسخ أمر التجهيز", systemImage: "cloud.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy)
                Text("بضغطة واحدة يفتح AppOnFly وينسخ أمر التجهيز. داخل Windows افتح PowerShell والصق الأمر مرة واحدة؛ سيثبّت Gaming Services وXbox Identity Provider وXbox app ثم يفتح Xbox لتسجيل الدخول هناك بالحساب نفسه. جلسة التطبيق لا تنتقل للسحابي لأسباب أمنية.")
                    .font(.footnote)
                    .foregroundStyle(Color.sgText.opacity(0.75))
            }
        }
    }

    // MARK: سيرفر Companion الاختياري

    private var companionServerConfiguration: SaveServerConfiguration {
        SaveServerConfiguration(isEnabled: companionServerEnabled,
                                baseURLString: companionServerBaseURL,
                                apiKey: companionAPIKey.isEmpty ? nil : companionAPIKey)
    }

    private var companionServerCard: some View {
        card(title: "سيرفر Companion (اختياري)", icon: "server.rack") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $companionServerEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("تفعيل الاتصال بالسيرفر")
                            .font(.subheadline.weight(.semibold))
                        Text("معطّل افتراضيًا. المحرر المحلي يعمل بدونه، ولا تُرسل أي طلبات أو ملفات تلقائيًا.")
                            .font(.caption)
                            .foregroundStyle(Color.sgText.opacity(0.65))
                    }
                }
                .disabled(companionServerWorking)
                .padding(12)
                .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 6) {
                    Text("عنوان السيرفر")
                        .font(.subheadline.weight(.semibold))
                    TextField("http://192.168.1.10:8000", text: $companionServerBaseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1))
                        .disabled(!companionServerEnabled || companionServerWorking)
                        .environment(\.layoutDirection, .leftToRight)

                    Text("على iPad أو iPhone استخدم IP الجهاز الذي يشغّل السيرفر على الشبكة نفسها، أو اسم ‎.local‎. كلمة localhost تعني جهاز iOS نفسه، ولا تصل إلى كمبيوترك.")
                        .font(.caption)
                        .foregroundStyle(Color.sgText.opacity(0.65))

                    if companionServerEnabled,
                       let message = companionServerConfiguration.validationMessage {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.sgTangerine)
                    } else if companionServerEnabled,
                              companionServerConfiguration.pointsToLocalhost {
                        Label("العنوان الحالي localhost؛ لن يصل إلى سيرفر يعمل على جهاز آخر.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.sgTangerine)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("مفتاح API (إن كان مضبوطًا على السيرفر)")
                        .font(.subheadline.weight(.semibold))
                    SecureField("X-API-Key", text: $companionAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1))
                        .disabled(!companionServerEnabled || companionServerWorking)
                        .environment(\.layoutDirection, .leftToRight)
                        .onChange(of: companionAPIKey) { _, newValue in
                            CompanionKeychain.save(newValue)
                        }
                    HStack {
                        Text("يُحفظ في Keychain على هذا الجهاز فقط، ولا يُكتب في المشروع أو السجل.")
                            .font(.caption)
                            .foregroundStyle(Color.sgText.opacity(0.65))
                        Spacer()
                        if !companionAPIKey.isEmpty {
                            Button("حذف المفتاح", role: .destructive) {
                                companionAPIKey = ""
                                CompanionKeychain.delete()
                            }
                            .font(.caption.weight(.semibold))
                            .disabled(companionServerWorking)
                        }
                    }
                }

                Button {
                    Task { await testCompanionServer() }
                } label: {
                    HStack {
                        if companionServerWorking { ProgressView().tint(.white) }
                        Text(companionServerWorking ? "جارٍ اختبار الاتصال…" : "اختبار الاتصال الآن")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!companionServerEnabled
                          || companionServerWorking
                          || companionServerConfiguration.validationMessage != nil)

                if let companionServerStatus {
                    Label(companionServerStatus,
                          systemImage: companionServerStatusIsError
                              ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(companionServerStatusIsError ? Color.sgCoral : Color.sgCash)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("وظائف Save Garage عبر السيرفر")
                        .font(.subheadline.weight(.semibold))
                    Text(jsav == nil
                         ? "حمّل وفكّ تخزينة أولًا لتفعيل الفحص وChecklist وGarage وتعديل الأموال."
                         : "كل زر يطلب تأكيدًا قبل رفع نسخة JSAV المفكوكة. تعديل الأموال يستخدم القيم المستهدفة في تبويب Money ويرجع نسخة منفصلة موثقة بـSHA-256.")
                        .font(.caption)
                        .foregroundStyle(Color.sgText.opacity(0.65))
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        companionActionButton("فحص JSAV", icon: "doc.text.magnifyingglass", action: .inspect)
                        companionActionButton("Checklist / المهام", icon: "checklist", action: .checklist)
                        companionActionButton("قراءة Garage", icon: "car.fill", action: .garage)
                        companionActionButton("تعديل الأموال", icon: "banknote.fill", action: .money)
                    }
                    Button {
                        Task { await listCompanionBackups() }
                    } label: {
                        Label("عرض نسخ السيرفر الاحتياطية", systemImage: "externaldrive.badge.timemachine")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!companionServerEnabled || companionServerWorking ||
                              companionServerConfiguration.validationMessage != nil)
                    if let companionResultURL {
                        ShareLink(item: companionResultURL) {
                            Label("مشاركة النسخة المعدّلة من السيرفر", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }

                Text("ملفات الحفظ الأصلية لا تُرفع تلقائيًا ولا تُستبدل. الرفع يحدث فقط بعد تأكيدك لزر محدد، وأي نسخة معدّلة تُحفظ منفصلة في Documents/Exports/CompanionServer بعد التحقق من SHA-256. إذا كان محرك Save Garage غير مركّب على السيرفر، سترجع مساراته خطأ 503 واضحًا ويبقى المحرر المحلي يعمل.")
                    .font(.caption)
                    .foregroundStyle(Color.sgText.opacity(0.65))
            }
        }
    }

    @MainActor
    private func testCompanionServer() async {
        let configuration = companionServerConfiguration
        guard configuration.isEnabled else {
            companionServerStatus = SaveServerError.disabled.errorDescription
            companionServerStatusIsError = true
            return
        }

        companionServerWorking = true
        companionServerStatus = nil
        companionServerStatusIsError = false
        defer { companionServerWorking = false }

        let client = SaveServerClient(configuration: configuration)
        do {
            let health = try await client.health()
            do {
                let engine = try await client.engineStatus()
                let mounted = engine.upstream_save_garage.mounted
                companionServerStatus =
                    "السيرفر يعمل: \(health.service) \(health.version) (\(health.environment)). " +
                    "المحوّل النشط: \(engine.active_adapter). محرك Save Garage: " +
                    (mounted ? "مركّب وجاهز." : "غير مركّب بعد؛ مسارات Save Garage سترجع 503 حتى تركيبه.") +
                    (mounted ? "" : "\n\(engine.upstream_save_garage.message)")
                companionServerStatusIsError = false
                diag.log("CompanionServer",
                         "Health ok version=\(health.version) adapter=\(engine.active_adapter) mounted=\(mounted)")
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                companionServerStatus =
                    "السيرفر يرد على /health (\(health.service) \(health.version))، لكن فحص المحرك فشل: \(message)"
                companionServerStatusIsError = true
                diag.log("CompanionServer", "Health ok; engine status failed: \(message)")
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            companionServerStatus = message
            companionServerStatusIsError = true
            diag.log("CompanionServer", "Health failed: \(message)")
        }
    }

    private func companionActionButton(_ title: String,
                                       icon: String,
                                       action: CompanionUploadAction) -> some View {
        Button {
            companionPendingAction = action
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(!companionServerEnabled || companionServerWorking || jsav == nil ||
                  companionServerConfiguration.validationMessage != nil)
    }

    @MainActor
    private func runCompanionAction(_ action: CompanionUploadAction) async {
        guard let jsav else {
            companionServerStatus = "حمّل وفكّ تخزينة أولًا حتى تتوفر نسخة JSAV المفكوكة محليًا."
            companionServerStatusIsError = true
            return
        }
        let client = SaveServerClient(configuration: companionServerConfiguration)
        let filename = "\(downloaded?.container.id ?? "save").jsav"
        companionServerWorking = true
        companionServerStatus = nil
        companionServerStatusIsError = false
        defer { companionServerWorking = false }

        do {
            switch action {
            case .inspect:
                let result = try await client.inspectSaveGarage(
                    data: jsav, filename: filename, userApprovedUpload: true)
                let moneyText = result.money_scan.map {
                    " عناصر الأموال: \($0.items.count)، statCash: \($0.statCash.map { $0.map(String.init) ?? "—" }.joined(separator: "، "))."
                } ?? ""
                companionServerStatus =
                    "فحص Save Garage: JSAV \(result.jsav_valid ? "صالح" : "غير صالح")، " +
                    "الحجم \(result.size_bytes) بايت، SHA-256: \(result.sha256)." + moneyText +
                    (result.errors.isEmpty ? "" : " أخطاء: \(result.errors.joined(separator: "؛ "))")
                companionServerStatusIsError = !result.jsav_valid
                diag.log("CompanionServer", "Save Garage inspect valid=\(result.jsav_valid) bytes=\(result.size_bytes)")

            case .checklist:
                let result = try await client.readSaveGarageChecklist(
                    data: jsav, filename: filename, userApprovedUpload: true)
                companionServerStatus =
                    "Checklist/المهام: \(result.lineCount) سطرًا" +
                    (result.overallLabel.map { "، الإجمالي: \($0)" } ?? "") + "."
                companionServerStatusIsError = false
                diag.log("CompanionServer", "Checklist lines=\(result.lineCount)")

            case .garage:
                let result = try await client.readSaveGarageGarage(
                    data: jsav, filename: filename, userApprovedUpload: true)
                let detail: String
                if case .object(let object) = result.garage {
                    detail = "الحقول: \(object.keys.sorted().joined(separator: "، "))"
                } else if let array = result.garage.arrayValue {
                    detail = "العناصر: \(array.count)"
                } else {
                    detail = "تمت قراءة بيانات Garage."
                }
                companionServerStatus = "Garage عبر السيرفر: \(detail)."
                companionServerStatusIsError = false
                diag.log("CompanionServer", "Garage read completed")

            case .money:
                guard let originalMoney, let targetMoney else {
                    throw SaveEngineError.message("بيانات الأموال المحلية غير جاهزة.")
                }
                let inspected = try await client.inspectSaveGarage(
                    data: jsav, filename: filename, userApprovedUpload: true)
                guard inspected.jsav_valid, let scan = inspected.money_scan else {
                    throw SaveEngineError.message(
                        "السيرفر لم يؤكد صلاحية JSAV أو لم يرجع money_scan. \(inspected.errors.joined(separator: "؛ "))")
                }
                let changes = try companionMoneyChanges(
                    scan: scan, original: originalMoney, target: targetMoney)
                guard !changes.isEmpty else {
                    companionServerStatus = "لا توجد تغييرات أموال مختلفة عن القيم الأصلية لإرسالها."
                    companionServerStatusIsError = false
                    return
                }
                let (result, editedData) = try await client.patchSaveGarageMoneyAndDownloadCopy(
                    data: jsav,
                    filename: filename,
                    changes: changes,
                    userApprovedUpload: true
                )
                let savedURL = try SaveServerClient.writeModifiedCopy(
                    editedData,
                    suggestedFileName: result.edited_filename,
                    expectedSHA256: result.edited_sha256
                )
                companionResultURL = savedURL
                companionServerStatus =
                    "تم تعديل \(changes.count) قيمة أموال عبر السيرفر وحفظ نسخة منفصلة: " +
                    "\(savedURL.lastPathComponent). SHA-256: \(result.edited_sha256). الأصل المحلي لم يتغير."
                companionServerStatusIsError = false
                diag.log("CompanionServer",
                         "Money patch changes=\(changes.count) backup=\(result.backup_id) bytes=\(result.edited_size_bytes)")
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            companionServerStatus = message
            companionServerStatusIsError = true
            diag.log("CompanionServer", "Action \(action.rawValue) failed: \(message)")
        }
    }

    private func companionMoneyChanges(scan: CompanionMoneyScan,
                                       original: MoneyState,
                                       target: MoneyState) throws -> [CompanionMoneyChange] {
        let fields: [(inv: Int, hints: [String], before: Int, after: Int, label: String)] = [
            (0, ["cash", "wallet", "pocket"], original.luciaCash, target.luciaCash, "Lucia cash"),
            (0, ["bank", "checking", "buckme"], original.luciaBank, target.luciaBank, "Lucia bank"),
            (0, ["saving", "savings", "family"], original.luciaSavings, target.luciaSavings, "Lucia savings"),
            (1, ["cash", "wallet", "pocket"], original.jasonCash, target.jasonCash, "Jason cash"),
            (1, ["bank", "checking", "buckme"], original.jasonBank, target.jasonBank, "Jason bank"),
            (1, ["saving", "savings", "family"], original.jasonSavings, target.jasonSavings, "Jason savings")
        ]
        var changes: [CompanionMoneyChange] = []
        var used = Set<String>()
        for field in fields where field.before != field.after {
            let candidates = scan.items.filter {
                $0.inv == field.inv && $0.value == field.before &&
                !used.contains("\($0.inv):\($0.idx)")
            }
            let hinted = candidates.filter { item in
                guard let kind = item.kind?.lowercased() else { return false }
                return field.hints.contains { kind.contains($0) }
            }
            let selected: CompanionMoneyItem?
            if hinted.count == 1 {
                selected = hinted.first
            } else if candidates.count == 1 {
                selected = candidates.first
            } else {
                selected = nil
            }
            guard let item = selected else {
                throw SaveEngineError.message(
                    "تعذّرت مطابقة \(field.label) بصورة وحيدة في money_scan (مرشحون: \(candidates.count)). لم يُرسل تعديل الأموال.")
            }
            used.insert("\(item.inv):\(item.idx)")
            changes.append(CompanionMoneyChange(
                inv: item.inv, idx: item.idx, value: item.value, newValue: field.after))
        }
        return changes
    }

    @MainActor
    private func listCompanionBackups() async {
        companionServerWorking = true
        companionServerStatus = nil
        companionServerStatusIsError = false
        defer { companionServerWorking = false }
        do {
            let backups = try await SaveServerClient(
                configuration: companionServerConfiguration).listBackups()
            if backups.isEmpty {
                companionServerStatus = "لا توجد نسخ احتياطية على السيرفر بعد."
            } else {
                let lines = backups.prefix(10).map {
                    "\($0.filename) — \($0.size_bytes) بايت — \($0.created_at) — \($0.sha256)"
                }
                companionServerStatus = "نسخ السيرفر (\(backups.count)):\n" + lines.joined(separator: "\n")
            }
            companionServerStatusIsError = false
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            companionServerStatus = message
            companionServerStatusIsError = true
        }
    }

    // MARK: سجل التشخيص

    private var diagnosticsCard: some View {
        card(title: "سجل التشخيص", icon: "list.bullet.rectangle.fill") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        Task { @MainActor in
                            UIPasteboard.general.string = diag.text
                            infoText = "تم نسخ سجل التشخيص."
                        }
                    } label: {
                        Label("نسخ السجل", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle())

                    Button(role: .destructive) {
                        Task { @MainActor in diag.clear() }
                        selfTestResults = []
                    } label: {
                        Label("مسح", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle())

                    Button {
                        runSelfTest()
                    } label: {
                        Label("فحص ذاتي", systemImage: "stethoscope")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(busy)
                }

                if !selfTestResults.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("نتائج الفحص الذاتي")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.sgJason)
                        ForEach(Array(selfTestResults.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                }

                if diag.lines.isEmpty {
                    Text("السجل فارغ حالياً.")
                        .font(.footnote)
                        .foregroundStyle(Color.sgText.opacity(0.6))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(diag.lines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(12)
                    }
                    .frame(maxHeight: 260)
                    .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
                    .environment(\.layoutDirection, .leftToRight)
                }
            }
        }
    }

    private var attribution: some View {
        Text("Based on Save Garage by NotHGM (https://github.com/NotHGM/save-garage) — GPL-3.0 — نسخة معدّلة غير رسمية، وليست Save Garage الرسمية ولا يدعمها NotHGM")
            .font(.caption)
            .foregroundStyle(Color.sgText.opacity(0.5))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
    }

    // MARK: مكوّنات مشتركة

    private func card<Content: View>(title: String, icon: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(Color.sgText)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.sgCard, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }

    private func moneyBinding(_ keyPath: WritableKeyPath<MoneyState, Int>, limit: Int) -> Binding<Int> {
        Binding(
            get: { targetMoney?[keyPath: keyPath] ?? 0 },
            set: { newValue in
                guard var target = targetMoney else { return }
                target[keyPath: keyPath] = min(max(0, newValue), max(0, limit))
                targetMoney = target
            }
        )
    }

    // MARK: العمليات

    @MainActor
    private func prepareKeys() async {
        guard keys == nil, !preparingKeys else { return }
        preparingKeys = true
        defer { preparingKeys = false }
        do {
            keys = try await SaveEngine.fetchKeys()
            diag.log("Keys", "تم تجهيز مفاتيح الفك بنجاح.")
        } catch {
            showError("فشل تجهيز مفاتيح الفك", error)
        }
    }

    @MainActor
    private func signIn() async {
        errorText = nil
        successText = nil
        do {
            try await xbox.signIn()
            if let gamertag = xbox.session?.gamertag {
                successText = "تم تسجيل الدخول بنجاح — أهلاً \(gamertag)."
            } else {
                successText = "تم تسجيل الدخول بنجاح."
            }
        } catch {
            showError("فشل تسجيل الدخول بحساب Xbox", error)
        }
    }

    @MainActor
    private func loadContainers() async {
        errorText = nil
        working = true
        workingText = "جارٍ جلب قائمة التخزينات من Xbox…"
        defer { working = false; workingText = "" }
        do {
            containers = try await xbox.listContainers()
            selectedContainerIndex = containers.isEmpty ? nil : 0
            if containers.isEmpty {
                infoText = "لا توجد تخزينات على هذا الحساب."
            } else {
                infoText = "تم جلب \(containers.count) تخزينة. اختر واحدة ثم نزّلها."
            }
        } catch {
            showError("فشل جلب قائمة التخزينات", error)
        }
    }

    @MainActor
    private func downloadSelected() async {
        guard let index = selectedContainerIndex, containers.indices.contains(index) else {
            errorText = "اختر تخزينة أولاً."
            return
        }
        errorText = nil
        successText = nil
        // مسح أي تخزينة سابقة حتى لا تختلط بالمحرر إن فشل هذا التنزيل.
        downloaded = nil
        exportURL = nil
        backupFolderName = nil
        originalASAV = nil
        jsav = nil
        originalMoney = nil
        targetMoney = nil
        working = true
        defer { working = false; workingText = "" }
        do {
            workingText = "جارٍ تنزيل التخزينة من Xbox…"
            let save = try await xbox.download(containers[index])

            workingText = "جارٍ حفظ النسخة الاحتياطية…"
            backupFolderName = try saveBackup(save)
            infoText = "تم حفظ نسخة احتياطية خام في Documents/Backups/\(backupFolderName ?? "")"

            workingText = "جارٍ فك التخزينة…"
            try await decode(save)
            downloaded = save
            successText = "تم تنزيل التخزينة وفكّها بنجاح. عدّل ثم جهّز حزمة التصدير."
        } catch {
            showError("فشل تنزيل أو فك التخزينة", error)
        }
    }

    /// حفظ كل الـ atoms خاماً في Documents/Backups/<timestamp>/ وإرجاع اسم المجلد.
    @MainActor
    private func saveBackup(_ save: DownloadedSave) throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folderName = formatter.string(from: Date())

        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents
            .appendingPathComponent("Backups", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for (name, data) in save.atoms {
            let safeName = name
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            try data.write(to: folder.appendingPathComponent(safeName), options: .atomic)
        }
        if let manifestData = try? JSONSerialization.data(withJSONObject: save.manifest,
                                                           options: [.prettyPrinted, .sortedKeys]) {
            try? manifestData.write(to: folder.appendingPathComponent("_manifest.json"),
                                    options: .atomic)
        }
        diag.log("Backup", "تم حفظ نسخة احتياطية (\(save.atoms.count) atoms) في Documents/Backups/\(folderName)")
        return folderName
    }

    @MainActor
    private func decode(_ save: DownloadedSave) async throws {
        if keys == nil {
            workingText = "جارٍ تجهيز مفاتيح الفك…"
            keys = try await SaveEngine.fetchKeys()
        }
        guard let keys else {
            throw SaveEditorUIError.message("مفاتيح الفك غير جاهزة بعد. حاول مرة أخرى.")
        }
        guard let asav = save.atoms["Save Game Data"] else {
            let available = save.atoms.keys.sorted().joined(separator: "، ")
            throw SaveEditorUIError.message(
                "لم يتم العثور على atom باسم «Save Game Data» في هذه التخزينة. الـ atoms الموجودة: \(available)")
        }
        let decoded = try SaveEngine.decodeASAV(asav, keys: keys)
        originalASAV = asav
        jsav = decoded
        let money = try MoneyEditor.scan(jsav: decoded)
        originalMoney = money
        targetMoney = money
        featureState = FeatureEditor.scan(jsav: decoded)
        featureOptions = FeatureOptions()
        let info = SaveEngine.saveInfo(asav: asav)
        saveTitle = info.title
        saveDate = info.savedAt
        diag.log("Decode", "تم فك «Save Game Data» (\(asav.count) بايت) وقراءة الأموال.")
    }

    private struct ModifiedPackage {
        let save: DownloadedSave
        let jsav: Data
        let asav: Data
        let atoms: [String: Data]
        let target: MoneyState
    }

    @MainActor
    private func makeModifiedPackage() throws -> ModifiedPackage {
        guard let save = downloaded, let jsav, let originalASAV,
              let target = targetMoney, let keys else {
            throw SaveEditorUIError.message("لا توجد تخزينة مفكوكة جاهزة. نزّل تخزينة وفكّها أولاً.")
        }
        var modifiedJSAV = try MoneyEditor.apply(jsav: jsav, target: target)
        if featureOptions.anyEnabled {
            modifiedJSAV = try FeatureEditor.apply(jsav: modifiedJSAV, options: featureOptions)
            diag.log("Features", "طُبقت تعديلات التبويبات المفعّلة.")
        }
        let modifiedASAV = try SaveEngine.encodeASAV(jsav: modifiedJSAV,
                                                 template: originalASAV,
                                                 keys: keys)
        var modifiedAtoms: [String: Data] = [:]
        if save.atoms["Save Game Data"] != nil {
            modifiedAtoms["Save Game Data"] = modifiedASAV
        }
        if save.atoms["Save Game Header"] != nil {
            modifiedAtoms["Save Game Header"] = try SaveEngine.buildHeader(asav: modifiedASAV)
        }
        guard !modifiedAtoms.isEmpty else {
            throw SaveEditorUIError.message("لا توجد atoms قابلة للتصدير في التخزينة الأصلية.")
        }
        return ModifiedPackage(save: save, jsav: modifiedJSAV, asav: modifiedASAV,
                               atoms: modifiedAtoms, target: target)
    }

    @MainActor
    private func exportModified() async {
        errorText = nil
        successText = nil
        working = true
        workingText = "جارٍ تطبيق التعديلات وتجهيز حزمة ZIP…"
        defer { working = false; workingText = "" }
        do {
            let package = try makeModifiedPackage()
            let url = try writeExportPackage(package)
            exportURL = url
            diag.log("Export", "تم تجهيز حزمة معدلة: \(url.lastPathComponent)")
            successText = "تم تصدير حزمة ZIP المعدّلة محليًا في Documents/Exports. لم يتم رفع التخزينة إلى Xbox، والنسخة الأصلية والاحتياطية ما زالتا محفوظتين."
        } catch {
            showError("فشل تجهيز حزمة التخزينة المعدلة", error)
        }
    }

    @MainActor
    private func writeExportPackage(_ package: ModifiedPackage) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let safeContainer = package.save.container.id
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ",", with: "-")
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("MOATH-\(safeContainer)-modified-\(stamp).zip")

        var atomInfo: [String: Any] = [:]
        for (name, data) in package.atoms {
            atomInfo[name] = [
                "size": data.count,
                "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                "cloudAtomGUID": package.save.manifest[name] ?? ""
            ]
        }
        let manifest: [String: Any] = [
            "format": "MOATH Xbox Connected Storage export v1",
            "container": package.save.container.id,
            "displayName": package.save.container.displayName,
            "etag": package.save.container.etag ?? "",
            "clientFileTime": package.save.container.clientFileTime ?? "",
            "atoms": atomInfo,
            "warning": "Upload only to the same Xbox account/title. Keep the original backup."
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest,
                                                      options: [.prettyPrinted, .sortedKeys])
        let readme = """
        MOATH Save Editor — حزمة تخزينة Xbox معدلة

        لماذا لا تُرفع مباشرة من الجوال؟
        Xbox يرفض كتابة Connected Storage من هذا العميل برمز 2016 (سياسة منصة).
        الكتابة الموثقة تكون من Xbox أو Windows موثوق، وأدوات الرفع الناجحة تستخدم Xbox app على Windows.

        الاستخدام العملي:
        1. انقل ملف ZIP إلى Windows PC.
        2. سجّل الدخول في Xbox app بالحساب نفسه.
        3. استخدم Save Garage أو أداة Connected Storage موثوقة على Windows لاستبدال atoms الحاوية المذكورة في _manifest.json.
        4. أغلق اللعبة على Xbox قبل الإرسال، واحتفظ بالنسخة الاحتياطية الأصلية.
        5. تحقق من SHA256 في _manifest.json قبل الاستبدال.

        لا ترسل الحزمة لحساب آخر، ولا تستبدل حاوية مختلفة.
        """
        var entries: [(String, Data)] = package.atoms.keys.sorted().map { ($0, package.atoms[$0]!) }
        entries.append(("_manifest.json", manifestData))
        entries.append(("README.txt", Data(readme.utf8)))
        try StoredZip.make(entries: entries).write(to: url, options: .atomic)
        return url
    }

    @MainActor
    private func uploadModified() async {
        infoText = "الرفع السحابي غير مدعوم حاليًا بسبب قيود صلاحيات Xbox Connected Storage."
        diag.log("Upload", "تم منع استدعاء الرفع السحابي محليًا دون أي طلب شبكة.")
    }

    private func setAllToMax() {
        guard var target = targetMoney, let original = originalMoney else { return }
        if originalMoney?.luciaCashAvailable == true { target.luciaCash = 20_000 }
        if originalMoney?.jasonCashAvailable == true { target.jasonCash = 20_000 }
        if original.luciaBankAvailable { target.luciaBank = max(0, original.bankCapacity) }
        if original.jasonBankAvailable { target.jasonBank = max(0, original.bankCapacity) }
        if original.luciaSavingsAvailable { target.luciaSavings = max(0, original.savingsCapacity) }
        if original.jasonSavingsAvailable { target.jasonSavings = max(0, original.savingsCapacity) }
        targetMoney = target
    }

    private func runSelfTest() {
        let results = SaveEngine.selfTest()
        selfTestResults = results
        Task { @MainActor in
            diag.log("SelfTest", "بدأ الفحص الذاتي (\(results.count) نتيجة).")
            for line in results {
                diag.log("SelfTest", line)
            }
        }
        if results.isEmpty {
            infoText = "اكتمل الفحص الذاتي بدون أي نتائج."
        }
    }

    private func resetSaveState() {
        containers = []
        selectedContainerIndex = nil
        downloaded = nil
        exportURL = nil
        backupFolderName = nil
        originalASAV = nil
        jsav = nil
        originalMoney = nil
        targetMoney = nil
        featureState = nil
        featureOptions = FeatureOptions()
        successText = nil
        infoText = nil
    }

    @MainActor
    private func showError(_ title: String, _ error: Error) {
        let detail = (error as NSError).localizedDescription
        let full = String(describing: error)
        errorText = detail == full ? "\(title):\n\(full)" : "\(title):\n\(detail)\n\(full)"
        diag.log("Error", "\(title): \(full)")
    }
}


// MARK: - ZIP غير مضغوط للتصدير

private enum StoredZip {
    static func make(entries: [(String, Data)]) -> Data {
        var out = Data()
        var central = Data()
        for (name, data) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32(data)
            let offset = UInt32(out.count)
            append32(&out, 0x04034b50); append16(&out, 20); append16(&out, 0x0800)
            append16(&out, 0); append16(&out, 0); append16(&out, 0x21)
            append32(&out, crc); append32(&out, UInt32(data.count)); append32(&out, UInt32(data.count))
            append16(&out, UInt16(nameData.count)); append16(&out, 0)
            out.append(nameData); out.append(data)

            append32(&central, 0x02014b50); append16(&central, 20); append16(&central, 20)
            append16(&central, 0x0800); append16(&central, 0); append16(&central, 0); append16(&central, 0x21)
            append32(&central, crc); append32(&central, UInt32(data.count)); append32(&central, UInt32(data.count))
            append16(&central, UInt16(nameData.count)); append16(&central, 0); append16(&central, 0)
            append16(&central, 0); append16(&central, 0); append32(&central, 0); append32(&central, offset)
            central.append(nameData)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        append32(&out, 0x06054b50); append16(&out, 0); append16(&out, 0)
        append16(&out, UInt16(entries.count)); append16(&out, UInt16(entries.count))
        append32(&out, UInt32(central.count)); append32(&out, centralOffset); append16(&out, 0)
        return out
    }

    private static func append16(_ data: inout Data, _ value: UInt16) {
        var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
    private static func append32(_ data: inout Data, _ value: UInt32) {
        var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xedb88320 & (0 &- (crc & 1))) }
        }
        return crc ^ 0xffffffff
    }
}

// MARK: - أزرار


private enum CompanionUploadAction: String {
    case inspect
    case checklist
    case garage
    case money

    var confirmTitle: String {
        switch self {
        case .inspect: return "رفع وفحص JSAV"
        case .checklist: return "رفع وقراءة Checklist"
        case .garage: return "رفع وقراءة Garage"
        case .money: return "رفع وتعديل الأموال"
        }
    }
}

private enum CompanionKeychain {
    private static let service = "com.moath.saveditor.companion-server"
    private static let account = "api-key"

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete()
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: Data(trimmed.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            for (key, value) in attributes { addQuery[key] = value }
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

private struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(Color.sgGradient, in: RoundedRectangle(cornerRadius: 14))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

private struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.sgText)
            .padding(.vertical, 11)
            .padding(.horizontal, 14)
            .background(Color.sgBackground, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

// MARK: - خطأ واجهة محلي

private enum SaveEditorUIError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}


private struct CloudWindowsView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        return SFSafariViewController(url: url, configuration: configuration)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
