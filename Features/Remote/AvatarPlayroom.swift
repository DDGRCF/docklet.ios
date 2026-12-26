import SwiftUI
import BotMotion

struct AvatarPlayroom: View {
    @Binding var person: AgentIdentity
    let neighbors: [(String, AgentIdentity)]
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [String] = []
    @State private var mode: CabinMode = .auto
    @State private var game = CabinPlay(count: 1)
    private var players: [AgentIdentity] {
        [person] + selected.compactMap { key in neighbors.first(where: { $0.0 == key })?.1 }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    platform
                    Text("avatar.play_hint").font(.footnote).foregroundStyle(.secondary)
                    Picker("avatar.room", selection: $mode) {
                        Text("avatar.auto").tag(CabinMode.auto)
                        Text("avatar.chat").tag(CabinMode.chat)
                        Text("avatar.play").tag(CabinMode.play)
                        Text("avatar.solo").tag(CabinMode.solo)
                    }.pickerStyle(.segmented)
                    Text(neighbors.isEmpty ? LocalizedStringKey("avatar.room_empty") : LocalizedStringKey("avatar.room_invite"))
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(neighbors, id: \.0) { key, item in
                        Button {
                            if let index = selected.firstIndex(of: key) { selected.remove(at: index) }
                            else if selected.count < 2 { selected.append(key) }
                            game = CabinPlay(count: selected.count + 1)
                        } label: {
                            HStack {
                                AgentAvatar(identity: item, size: 46)
                                Text(verbatim: item.name).foregroundStyle(.primary)
                                Spacer()
                                let visits = person.friends[key] ?? 0
                                Text(LocalizedStringKey(visits >= 15 ? "avatar.close" : visits >= 3 ? "avatar.familiar" : "avatar.new"))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Image(systemName: selected.contains(key) ? "checkmark.circle.fill" : "circle")
                            }
                        }
                        .disabled(!selected.contains(key) && selected.count >= 2)
                    }
                }.padding(18)
            }
            .navigationTitle("avatar.room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("avatar.room_back") { dismiss() } }
        }
    }

    private var platform: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / 384
            let people = players
            ZStack(alignment: .topLeading) {
                Ellipse().fill(SidekickStyle.accent.opacity(0.18)).frame(width: 364, height: 122).position(x: 192, y: 159)
                ForEach(game.players.indices.sorted { game.players[$0].y < game.players[$1].y }, id: \.self) { index in
                    let actor = game.players[index]
                    if people.indices.contains(index),
                       let image = CabinSprites.frame(people[index].portrait, actor.clip, actor.frame) {
                        let lift = CabinCatalog.grounded(people[index].portrait) ? actor.lift : 0
                        Ellipse().fill(.black.opacity(0.12)).frame(width: 42, height: 9).position(x: CGFloat(actor.x), y: CGFloat(actor.y))
                        Image(uiImage: UIImage(cgImage: image)).resizable()
                            .frame(width: CGFloat(actor.size), height: CGFloat(actor.size))
                            .position(x: CGFloat(actor.x), y: CGFloat(actor.y - lift - actor.size * 0.45))
                            .accessibilityLabel(Text(verbatim: people[index].name))
                    }
                }
                Ellipse().fill(.black.opacity(0.18)).frame(width: 18, height: 6).position(x: CGFloat(game.ballX), y: CGFloat(game.ballY))
                Circle().fill(.orange.gradient).frame(width: 16, height: 16)
                    .position(x: CGFloat(game.ballX), y: CGFloat(game.ballY - game.height - 8))
            }
            .frame(width: 384, height: 228, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { point in
                game.touch(x: Double(point.x), y: Double(point.y))
                if reduced {
                    for _ in 0..<14 { game.advance(seconds: 0.1, mode: mode) }
                }
            }
            .scaleEffect(scale, anchor: .topLeading)
        }
        .aspectRatio(384.0 / 228.0, contentMode: .fit)
        .task(id: scene == .active && !reduced) {
            guard scene == .active, !reduced else { return }
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                let passes = game.passes
                game.advance(seconds: now - last, mode: mode)
                if game.passes > passes {
                    for key in selected { person.friends[key] = min(999_999, (person.friends[key] ?? 0) + 1) }
                }
                last = now
                do { try await Task.sleep(for: .milliseconds(48)) } catch { break }
            }
        }
    }
}
