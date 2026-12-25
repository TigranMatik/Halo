import SwiftUI

/// Recently copied things under the bar: text previews and image thumbnails, newest first.
/// Return (or a click) pastes the highlighted one into the app you were using.
struct ClipboardList: View {
    @ObservedObject var model: HaloModel
    @ObservedObject var clipboard: ClipboardHistory
    static let maxHeight: CGFloat = 380
    @State private var contentHeight: CGFloat = 60
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let items = clipboard.matching(model.query)
        let swap: AnyTransition = reduceMotion ? .opacity : AnyTransition(.blurReplace)
        VStack(spacing: 0) {
            if !clipboard.items.isEmpty {
                header.transition(swap)
            }
            if items.isEmpty {
                empty.transition(swap)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                ClipRow(item: item, selected: model.selection == i,
                                        paste: { model.paste(item) },
                                        copy: { clipboard.write(item) },
                                        delete: { clipboard.remove(item) })
                                    .id(item.id)
                            }
                        }
                        .padding(6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                    }
                    .scrollIndicators(.never)
                    .scrollDisabled(contentHeight <= ClipboardList.maxHeight)
                    .frame(height: min(contentHeight, ClipboardList.maxHeight))
                    .onChange(of: model.selection) { _, i in
                        guard let i, items.indices.contains(i) else { return }
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(items[i].id) }
                    }
                }
                .transition(swap)
            }
        }
        .animation(Motion.quick, value: items.map(\.id))
        .animation(Motion.quick, value: model.selection)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Copied today")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.8))
            Spacer(minLength: 0)
            Button {
                withAnimation(Motion.appear) { clipboard.clear() }
                model.focusTick += 1 // keep typing in the bar
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash").font(.system(size: 10, weight: .bold))
                    Text("Clear")
                }
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.6))
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .help("Clear everything you copied")
            .accessibilityLabel("Clear clipboard")
            // Clears everything, so it steps aside while a search shows only part of the list.
            .opacity(model.query.isEmpty ? 1 : 0)
            .disabled(!model.query.isEmpty)
            .accessibilityHidden(!model.query.isEmpty)
            .animation(Motion.quick, value: model.query.isEmpty)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 12)
        .padding(.bottom, 2)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "list.clipboard")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.4))
            Text(model.query.isEmpty ? "Clipboard is empty" : "No copied text matches")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.75))
            Text(model.query.isEmpty
                 ? "Things you copy today show up here. The list clears every night at midnight."
                 : "Try a different word.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
    }
}

private struct ClipRow: View {
    let item: ClipboardHistory.Item
    let selected: Bool
    let paste: () -> Void
    let copy: () -> Void
    let delete: () -> Void

    var body: some View {
        Button(action: paste) {
            HStack(alignment: .top, spacing: 10) {
                preview
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "return")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .padding(.top, 3)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.16 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            Button("Paste", action: paste)
            Button("Copy", action: copy)
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
        .accessibilityLabel("Paste \(item.text ?? "image")")
    }

    @ViewBuilder
    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch item.content {
            case .text(let s):
                Text(Self.excerpt(s))
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            case .image(let image):
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 220, maxHeight: 90, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Text(meta)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.4))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var meta: String {
        let when = item.copied.formatted(.relative(presentation: .named))
        return [item.source, when].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    /// Long clips show their start (about 3 lines), cut between words; extra blank lines collapse.
    static func excerpt(_ s: String) -> String {
        let flat = s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " \u{21B5} ")
        guard flat.count > 160 else { return flat }
        var cut = String(flat.prefix(160))
        if let space = cut.lastIndex(of: " ") { cut = String(cut[..<space]) }
        return cut + " \u{2026}"
    }
}
