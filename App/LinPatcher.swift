import SwiftUI
import UniformTypeIdentifiers

let moss = Color(red: 0.71, green: 0.85, blue: 0.59)
let base = Color(red: 0.07, green: 0.085, blue: 0.065)
let surface = Color(red: 0.14, green: 0.17, blue: 0.135)
let ipaType = UTType(filenameExtension: "ipa") ?? .archive

struct Seal: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 0...180 {
            let a = Double(i) * .pi / 90
            let r = min(rect.width, rect.height) * (0.46 + 0.035 * cos(8 * a))
            let p = CGPoint(x: rect.midX + cos(a)*r, y: rect.midY + sin(a)*r)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
}

struct Mark: View {
    let name: String
    var body: some View {
        ZStack {
            Seal().fill(moss)
            Text(String(name.prefix(1))).font(.title2.bold()).foregroundStyle(base)
        }.frame(width: 50, height: 50)
    }
}

struct Primary: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(moss, in: Capsule()).foregroundStyle(base).opacity(configuration.isPressed ? 0.72 : 1)
    }
}

@main struct LinPatcherApp: App {
    @StateObject private var catalog = Catalog()
    var body: some Scene {
        WindowGroup {
            Library().environmentObject(catalog).preferredColorScheme(.dark).tint(moss)
        }
    }
}

struct Library: View {
    @EnvironmentObject var db: Catalog
    @State private var settings = false
    @State private var admin = false
    @State private var search = ""
    @State private var error: String?
    private var filtered: [Listing] {
        db.apps.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
    }
    func reload() async {
        do { try await db.refresh(); error = nil } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if db.writable {
                        Picker("Раздел", selection: $admin) {
                            Text("Каталог").tag(false); Text("Кабинет").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    if db.loading { ProgressView("Загрузка каталога") }
                    if let error {
                        Text(error).font(.callout)
                        Button("Настроить подключение") { settings = true }
                        Button("Повторить") { Task { await reload() } }
                    }
                    if admin && db.writable {
                        NavigationLink { Editor(original: nil, update: true) } label: {
                            Label("Добавить приложение", systemImage: "plus")
                        }.buttonStyle(Primary())
                    }
                    if !admin, search.isEmpty, let first = db.apps.first {
                        NavigationLink { Details(id: first.id) } label: {
                            VStack(alignment: .leading, spacing: 18) {
                                HStack { Text("Последнее обновление"); Spacer(); Mark(name: first.title) }
                                Text(first.title).font(.largeTitle.bold())
                                Text(first.category + "   ·   " + (first.current?.version ?? ""))
                            }.padding(20).background(surface, in: RoundedRectangle(cornerRadius: 28))
                        }.buttonStyle(.plain)
                    }
                    if !filtered.isEmpty { Text("Приложения").font(.title2.bold()) }
                    ForEach(filtered) { item in
                        NavigationLink { Details(id: item.id, admin: admin && db.writable) } label: {
                            HStack {
                                Mark(name: item.title)
                                VStack(alignment: .leading) {
                                    Text(item.title).font(.headline)
                                    Text(item.category + "  ·  " + (item.current?.version ?? "")).foregroundStyle(.secondary)
                                }
                                Spacer(); Image(systemName: "chevron.right")
                            }.padding(12).background(surface, in: RoundedRectangle(cornerRadius: 19))
                        }.buttonStyle(.plain)
                    }
                    if filtered.isEmpty && !db.loading && error == nil {
                        Text(search.isEmpty ? "В каталоге пока нет приложений." : "Ничего не найдено.").foregroundStyle(.secondary)
                    }
                }.padding(20)
            }.background(base).navigationTitle(admin && db.writable ? "Мои приложения" : "Библиотека IPA")
                .toolbar { Button { settings = true } label: { Image(systemName: "gearshape").accessibilityLabel("Подключение") } }
                .searchable(text: $search, prompt: "Поиск приложений")
                .refreshable { await reload() }.task { await reload() }
                .sheet(isPresented: $settings, onDismiss: { Task { await reload() } }) { Connection() }
        }
    }
}

struct Connection: View {
    @EnvironmentObject var db: Catalog
    @Environment(\.dismiss) var dismiss
    @State private var repo = ""
    @State private var token = ""
    @State private var error = ""
    @State private var busy = false
    var body: some View {
        NavigationStack {
            Form {
                Section("Источник каталога") {
                    TextField("Владелец/репозиторий", text: $repo)
                    SecureField("Токен GitHub", text: $token)
                }.textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("Для приватного каталога нужен токен с доступом Contents: Read. Для публикации нужен Contents: Read and write. Токен хранится в Связке ключей.")
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                Button(busy ? "Подключение…" : "Подключиться") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await db.configure(repo.trimmingCharacters(in: .whitespacesAndNewlines), token.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(busy)
            }.navigationTitle("Подключение").onAppear { repo = db.repository; token = Credentials.read() }
                .toolbar { Button("Закрыть") { dismiss() } }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct Details: View {
    @EnvironmentObject var db: Catalog
    @Environment(\.openURL) var openURL
    let id: UUID
    var admin = false
    @State private var busy = false
    @State private var error = ""
    @State private var file: URL?
    @State private var share = false
    var body: some View {
        ScrollView {
            if let app = db.apps.first(where: { $0.id == id }), let release = app.current {
                VStack(alignment: .leading, spacing: 18) {
                    HStack { Mark(name: app.title); Text(app.category).font(.headline); Spacer() }
                    Text(app.title).font(.largeTitle.bold())
                    Text("Версия " + release.version + "   ·   " + ByteCountFormatter.string(fromByteCount: release.bytes, countStyle: .file)).foregroundStyle(moss)
                    Text("О приложении").font(.title2.bold()); Text(app.about)
                    if !release.notes.isEmpty { Text("Что нового").font(.title2.bold()); Text(release.notes) }
                    if admin {
                        NavigationLink("Редактировать карточку") { Editor(original: app, update: false) }.buttonStyle(Primary())
                        NavigationLink("Загрузить новую версию IPA") { Editor(original: app, update: true) }.buttonStyle(Primary())
                    } else {
                        Text("Способ установки").font(.title2.bold())
                        if let manifest = release.manifest {
                            Button("Установить подписанную сборку") {
                                var url = URLComponents()
                                url.scheme = "itms-services"; url.host = ""
                                url.queryItems = [.init(name: "action", value: "download-manifest"), .init(name: "url", value: manifest.absoluteString)]
                                if let target = url.url { openURL(target) { ok in if !ok { error = "Не удалось открыть установщик iOS." } } }
                            }.buttonStyle(Primary())
                        }
                        Button("Скачать IPA в «Файлы»") { fetch(release, app.title) }.buttonStyle(Primary())
                        Button("Передать в менеджер IPA") { fetch(release, app.title) }
                        Text("Выберите «Сохранить в Файлы» или совместимый менеджер в меню iOS.").font(.footnote).foregroundStyle(.secondary)
                    }
                    if busy { ProgressView("Загрузка IPA") }
                    if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                }.disabled(busy).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.background(base).navigationTitle(admin ? "Управление" : "Карточка").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $share, onDismiss: { if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }; file = nil }) {
                if let file { ShareSheet(file: file) }
            }
    }
    func fetch(_ r: Release, _ name: String) {
        busy = true; error = ""
        Task {
            defer { busy = false }
            do { file = try await db.download(r, title: name); share = true }
            catch { self.error = error.localizedDescription }
        }
    }
}
