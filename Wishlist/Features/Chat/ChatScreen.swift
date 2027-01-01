import SwiftUI

/// Чат двоих.
struct ChatScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(WishlistStore.self) private var store
    @Environment(ChatStore.self) private var chat
    @Environment(\.scenePhase) private var scenePhase

    /// Недописанное сообщение переживает перезапуск.
    @AppStorage("chat.draft") private var draft = ""
    @State private var isPickingPhoto = false
    @State private var replyingTo: ChatMessage?
    @State private var editing: ChatMessage?
    /// Текст, который был в поле до начала правки.
    @State private var draftBeforeEditing = ""
    @State private var isAtBottom = true
    /// Сколько сообщений пришло, пока человек читал историю выше.
    @State private var newBelow = 0
    @State private var highlighted: UUID?
    @State private var feedback = 0
    @State private var openedImage: OpenedImage?
    @FocusState private var isTyping: Bool

    private struct OpenedImage: Identifiable {
        let id: UUID
    }

    var body: some View {
        let couple = store.couple
        NavigationStack {
            Group {
                if app.link == .connected || !chat.messages.isEmpty {
                    conversation(couple)
                } else {
                    locked(couple)
                }
            }
            .background(Shared.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { title(couple) }
                ToolbarItem(placement: .topBarTrailing) { SyncBadge() }
            }
            .toolbarBackground(Shared.background, for: .navigationBar)
        }
        .fullScreenCover(item: $openedImage) { image in
            ImageViewer(id: image.id).sharedState(app)
        }
        .photoPicker(isPresented: $isPickingPhoto) { data in
            Task { await chat.send(photo: data) }
        }
        .onAppear { updateVisibility() }
        .onDisappear { chat.isVisible = false }
        .onChange(of: scenePhase) { updateVisibility() }
        .onChange(of: app.tab) { updateVisibility() }
    }

    /// Сообщения считаются прочитанными, только когда чат действительно на экране.
    private func updateVisibility() {
        chat.isVisible = scenePhase == .active && app.tab == .chat
    }

    private func title(_ couple: Couple) -> some View {
        HStack(spacing: 10) {
            PersonBadge(person: couple.partner, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(couple.partner.name)
                    .font(.display(.headline))
                if let status = statusText(couple.partner) {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(chat.isPartnerTyping || couple.partner.isOnline() ? couple.partner.role.accent : .secondary)
                        .contentTransition(.opacity)
                }
            }
        }
        .animation(.smooth(duration: 0.2), value: chat.isPartnerTyping)
        .accessibilityElement(children: .combine)
    }

    private func statusText(_ partner: Person) -> String? {
        if chat.isPartnerTyping { return "печатает…" }
        guard partner.isConnected else { return "не в паре" }
        // Время в сети видно, только если партнёр этого не скрыл.
        guard partner.sharesLastSeen, let seen = partner.lastSeenAt else { return nil }
        if partner.isOnline() { return "в сети" }
        let style = Date.RelativeFormatStyle(presentation: .named, unitsStyle: .wide, locale: Locale(identifier: "ru_RU"))
        return "в сети \(seen.formatted(style))"
    }

    // MARK: Переписка

    private func conversation(_ couple: Couple) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if chat.messages.isEmpty {
                        Text("Это ваш чат. Его видите только вы двое.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 120)
                            .padding(.horizontal, 40)
                    }
                    ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? chat.messages[index - 1] : nil
                        let next = index + 1 < chat.messages.count ? chat.messages[index + 1] : nil
                        let startsDay = previous.map { !Calendar.current.isDate($0.createdAt, inSameDayAs: message.createdAt) } ?? true
                        let endsDay = next.map { !Calendar.current.isDate($0.createdAt, inSameDayAs: message.createdAt) } ?? true
                        if startsDay { DaySeparator(date: message.createdAt) }
                        MessageBubble(
                            message: message,
                            isMine: chat.isMine(message),
                            role: couple.role(of: message.senderID),
                            status: chat.status(of: message),
                            startsGroup: startsDay || previous?.senderID != message.senderID,
                            endsGroup: endsDay || next?.senderID != message.senderID,
                            quote: quote(for: message, couple: couple),
                            isHighlighted: highlighted == message.id,
                            canAct: app.link == .connected,
                            onOpenImage: { openedImage = OpenedImage(id: $0) },
                            onOpenQuote: { jump(to: $0, proxy: proxy) },
                            onReply: { startReply(to: message) },
                            onEdit: { startEditing(message) },
                            onReact: { reaction in
                                feedback += 1
                                Task { await chat.react(to: message, with: reaction) }
                            },
                            onDelete: {
                                if editing?.id == message.id { cancelComposing() }
                                if replyingTo?.id == message.id { replyingTo = nil }
                                Task { await chat.delete(message) }
                            }
                        )
                        .id(message.id)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .scale(scale: 0.9).combined(with: .opacity)
                        ))
                    }
                    if chat.isPartnerTyping {
                        TypingBubble(role: couple.partner.role)
                            .transition(.scale(scale: 0.8, anchor: .bottomLeading).combined(with: .opacity))
                    }
                    Color.clear.frame(height: 1).id("bottom")
                        .onAppear {
                            isAtBottom = true
                            newBelow = 0
                        }
                        .onDisappear { isAtBottom = false }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .animation(.snappy(duration: 0.3), value: chat.messages)
                .animation(.snappy(duration: 0.3), value: chat.isPartnerTyping)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .sensoryFeedback(.impact(weight: .light), trigger: feedback)
            .overlay(alignment: .bottomTrailing) {
                if !isAtBottom {
                    scrollDownButton(couple) { scrollDown(proxy) }
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: isAtBottom)
            .onChange(of: chat.messages.last?.id) {
                guard let last = chat.messages.last else { return }
                // Читает историю выше: не дёргаем экран, а показываем, что внизу есть новое.
                if isAtBottom || chat.isMine(last) {
                    scrollDown(proxy)
                } else {
                    newBelow += 1
                }
            }
            .onChange(of: chat.isPartnerTyping) {
                if isAtBottom { scrollDown(proxy) }
            }
            .onChange(of: isTyping) { _, isTyping in
                guard isTyping, isAtBottom else { return }
                // Клавиатура поднимается не сразу: прокручиваем, когда она уже на месте.
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    scrollDown(proxy)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if app.link == .connected {
                inputBar(couple)
            } else {
                Text("Чат откроется снова, когда пара будет соединена.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Shared.background)
            }
        }
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    /// Показывает сообщение, на которое ответили, и ненадолго подсвечивает его.
    private func jump(to id: UUID, proxy: ScrollViewProxy) {
        guard chat.message(id: id) != nil else { return }
        withAnimation(.snappy(duration: 0.35)) {
            proxy.scrollTo(id, anchor: .center)
            highlighted = id
        }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(.smooth(duration: 0.4)) { if highlighted == id { highlighted = nil } }
        }
    }

    private func quote(for message: ChatMessage, couple: Couple) -> MessageQuote? {
        guard let id = message.replyToID else { return nil }
        guard let original = chat.message(id: id) else {
            return MessageQuote(id: id, author: "", text: "Сообщение удалено", role: couple.role(of: message.senderID), imageID: nil)
        }
        return MessageQuote(
            id: id,
            author: chat.isMine(original) ? "Вы" : couple.partner.name,
            text: original.preview,
            role: couple.role(of: original.senderID),
            imageID: original.imageID
        )
    }

    private func scrollDownButton(_ couple: Couple, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Shared.surface, in: .circle)
                .overlay(alignment: .top) {
                    if newBelow > 0 {
                        Text("\(newBelow)")
                            .font(.display(.caption2, weight: .bold))
                            .foregroundStyle(couple.partner.role.onAccent)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(couple.partner.role.accent, in: .capsule)
                            .offset(y: -10)
                    }
                }
                .frame(width: 52, height: 52)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 6)
        .padding(.bottom, 4)
        .accessibilityLabel(newBelow > 0 ? "К новым сообщениям: \(newBelow)" : "К последнему сообщению")
    }

    // MARK: Ввод

    private func startReply(to message: ChatMessage) {
        if editing != nil { cancelComposing() }
        feedback += 1
        withAnimation(.snappy(duration: 0.25)) { replyingTo = message }
        isTyping = true
    }

    private func startEditing(_ message: ChatMessage) {
        draftBeforeEditing = editing == nil ? draft : draftBeforeEditing
        withAnimation(.snappy(duration: 0.25)) {
            replyingTo = nil
            editing = message
        }
        draft = message.text
        isTyping = true
    }

    private func cancelComposing() {
        if editing != nil { draft = draftBeforeEditing }
        withAnimation(.snappy(duration: 0.25)) {
            editing = nil
            replyingTo = nil
        }
    }

    private func submit() {
        let text = draft
        if let message = editing {
            draft = draftBeforeEditing
            Task { await chat.edit(message, text: text) }
        } else {
            let reply = replyingTo?.id
            draft = ""
            Task { await chat.send(text: text, replyTo: reply) }
        }
        withAnimation(.snappy(duration: 0.25)) {
            editing = nil
            replyingTo = nil
        }
    }

    private func inputBar(_ couple: Couple) -> some View {
        let canSend = !draft.trimmed.isEmpty && draft.trimmed != editing?.text
        return VStack(spacing: 0) {
            if let message = editing ?? replyingTo {
                composingBanner(message, couple: couple)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // Всё в одной строке: фото слева, отправка появляется, когда есть что отправить.
            HStack(alignment: .bottom, spacing: 0) {
                if editing == nil {
                    Button("Отправить фото", systemImage: "photo") { isPickingPhoto = true }
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .contentShape(.rect)
                        .buttonStyle(.plain)
                }

                TextField("Сообщение", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($isTyping)
                    .padding(.vertical, 13)
                    .padding(.leading, editing == nil ? 0 : 18)
                    .onChange(of: draft) { _, text in
                        if !text.isEmpty, editing == nil { chat.userIsTyping() }
                    }

                Button(action: submit) {
                    Image(systemName: editing == nil ? "arrow.up" : "checkmark")
                        .font(.body.weight(.bold))
                        .foregroundStyle(couple.me.role.onAccent)
                        .frame(width: 38, height: 38)
                        .background(couple.me.role.accent, in: .circle)
                        .frame(width: 48, height: 48)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0)
                .scaleEffect(canSend ? 1 : 0.5)
                .animation(.snappy(duration: 0.22), value: canSend)
                .accessibilityLabel(editing == nil ? "Отправить" : "Сохранить")
                .sensoryFeedback(.impact(weight: .light), trigger: chat.messages.count) { $1 > $0 }
            }
        }
        .background(Shared.wash, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Shared.background)
    }

    /// Над полем ввода: на что отвечаем или что исправляем.
    private func composingBanner(_ message: ChatMessage, couple: Couple) -> some View {
        let role = editing == nil ? couple.role(of: message.senderID) : couple.me.role
        let title = editing != nil ? "Исправление" : chat.isMine(message) ? "Ответ себе" : "Ответ: \(couple.partner.name)"
        return HStack(spacing: 10) {
            Capsule().fill(role.accent).frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(role.accent)
                Text(message.preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Отменить", systemImage: "xmark", action: cancelComposing)
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .buttonStyle(.plain)
        }
        .padding(.leading, 16)
        .padding(.top, 6)
    }

    /// Чат без пары: объясняем, что нужно сделать.
    private func locked(_ couple: Couple) -> some View {
        ContentUnavailableView {
            Label("Чат для двоих", systemImage: "bubble.left.and.bubble.right")
        } description: {
            Text(lockedText(couple))
        } actions: {
            Button("На главную") { app.tab = .home }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(couple.me.role.onAccent)
        }
    }

    private func lockedText(_ couple: Couple) -> String {
        switch app.link {
        case .serverOff: "Переписка идёт через сервер. Подключите его, и чат заработает."
        case .waitingForPartner: "Чат откроется, когда \(couple.partner.name) введёт код приглашения."
        default: "Соедините телефоны на главной, и здесь появится ваш личный чат."
        }
    }
}

// MARK: Пузырьки

/// Сообщение, на которое ответили: показывается внутри пузырька.
private struct MessageQuote {
    let id: UUID
    let author: String
    let text: String
    let role: Role
    let imageID: UUID?
}

@MainActor
private enum MessageText {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Текст, в котором ссылки можно нажать.
    static func rich(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector else { return result }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, let range = Range(match.range, in: text),
                  let target = Range(range, in: result) else { continue }
            result[target].link = url
            result[target].underlineStyle = .single
        }
        return result
    }
}

private struct MessageBubble: View {
    static let reactions = ["❤️", "😂", "😮", "😢", "👍", "🔥"]

    let message: ChatMessage
    let isMine: Bool
    let role: Role
    let status: ChatMessage.Status
    /// Первое сообщение в серии от одного человека: перед ним отступ побольше.
    let startsGroup: Bool
    /// Последнее в серии: у него острый уголок.
    let endsGroup: Bool
    let quote: MessageQuote?
    let isHighlighted: Bool
    /// Пара соединена: можно отвечать, править и ставить реакции.
    let canAct: Bool
    let onOpenImage: (UUID) -> Void
    let onOpenQuote: (UUID) -> Void
    let onReply: () -> Void
    let onEdit: () -> Void
    let onReact: (String) -> Void
    let onDelete: () -> Void

    /// Сдвиг пузырька при свайпе «ответить».
    @State private var pull: CGFloat = 0

    private static let replyThreshold: CGFloat = 56

    var body: some View {
        HStack {
            if isMine { Spacer(minLength: 56) }
            content
                .overlay(alignment: isMine ? .bottomLeading : .bottomTrailing) { reactionBadge }
                .contextMenu { menu }
                .onTapGesture(count: 2) {
                    if canAct, !isMine { onReact(Self.reactions[0]) }
                }
            if !isMine { Spacer(minLength: 56) }
        }
        .padding(.top, startsGroup ? 8 : 0)
        .padding(.bottom, message.reaction == nil ? 0 : 14)
        .offset(x: pull)
        .background(alignment: .trailing) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Shared.wash, in: .circle)
                .opacity(Double(min(1, -pull / Self.replyThreshold)))
                .scaleEffect(min(1, 0.5 - pull / Self.replyThreshold / 2))
                .accessibilityHidden(true)
        }
        .background(role.accent.opacity(isHighlighted ? 0.14 : 0).padding(.horizontal, -12))
        .simultaneousGesture(swipeToReply, including: canAct ? .all : .subviews)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityAction(named: "Ответить") { if canAct { onReply() } }
    }

    /// Свайп влево по сообщению — ответить на него. Вертикальную прокрутку не перехватывает.
    private var swipeToReply: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                let x = value.translation.width
                guard x < 0, abs(x) > abs(value.translation.height) * 1.6 else { return }
                pull = max(-76, x * 0.55)
            }
            .onEnded { _ in
                if pull <= -Self.replyThreshold { onReply() }
                withAnimation(.snappy(duration: 0.25)) { pull = 0 }
            }
    }

    @ViewBuilder
    private var menu: some View {
        if canAct, !isMine {
            ControlGroup {
                ForEach(Self.reactions, id: \.self) { reaction in
                    Button(reaction) { onReact(reaction) }
                }
            }
            .controlGroupStyle(.compactMenu)
        }
        if canAct {
            Button("Ответить", systemImage: "arrowshape.turn.up.left", action: onReply)
        }
        if !message.text.isEmpty {
            Button("Скопировать", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = message.text
            }
        }
        if isMine, canAct, message.imageID == nil {
            Button("Изменить", systemImage: "pencil", action: onEdit)
        }
        if isMine {
            Button("Удалить у обоих", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder
    private var reactionBadge: some View {
        if let reaction = message.reaction {
            Text(reaction)
                .font(.footnote)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Shared.surface, in: .capsule)
                .overlay { Capsule().strokeBorder(Shared.background, lineWidth: 2) }
                .offset(x: isMine ? 8 : -8, y: 14)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
                .accessibilityLabel("Реакция \(reaction)")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let imageID = message.imageID {
            Button {
                onOpenImage(imageID)
            } label: {
                role.wash
                    .frame(width: 230, height: 280)
                    .overlay { StoredImage(id: imageID, maxPixels: 900).allowsHitTesting(false) }
                    .clipShape(shape)
                    .overlay(alignment: .bottomTrailing) {
                        meta
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.45), in: .capsule)
                            .padding(8)
                    }
            }
            .buttonStyle(.plain)
        } else if message.isEmojiOnly, quote == nil {
            VStack(alignment: isMine ? .trailing : .leading, spacing: 2) {
                Text(message.text).font(.system(size: 52))
                meta.foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let quote { quoteView(quote) }
                // Время стоит в конце последней строки: невидимая копия резервирует под него место.
                (Text(MessageText.rich(message.text)) + Text("  ") + Text(metaPlaceholder).font(.caption2).foregroundStyle(.clear))
                    .foregroundStyle(isMine ? role.onAccent : .white)
                    .tint(isMine ? role.onAccent : role.accent)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .overlay(alignment: .bottomTrailing) {
                meta
                    .foregroundStyle(isMine ? role.onAccent.opacity(0.6) : role.accent.opacity(0.8))
                    .padding(.trailing, 13)
                    .padding(.bottom, 9)
            }
            .background(isMine ? role.accent : role.wash, in: shape)
        }
    }

    private func quoteView(_ quote: MessageQuote) -> some View {
        let tint = isMine ? role.onAccent : quote.role.accent
        return Button {
            onOpenQuote(quote.id)
        } label: {
            HStack(spacing: 8) {
                Capsule().fill(tint).frame(width: 3)
                if let imageID = quote.imageID {
                    Color.clear
                        .frame(width: 34, height: 34)
                        .overlay { StoredImage(id: imageID, maxPixels: 200) }
                        .clipShape(.rect(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 1) {
                    if !quote.author.isEmpty {
                        Text(quote.author)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tint)
                    }
                    Text(quote.text)
                        .font(.footnote)
                        .foregroundStyle(isMine ? role.onAccent.opacity(0.75) : .white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Уголок со стороны отправителя острее: видно, откуда «говорит» пузырёк.
    private var shape: UnevenRoundedRectangle {
        let tail: CGFloat = endsGroup ? 7 : 22
        return UnevenRoundedRectangle(
            topLeadingRadius: 22, bottomLeadingRadius: isMine ? 22 : tail,
            bottomTrailingRadius: isMine ? tail : 22, topTrailingRadius: 22
        )
    }

    private var time: String {
        let time = message.createdAt.formatted(.dateTime.hour().minute().locale(Locale(identifier: "ru_RU")))
        return message.editedAt == nil ? time : "изм. \(time)"
    }

    private var metaPlaceholder: String {
        isMine ? "\(time) ✓✓" : time
    }

    private var meta: some View {
        HStack(spacing: 3) {
            Text(time)
            if isMine {
                Image(systemName: statusSymbol)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .font(.caption2.weight(.medium))
        .monospacedDigit()
    }

    private var statusSymbol: String {
        switch status {
        case .sending: "clock"
        case .sent: "checkmark"
        case .delivered: "checkmark.circle"
        case .read: "checkmark.circle.fill"
        }
    }

    private var accessibilityText: String {
        var body = message.preview
        if let reaction = message.reaction { body += ", реакция \(reaction)" }
        guard isMine else { return "\(body), \(time)" }
        let state = switch status {
        case .sending: "отправляется"
        case .sent: "отправлено"
        case .delivered: "доставлено"
        case .read: "прочитано"
        }
        return "Вы: \(body), \(time), \(state)"
    }
}

/// «Печатает…»: три точки в пузырьке партнёра.
private struct TypingBubble: View {
    let role: Role
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        let phase = sin(time * 5 - Double(index) * 0.9)
                        Circle()
                            .fill(role.accent)
                            .frame(width: 7, height: 7)
                            .opacity(reduceMotion ? 0.7 : 0.45 + 0.45 * max(0, phase))
                            .offset(y: reduceMotion ? 0 : -3 * max(0, phase))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(role.wash, in: .rect(cornerRadius: 22))
            Spacer()
        }
        .padding(.top, 8)
        .accessibilityLabel("Печатает")
    }
}

private struct DaySeparator: View {
    let date: Date

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 20)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private var text: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Сегодня" }
        if calendar.isDateInYesterday(date) { return "Вчера" }
        let sameYear = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        let format = sameYear ? Date.FormatStyle().day().month(.wide) : Date.FormatStyle().day().month(.wide).year()
        return date.formatted(format.locale(Locale(identifier: "ru_RU")))
    }
}

/// Фотография из чата на весь экран.
private struct ImageViewer: View {
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var zoom = 1.0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            StoredImage(id: id, maxPixels: 2400, contentMode: .fit)
                .scaleEffect(zoom)
                .gesture(
                    MagnifyGesture()
                        .onChanged { zoom = max(1, min(4, $0.magnification)) }
                        .onEnded { _ in withAnimation(.snappy) { zoom = 1 } }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onTapGesture { dismiss() }
            Button("Закрыть", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.18), in: .circle)
                .padding()
        }
        .preferredColorScheme(.dark)
    }
}
