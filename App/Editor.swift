import SwiftUI
import UniformTypeIdentifiers

struct Editor: View {
    @EnvironmentObject var db: Catalog
    @Environment(\.dismiss) var dismiss
    let original: Listing?
    let update: Bool
    @State private var title = ""
    @State private var category = ""
    @State private var about = ""
    @State private var version = ""
    @State private var notes = ""
    @State private var manifest = ""
    @State private var file: URL?
    @State private var importing = false
    @State private var preview = false
    @State private var busy = false
    @State private var message = ""
    @State private var started = false
    private var draftKey: String {
        "draft/\(db.repository)/\(original?.id.uuidString ?? "new")/\(update)"
    }
    private var versionText: String { version.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (!update || (file != nil && !versionText.isEmpty))
    }
    var body: some View {
        Form {
            if preview {
                Section("Предпросмотр") {
                    HStack { Mark(name: title); Text(title).font(.title2.bold()) }
                    Text(category); Text(about)
                    if update { Text("Версия " + versionText); if !notes.isEmpty { Text(notes) } }
                    if let file { Label(file.lastPathComponent, systemImage: "doc.zipper") }
                }
                Button("Вернуться к редактированию") { preview = false }
                Button(busy ? "Публикация…" : "Подтвердить публикацию") { publish() }
            } else {
                Section("Карточка приложения") {
                    TextField("Название", text: $title)
                    TextField("Категория", text: $category)
                    TextField("Описание", text: $about, axis: .vertical).lineLimit(3...8)
                }
                if update {
                    Section("Сборка IPA") {
                        if let current = original?.current { Text("В каталоге: " + current.version).foregroundStyle(.secondary) }
                        Button { importing = true } label: { Label(file?.lastPathComponent ?? "Выбрать IPA", systemImage: "doc.badge.plus") }
                        TextField("Номер новой версии", text: $version).textInputAutocapitalization(.never)
                        TextField("Что нового", text: $notes, axis: .vertical)
                    }
                    Section {
                        TextField("https://…/manifest.plist", text: $manifest).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } header: { Text("Установка по сертификату") } footer: {
                        Text("Необязательно. Укажите HTTPS-манифест для уже подписанной и размещённой сборки.")
                    }
                }
                Button("Проверить публикацию") {
                    if update && original?.releases.contains(where: { $0.version == versionText }) == true {
                        message = "Такая версия уже опубликована."
                    } else if update && !manifest.isEmpty && (URL(string: manifest)?.scheme != "https" || URL(string: manifest)?.host == nil) {
                        message = "Укажите полный HTTPS-адрес манифеста."
                    } else { preview = true; message = "" }
                }.disabled(!valid)
                Button("Сохранить текст черновика") {
                    UserDefaults.standard.set([title, category, about, version, notes, manifest], forKey: draftKey)
                    message = "Текст сохранён на устройстве. После возвращения выберите IPA повторно."
                }
            }
            if busy { ProgressView("Отправка данных в GitHub") }
            if !message.isEmpty { Text(message).font(.callout) }
        }.disabled(busy).navigationBarBackButtonHidden(busy)
            .navigationTitle(preview ? "Предпросмотр" : original == nil ? "Публикация" : update ? "Новая версия" : "Редактор")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                guard !started else { return }; started = true
                title = original?.title ?? ""; category = original?.category ?? ""; about = original?.about ?? ""
                if let d = UserDefaults.standard.stringArray(forKey: draftKey), d.count == 6 {
                    title = d[0]; category = d[1]; about = d[2]; version = d[3]; notes = d[4]; manifest = d[5]
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [ipaType, .archive, .data]) { result in
                do {
                    let url = try result.get()
                    guard url.pathExtension.lowercased() == "ipa" else { throw CatalogError("Выберите файл .ipa.") }
                    file = url; message = ""
                } catch { message = error.localizedDescription }
            }
    }
    func publish() {
        busy = true
        Task {
            defer { busy = false }
            do {
                var entry = original ?? Listing(id: UUID(), title: title, category: category, about: about, releases: [])
                if let original {
                    guard let latest = db.apps.first(where: { $0.id == original.id }),
                          latest.current?.asset == original.current?.asset,
                          latest.title == original.title, latest.about == original.about, latest.category == original.category else {
                        throw CatalogError("Карточка изменилась. Откройте её заново.")
                    }
                }
                entry.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                entry.category = category; entry.about = about
                let access = file?.startAccessingSecurityScopedResource() ?? false
                defer { if access { file?.stopAccessingSecurityScopedResource() } }
                try await db.publish(entry, file: update ? file : nil, version: versionText, notes: notes, manifest: manifest.isEmpty ? nil : URL(string: manifest))
                UserDefaults.standard.removeObject(forKey: draftKey)
                dismiss()
            } catch { message = error.localizedDescription }
        }
    }
}
