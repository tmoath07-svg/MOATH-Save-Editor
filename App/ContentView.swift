import SwiftUI

@MainActor
struct ContentView: View {
    @StateObject private var xbox = XboxClient()
    @StateObject private var diag = DiagLog.shared
    var body: some View {
        VStack(spacing: 16) {
            Text("MOATH Save Editor").font(.title.bold())
            Text(xbox.statusText)
            Button("تسجيل الدخول بحساب Xbox") { Task { try? await xbox.signIn() } }
            Button("فحص ذاتي") { SaveEngine.selfTest().forEach { diag.log("SelfTest", $0) } }
            ScrollView { Text(diag.text).font(.caption.monospaced()) }
        }.padding()
    }
}
