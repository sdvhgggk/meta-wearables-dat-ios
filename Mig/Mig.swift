import SwiftUI
import Combine
import UIKit
import AVFoundation
import PhotosUI
import CoreImage
import MultipeerConnectivity
import ImageIO

let lime = Color(red: 0.79, green: 1, blue: 0.29)
let ink = Color(red: 0.052, green: 0.057, blue: 0.069)
let service = "mig-pics"
let ttl: TimeInterval = 86400

struct Note: Codable, Identifiable {
    let id: UUID
    let body: String
    let photo: Data?
    let seconds: Int
    let story: Bool
    let created: Date
    init(_ body: String, photo: Data? = nil, seconds: Int = 5, story: Bool = false) {
        id = UUID(); self.body = String(body.prefix(400)); self.photo = photo
        self.seconds = seconds; self.story = story; created = Date()
    }
    var valid: Bool {
        guard [3,5,10].contains(seconds), body.count <= 400,
              created.timeIntervalSinceNow > -ttl, created.timeIntervalSinceNow < 120 else { return false }
        guard let photo else { return !story && !body.isEmpty }
        guard photo.count < 1900000,
              let src = CGImageSourceCreateWithData(photo as CFData, nil),
              CGImageSourceGetCount(src) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString:Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...1800).contains(w), (1...1800).contains(h) else { return false }
        return UIImage(data: photo) != nil
    }
}
struct Line: Identifiable {
    let id: UUID
    let mine: Bool
    let label: String
    var snap: Note?
}
final class Circle: NSObject, ObservableObject, MCSessionDelegate {
    let me = MCPeerID(displayName: "Миг " + String(Int.random(in: 1000...9999)))
    lazy var session = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
    private var advertiser: MCAdvertiserAssistant?
    @Published var open = false
    @Published var partner: MCPeerID?
    @Published var lines = [Line]()
    @Published var stories = [Note]()
    @Published var problem = ""
    @Published var unread = 0
    private var seen = Set<UUID>()
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MigStories", isDirectory: true)
    private func path(_ n: Note) -> URL { folder.appendingPathComponent(n.id.uuidString + ".json") }
    override init() {
        super.init()
        session.delegate = self
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var directory = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
                if let data = try? Data(contentsOf: url), let n = try? JSONDecoder().decode(Note.self, from: data), n.story && n.valid {
                    stories.append(n)
                } else { try? FileManager.default.removeItem(at: url) }
            }
            stories.sort { $0.created > $1.created }
        } catch { problem = "Не удалось открыть хранилище историй." }
    }
    func expire() {
        for n in stories where n.created.timeIntervalSinceNow <= -ttl { try? FileManager.default.removeItem(at: path(n)) }
        stories.removeAll { $0.created.timeIntervalSinceNow <= -ttl }
        lines.removeAll { ($0.snap?.created.timeIntervalSinceNow ?? 0) <= -ttl }
    }
    func erase(_ n: Note) {
        do { try FileManager.default.removeItem(at: path(n)); stories.removeAll { $0.id == n.id } }
        catch { problem = "Не удалось удалить историю." }
    }
    func save(_ n: Note) -> Bool {
        do {
            try JSONEncoder().encode(n).write(to: path(n), options: [.atomic, .completeFileProtection])
            stories.insert(n, at: 0)
            while stories.count > 16 {
                let old = stories.removeLast()
                try? FileManager.default.removeItem(at: path(old))
            }
            return true
        } catch { problem = "Не удалось сохранить историю."; return false }
    }
    func discover(_ active: Bool) {
        advertiser?.stop(); advertiser = nil
        open = active
        if active {
            let a = MCAdvertiserAssistant(serviceType: service, discoveryInfo: nil, session: session)
            advertiser = a; a.start()
        }
    }
    func leave() {
        discover(false); session.disconnect()
        partner = nil; clearChat()
    }
    func clearChat() { lines.removeAll(); unread = 0 }
    func append(_ line: Line) {
        lines.append(line)
        if lines.count > 36 { lines.removeFirst() }
    }
    @discardableResult func send(_ n: Note, to recipient: MCPeerID?) -> Bool {
        guard let peer = recipient, peer == partner, session.connectedPeers == [peer] else {
            problem = "Подключи друга во вкладке «Чат»."; return false
        }
        guard n.valid else { problem = "Не удалось подготовить сообщение."; return false }
        do {
            try session.send(JSONEncoder().encode(n), toPeers: [peer], with: .reliable)
            append(Line(id: n.id, mine: true, label: n.photo == nil ? n.body : "Отправлено фото · \(n.seconds) с"))
            return true
        } catch { problem = "Нет связи. Пожалуйста, повтори отправку."; return false }
    }
    func session(_ s: MCSession, peer p: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            guard s === self.session else { return }
            if s.connectedPeers.count > 1 { self.leave(); self.problem = "Допускается только один собеседник."; return }
            let next = s.connectedPeers.first
            if self.partner != next { self.clearChat(); self.partner = next }
            if next != nil { self.discover(false) }
        }
    }
    func session(_ s: MCSession, didReceive data: Data, fromPeer p: MCPeerID) {
        guard data.count < 2700000, let n = try? JSONDecoder().decode(Note.self, from: data), !n.story, n.valid else { return }
        DispatchQueue.main.async {
            guard s === self.session, p == self.partner, !self.seen.contains(n.id) else { return }
            self.seen.insert(n.id)
            self.append(Line(id: n.id, mine: false, label: n.photo == nil ? n.body : "Открыть фото · \(n.seconds) с", snap: n.photo == nil ? nil : n))
            self.unread += 1
        }
    }
    func session(_ session: MCSession, didReceive stream: InputStream, withName name: String, fromPeer peerID: MCPeerID) { stream.close() }
    func session(_ session: MCSession, didStartReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, with progress: Progress) { progress.cancel() }
    func session(_ session: MCSession, didFinishReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
struct Nearby: UIViewControllerRepresentable {
    let session: MCSession
    @Environment(\.dismiss) var dismiss
    func makeCoordinator() -> Agent { Agent { dismiss() } }
    final class Agent: NSObject, MCBrowserViewControllerDelegate {
        let close: () -> Void
        init(_ close: @escaping () -> Void) { self.close = close }
        func browserViewControllerDidFinish(_ controller: MCBrowserViewController) { close() }
        func browserViewControllerWasCancelled(_ controller: MCBrowserViewController) { close() }
    }
    func makeUIViewController(context: Context) -> MCBrowserViewController {
        let vc = MCBrowserViewController(serviceType: service, session: session)
        vc.minimumNumberOfPeers = 2; vc.maximumNumberOfPeers = 2
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: MCBrowserViewController, context: Context) {}
}

final class Camera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let capture = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.mig.capture")
    private let output = AVCapturePhotoOutput()
    @Published var issue = ""
    @Published var result: UIImage?
    @Published var busy = false
    @Published var ready = false
    private var requested = false
    func active(_ on: Bool) {
        requested = on
        if !on {
            ready = false
            queue.async { if self.capture.isRunning { self.capture.stopRunning() } }
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            issue = ""
            queue.async {
                if self.capture.inputs.isEmpty { self.configure(.back) }
                if !self.capture.inputs.isEmpty && !self.capture.isRunning { self.capture.startRunning() }
                let ok = self.capture.isRunning
                DispatchQueue.main.async {
                    self.ready = self.requested && ok
                    if !ok { self.issue = "Камера недоступна" }
                }
            }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async { if self.requested { self.active(true) } }
            }
        default: issue = "Разреши доступ к камере в настройках iPhone"
        }
    }
    private func configure(_ position: AVCaptureDevice.Position) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        capture.beginConfiguration()
        defer { capture.commitConfiguration() }
        capture.sessionPreset = .photo
        let old = capture.inputs.first
        if let old { capture.removeInput(old) }
        if capture.canAddInput(input) { capture.addInput(input) }
        else if let old, capture.canAddInput(old) { capture.addInput(old) }
        if capture.outputs.isEmpty && capture.canAddOutput(output) { capture.addOutput(output) }
    }
    func flip() {
        queue.async {
            let current = (self.capture.inputs.first as? AVCaptureDeviceInput)?.device.position
            self.configure(current == .back ? .front : .back)
        }
    }
    func shoot() {
        guard ready, !busy else { return }
        busy = true
        queue.async {
            guard self.capture.isRunning, let c = self.output.connection(with: .video), c.isActive else {
                DispatchQueue.main.async { self.busy = false; self.issue = "Камера не готова" }
                return
            }
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = (self.capture.inputs.first as? AVCaptureDeviceInput)?.device.position == .front
            }
            self.output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photo.fileDataRepresentation().flatMap { small($0) }
        DispatchQueue.main.async {
            self.busy = false
            if let image { self.result = image } else { self.issue = "Не получилось снять фото" }
        }
    }
}
func small(_ data: Data) -> UIImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let opts: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
        kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:1500]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    return UIImage(cgImage: cg)
}
let ci = CIContext()
func toned(_ image: UIImage, _ index: Int) -> UIImage {
    let filters = ["", "CIPhotoEffectChrome", "CIPhotoEffectNoir", "CIPhotoEffectFade", "CIPhotoEffectInstant"]
    guard index > 0, let input = CIImage(image: image) else { return image }
    let output = input.applyingFilter(filters[index])
    guard let cg = ci.createCGImage(output, from: input.extent) else { return image }
    return UIImage(cgImage: cg)
}
final class Lens: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
struct Live: UIViewRepresentable {
    let capture: AVCaptureSession
    func makeUIView(context: Context) -> Lens {
        let v = Lens()
        v.preview.session = capture
        v.preview.videoGravity = .resizeAspectFill
        return v
    }
    func updateUIView(_ uiView: Lens, context: Context) {}
}
struct ShareSheet: UIViewControllerRepresentable {
    let photo: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [photo], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
struct Draft: Identifiable {
    let id = UUID()
    let image: UIImage
}
struct Round: View {
    let symbol: String
    init(_ symbol: String) { self.symbol = symbol }
    var body: some View {
        Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
            .foregroundStyle(.white).frame(width: 48, height: 48)
            .background(.black.opacity(0.52), in: CircleShape())
    }
}
typealias CircleShape = SwiftUI.Circle

struct Editor: View {
    @ObservedObject var circle: Circle
    let original: UIImage
    let complete: (Int) -> Void
    @State private var filtered: UIImage?
    @State private var caption = ""
    @State private var tone = 0
    @State private var seconds = 5
    @State private var export: Draft?
    @State private var findFriend = false
    @FocusState private var typing: Bool
    var image: UIImage { filtered ?? original }
    let names = ["Чисто","Хром","Нуар","Дымка","Ретро"]
    func render() -> UIImage {
        guard !caption.isEmpty else { return image }
        let size = image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(at: .zero)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let font = UIFont.systemFont(ofSize: min(size.width * 0.051,size.height * 0.1), weight: .bold)
            let rect = CGRect(x: 0, y: size.height * 0.67, width: size.width, height: font.lineHeight * 1.65)
            UIColor.black.withAlphaComponent(0.58).setFill(); UIRectFill(rect)
            (caption as NSString).draw(in: rect.insetBy(dx: 10, dy: font.lineHeight * 0.30),
                withAttributes: [.font: font, .paragraphStyle: style, .foregroundColor: UIColor.white])
        }
    }
    func submit(_ story: Bool, to peer: MCPeerID? = nil) {
        let pic = render()
        guard var data = pic.jpegData(compressionQuality: 0.8) else { circle.problem = "Не удалось создать JPEG."; return }
        if data.count >= 1900000 { data = pic.jpegData(compressionQuality: 0.5) ?? data }
        let n = Note("", photo: data, seconds: seconds, story: story)
        guard n.valid else { circle.problem = "Слишком большой файл."; return }
        if story ? circle.save(n) : circle.send(n, to: peer) { complete(story ? 2 : 0) }
    }
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button { complete(1) } label: { Round("xmark") }
                Spacer()
                Menu {
                    ForEach([3,5,10], id: \.self) { s in Button("\(s) с") { seconds = s } }
                } label: { Label("\(seconds) с", systemImage: "timer").padding(12).background(.white.opacity(0.1), in: Capsule()) }
                Button { export = Draft(image: render()) } label: { Round("square.and.arrow.up") }
            }
            Color.black.overlay {
                Image(uiImage: render()).resizable().scaledToFit()
            }.clipShape(RoundedRectangle(cornerRadius: 28)).onTapGesture { typing = false }
            TextField("Подпись на фото", text: $caption).focused($typing).multilineTextAlignment(.center)
                .padding(12).background(.white.opacity(0.09), in: Capsule())
                .onChange(of: caption) { _, value in caption = String(value.prefix(28)) }
                .onSubmit { typing = false }
            if !typing {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(names.indices, id: \.self) { i in
                            Button(names[i]) { tone = i; filtered = toned(original, i) }
                                .font(.subheadline.bold()).padding(10)
                                .foregroundStyle(tone == i ? ink : Color.white)
                                .background(tone == i ? lime : Color.white.opacity(0.1), in: Capsule())
                        }
                    }
                }
                HStack {
                    Button { submit(true) } label: { Label("Себе", systemImage: "clock").padding(15).background(.white.opacity(0.12), in: Capsule()) }
                    if let p = circle.partner {
                        Button { submit(false, to: p) } label: {
                            Label(p.displayName, systemImage: "paperplane.fill").lineLimit(1).frame(maxWidth: .infinity).padding(15).background(lime, in: Capsule()).foregroundStyle(ink)
                        }
                    } else {
                        Button { circle.discover(false); findFriend = true } label: {
                            Label("Найти друга", systemImage: "person.badge.plus").frame(maxWidth: .infinity).padding(15).background(lime, in: Capsule()).foregroundStyle(ink)
                        }
                    }
                }.font(.headline)
                Text("Себе на 24 ч · Только в чате фото исчезнет после просмотра").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).background(ink).sheet(isPresented: $findFriend) { Nearby(session: circle.session) }.sheet(item: $export) { draft in ShareSheet(photo: draft.image) }
    }
}

