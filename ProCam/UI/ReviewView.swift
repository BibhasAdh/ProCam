import SwiftUI
import UIKit

/// Full-screen viewer for this session's shots. Swipe between photos, pinch or double-tap to
/// zoom, view the capture details, and share the full-resolution original.
struct ReviewView: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var selection: UUID?
    @State private var showInfo = true
    @State private var showRGB = false

    private var current: ReviewItem? {
        model.recentCaptures.first { $0.id == selection } ?? model.recentCaptures.first
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selection) {
                ForEach(model.recentCaptures) { item in
                    ZoomableImage(image: item.image)
                        .tag(Optional(item.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showInfo.toggle() } }

            if showInfo {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    if let item = current {
                        infoPanel(item)
                    }
                }
                .transition(.opacity)
            }
        }
        .foregroundStyle(theme.foreground)
        .statusBarHidden()
        .onAppear { selection = model.recentCaptures.first?.id }
    }

    private var topBar: some View {
        HStack(spacing: 18) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.black.opacity(0.5)))
            }
            .accessibilityLabel("Close")

            Spacer()

            if let item = current, let index = model.recentCaptures.firstIndex(where: { $0.id == item.id }) {
                Text("\(index + 1) / \(model.recentCaptures.count)")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.5)))
            }

            Spacer()

            if let item = current {
                ShareLink(item: item.fileURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.black.opacity(0.5)))
                }
                .accessibilityLabel("Share original")
            }

            Button {
                if let url = URL(string: "photos-redirect://") { openURL(url) }
            } label: {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.black.opacity(0.5)))
            }
            .accessibilityLabel("Open Photos")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func infoPanel(_ item: ReviewItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TagBadge(text: item.format.label, highlighted: true)
                if let look = item.look {
                    TagBadge(text: look.uppercased())
                        .accessibilityLabel("Look \(look)")
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.secondary)
                Text(item.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.secondary)
            }
            HStack(alignment: .top, spacing: 12) {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 6) {
                    ForEach(item.info.filter { $0.id != "Format" }) { line in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.id.uppercased())
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.secondary)
                            Text(line.value)
                                .font(.footnote.weight(.medium).monospaced())
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if let histogram = item.histogram {
                    VStack(spacing: 4) {
                        HistogramView(histogram: histogram, rgb: showRGB)
                            .frame(width: 110, height: 60)
                            .onTapGesture { showRGB.toggle() }
                        Text(showRGB ? "RGB" : "LUMA")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(theme.secondary)
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Switches between luminance and RGB")
                }
            }
            Text("Saved to your library. Sharing sends the full-resolution original.")
                .font(.caption2)
                .foregroundStyle(theme.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(theme.panelFill))
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

/// Pinch to zoom, drag to pan while zoomed, double-tap to switch between fit and 2.5×.
/// Panning is off at 1×, so horizontal swipes still page between photos.
struct ZoomableImage: View {
    let image: UIImage

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if scale > 1 {
                        reset()
                    } else {
                        scale = 2.5
                        lastScale = 2.5
                    }
                }
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in scale = min(max(1, lastScale * value.magnification), 8) }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= 1.01 { withAnimation(.snappy) { reset() } }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        offset = CGSize(width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height)
                    }
                    .onEnded { _ in lastOffset = offset },
                including: scale > 1 ? .all : .subviews
            )
    }

    private func reset() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }
}
