import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var engine: Engine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var ip = Settings.deviceIP
    @State private var pairingReady = PairingStore.exists
    @State private var importing = false
    @State private var importError = ""
    @State private var diskReady = DiskImageStore.ready

    private let localDevVPN = URL(string: "https://apps.apple.com/app/id6755608044")!

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("١. شغّل LocalDevVPN واضغط Connect (لا يمرّ عبره إنترنت).\n٢. افتح Locational، اختر المكان والمؤقّت، واضغط «ابدأ تغيير الموقع».\n٣. «إرجاع الموقع الأصلي» يعيد الموقع الحقيقي فورًا.")
                        .font(.footnote)
                    Button("فتح LocalDevVPN في App Store") { openURL(localDevVPN) }
                } header: { Text("طريقة العمل") }

                Section {
                    HStack {
                        Text("ملف الاقتران")
                        Spacer()
                        Text(pairingReady ? "موجود" : "غير موجود").foregroundStyle(pairingReady ? Color.green : Color.red)
                    }
                    Button(pairingReady ? "استبدال ملف الاقتران" : "استيراد ملف الاقتران") { importing = true }
                    if !importError.isEmpty { Text(importError).font(.footnote).foregroundStyle(.red) }
                    Text("يُجهَّز من الحاسوب داخل التطبيق نفسه. إن تغيّر رمز قفل الجوال أو أُلغي «الوثوق» فأعد تجهيزه.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: { Text("الاقتران") }

                Section {
                    HStack {
                        Text("عنوان الجوال")
                        Spacer()
                        TextField(Settings.defaultIP, text: $ip)
                            .multilineTextAlignment(.leading)
                            .keyboardType(.numbersAndPunctuation)
                            .environment(\.layoutDirection, .leftToRight)
                            .frame(maxWidth: 160)
                            .onSubmit { Settings.deviceIP = ip }
                    }
                    if ip != Settings.defaultIP {
                        Button("إعادة \(Settings.defaultIP)") { ip = Settings.defaultIP; Settings.deviceIP = ip }
                    }
                } header: { Text("الاتصال") } footer: { Text("10.7.0.1 هو هذا الجوال نفسه عبر LocalDevVPN.") }

                Section {
                    HStack {
                        Text("ملفات قرص المطوّر")
                        Spacer()
                        Text(diskReady ? "منزّلة" : "تُنزَّل عند الحاجة").foregroundStyle(.secondary)
                    }
                    if !engine.diskImageNote.isEmpty { Text(engine.diskImageNote).font(.footnote) }
                    Button("فحص الاتصال (يركّب قرص المطوّر إن لزم)") {
                        Settings.deviceIP = ip
                        engine.test()
                    }
                    .disabled(engine.isPending)
                    Text(engine.status).font(.footnote).foregroundStyle(.secondary)
                    if !engine.lastError.isEmpty { Text(engine.lastError).font(.footnote).foregroundStyle(.red) }
                } header: { Text("الفحص") } footer: {
                    Text("بعد كل إعادة تشغيل للجوال يُركَّب قرص المطوّر مرة واحدة تلقائيًا (يحتاج إنترنت).")
                }

                Section {
                    if engine.log.isEmpty { Text("لا شيء بعد").foregroundStyle(.secondary) }
                    ForEach(engine.log) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.time.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                            Text(line.text).font(.footnote).foregroundStyle(line.isError ? Color.red : Color.primary)
                        }
                    }
                } header: { Text("السجل") }

                Section {
                    Text("Locational \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("الإعدادات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { Settings.deviceIP = ip; dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: PairingStore.contentTypes) { result in
                switch result {
                case .success(let url):
                    do {
                        try PairingStore.importFile(url)
                        importError = ""
                        pairingReady = true
                    } catch {
                        importError = error.localizedDescription
                    }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
            .onChange(of: engine.diskImageNote) { diskReady = DiskImageStore.ready }
        }
    }
}