struct Chat: View {
    @ObservedObject var circle: Circle
    @Binding var viewer: Note?
    let shoot: () -> Void
    @State private var browse = false
    @State private var message = ""
    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(circle.partner?.displayName ?? "Чат").font(.largeTitle.bold())
                Spacer()
                if circle.partner != nil {
                    Menu {
                        Button("Очистить у меня") { circle.clearChat() }
                        Button("Отключиться", role: .destructive) { circle.leave() }
                    } label: { Round("ellipsis") }
                }
            }
            if let peer = circle.partner {
                HStack { SwiftUI.Circle().fill(lime).frame(width: 8, height: 8); Text("На связи · история до отключения").font(.caption); Spacer() }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(circle.lines) { line in
                                HStack {
                                    if line.mine { Spacer(minLength: 40) }
                                    Button {
                                        guard let i = circle.lines.firstIndex(where: { $0.id == line.id }),
                                              let n = circle.lines[i].snap else { return }
                                        circle.lines[i] = Line(id: line.id, mine: false, label: "Просмотрено")
                                        if n.valid { viewer = n }
                                    } label: {
                                        HStack {
                                            if line.snap != nil { Image(systemName: "viewfinder") }
                                            Text(line.label).multilineTextAlignment(.leading)
                                        }.padding(14).foregroundStyle(line.mine ? ink : Color.white)
                                            .background(line.mine ? lime : Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 18))
                                    }.disabled(line.snap == nil)
                                    if !line.mine { Spacer(minLength: 40) }
                                }.id(line.id)
                            }
                        }
                    }.onChange(of: circle.lines.last?.id, initial: true) { _, last in
                        circle.unread = 0
                        if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                    }
                }
                HStack {
                    Button(action: shoot) { Round("camera.fill") }
                    TextField("Сообщение", text: $message, axis: .vertical)
                        .lineLimit(1...4).padding(12).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 20))
                        .onChange(of: message) { _, value in message = String(value.prefix(400)) }
                    Button {
                        let body = message.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !body.isEmpty && circle.send(Note(body), to: peer) { message = "" }
                    } label: { Image(systemName:"arrow.up.circle.fill").font(.largeTitle).foregroundStyle(lime) }
                }
            } else {
                Spacer()
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 62)).foregroundStyle(lime)
                Text(circle.me.displayName).font(.title.bold())
                Text("На одном iPhone включи видимость. На другом нажми «Найти друга» и выбери имя выше. Сверьте имена перед подключением.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
                Spacer()
                Toggle("Видимость рядом", isOn: Binding(get: { circle.open }, set: { circle.discover($0) }))
                    .tint(.green).padding().background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
                Button { circle.discover(false); browse = true } label: {
                    Label("Найти друга", systemImage: "magnifyingglass").font(.headline)
                        .frame(maxWidth: .infinity).padding().background(lime, in: Capsule()).foregroundStyle(ink)
                }
                Text("Оба iPhone должны быть рядом с открытым приложением. Собеседник может сделать скриншот.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }.padding(18)
            .sheet(isPresented: $browse) { Nearby(session: circle.session) }
            .onChange(of: circle.partner) { _, _ in message = "" }
    }
}

struct Stories: View {
    @ObservedObject var circle: Circle
    @Binding var viewer: Note?
    let camera: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Мои истории").font(.largeTitle.bold())
            Text("Только на этом iPhone · до 16 кадров на 24 часа").font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    Button(action: camera) {
                        VStack(spacing: 12) {
                            Image(systemName:"plus.circle.fill").font(.largeTitle)
                            Text("Новый кадр").bold()
                        }.frame(maxWidth: .infinity).frame(height: 216)
                            .foregroundStyle(ink).background(lime, in: RoundedRectangle(cornerRadius: 25))
                    }
                    ForEach(circle.stories) { n in
                        if let data = n.photo, let img = UIImage(data: data) {
                            Button { if n.valid { viewer = n } } label: {
                                Color.black.frame(height: 216).overlay { Image(uiImage: img).resizable().scaledToFill() }
                                    .overlay(alignment: .bottomLeading) {
                                        Text(n.created, style: .time).font(.caption.bold()).padding(8).background(.black.opacity(0.5), in: Capsule()).padding(10)
                                    }.clipShape(RoundedRectangle(cornerRadius: 25))
                            }.contextMenu { Button("Удалить", role: .destructive) { circle.erase(n) } }
                        }
                    }
                }
            }
        }.padding(18)
    }
}
struct Replay: View {
    let n: Note
    let close: () -> Void
    @State private var start = Date()
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let data = n.photo, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
            }
            VStack {
                TimelineView(.periodic(from: start, by: 0.05)) { ctx in
                    ProgressView(value: max(0, min(1, 1 - ctx.date.timeIntervalSince(start) / Double(n.seconds))))
                        .tint(lime)
                }
                HStack {
                    Text(n.story ? "Моя история" : "Один просмотр").bold()
                    Spacer()
                    Button(action: close) { Round("xmark") }
                }
                Spacer()
            }.padding()
        }.task {
            do {
                try await Task.sleep(nanoseconds: UInt64(n.seconds) * 1_000_000_000)
                close()
            } catch {}
        }
    }
}

struct Home: View {
    @StateObject private var circle = Circle()
    @StateObject private var camera = Camera()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var tab = 1
    @State private var draft: Draft?
    @State private var viewer: Note?
    @State private var selection: PhotosPickerItem?
    @State private var picker = false
    @State private var importing = false
    private var running: Bool { phase == .active && tab == 1 && viewer == nil && draft == nil && !picker }
    private let tick = Timer.publish(every: 15, on: .main, in: .common).autoconnect()
    var body: some View {
        ZStack {
            ink.ignoresSafeArea()
            if let n = viewer {
                Replay(n: n) { viewer = nil }.id(n.id)
            } else if let d = draft {
                Editor(circle: circle, original: d.image) { index in draft = nil; tab = index }
            } else {
                VStack(spacing: 0) {
                    Group {
                        if tab == 0 { Chat(circle: circle, viewer: $viewer) { tab = 1 } }
                        else if tab == 1 { finder }
                        else { Stories(circle: circle, viewer: $viewer) { tab = 1 } }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack {
                        nav(0,"bubble.left.and.bubble.right.fill","Чат")
                        nav(1,"camera.fill","Камера")
                        nav(2,"rectangle.stack.fill","Истории")
                    }.padding(.top, 8)
                }
            }
            if phase != .active { ink.ignoresSafeArea().overlay { Image(systemName:"bolt.fill").font(.largeTitle).foregroundStyle(lime) } }
        }.foregroundStyle(.white).preferredColorScheme(.dark).tint(.white)
            .onChange(of: running, initial: true) { _, next in camera.active(next) }
            .onChange(of: phase) { _, p in
                if p != .active { viewer = nil }
                if p == .active { circle.expire() }
                if p == .background { circle.leave() }
            }
            .onChange(of: camera.result) { _, result in
                if let result { draft = Draft(image: result); camera.result = nil }
            }
            .onReceive(tick) { _ in circle.expire() }
            .photosPicker(isPresented: $picker, selection: $selection, matching: .images)
            .onChange(of: selection) { _, item in
                guard let item else { return }
                importing = true
                Task {
                    defer { importing = false; selection = nil }
                    if let data = try? await item.loadTransferable(type: Data.self), let image = small(data) {
                        draft = Draft(image: image)
                    } else { circle.problem = "Не удалось загрузить фото." }
                }
            }
            .alert("Миг", isPresented: Binding(get: { !circle.problem.isEmpty }, set: { if !$0 { circle.problem = "" } })) {
                Button("Понятно") { circle.problem = "" }
            } message: { Text(circle.problem) }
    }
    func nav(_ i: Int, _ icon: String, _ label: String) -> some View {
        Button { tab = i } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.title3)
                    .overlay(alignment: .topTrailing) {
                        if i == 0 && circle.unread > 0 { SwiftUI.Circle().fill(lime).frame(width: 9, height: 9).offset(x: 6, y: -3) }
                    }
                Text(label).font(.caption.bold())
            }.frame(maxWidth: .infinity).padding(.vertical, 6)
                .foregroundStyle(tab == i ? lime : Color.white.opacity(0.65))
        }
    }
    var finder: some View {
        ZStack {
            Live(capture: camera.capture)
            LinearGradient(colors: [.black.opacity(0.5), .clear, .clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
            if !camera.issue.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "camera.fill").font(.largeTitle)
                    Text(camera.issue).multilineTextAlignment(.center)
                    Button("Настройки") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }.font(.headline).foregroundStyle(lime)
                }.padding(28)
            } else if importing || !camera.ready { ProgressView() }
            VStack {
                HStack {
                    Image(systemName: "bolt.fill").foregroundStyle(lime)
                    Text("МИГ").font(.system(size: 25, weight: .black, design: .rounded)).italic()
                    Spacer()
                    Button { tab = 0 } label: {
                        Label(circle.partner?.displayName ?? "Рядом", systemImage: "dot.radiowaves.left.and.right")
                            .font(.subheadline.bold()).padding(12).background(.black.opacity(0.42), in: Capsule())
                    }
                }
                Spacer()
                HStack {
                    Button { picker = true } label: { Round("photo.on.rectangle") }.accessibilityLabel("Выбрать фото")
                    Spacer()
                    Button { camera.shoot() } label: {
                        SwiftUI.Circle().fill(.white).frame(width: 70, height: 70)
                            .overlay { SwiftUI.Circle().stroke(lime, lineWidth: 4).padding(-7) }
                    }.disabled(!camera.ready || camera.busy || importing).accessibilityLabel("Снять фото")
                    Spacer()
                    Button { camera.flip() } label: { Round("arrow.triangle.2.circlepath.camera.fill") }
                        .disabled(!camera.ready || camera.busy).accessibilityLabel("Сменить камеру")
                }.padding(.horizontal, 12).padding(.bottom, 22)
            }.padding(18)
        }.clipShape(RoundedRectangle(cornerRadius: 34)).padding(.horizontal, 5)
    }
}
@main
struct MigApp: App {
    var body: some Scene { WindowGroup { Home() } }
}
